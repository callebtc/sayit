import Foundation
import SayItProtocol
import Testing

struct ProtocolRoundTripTests {
    @Test("Phonon voice imports survive wire encoding")
    func phononVoiceImportRoundTrip() throws {
        let data = Data([1, 2, 3])
        let original = ServiceCommand.importPhononVoice(modelID: "phonon-31m-en", name: "Custom", data: data)
        let decoded = try SayItWireCodec.decode(ServiceCommand.self, from: SayItWireCodec.encode(original))
        guard case .importPhononVoice(let model, let name, let bytes) = decoded else {
            Issue.record("Expected a Phonon voice import")
            return
        }
        #expect(model == "phonon-31m-en")
        #expect(name == "Custom")
        #expect(bytes == data)
    }

    @Test("Timing suffix metadata and optional audio ends survive wire encoding")
    func playbackTimingRoundTrip() throws {
        let chunk = PlaybackTextChunk(textStart: 100, textEnd: 200, audioStart: 12, audioEnd: 23)
        let original = PlaybackSnapshot(
            spokenChunks: [chunk], includesContent: false,
            includesWaveform: false, includesTiming: true, timingStartIndex: 4
        )
        let decoded = try SayItWireCodec.decode(
            PlaybackSnapshot.self, from: SayItWireCodec.encode(original)
        )
        #expect(decoded.spokenChunks == [chunk])
        #expect(decoded.includesTiming)
        #expect(!decoded.includesWaveform)
        #expect(!decoded.includesContent)
        #expect(decoded.timingStartIndex == 4)
        let legacy = try SayItWireCodec.decode(PlaybackTextChunk.self, from: Data(
            #"{"textStart":0,"textEnd":10,"audioStart":0}"#.utf8
        ))
        #expect(legacy.audioEnd == nil)
    }

    @Test("Waveform bucket duration survives wire encoding and defaults for old payloads")
    func waveformBucketDurationRoundTrip() throws {
        let original = PlaybackSnapshot(amplitudes: [0.2, 0.4], amplitudeBucketDuration: 0.4)
        let decoded = try SayItWireCodec.decode(
            PlaybackSnapshot.self, from: SayItWireCodec.encode(original)
        )
        #expect(decoded.amplitudes == [0.2, 0.4])
        #expect(decoded.amplitudeBucketDuration == 0.4)

        var legacy = try #require(
            JSONSerialization.jsonObject(with: SayItWireCodec.encode(original)) as? [String: Any]
        )
        legacy.removeValue(forKey: "amplitudeBucketDuration")
        let decodedLegacy = try SayItWireCodec.decode(
            PlaybackSnapshot.self,
            from: JSONSerialization.data(withJSONObject: legacy)
        )
        #expect(decodedLegacy.amplitudeBucketDuration == 0)
    }

    @Test
    func applicationIdentityMatchesTheBuildMode() {
#if DEBUG || SAYIT_LOCAL_BUILD
        #expect(
            SayItServiceIdentifiers.applicationBundle == "sh.sayit.mac.local"
        )
        #expect(
            SayItServiceIdentifiers.selectionAgentBundle
                == "sh.sayit.mac.selection-helper.local"
        )
#else
        #expect(SayItServiceIdentifiers.applicationBundle == "sh.sayit.mac")
        #expect(
            SayItServiceIdentifiers.selectionAgentBundle
                == "sh.sayit.mac.selection-helper"
        )
