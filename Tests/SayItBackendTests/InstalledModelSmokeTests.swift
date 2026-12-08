import Foundation
import SayItCore
import SayItProtocol
import Testing
@testable import SayItBackend

@Suite("Installed model smoke tests", .serialized)
struct InstalledModelSmokeTests {
    @Test("A default-only Phonon installation downloads its additional voices", .timeLimit(.minutes(3)))
    func configuredPhononVoiceUpgrade() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard auditValue("SAYIT_PHONON_UPGRADE_SMOKE", in: environment) == "1",
              let root = auditValue("SAYIT_MODEL_AUDIT_INSTALL_ROOT", in: environment) else { return }
        let catalog = try ModelCatalogLoader().bundledCatalog()
        let model = try #require(catalog.models.first { $0.id.rawValue == "phonon-31m-en" })
        var legacyJSON = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(model)) as? [String: Any]
        )
        legacyJSON["voices"] = ["default"]
        legacyJSON["files"] = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(model.files.filter { $0.source == nil })
        )
        let legacy = try JSONDecoder().decode(
            ModelDescriptor.self, from: JSONSerialization.data(withJSONObject: legacyJSON)
        )
        let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let directories = try AppDirectories.testing(root: temporary)
        let staging = directories.downloads.appending(path: "\(model.id.rawValue)-\(model.revision).partial")
        let source = URL(filePath: root).appending(path: "Application Support/Models")
            .appending(path: model.id.rawValue).appending(path: model.revision)
        for file in legacy.files {
            let destination = staging.appending(path: file.path)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try FileManager.default.copyItem(at: source.appending(path: file.path), to: destination)
        }
        let oldManager = ModelManager(
            catalog: ModelCatalog(schemaVersion: 1, generatedAt: "test", models: [legacy]),
            directories: directories, activeModelID: model.id
        )
        try await oldManager.install(model.id)
        let manager = ModelManager(catalog: catalog, directories: directories, activeModelID: model.id)
        #expect(await manager.availableVoices(for: model.id) == ["default"])
        let installed = try #require(await manager.installedURL(for: model.id))
        let weights = installed.appending(path: "model.safetensors")
        let original = try weights.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let voiceBytes = model.files.filter { $0.source != nil }.reduce(Int64(0)) { $0 + $1.byteCount }
        try await manager.install(model.id) { progress in
            #expect(progress.totalBytes == voiceBytes)
        }
        #expect(await manager.availableVoices(for: model.id) == model.voices)
        let updated = try weights.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        #expect(original.contentModificationDate == updated.contentModificationDate)
        #expect(original.fileSize == updated.fileSize)
        #expect(model.voices.count == 38)
    }

    @Test("All installed Phonon presets and imported voice files produce local speech", .timeLimit(.minutes(3)))
    @MainActor
    func configuredPhononVoiceFiles() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard auditValue("SAYIT_PHONON_VOICES_SMOKE", in: environment) == "1",
              let root = auditValue("SAYIT_MODEL_AUDIT_ROOT", in: environment) else { return }
        let model = try #require(ModelCatalogLoader().bundledCatalog().models.first {
            $0.id.rawValue == "phonon-31m-en"
        })
        let directory = URL(filePath: root, directoryHint: .isDirectory)
            .appending(path: model.id.rawValue).appending(path: model.revision)
        let synthesizer = SynthesisActor { _ in directory }
        #expect(model.voices.count == 38)
        for voice in model.voices {
            let request = SpeechRequest(
                cleanedText: CleanedText(text: "Hello from Phonon.", title: "Voice test", detectedLanguage: "en", cleanupSummary: CleanupSummary(sourceFormat: "plainText"), requiresLongTextConfirmation: false),
                model: model, voice: voice, language: "en", source: .preview
            )
            var samples: [Float] = []
            var finished = false
            for try await event in await synthesizer.synthesize(request) {
                if case .audio(let chunk) = event {
                    #expect(chunk.sampleRate == 24_000)
                    samples.append(contentsOf: chunk.samples)
                }
                if case .completed = event { finished = true }
            }
            #expect(finished, "Preset: \(voice)")
            #expect(samples.count > 1000, "Preset: \(voice)")
            #expect(samples.allSatisfy { $0.isFinite }, "Preset: \(voice)")
            #expect(samples.contains { abs($0) > 0.001 }, "Preset: \(voice)")
        }
        let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let store = VoiceProfileStore(directories: try AppDirectories.testing(root: temporary))
        let voiceData = try Data(contentsOf: directory.appending(path: "voices/Zoey.safetensors"))
        let profile = try store.importPhononVoice(data: voiceData, modelID: model.id.rawValue, name: "Imported Phonon")
        let record = try #require(store.record(id: profile.id))
        let reference = VoiceReference(phononEmbeddingURL: try store.referenceURL(for: record))
        let request = SpeechRequest(
            cleanedText: CleanedText(text: "My imported voice runs locally.", title: "Import test", detectedLanguage: "en", cleanupSummary: CleanupSummary(sourceFormat: "plainText"), requiresLongTextConfirmation: false),
            model: model, voice: nil, language: "en", voiceMode: .savedProfile,
            voiceReference: reference, voiceProfileID: profile.id, source: .preview
        )
        var importedSamples: [Float] = []
        for try await event in await synthesizer.synthesize(request) {
            if case .audio(let chunk) = event { importedSamples.append(contentsOf: chunk.samples) }
        }
        #expect(importedSamples.count > 1000)
        #expect(importedSamples.allSatisfy { $0.isFinite })
        #expect(importedSamples.contains { abs($0) > 0.001 })
        let preview = try await synthesizer.generateVoiceSample(
            model: model, text: "Preview my imported voice.", language: "en",
            tuning: VoiceSynthesisTuning(preset: "natural", parameters: [:]),
            seed: 42, reference: reference
        )
        #expect(preview.samples.count > 1000)
        #expect(preview.samples.allSatisfy { $0.isFinite })
        #expect(preview.samples.contains { abs($0) > 0.001 })
        await synthesizer.unloadModel()
    }

    @Test("Configured Phonon or Woof speech cancels, restarts, and reloads", .timeLimit(.minutes(1)))
    func configuredModelRestartsAfterCancellation() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let modelID = auditValue("SAYIT_MODEL_AUDIT_ID", in: environment),
              ["phonon-31m-en", "underdog-woof"].contains(modelID),
              let root = auditValue("SAYIT_MODEL_AUDIT_ROOT", in: environment) else {
            return
        }
        let model = try #require(
            ModelCatalogLoader().bundledCatalog().models.first {
                $0.id == ModelID(modelID)
            }
        )
        let directory = URL(filePath: root, directoryHint: .isDirectory)
            .appending(path: model.id.rawValue)
            .appending(path: model.revision)
        let synthesizer = SynthesisActor { id in id == model.id ? directory : nil }
        let longRequest = smokeRequest(
            model: model,
            text: String(repeating: "This passage tests interruption during streamed speech. ", count: 100)
        )
        var receivedAudio = false
        var cancelled = false
        var completed = false
        do {
            for try await event in await synthesizer.synthesize(longRequest) {
                switch event {
                case .audio where !receivedAudio:
                    receivedAudio = true
                    await synthesizer.cancelCurrentRequest()
                case .cancelled:
                    cancelled = true
                case .completed:
                    completed = true
                default:
                    break
                }
            }
        } catch is CancellationError {
            cancelled = true
        }
        #expect(receivedAudio)
        #expect(cancelled)
        #expect(!completed)

        for reload in [false, true] {
            if reload { await synthesizer.unloadModel() }
            let request = smokeRequest(model: model, text: "Speech restarts clearly after stopping.")
            var samples: [Float] = []
            var audioEvents = 0
            var loaded = false
            var finished = false
            for try await event in await synthesizer.synthesize(request) {
                switch event {
                case .modelLoaded:
                    loaded = true
                case .audio(let chunk):
                    #expect(chunk.requestID == request.id)
                    #expect(chunk.sampleRate == 24_000)
                    samples.append(contentsOf: chunk.samples)
                    audioEvents += 1
                case .completed:
                    finished = true
                default:
                    break
                }
            }
            #expect(finished)
            #expect(loaded == reload)
            #expect(audioEvents > 1)
            #expect(samples.count > 1_000)
            #expect(samples.allSatisfy { $0.isFinite })
            #expect(samples.contains { abs($0) > 0.001 })
        }
        await synthesizer.unloadModel()
    }

    private func smokeRequest(model: ModelDescriptor, text: String) -> SpeechRequest {
        SpeechRequest(
            cleanedText: CleanedText(
                text: text, title: "Speech smoke test", detectedLanguage: "en",
                cleanupSummary: CleanupSummary(sourceFormat: "plainText"),
                requiresLongTextConfirmation: false
            ),
            model: model, voice: model.defaultVoice, language: "en", source: .preview
        )
    }

    @Test("Configured local snapshot imports into the isolated audit profile")
    func configuredModelImportsSnapshot() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let modelID = auditValue("SAYIT_MODEL_AUDIT_IMPORT_ID", in: environment),
              let source = auditValue("SAYIT_MODEL_AUDIT_IMPORT_SOURCE", in: environment) else {
            return
        }
