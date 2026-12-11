import Foundation
import SayItCore
import Testing
@testable import SayItBackend

@Suite("Synthesis actor lifecycle")
struct SynthesisActorTests {
    @Test("Missing model URLs fail voice samples without loading MLX")
    func missingVoiceSampleModel() async throws {
        let requestedIDs = ModelIDRecorder()
        let synthesizer = SynthesisActor { id in
            await requestedIDs.append(id)
            return nil
        }
        let model = try #require(
            ModelCatalogLoader().bundledCatalog().models.first
        )

        await #expect(throws: SynthesisError.self) {
            _ = try await synthesizer.generateVoiceSample(
                model: model,
                text: "Sample",
                language: model.defaultLanguage,
                tuning: VoiceSynthesisTuning(
                    preset: "natural",
                    parameters: [:]
                ),
                seed: 7
            )
        }
        #expect(await requestedIDs.values == [model.id])
        await synthesizer.cancelCurrentRequest()
        await synthesizer.unloadModel()
    }

    @Test("Synthesis streams loading then surface missing installations")
    func missingModelStream() async throws {
        let synthesizer = SynthesisActor { _ in nil }
        let model = try #require(
            ModelCatalogLoader().bundledCatalog().models.first
        )
        let request = SpeechRequest(
            cleanedText: CleanedText(
                text: "Short text.",
                title: "Short text",
                detectedLanguage: "en",
                cleanupSummary: CleanupSummary(sourceFormat: "plainText"),
                requiresLongTextConfirmation: false
            ),
            model: model,
            voice: model.defaultVoice,
            language: model.defaultLanguage,
            source: .frontend
        )
        let stream = await synthesizer.synthesize(request)
        var events: [SynthesisEvent] = []
        do {
            for try await event in stream {
                events.append(event)
            }
            Issue.record("Expected synthesis to fail")
        } catch let error as SynthesisError {
            #expect(error.errorDescription?.contains("not installed") == true)
        }
        #expect(events.contains { event in
            if case .loadingModel(let id) = event { return id == model.id }
            return false
        })
    }

    @Test("Configuration clamps negative timing and supports dependency-free models")
    func configurationAndDependencyPreparation() async throws {
        let synthesizer = SynthesisActor { _ in nil }
        await synthesizer.updateConfiguration(
            chunkTarget: 1,
            chunkDelay: -1,
            paragraphPause: -1,
            idleUnloadDelay: -1
        )
        let qwen = try #require(
            ModelCatalogLoader().bundledCatalog().models.first {
                $0.modelType.lowercased() == "qwen3_tts"
            }
        )
        try await synthesizer.prepareDependencies(for: qwen)
        await synthesizer.cancelCurrentRequest()
        await synthesizer.unloadModel()
    }

    @Test("Orpheus long form stays below its audio-token ceiling")
    func orpheusLongFormChunking() {
        let text = """
        The first paragraph introduces one complete idea in a measured voice and should never be joined to unrelated material from another block.

        The second paragraph continues with a distinct subject, enough words to require several safe synthesis requests, and a clear ending.
        """
        let chunks = SynthesisActor.boundedChunker(
            TextChunker(),
            characterLimit: SynthesisActor.orpheusCharacterLimit
        ).chunks(for: text)

        #expect(chunks.count >= 3)
        #expect(chunks.allSatisfy { $0.text.count <= 120 })
        #expect(chunks.contains { $0.text.hasPrefix("The second paragraph") })
        #expect(
            chunks.flatMap { $0.text.split(whereSeparator: \.isWhitespace) }
                == text.split(whereSeparator: \.isWhitespace)
        )
    }

    @Test("Mono reference resampling matches scalar linear interpolation including the final sample")
    func resampleMonoEndpointParity() {
        let input: [Float] = (0..<17).map { index in
            sin(Float(index) * 0.37) + Float(index) * 0.05
        }
        for (sourceRate, targetRate) in [(16_000.0, 24_000.0), (44_100.0, 24_000.0), (24_000.0, 44_100.0)] {
            let resampled = SynthesisActor.resampleMono(
                input,
                from: sourceRate,
                to: targetRate
            )
            let expectedCount = max(Int(Double(input.count) * targetRate / sourceRate), 1)
            #expect(resampled.count == expectedCount)
            let step = Float(sourceRate / targetRate)
            for outIndex in 0..<expectedCount {
                let rawPos = Float(outIndex) * step
                let clamped = min(max(rawPos, 0), Float(input.count - 1))
                let lo = Int(floor(clamped))
                let hi = min(lo + 1, input.count - 1)
                let frac = clamped - Float(lo)
                let expected = input[lo] + (input[hi] - input[lo]) * frac
                #expect(abs(resampled[outIndex] - expected) < 1e-5)
            }
            #expect(resampled.allSatisfy { $0.isFinite })
        }

        // Single-sample and matching-rate edge cases.
        #expect(SynthesisActor.resampleMono([0.42], from: 16_000, to: 24_000) == [0.42])
        #expect(SynthesisActor.resampleMono(input, from: 24_000, to: 24_000) == input)
        #expect(SynthesisActor.resampleMono([], from: 16_000, to: 24_000).isEmpty)
    }

    @Test("Automatic voice anchor policy covers single-chunk, threshold boundaries, and retry splits")
    func automaticStableAnchorPolicy() {
        // Single-chunk requests skip anchor synthesis altogether.
        #expect(
            SynthesisActor.automaticStableAnchorAction(
                voiceMode: .automaticStable,
                supportsRandomVoiceSampling: true,
                hasReferenceAudio: false,
                chunkCount: 1,
                firstChunkLength: 100
            ) == .none
        )
        // Multi-chunk below the 36-char threshold synthesizes an upfront anchor.
        #expect(
            SynthesisActor.automaticStableAnchorAction(
                voiceMode: .automaticStable,
                supportsRandomVoiceSampling: true,
                hasReferenceAudio: false,
                chunkCount: 2,
                firstChunkLength: 35
            ) == .synthesizeAnchorUpfront
        )
        // Multi-chunk at or above 36 chars self-anchors on chunk 0.
        #expect(
            SynthesisActor.automaticStableAnchorAction(
                voiceMode: .automaticStable,
                supportsRandomVoiceSampling: true,
                hasReferenceAudio: false,
                chunkCount: 2,
                firstChunkLength: 36
            ) == .selfAnchorFirstChunk
        )
        // Existing reference audio or non-automatic modes never re-anchor.
        #expect(
            SynthesisActor.automaticStableAnchorAction(
                voiceMode: .automaticStable,
                supportsRandomVoiceSampling: true,
                hasReferenceAudio: true,
                chunkCount: 3,
                firstChunkLength: 40
            ) == .none
        )
        #expect(
            SynthesisActor.automaticStableAnchorAction(
                voiceMode: .standard,
                supportsRandomVoiceSampling: true,
                hasReferenceAudio: false,
                chunkCount: 3,
                firstChunkLength: 40
            ) == .none
        )
    }

    @Test("Qwen3 conditioning cache only stores persistent saved profiles")
    func qwen3ConditioningCachePolicy() {
        #expect(SynthesisActor.shouldCacheQwen3Conditioning(voiceMode: .savedProfile))
        #expect(!SynthesisActor.shouldCacheQwen3Conditioning(voiceMode: .automaticStable))
        #expect(!SynthesisActor.shouldCacheQwen3Conditioning(voiceMode: .standard))
        #expect(!SynthesisActor.shouldCacheQwen3Conditioning(voiceMode: .randomPerParagraph))
    }

    @Test("Ming chunker keeps long paragraphs within per-chunk limits and normalizes language tags")
    func mingChunkerAndLanguageNormalization() {
        let paragraph = Array(
            repeating: "This sentence keeps Ming generation safely inside its step budget.",
            count: 8
        ).joined(separator: " ")
        let chunks = SynthesisActor.boundedChunker(
            TextChunker(),
            characterLimit: SynthesisActor.mingCharacterLimit
        ).chunks(for: paragraph)
        #expect(chunks.count > 1)
        #expect(chunks.allSatisfy { $0.text.count <= 240 })
        #expect(SynthesisActor.normalizedMingLanguage("en-US") == "en")
        #expect(SynthesisActor.normalizedMingLanguage("zh_CN") == "zh")
        #expect(SynthesisActor.normalizedMingLanguage("   ") == nil)
    }

    @Test("ZONOS3 bounds oversized text blocks and clamps unstable fast speaking pace")
    func zonos3ChunkingAndSpeakingPaceClamp() {
        let oversizedConfigured = TextChunker(
            targetCharacterCount: 1_714,
            hardCharacterLimit: 2_064
        )
        let boundedLarge = SynthesisActor.boundedChunker(
            oversizedConfigured,
            characterLimit: SynthesisActor.zonos3CharacterLimit
        )
        #expect(boundedLarge.targetCharacterCount == 450)
        #expect(boundedLarge.hardCharacterLimit == 450)

        let compactConfigured = TextChunker(
            targetCharacterCount: 150,
            hardCharacterLimit: 1_000
        )
        let boundedCompact = SynthesisActor.boundedChunker(
            compactConfigured,
            characterLimit: SynthesisActor.zonos3CharacterLimit
        )
        #expect(boundedCompact.targetCharacterCount == 150)
        #expect(boundedCompact.hardCharacterLimit == 450)

        let longText = """
        \(Array(repeating: "This long paragraph stays well inside ZONOS3's reliable utterance window.", count: 10).joined(separator: " "))

        \(Array(repeating: "The second paragraph continues after the first without exceeding the limit.", count: 8).joined(separator: " "))
        """
        let chunks = boundedLarge.chunks(for: longText)
        #expect(chunks.count >= 4)
        #expect(chunks.allSatisfy { $0.text.count <= 450 })
        #expect(chunks.contains { $0.text.contains("The second paragraph") })
        #expect(
            chunks.flatMap { $0.text.split(whereSeparator: \.isWhitespace) }
                == longText.split(whereSeparator: \.isWhitespace)
        )

        #expect(SynthesisActor.resolvedZonos3Speed(for: .slower) == 0.75)
        #expect(SynthesisActor.resolvedZonos3Speed(for: .slow) == 0.9)
        #expect(SynthesisActor.resolvedZonos3Speed(for: .natural) == 1.0)
        #expect(SynthesisActor.resolvedZonos3Speed(for: .brisk) == 1.1)
        #expect(SynthesisActor.resolvedZonos3Speed(for: .fast) == 1.25)
        #expect(SynthesisActor.resolvedZonos3Speed(for: .faster) == 1.25)
    }

    @Test("Capped models pack short paragraphs into shared model calls up to their limit")
    func cappedModelsPackParagraphsUpToLimit() {
        // Mirrors an article with short paragraphs and one long paragraph.
        let paragraphs = [
            "This first paragraph sets the scene in a single sentence of moderate length for the reader.",
            "The second paragraph is short. It adds one more thought.",
            Array(
                repeating: "The third paragraph keeps going with several sentences of similar length.",
                count: 6
            ).joined(separator: " "),
            "A closing paragraph wraps everything up.",
            "One more short paragraph follows it."
        ]
        let text = paragraphs.joined(separator: "\n\n")
        let configured = TextChunker(targetCharacterCount: 1_700, hardCharacterLimit: 2_050)
        let limit = SynthesisActor.zonos3CharacterLimit
        let chunks = SynthesisActor.boundedChunker(configured, characterLimit: limit)
            .chunks(for: text)

        #expect(chunks.allSatisfy { $0.text.count <= limit })
        // The first two short paragraphs share one generation instead of two.
        #expect(chunks[0].text.contains("It adds one more thought."))
        // The two trailing short paragraphs share a generation, packed after the
        // end of the long paragraph rather than each starting a new one.
        #expect(chunks.last?.text.contains("A closing paragraph wraps everything up.") == true)
        #expect(chunks.last?.text.hasSuffix("One more short paragraph follows it.") == true)
        // Packing to the limit leaves fewer calls than one per paragraph or sentence.
        #expect(chunks.count < paragraphs.count)
        // Every block except the last is filled past the old 300-character target
        // whenever the next sentence would still have fit.
        for (current, next) in zip(chunks, chunks.dropFirst()) {
            let firstSentenceOfNext = next.text.split(separator: ".", maxSplits: 1).first?.count ?? 0
            #expect(current.text.count + 2 + firstSentenceOfNext > limit)
        }
        #expect(
            chunks.flatMap { $0.text.split(whereSeparator: \.isWhitespace) }
                == text.split(whereSeparator: \.isWhitespace)
        )
    }

    @Test("Model character limits bound every token-capped architecture against oversized blocks")
    func modelCharacterLimitsCoverTokenCappedArchitectures() throws {
        let oversized = TextChunker(
            targetCharacterCount: 1_714,
            hardCharacterLimit: 2_064
        )
        let expected: [(String, Int)] = [
            ("orpheus", 120),
            ("llama_tts", 120),
            ("qwen3", 120),
            ("irodori_tts", 200),
            ("ming_dense", 240),
            ("ming_tiny", 240),
            ("chatterbox", 300),
            ("chatterbox_turbo", 300),
            ("echo_tts", 300),
            ("breeze_tts", 300),
            ("indextts", 300),
            ("zonos3", 450),
            ("higgs_audio_v3", 450),
            ("csm", 650),
            ("vibevoice_streaming", 650)
        ]
        for (modelType, limit) in expected {
            let modelLimit = try #require(
                SynthesisActor.modelCharacterLimit(forModelType: modelType),
                "Missing character limit for \(modelType)"
            )
            #expect(modelLimit == limit, "Limit mismatch for \(modelType)")
            let bounded = SynthesisActor.boundedChunker(oversized, characterLimit: modelLimit)
            #expect(bounded.targetCharacterCount == limit, "Target mismatch for \(modelType)")
            #expect(bounded.hardCharacterLimit == limit, "Hard limit mismatch for \(modelType)")
        }
        for unbounded in ["kokoro", "qwen3_tts", "pocket_tts", "phonon", "voxtral_tts", "voxcpm2"] {
            #expect(
                SynthesisActor.modelCharacterLimit(forModelType: unbounded) == nil,
                "Unexpected limit for \(unbounded)"
            )
        }
    }

    @Test("Separate model calls pause at paragraphs and sentence ends but not mid-sentence")
    func boundaryPausesBetweenModelCalls() {
        func frames(paragraph: Bool, listItem: Bool = false, sentenceEnd: Bool) -> Int {
            SynthesisActor.boundaryPauseFrameCount(
                sampleRate: 1_000,
                paragraphPause: 0.2,
                startsParagraph: paragraph,
                startsListItem: listItem,
                followsSentenceEnd: sentenceEnd
            )
        }
        #expect(frames(paragraph: true, sentenceEnd: true) == 200)
        #expect(frames(paragraph: true, sentenceEnd: false) == 200)
        #expect(frames(paragraph: false, listItem: true, sentenceEnd: false) == 250)
        #expect(frames(paragraph: false, sentenceEnd: true) == 100)
        #expect(frames(paragraph: false, sentenceEnd: false) == 0)
        #expect(SynthesisActor.boundaryPauseFrameCount(
            sampleRate: 1_000,
            paragraphPause: 0,
            startsParagraph: false,
            startsListItem: false,
            followsSentenceEnd: true
        ) == 0)

        #expect(SynthesisActor.endsSentence("It ends here."))
        #expect(SynthesisActor.endsSentence("Did it end?  "))
        #expect(SynthesisActor.endsSentence("He said \"stop!\""))
        #expect(SynthesisActor.endsSentence("(as noted above.)"))
        #expect(SynthesisActor.endsSentence("\u{6587}\u{3002}"))
        #expect(!SynthesisActor.endsSentence("which continues,"))
        #expect(!SynthesisActor.endsSentence("a clause cut at a space"))
        #expect(!SynthesisActor.endsSentence(""))
    }

    @Test("Pre-cancelled synthesis or voice-sample caller does not preempt active operation")
    func preCancelledCallerDoesNotPreemptActiveOperation() async throws {
        let gate = SynthesisActorCancellationGate()
        let synthesizer = SynthesisActor { _ in
            await gate.wait()
            return nil
        }
        let model = try #require(
            ModelCatalogLoader().bundledCatalog().models.first
        )
        let request = SpeechRequest(
            cleanedText: CleanedText(
                text: "Active request.",
                title: "Active request",
                detectedLanguage: "en",
                cleanupSummary: CleanupSummary(sourceFormat: "plainText"),
                requiresLongTextConfirmation: false
            ),
            model: model,
            voice: model.defaultVoice,
            language: model.defaultLanguage,
            source: .frontend
        )

        let activeStream = await synthesizer.synthesize(request)
        let activeTask = Task { () -> Bool in
            do {
                for try await _ in activeStream {}
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        await gate.waitUntilEntered()

        let cancelledSynthTask = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            let stream = await synthesizer.synthesize(request)
            do {
                for try await _ in stream {}
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        #expect(await cancelledSynthTask.value)

        let cancelledSampleTask = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await synthesizer.generateVoiceSample(
                    model: model,
                    text: "Sample",
                    language: model.defaultLanguage,
                    tuning: VoiceSynthesisTuning(preset: "natural", parameters: [:]),
                    seed: 1
                )
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        #expect(await cancelledSampleTask.value)

        // The original operation must still be running, uncancelled.
        #expect(!(await gate.observedCancellation))
        await gate.release()
        #expect(!(await activeTask.value))
    }
}

private actor SynthesisActorCancellationGate {
    private var entered = false
    private var released = false
    private(set) var observedCancellation = false
    private var enterWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        entered = true
        for waiter in enterWaiters { waiter.resume() }
        enterWaiters.removeAll()
        if released { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if released {
                    continuation.resume()
                } else {
                    releaseWaiters.append(continuation)
                }
            }
        } onCancel: {
            Task { await self.markCancelled() }
        }
    }

    private func markCancelled() {
        observedCancellation = true
        release()
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { enterWaiters.append($0) }
    }

    func release() {
        released = true
        for waiter in releaseWaiters { waiter.resume() }
        releaseWaiters.removeAll()
    }
}

private actor ModelIDRecorder {
    private(set) var values: [ModelID] = []

    func append(_ value: ModelID) {
        values.append(value)
    }
}