#endif
    }

    @Test
    func selectionServiceMessagesRoundTripThroughJSON() throws {
        let responses: [SelectionServiceResponse] = [
            .authorizationStatus(isTrusted: true),
            .selectedContent(
                PasteboardContent(
                    html: Data("<p>Selected text</p>".utf8),
                    richText: Data("rich text".utf8),
                    plainText: "Selected text"
                )
            ),
            .selectedText("Selected text"),
            .authorizationRequired,
            .noSelection,
            .selectionTooLong(maximumCharacters: 1_000_000),
            .unavailable
        ]

        for response in responses {
            let decoded = try SayItWireCodec.decode(
                SelectionServiceResponse.self,
                from: SayItWireCodec.encode(response)
            )
            #expect(decoded == response)
        }

        let request = SelectionServiceRequest.selectedText
        let decodedRequest = try SayItWireCodec.decode(
            SelectionServiceRequest.self,
            from: SayItWireCodec.encode(request)
        )
        #expect(decodedRequest == request)
        #expect(SayItProtocolVersion.current == 11)
    }

    @Test
    func serviceRequestRoundTripsThroughJSON() throws {
        let request = ServiceRequest(
            command: .submit(
                SpeechSubmission(
                    text: "Hello from another process.",
                    source: .commandLine,
                    voice: "af_heart",
                    queuePolicy: .interruptCurrent
                )
            )
        )

        let data = try JSONEncoder().encode(request)
        let decoded = try JSONDecoder().decode(ServiceRequest.self, from: data)

        #expect(decoded.id == request.id)
        guard case .submit(let submission) = decoded.command else {
            Issue.record("Expected a submission command")
            return
        }
        #expect(submission.text == "Hello from another process.")
        #expect(submission.queuePolicy == .interruptCurrent)
    }

    @Test
    func terminalJobStatesAreIdentified() {
        #expect(SpeechJobState.completed.isTerminal)
        #expect(SpeechJobState.canceled.isTerminal)
        #expect(SpeechJobState.failed.isTerminal)
        #expect(!SpeechJobState.playing.isTerminal)
    }

    @Test
    func eventRequestsRoundTripThroughJSON() throws {
        let request = ServiceRequest(command: .events(after: 42))
        let data = try SayItWireCodec.encode(request)
        let decoded = try SayItWireCodec.decode(
            ServiceRequest.self,
            from: data
        )
        guard case .events(let sequence) = decoded.command else {
            Issue.record("Expected an event request")
            return
        }
        #expect(sequence == 42)
    }

    @Test("Waiting event requests preserve revision and playback cadence")
    func waitingEventRequestsRoundTripThroughJSON() throws {
        let request = ServiceRequest(
            command: .waitForEvents(after: 42, playbackInterval: 0.25)
        )
        let data = try SayItWireCodec.encode(request)
        let decoded = try SayItWireCodec.decode(
            ServiceRequest.self,
            from: data
        )
        guard case .waitForEvents(
            let sequence,
            let playbackInterval
        ) = decoded.command else {
            Issue.record("Expected a waiting event request")
            return
        }
        #expect(sequence == 42)
        #expect(playbackInterval == 0.25)
    }

    @Test
    func diagnosticDetailsRoundTripThroughJSON() throws {
        let snapshot = DiagnosticSnapshot(
            id: UUID(),
            timestamp: .now,
            severity: "info",
            category: "model",
            code: "model.switch_completed",
            modelID: "kitten-mini-08",
            durationMilliseconds: 42,
            byteCount: 128,
            numericValue: 3.5,
            errorDomain: NSCocoaErrorDomain,
            errorCode: 4
        )

        let decoded = try SayItWireCodec.decode(
            DiagnosticSnapshot.self,
            from: SayItWireCodec.encode(snapshot)
        )

        #expect(decoded.modelID == snapshot.modelID)
        #expect(decoded.durationMilliseconds == 42)
        #expect(decoded.byteCount == 128)
        #expect(decoded.numericValue == 3.5)
        #expect(decoded.errorDomain == NSCocoaErrorDomain)
        #expect(decoded.errorCode == 4)

        var legacy = try #require(
            JSONSerialization.jsonObject(with: SayItWireCodec.encode(snapshot))
                as? [String: Any]
        )
        legacy.removeValue(forKey: "errorDomain")
        legacy.removeValue(forKey: "errorCode")
        let legacyDecoded = try SayItWireCodec.decode(
            DiagnosticSnapshot.self,
            from: JSONSerialization.data(withJSONObject: legacy)
        )
        #expect(legacyDecoded.errorDomain == nil)
        #expect(legacyDecoded.errorCode == nil)
    }

    @Test
    func tokenPresetsNeverGrantWritesToReadOnlyClients() {
        #expect(!APITokenPreset.readOnly.scopes.contains(.speechSubmit))
        #expect(!APITokenPreset.readOnly.scopes.contains(.settingsWrite))
        #expect(APITokenPreset.readOnly.scopes.contains(.voicesRead))
        #expect(!APITokenPreset.readOnly.scopes.contains(.voicesWrite))
        #expect(APITokenPreset.fullAccess.scopes == Set(APITokenScope.allCases))
    }

    @Test
    func voiceSelectionsRoundTripThroughJSON() throws {
        let profileID = UUID()
        let selections: [VoiceSelection] = [
            .automaticStable,
            .preset("af_heart"),
            .profile(profileID),
            .randomPerParagraph
        ]

        for selection in selections {
            let encoded = try SayItWireCodec.encode(selection)
            let decoded = try SayItWireCodec.decode(
                VoiceSelection.self,
                from: encoded
            )
            #expect(decoded == selection)
        }
    }

    @Test
    func legacyVoiceMigratesToCurrentModelPreset() throws {
        let legacyJSON = """
        {
          "activeModelID": "kokoro-bf16",
          "activeVoice": "af_sky",
          "activeLanguage": "en-US",
          "voiceDescription": "",
          "speakingPace": 1,
          "playbackRate": 1,
          "rewindInterval": 15,
          "forwardInterval": 30,
          "showNowPlayingTitles": false,
          "retentionPeriod": "thirtyDays",
          "historyQuotaBytes": 2147483648,
          "httpEnabled": false,
          "httpPort": 59125
        }
        """

        let settings = try SayItWireCodec.decode(
            BackendSettingsSnapshot.self,
            from: Data(legacyJSON.utf8)
        )

        #expect(settings.voiceSelections["kokoro-bf16"] == .preset("af_sky"))
    }

    @Test
    func speechSubmissionRetainsLegacyVoiceCompatibility() throws {
        let legacyJSON = """
        {
          "text": "Legacy request",
          "inputFormat": "plainText",
          "source": "commandLine",
          "voice": "af_heart",
          "queuePolicy": "enqueue",
          "permitsLongText": false
        }
        """

        let submission = try SayItWireCodec.decode(
            SpeechSubmission.self,
            from: Data(legacyJSON.utf8)
        )

        #expect(submission.voice == "af_heart")
        #expect(submission.voiceSelection == nil)
        #expect(submission.playbackEnabled == nil)
        #expect(submission.textPreprocessingMode == nil)
        #expect(submission.pronunciationDictionaryEnabled == nil)
    }

    @Test("Text preprocessing overrides and opt-in settings round-trip with legacy defaults")
    func textPreprocessingRoundTrip() throws {
        let submission = SpeechSubmission(
            text: "Run kubectl.",
            source: .commandLine,
            textPreprocessingMode: .raw,
            pronunciationDictionaryEnabled: false
        )
        let decodedSubmission = try SayItWireCodec.decode(
            SpeechSubmission.self,
            from: SayItWireCodec.encode(submission)
        )
        #expect(decodedSubmission.textPreprocessingMode == .raw)
        #expect(decodedSubmission.pronunciationDictionaryEnabled == false)

        let settings = BackendSettingsSnapshot(
            voiceSelections: ["kokoro-bf16": .preset("af_heart")],
            textCleaningSummarizeCodeBlocks: true,
            textCleaningSummarizeMarkdownTables: true,
            textCleaningShortenURLs: true,
            pronunciationDictionaryEnabled: true,
            pronunciationSplitIdentifiers: true
        )
        let decodedSettings = try SayItWireCodec.decode(
            BackendSettingsSnapshot.self,
            from: SayItWireCodec.encode(settings)
        )
        #expect(decodedSettings == settings)

        let legacyDefaults = try SayItWireCodec.decode(
            BackendSettingsSnapshot.self,
            from: Data("{}".utf8)
        )
        #expect(!legacyDefaults.textCleaningSummarizeCodeBlocks)
        #expect(!legacyDefaults.textCleaningSummarizeMarkdownTables)
        #expect(!legacyDefaults.textCleaningShortenURLs)
        #expect(!legacyDefaults.pronunciationDictionaryEnabled)
        #expect(!legacyDefaults.pronunciationSplitIdentifiers)
    }

    @Test("Silent speech and WAV export speed survive wire encoding independently")
    func speechExportRoundTrip() throws {
        let submission = SpeechSubmission(
            text: "Save this speech", source: .commandLine,
            speakingPace: 1.1, playbackRate: 1.5, playbackEnabled: false
        )
        let decoded = try SayItWireCodec.decode(
            SpeechSubmission.self, from: SayItWireCodec.encode(submission)
        )
        #expect(decoded.playbackEnabled == false)
        #expect(decoded.playbackRate == 1.5)
        #expect(decoded.speakingPace == 1.1)
        let id = UUID()
        for rate in [nil, 1.2] as [Double?] {
            let command = ServiceCommand.exportHistory(id, format: "wav", rate: rate)
            let decodedCommand = try SayItWireCodec.decode(
                ServiceCommand.self, from: SayItWireCodec.encode(command)
            )
            guard case .exportHistory(let exportedID, let format, let exportedRate) = decodedCommand else {
                Issue.record("Expected a history export")
                return
            }
            #expect(exportedID == id)
            #expect(format == "wav")
            #expect(exportedRate == rate)
        }
    }

    @Test
    func voiceCloneCommandsRoundTripThroughProtocolV3() throws {
        let recordingID = UUID()
        let request = ServiceRequest(
            command: .startVoiceClone(
                VoiceCloneRequest(
                    recordingID: recordingID,
                    modelID: "omnivoice",
                    language: "en-US",
                    transcript: "A clear reference passage.",
                    tuning: VoiceTuning(
                        preset: .faithful,
                        parameters: ["guidance": 2.5]
                    )
                )
            )
        )

        let decoded = try SayItWireCodec.decode(
            ServiceRequest.self,
            from: SayItWireCodec.encode(request)
        )
        guard case .startVoiceClone(let clone) = decoded.command else {
            Issue.record("Expected a clone command")
            return
        }
        #expect(clone.recordingID == recordingID)
        #expect(clone.modelID == "omnivoice")
        #expect(clone.tuning.preset == .faithful)
        #expect(clone.tuning.parameters["guidance"] == 2.5)
    }

    @Test
    func cliVoiceProfileResolutionSupportsUUIDAndModelScopedNames() throws {
        let qwen = voiceProfile(name: "Silver Lark", modelID: "qwen")
        let omni = voiceProfile(name: "Silver Lark", modelID: "omni")
        let resolver = VoiceProfileResolver()

        #expect(
            try resolver.resolve(
                identifier: qwen.id.uuidString,
                requestedModelID: nil,
                currentModelID: "omni",
                profiles: [qwen, omni]
            ).id == qwen.id
        )
        #expect(
            try resolver.resolve(
                identifier: "silver lark",
                requestedModelID: "omni",
                currentModelID: "qwen",
                profiles: [qwen, omni]
            ).id == omni.id
        )
        #expect(throws: ServiceFailure.self) {
            _ = try resolver.resolve(
                identifier: qwen.id.uuidString,
                requestedModelID: "omni",
                currentModelID: "omni",
                profiles: [qwen, omni]
            )
        }
    }

    @Test
    func voiceReorderCommandRoundTripsThroughJSON() throws {
        let orderedIDs = [UUID(), UUID(), UUID()]
        let request = ServiceRequest(
            command: .reorderVoices(modelID: "qwen3_tts", orderedIDs: orderedIDs)
        )

        let decoded = try SayItWireCodec.decode(
            ServiceRequest.self,
            from: SayItWireCodec.encode(request)
        )
        guard case .reorderVoices(let modelID, let decodedIDs) = decoded.command
        else {
            Issue.record("Expected a reorder command")
            return
        }
        #expect(modelID == "qwen3_tts")
        #expect(decodedIDs == orderedIDs)
    }

    private func voiceProfile(
        name: String,
        modelID: String
    ) -> VoiceProfileSnapshot {
        VoiceProfileSnapshot(
            id: UUID(),
            modelID: modelID,
            displayName: name,
            origin: .generated,
            language: "en-US",
            duration: 7,
            createdAt: .now,
            updatedAt: .now,
            tuning: VoiceTuning()
        )
    }

    @Test
    func localHTTPFailuresRoundTripSeparatelyFromGlobalErrors() throws {
        let snapshot = ServiceSnapshot(
            serviceVersion: "1.0",
            revision: 1,
            statusText: "Ready to speak",
            lastError: nil,
            httpServiceError: "The local API could not start.",
            activeJob: nil,
            queuedJobs: [],
            playback: PlaybackSnapshot(),
            download: nil,
            installedModelIDs: [],
            settings: BackendSettingsSnapshot(),
            modelsRevision: 0,
            historyRevision: 0,
            diagnosticsRevision: 0
        )

        let data = try SayItWireCodec.encode(snapshot)
        let decoded = try SayItWireCodec.decode(
            ServiceSnapshot.self,
            from: data
        )

        #expect(decoded.lastError == nil)
        #expect(decoded.httpServiceError == "The local API could not start.")
    }

    @Test
    func serviceSnapshotDecodesWithoutLocalHTTPFailureField() throws {
        let snapshot = ServiceSnapshot(
            serviceVersion: "1.0",
            revision: 1,
            statusText: "Ready to speak",
            lastError: nil,
            activeJob: nil,
            queuedJobs: [],
            playback: PlaybackSnapshot(),
            download: nil,
            installedModelIDs: [],
            settings: BackendSettingsSnapshot(),
            modelsRevision: 0,
            historyRevision: 0,
            diagnosticsRevision: 0
        )
        let encoded = try SayItWireCodec.encode(snapshot)
        var legacyJSON = try #require(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        legacyJSON["httpServiceError"] = nil
        legacyJSON["voicesRevision"] = nil
        legacyJSON["voiceStudio"] = nil
        legacyJSON["confirmationJobs"] = nil
        legacyJSON["queueBlock"] = nil
        let legacyData = try JSONSerialization.data(withJSONObject: legacyJSON)

        let decoded = try SayItWireCodec.decode(
            ServiceSnapshot.self,
            from: legacyData
        )

        #expect(decoded.httpServiceError == nil)
        #expect(decoded.voicesRevision == 0)
        #expect(decoded.voiceStudio == nil)
        #expect(decoded.confirmationJobs.isEmpty)
        #expect(decoded.queueBlock == nil)
    }

    @Test
    func queueBlockingMetadataRoundTrips() throws {
        let confirmation = SpeechJob(
            source: .frontend,
            title: "Needs confirmation",
            state: .awaitingConfirmation
        )
        let snapshot = ServiceSnapshot(
            serviceVersion: "1.0",
            revision: 1,
            statusText: "Playback is paused",
            lastError: nil,
            activeJob: nil,
            queuedJobs: [],
            confirmationJobs: [confirmation],
            queueBlock: QueueBlockSnapshot(
                reason: .playbackPaused,
                jobID: confirmation.id,
                message: "Playback is paused."
            ),
            playback: PlaybackSnapshot(state: "paused"),
            download: nil,
            installedModelIDs: [],
            settings: BackendSettingsSnapshot(),
            modelsRevision: 0,
            historyRevision: 0,
            diagnosticsRevision: 0
        )

        let decoded = try SayItWireCodec.decode(
            ServiceSnapshot.self,
            from: SayItWireCodec.encode(snapshot)
        )

        #expect(decoded.confirmationJobs.map(\.id) == [confirmation.id])
        #expect(decoded.queueBlock?.reason == .playbackPaused)
        #expect(decoded.queueBlock?.jobID == confirmation.id)
    }

    @Test
    func playbackSnapshotContentMetadataIsBackwardCompatible() throws {
        let snapshot = PlaybackSnapshot(
            state: "playing",
            elapsed: 2,
            generatedDuration: 5,
            estimatedDuration: 5,
            spokenText: "Hello"
        )
        let encoded = try SayItWireCodec.encode(snapshot)
        var legacyJSON = try #require(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        legacyJSON["includesContent"] = nil
        legacyJSON["includesWaveform"] = nil
        legacyJSON["includesTiming"] = nil
        legacyJSON["timingStartIndex"] = nil
        let legacyData = try JSONSerialization.data(withJSONObject: legacyJSON)

        let decoded = try SayItWireCodec.decode(
            PlaybackSnapshot.self,
            from: legacyData
        )

        #expect(decoded.includesContent)
        #expect(decoded.includesTiming)
        #expect(decoded.includesWaveform)
        #expect(decoded.timingStartIndex == 0)
        #expect(decoded.spokenText == "Hello")
    }
}