#if SAYIT_MODEL_AUDIT_BUILD
        let catalog = try ModelCatalogLoader().bundledCatalog()
        let model = try #require(catalog.models.first { $0.id.rawValue == modelID })
        let directories = try AppDirectories.shared(appGroupIdentifier: "app.sayit.audit")
        let manager = ModelManager(
            catalog: catalog, directories: directories, activeModelID: ModelID("model-audit")
        )
        try await manager.importLocalModel(model, from: URL(filePath: source))
        #expect(await manager.installedURL(for: model.id) != nil)
        print("MODEL_AUDIT_IMPORT_RESULT id=\(model.id.rawValue) imported=true")
#else
        Issue.record("Snapshot import requires SAYIT_MODEL_AUDIT_BUILD isolation.")
#endif
    }

    @Test("Configured model completes its production download")
    func configuredModelCompletesDownload() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let modelID = auditValue(
            "SAYIT_MODEL_AUDIT_INSTALL_ID",
            in: environment
        ) else {
            return
        }

        let catalog = try ModelCatalogLoader().bundledCatalog()
        let model = try #require(catalog.models.first {
            $0.id.rawValue == modelID
        })
        let directories: AppDirectories
        if let installRoot = auditValue(
            "SAYIT_MODEL_AUDIT_INSTALL_ROOT",
            in: environment
        ) {
            directories = try AppDirectories.testing(
                root: URL(filePath: installRoot, directoryHint: .isDirectory)
            )
        } else {
            directories = try AppDirectories.shared(
                appGroupIdentifier: "app.sayit.audit"
            )
        }
        let manager = ModelManager(
            catalog: catalog,
            directories: directories,
            activeModelID: ModelID("model-audit")
        )
        try await manager.install(model.id)
        print("MODEL_AUDIT_DOWNLOAD_RESULT id=\(model.id.rawValue) downloaded=true")
        try await manager.markDependenciesVerified(model.id)

        #expect(await manager.installedURL(for: model.id) != nil)
        print("MODEL_AUDIT_INSTALL_RESULT id=\(model.id.rawValue) installed=true")
    }

    @Test("Configured model generates finite, audible samples")
    @MainActor
    func configuredModelGeneratesAudio() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let modelID = auditValue("SAYIT_MODEL_AUDIT_ID", in: environment),
              let modelsRoot = auditValue(
                  "SAYIT_MODEL_AUDIT_ROOT",
                  in: environment
              ) else {
            return
        }

        let model = try #require(
            ModelCatalogLoader().bundledCatalog().models.first {
                $0.id.rawValue == modelID
            }
        )
        let modelsRootURL = URL(filePath: modelsRoot, directoryHint: .isDirectory)
        setenv(
            "HF_HUB_CACHE",
            modelsRootURL.deletingLastPathComponent()
                .appending(path: "Hugging Face", directoryHint: .isDirectory)
                .path,
            1
        )
        let modelURL = modelsRootURL
            .appending(path: model.id.rawValue, directoryHint: .isDirectory)
            .appending(path: model.revision, directoryHint: .isDirectory)
        let synthesizer = SynthesisActor(
            modelURLProvider: { requestedID in
                requestedID == model.id ? modelURL : nil
            }
        )
        let voiceReference = auditValue(
            "SAYIT_MODEL_AUDIT_REFERENCE",
            in: environment
        ).map {
            VoiceReference(
                audioURL: URL(filePath: $0),
                transcript: auditValue(
                    "SAYIT_MODEL_AUDIT_REFERENCE_TEXT",
                    in: environment
                )
            )
        }
        let auditVoiceDescription = auditValue(
            "SAYIT_MODEL_AUDIT_VOICE_DESCRIPTION",
            in: environment
        )
        let voices: [String?]
        if environment["SAYIT_MODEL_AUDIT_ALL_VOICES"] == "1",
           !model.voices.isEmpty {
            voices = model.voices.map(Optional.some)
        } else if let requestedVoice = auditValue(
            "SAYIT_MODEL_AUDIT_VOICE",
            in: environment
        ) {
            voices = [requestedVoice]
        } else if auditVoiceDescription != nil,
                  model.capabilities.voiceDescription {
            voices = [nil]
        } else {
            voices = [model.defaultVoice]
        }
        let auditText = auditValue("SAYIT_MODEL_AUDIT_TEXT", in: environment)
        let auditLanguage = auditValue(
            "SAYIT_MODEL_AUDIT_LANGUAGE",
            in: environment
        )
        let auditSpeakingPace = auditValue(
            "SAYIT_MODEL_AUDIT_SPEAKING_PACE",
            in: environment
        )
        .flatMap(Double.init)
        .flatMap(SpeakingPace.init(rawValue:))
            ?? .natural

        let repeats = max(
            1,
            auditValue("SAYIT_MODEL_AUDIT_REPEATS", in: environment).flatMap(Int.init) ?? 1
        )
        let shouldPreload = environment["SAYIT_MODEL_AUDIT_PRELOAD"] == "1"

        for voice in voices {
            let voiceName = voice ?? "none"
            let language = auditLanguage
                ?? model.inferredLanguage(forPresetVoice: voice)
                ?? model.defaultLanguage
            if shouldPreload {
                let preloadStart = ContinuousClock.now
                await synthesizer.preloadModel(
                    model,
                    voice: voice,
                    voiceReference: voiceReference,
                    language: language
                )
                await synthesizer.waitForActiveOperation()
                let preloadElapsed = preloadStart.duration(to: .now)
                let preloadSeconds = Double(preloadElapsed.components.seconds)
                    + Double(preloadElapsed.components.attoseconds) / 1e18
                print("MODEL_AUDIT_PRELOAD id=\(model.id.rawValue) voice=\(voiceName) seconds=\(preloadSeconds)")
            }
            for iteration in 1...repeats {
                let request = SpeechRequest(
                    cleanedText: CleanedText(
                        text: auditText ?? sampleText(for: model, language: language),
                        title: "Model audit",
                        detectedLanguage: language ?? "en",
                        cleanupSummary: CleanupSummary(sourceFormat: "plainText"),
                        requiresLongTextConfirmation: false
                    ),
                    model: model,
                    voice: voice,
                    language: language,
                    voiceDescription: model.capabilities.voiceDescription
                        ? auditVoiceDescription
                            ?? "A calm, clear adult voice with natural pacing."
                        : nil,
                    voiceMode: voiceReference == nil
                        ? model.capabilities.supportsRandomVoiceSampling
                            ? .automaticStable
                            : .standard
                        : .savedProfile,
                    voiceReference: voiceReference,
                    speakingPace: model.supportsNativeSpeakingPace
                        ? auditSpeakingPace
                        : .natural,
                    source: .preview
                )

                let startedAt = ContinuousClock.now
                let playback = environment["SAYIT_MODEL_AUDIT_PLAYBACK"] == "1" ? PlaybackController() : nil
                var firstPlaybackSeconds: Double?
                var rebufferCount = 0
                var previousState = PlaybackState.idle
                func elapsedSeconds() -> Double {
                    let elapsed = startedAt.duration(to: .now)
                    return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                }
                playback?.onStateChange = { state in
                    if state == .playing, firstPlaybackSeconds == nil { firstPlaybackSeconds = elapsedSeconds() }
                    if state == .buffering, previousState == .playing { rebufferCount += 1 }
                    previousState = state
                }
                playback?.volume = 0
                if let rate = auditValue("SAYIT_MODEL_AUDIT_PLAYBACK_RATE", in: environment).flatMap(Double.init) {
                    playback?.rate = rate
                }
                playback?.setPlaybackMode(model.playbackMode)
                playback?.prepare(
                    requestID: request.id,
                    title: "Timing audit",
                    estimatedDuration: Double(request.cleanedText.text.count) / 14,
                    modelID: model.id.rawValue
                )
                playback?.setSpokenText(request.cleanedText.text)
                defer { playback?.stop() }
                let stream = await synthesizer.synthesize(request)
                var samples: [Float] = []
                var firstAudioSeconds: Double?
                var audioEventCount = 0
                var sampleRate = 0.0
                var synthesizedChunks: [SpeechChunk] = []
                var chunkDurations: [Double] = []
                for try await event in stream {
                    switch event {
                    case .chunkStarted(_, let chunk):
                        synthesizedChunks.append(chunk)
                        playback?.appendSpokenChunk(PlaybackTextChunk(
                            textStart: chunk.sourceRange.lowerBound,
                            textEnd: chunk.sourceRange.upperBound,
                            audioStart: playback?.generatedDuration ?? 0
                        ))
                    case .audio(let chunk):
                        if firstAudioSeconds == nil {
                            let elapsed = startedAt.duration(to: .now)
                            firstAudioSeconds = Double(elapsed.components.seconds)
                                + Double(elapsed.components.attoseconds) / 1e18
                        }
                        audioEventCount += 1
                        samples.append(contentsOf: chunk.samples)
                        sampleRate = chunk.sampleRate
                        try playback?.enqueue(chunk)
                        if playback?.shouldStartWhenBuffered == true { playback?.play() }
                    case .progress(let progress):
                        playback?.observeSynthesisProgress(progress)
                        if playback?.shouldStartWhenBuffered == true { playback?.play() }
                    case .metrics(let metrics):
                        chunkDurations.append(metrics.audioDuration)
                        if let playback, let chunk = playback.spokenChunks.last {
                            playback.appendSpokenChunk(PlaybackTextChunk(
                                textStart: chunk.textStart,
                                textEnd: chunk.textEnd,
                                audioStart: chunk.audioStart,
                                audioEnd: playback.generatedDuration + metrics.trailingAudioDuration
                            ))
                            playback.observeSynthesisMetrics(metrics)
                            if playback.shouldStartWhenBuffered { playback.play() }
                        }
                        print("MODEL_AUDIT_CHUNK index=\(metrics.chunkIndex) generation=\(metrics.generationDuration) audio=\(metrics.audioDuration) rtf=\(metrics.realTimeFactor)")
                    case .timing(let timing):
                        #expect(timing.duration.isFinite && timing.duration >= 0)
                        print("MODEL_AUDIT_TIMING phase=\(timing.phase.rawValue) seconds=\(timing.duration)")
                    case .completed:
                        playback?.finishBuffering()
                    default:
                        break
                    }
                }

                let elapsed = startedAt.duration(to: .now)
                let seconds = Double(elapsed.components.seconds)
                    + Double(elapsed.components.attoseconds) / 1e18
                if let playback {
                    let deadline = ContinuousClock.now.advanced(by: .seconds(playback.generatedDuration + 10))
                    while playback.state == .playing || playback.state == .buffering {
                        if ContinuousClock.now >= deadline { break }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    #expect(playback.state == .finished)
                    #expect(rebufferCount == 0, "Adaptive playback ran out of audio")
                    #expect(firstPlaybackSeconds != nil)
                    print("MODEL_AUDIT_PLAYBACK firstStart=\(firstPlaybackSeconds ?? -1) synthesisComplete=\(seconds) rebuffers=\(rebufferCount)")
                }
                let finiteSamples = samples.filter(\.isFinite)
                let peak = finiteSamples.map { abs($0) }.max() ?? 0
                let rms = finiteSamples.isEmpty
                    ? 0
                    : sqrt(
                        finiteSamples.reduce(0.0) { sum, sample in
                            sum + Double(sample * sample)
                        } / Double(finiteSamples.count)
                    )
                let audioDuration = sampleRate > 0
                    ? Double(samples.count) / sampleRate
                    : 0
                print(
                    "MODEL_AUDIT_RESULT id=\(model.id.rawValue) "
                        + "voice=\(voiceName) "
                        + "run=\(iteration) "
                        + "samples=\(samples.count) rate=\(sampleRate) "
                        + "duration=\(audioDuration) peak=\(peak) rms=\(rms) "
                        + "elapsed=\(seconds) firstAudio=\(firstAudioSeconds ?? -1) "
                        + "audioEvents=\(audioEventCount) "
                        + "rtf=\(audioDuration > 0 ? seconds / audioDuration : -1) "
                        + "peakFootprintBytes=\(peakPhysicalFootprint() ?? 0)"
                )

                #expect(samples.count > 1_000, "No audio for voice \(voiceName)")
                #expect(
                    finiteSamples.count == samples.count,
                    "Non-finite audio for voice \(voiceName)"
                )
                #expect(sampleRate >= 8_000, "Invalid rate for voice \(voiceName)")
                #expect(peak > 0.001, "Silent audio for voice \(voiceName)")
                #expect(rms > 0.0001, "Silent audio for voice \(voiceName)")

                if let outputPath = auditValue(
                    "SAYIT_MODEL_AUDIT_OUTPUT",
                    in: environment
                ),
                   voices.count == 1 {
                    let baseURL = URL(filePath: outputPath)
                    let outputURL: URL
                    if repeats > 1 {
                        let stem = baseURL.deletingPathExtension().lastPathComponent
                        let ext = baseURL.pathExtension
                        let runName = ext.isEmpty
                            ? "\(stem)-run\(iteration)"
                            : "\(stem)-run\(iteration).\(ext)"
                        outputURL = baseURL.deletingLastPathComponent().appending(path: runName)
                    } else {
                        outputURL = baseURL
                    }
                    let outputDirectory = outputURL.deletingLastPathComponent()
                    try FileManager.default.createDirectory(
                        at: outputDirectory,
                        withIntermediateDirectories: true
                    )
                    let archive = AudioArchive(directory: outputDirectory)
                    try await archive.writeWAV(
                        samples: samples,
                        sampleRate: sampleRate,
                        destination: outputURL
                    )
                    let diagnostics = synthesizedChunks.enumerated().map {
                        index, chunk in
                        let duration = chunkDurations.indices.contains(index)
                            ? chunkDurations[index]
                            : 0
                        return "\(chunk.id)\t\(chunk.text.count)\t\(duration)\t\(chunk.text)"
                    }.joined(separator: "\n")
                    try diagnostics.write(
                        to: outputURL.appendingPathExtension("chunks.txt"),
                        atomically: true,
                        encoding: .utf8
                    )
                    print("MODEL_AUDIT_OUTPUT path=\(outputURL.path)")
                }
            }
        }
        await synthesizer.unloadModel()
    }

    /// Process-lifetime peak footprint, which includes Metal allocations on
    /// Apple silicon, so audits can compare model and reference memory cost.
    private func peakPhysicalFootprint() -> Int64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.ledger_phys_footprint_peak : nil
    }

    private func auditValue(
        _ key: String,
        in environment: [String: String]
    ) -> String? {
        guard let value = environment[key],
              !value.isEmpty,
              !value.hasPrefix("$(") else {
            return nil
        }
        return value
    }

    private func sampleText(
        for model: ModelDescriptor,
        language: String?
    ) -> String {
        switch language?.lowercased() {
        case "es":
            "Hoy es un día tranquilo. Esta es una prueba breve de una voz clara."
        case "fr":
            "Aujourd’hui est une journée calme. Ceci est un bref test vocal."
        case "ja":
            "今日は穏やかな一日です。自然で明瞭な声のテストをしています。"
        case "cmn", "zh":
            "今天是平静的一天。这是一次清晰自然的语音测试。"
        default:
            "Today is a calm day. This is a short test of clear, natural speech."
        }
    }
}
