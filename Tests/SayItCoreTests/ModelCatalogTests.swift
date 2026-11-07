import Foundation
import Testing
@testable import SayItCore

@Suite("Model catalog")
struct ModelCatalogTests {
    @Test("Bundled catalog is valid and immutable")
    func bundledCatalogIsValid() throws {
        let catalog = try ModelCatalogLoader().bundledCatalog()

        #expect(catalog.models.count == 36)
        #expect(catalog.models.first?.id == ModelID("phonon-31m-en"))
        #expect(catalog.models.allSatisfy { $0.revision.count == 40 })
        #expect(catalog.models.allSatisfy {
            [
                "0.1.3", "bf14ae0", "624fd54", "624fd54 + DramaTTS 3.2.1",
                "cd0a5a5", "cd0a5a5 + SupertonicTTS 3.2.1"
            ].contains($0.testedMLXAudioVersion)
        })
    }

    @Test("Clone duration limits are ordered and processable")
    func cloneDurationLimits() throws {
        let catalog = try ModelCatalogLoader().bundledCatalog()
        let requirements = catalog.models.compactMap { model in
            model.capabilities.voiceCloneRequirements.map { (model, $0) }
        }

        #expect(!requirements.isEmpty)
        for (model, limits) in requirements {
            #expect(limits.minimumDuration > 0, "\(model.id)")
            #expect(
                limits.minimumDuration <= limits.recommendedMinimumDuration,
                "\(model.id)"
            )
            #expect(
                limits.recommendedMinimumDuration
                    <= limits.recommendedMaximumDuration,
                "\(model.id)"
            )
            #expect(
                limits.recommendedMaximumDuration <= limits.maximumDuration,
                "\(model.id)"
            )
            // VoiceRecordingProcessor rejects longer maximums.
            #expect(limits.maximumDuration <= 60, "\(model.id)")
        }

        for id in ["qwen3-06b-base-8bit", "qwen3-17b-customvoice-8bit"] {
            let qwen = try #require(
                catalog.models.first { $0.id.rawValue == id }?
                    .capabilities.voiceCloneRequirements
            )
            #expect(qwen.minimumDuration == 3)
            #expect(qwen.recommendedMinimumDuration == 10)
            #expect(qwen.recommendedMaximumDuration == 20)
            #expect(qwen.maximumDuration == 30)
            #expect(qwen.transcriptRequired)
        }
    }

    @Test("Phonon English is recommended with verified offline presets")
    func phononEnglishCapabilities() throws {
        let model = try #require(
            ModelCatalogLoader().bundledCatalog().models.first {
                $0.id == ModelID("phonon-31m-en")
            }
        )
        #expect(model.stability == .recommended)
        #expect(model.experience?.recommendationRank == 1)
        #expect(model.isSelectable)
        #expect(model.modelType == "phonon")
        #expect(model.languages == ["en"])
        #expect(model.defaultLanguage == "en")
        #expect(model.voices.count == 38)
        #expect(Set(model.voices).count == 38)
        #expect(model.voices.contains("Zoey"))
        #expect(model.voices.contains("Freya"))
        #expect(model.voices.contains("Captain Silas Blackwater"))
        #expect(model.supportsPhononVoiceImport)
        #expect(model.defaultVoice == "default")
        #expect(model.capabilities.presetVoices)
        #expect(model.capabilities.streaming)
        #expect(model.playbackMode == .progressive)
        #expect(!model.capabilities.voiceCloning)
        #expect(!model.capabilities.voiceDescription)
        #expect(!model.capabilities.languageSelection)
        #expect(!model.supportsNativeSpeakingPace)
        #expect(model.voiceAttribution == nil)
        #expect(model.license.commercialUseAllowed)
        #expect(!model.license.requiresAcceptance)
        #expect(model.downloadByteCount == 112_904_734)
        let voices = model.files.filter { $0.path.hasPrefix("voices/") }
        #expect(voices.count == 37)
        #expect(voices.allSatisfy {
            $0.source?.repository == "gradium/phonon-voices"
                && $0.source?.revision == "0ee17205f254b5abc43b266c8a0f215565c352f7"
        })
        #expect(model.files.allSatisfy { $0.sha256?.count == 64 })
        #expect(model.files.contains { $0.path == "default-voice.safetensors" })
        #expect(!model.files.contains { $0.path.hasSuffix(".gguf") })
    }

    @Test("Standard Drama uses the pinned upstream checkpoint")
    func drama3Variants() throws {
        let models = try ModelCatalogLoader().bundledCatalog().models
        let standard = try #require(models.first { $0.id.rawValue == "fish-drama3-standard-q4" })
        #expect(standard.displayName == "Fish Audio Drama 3 Q4")
        #expect(standard.modelType == "fish_drama3")
        #expect(standard.isSelectable && standard.capabilities.streaming)
        #expect(standard.playbackMode == .adaptive)
        #expect(standard.repository == "mlx-community/fish-audio-drama-3-4bit")
        #expect(standard.license.requiresAcceptance)
        #expect(models.filter { $0.modelType == "fish_drama3" }.count == 1)
        #expect(standard.license.url.absoluteString.contains(standard.repository))
    }

    @Test("Underdog Woof is experimental, pinned, and credited")
    func underdogWoofEntry() throws {
        let model = try #require(
            ModelCatalogLoader().bundledCatalog().models.first {
                $0.id == ModelID("underdog-woof")
            }
        )
        #expect(model.stability == .experimental)
        #expect(model.isSelectable)
        #expect(model.repository == "LoyalAI/Underdog-Woof")
        #expect(model.modelType == "underdog_woof")
        #expect(model.languages == ["en"])
        #expect(model.voices == ["Juno", "Mira"])
        #expect(model.defaultVoice == "Juno")
        #expect(model.playbackMode == .progressive)
        #expect(model.capabilities.presetVoices)
        #expect(!model.capabilities.streaming)
        #expect(!model.capabilities.voiceCloning)
        #expect(!model.capabilities.voiceDescription)
        #expect(!model.capabilities.languageSelection)
        #expect(!model.supportsNativeSpeakingPace)
        #expect(model.estimatedPeakMemoryBytes == 1_500_000_000)
        #expect(model.experience?.recommendationRank == 30)
        #expect(model.testedMLXAudioVersion == "cd0a5a5")
        #expect(!model.license.commercialUseAllowed)
        #expect(model.license.requiresAcceptance)
        #expect(model.license.url.absoluteString.contains(model.repository))
        #expect(model.license.url.absoluteString.contains(model.revision))
        #expect(model.experience?.note?.contains("Voice by Underdog Woof") == true)
        #expect(model.voiceAttribution?.label == "Voice by Underdog Woof")
        #expect(model.voiceAttribution?.url.absoluteString == "https://underdog.ai")
        #expect(model.files.map(\.path) == ["woof_int8.npz", "LICENSE", "NOTICE"])
        #expect(model.files.allSatisfy { $0.sha256?.count == 64 })
        #expect(model.downloadByteCount == model.estimatedDiskBytes)
    }

    @Test("Hands-on recommendations lead the ranked catalog")
    func recommendedModelsAndRanking() throws {
        let models = try ModelCatalogLoader().bundledCatalog().models
        let recommended = models
            .filter { $0.stability == .recommended }
            .sorted {
                ($0.experience?.recommendationRank ?? .max)
                    < ($1.experience?.recommendationRank ?? .max)
            }

        #expect(recommended.map(\.id.rawValue) == [
            "phonon-31m-en",
            "kokoro-bf16",
            "qwen3-06b-base-8bit",
            "qwen3-17b-customvoice-8bit",
            "omnivoice",
            "zonos3-mini",
            "voxcpm2-4bit",
            "ming-3-05b-8bit",
            "ming-3-tiny-4bit",
            "vibevoice-realtime-05b-8bit",
            "voxtral-4b-tts-4bit",
            "higgs-audio-v3-tts-4b",
        ])

        let ranked = models
            .compactMap { model in
                model.experience.map { ($0.recommendationRank, model.id) }
            }
            .sorted { $0.0 < $1.0 }
        #expect(ranked.prefix(12).map { $0.1.rawValue } == [
            "phonon-31m-en",
            "kokoro-bf16",
            "qwen3-06b-base-8bit",
            "qwen3-17b-customvoice-8bit",
            "omnivoice",
            "zonos3-mini",
            "voxcpm2-4bit",
            "ming-3-05b-8bit",
            "ming-3-tiny-4bit",
            "vibevoice-realtime-05b-8bit",
            "voxtral-4b-tts-4bit",
            "higgs-audio-v3-tts-4b",
        ])
        #expect(ranked.map(\.0) == Array(1...ranked.count))
    }

    @Test("Legacy unsupported downloads remain unavailable")
    func legacyUnsupportedModels() throws {
        let models = Dictionary(
            uniqueKeysWithValues: try ModelCatalogLoader()
                .bundledCatalog()
                .models
                .map { ($0.id.rawValue, $0) }
        )

        for id in ["moss-tts", "marvis-250m-8bit"] {
            #expect(models[id]?.stability == .unavailable)
            #expect(models[id]?.isSelectable == false)
        }
    }

    @Test("Reference-only models cannot be selected")
    func gatesReferenceAudioModels() throws {
        let catalog = try ModelCatalogLoader().bundledCatalog()
        let gated = catalog.models.filter {
            $0.capabilities.requiresReferenceAudio
        }

        #expect(gated.count == 4)
        #expect(gated.map(\.id.rawValue).sorted() == [
            "echo-base",
            "fish-s2-pro-8bit",
            "index-tts",
            "moss-nano-100m",
        ])
        #expect(gated.allSatisfy { !$0.isSelectable })
    }

    @Test("Hardware warning uses the seventy-percent boundary")
    func hardwareWarning() throws {
        let model = try #require(
            ModelCatalogLoader().bundledCatalog().models.first {
                $0.id == ModelID("kokoro-bf16")
            }
        )
        let advisor = HardwareAdvisor()

        #expect(
            advisor.suitability(
                for: model,
                physicalMemory: 16_000_000_000
            ) == .recommended
        )
        #expect(
            advisor.requiresMemoryConfirmation(
                for: model,
                physicalMemory: 1_500_000_000
            )
        )
    }

    @Test("Only verified native models advertise speaking pace")
    func nativeSpeakingPaceSupport() throws {
        let catalog = try ModelCatalogLoader().bundledCatalog()
        let supportedIDs = catalog.models
            .filter(\.supportsNativeSpeakingPace)
            .map(\.id)

        #expect(
            supportedIDs == [
                ModelID("kokoro-bf16"),
                ModelID("supertonic-3"),
                ModelID("zonos3-mini")
            ]
        )
    }

    @Test("Kokoro preset prefixes select their matching language")
    func kokoroPresetLanguages() throws {
        let model = try #require(
            ModelCatalogLoader().bundledCatalog().models.first {
                $0.id == ModelID("kokoro-bf16")
            }
        )

        #expect(model.inferredLanguage(forPresetVoice: "af_heart") == "en-US")
        #expect(model.inferredLanguage(forPresetVoice: "bm_george") == "en-GB")
        #expect(model.inferredLanguage(forPresetVoice: "ef_dora") == "es")
        #expect(model.inferredLanguage(forPresetVoice: "ff_siwis") == "fr")
        #expect(model.inferredLanguage(forPresetVoice: "jf_alpha") == "ja")
        #expect(model.inferredLanguage(forPresetVoice: "zm_yunxi") == "cmn")
        #expect(model.inferredLanguage(forPresetVoice: "if_sara") == "it")
        #expect(model.inferredLanguage(forPresetVoice: "hf_alpha") == "hi")
        #expect(model.inferredLanguage(forPresetVoice: "pf_dora") == "pt")
        #expect(
            Set(model.languages).isSubset(
                of: Set(model.voices.compactMap {
                    model.inferredLanguage(forPresetVoice: $0)
                })
            )
        )
        let voiceFilePaths = Set(
            model.files
                .map(\.path)
                .filter { $0.hasPrefix("voices/") && $0.hasSuffix(".safetensors") }
        )
        #expect(
            Set(model.voices.map { "voices/\($0).safetensors" })
                == voiceFilePaths
        )
    }

    @Test("Generated and cloned voice capabilities are explicitly routed")
    func voiceCapabilities() throws {
        let catalog = try ModelCatalogLoader().bundledCatalog()
        let models = Dictionary(
            uniqueKeysWithValues: catalog.models.map { ($0.id.rawValue, $0) }
        )
        for id in [
            "qwen3-06b-base-8bit",
            "omnivoice",
            "fish-s2-pro-8bit"
        ] {
            let model = try #require(models[id])
            #expect(model.capabilities.supportsVoiceDiscovery)
            #expect(model.capabilities.supportsRandomVoiceSampling)
            #expect(model.capabilities.voiceCloning)
            #expect(model.capabilities.voiceCloneRequirements != nil)
        }

        let omniVoice = try #require(models["omnivoice"])
        #expect(omniVoice.repository == "mlx-community/OmniVoice-bfloat16")
        #expect(omniVoice.quantization == "BF16")
        #expect(omniVoice.stability == .recommended)

        let kittenNano = try #require(models["kitten-nano-08-4bit"])
        #expect(kittenNano.voices.count == 8)
        #expect(kittenNano.defaultVoice == "Jasper")
        #expect(kittenNano.estimatedDiskBytes == 34_000_000)

        let orpheus4Bit = try #require(models["orpheus-3b-4bit"])
        #expect(orpheus4Bit.voices.count == 8)
        #expect(orpheus4Bit.defaultVoice == "tara")
        #expect(orpheus4Bit.quantization == "4-bit")

        let chatterbox = try #require(models["chatterbox-fp16"])
        #expect(!chatterbox.capabilities.supportsVoiceDiscovery)
        #expect(!chatterbox.capabilities.supportsRandomVoiceSampling)
        #expect(chatterbox.capabilities.voiceCloning)
        #expect(chatterbox.capabilities.voiceCloneRequirements != nil)

        let voiceDesign = try #require(
            models["qwen3-17b-voicedesign-8bit"]
        )
        #expect(voiceDesign.capabilities.voiceDescription)
        #expect(voiceDesign.capabilities.presetVoices)
        #expect(!voiceDesign.capabilities.voiceCloning)
        #expect(!voiceDesign.capabilities.supportsRandomVoiceSampling)
        #expect(voiceDesign.voices.count == 6)
        #expect(voiceDesign.defaultVoice == "Warm storyteller")

        let customVoice = try #require(
            models["qwen3-17b-customvoice-8bit"]
        )
        #expect(customVoice.capabilities.presetVoices)
        #expect(customVoice.capabilities.voiceCloning)
        #expect(!customVoice.capabilities.supportsRandomVoiceSampling)
        #expect(customVoice.defaultVoice == "ryan")
        #expect(customVoice.stability == .recommended)

        let chatterboxTurbo = try #require(models["chatterbox-turbo-fp16"])
        #expect(chatterboxTurbo.modelType == "chatterbox_turbo")
        #expect(chatterboxTurbo.capabilities.voiceCloning)
        #expect(!chatterboxTurbo.capabilities.requiresReferenceAudio)
        #expect(!chatterboxTurbo.capabilities.supportsRandomVoiceSampling)
        let chatterboxConditioning = try #require(
            catalog.dependencies.first {
                $0.id == "chatterbox-default-conditioning"
            }
        )
        #expect(!chatterboxConditioning.modelTypes.contains("chatterbox_turbo"))

        let chatterboxMultilingual = try #require(
            models["chatterbox-multilingual-v3-fp16"]
        )
        #expect(chatterboxMultilingual.languages.count == 23)
        #expect(chatterboxMultilingual.capabilities.languageSelection)
        #expect(chatterboxMultilingual.capabilities.voiceCloning)
        #expect(!chatterboxMultilingual.capabilities.requiresReferenceAudio)

        let breeze = try #require(models["breeze-2-4bit"])
        #expect(breeze.stability == .experimental)
        #expect(breeze.isSelectable)
        #expect(breeze.capabilities.voiceDescription)
        #expect(!breeze.capabilities.streaming)
        #expect(breeze.playbackMode == .buffered)
        #expect(!breeze.license.commercialUseAllowed)
        #expect(breeze.license.requiresAcceptance)
        #expect(models["index-tts-15"] == nil)

        let kokoro = try #require(models["kokoro-bf16"])
        #expect(!kokoro.capabilities.supportsVoiceDiscovery)
        #expect(!kokoro.capabilities.supportsRandomVoiceSampling)
        #expect(!kokoro.capabilities.voiceCloning)
        #expect(kokoro.capabilities.voiceCloneRequirements == nil)

        for id in [
            "supertonic-3",
            "zonos3-mini",
            "voxcpm2-4bit",
            "ming-3-05b-8bit",
            "ming-3-tiny-4bit",
            "phonon-40m-multilingual",
            "vibevoice-realtime-05b-8bit",
            "vibevoice-15b",
            "voxtral-4b-tts-4bit",
            "higgs-audio-v3-tts-4b"
        ] {
            let entry = try #require(models[id], "Missing \(id)")
            #expect(entry.isSelectable, "\(id)")
            #expect(entry.revision.count == 40, "\(id)")
        }

        let supertonic = try #require(models["supertonic-3"])
        #expect(supertonic.modelType == "supertonic")
        #expect(supertonic.stability == .experimental)
        #expect(supertonic.experience?.note?.localizedCaseInsensitiveContains("glitchy") == true)
        #expect(supertonic.voices.count == 10)
        #expect(supertonic.languages.count == 31)
        #expect(!supertonic.capabilities.languageSelection)
        #expect(supertonic.supportsNativeSpeakingPace)

        let vibeVoice15B = try #require(models["vibevoice-15b"])
        #expect(vibeVoice15B.stability == .experimental)

        let zonos3 = try #require(models["zonos3-mini"])
        #expect(zonos3.modelType == "zonos3")
        #expect(zonos3.voices.count == 27)
        #expect(zonos3.capabilities.streaming)
        #expect(zonos3.capabilities.voiceCloning)
        #expect(zonos3.supportsNativeSpeakingPace)
        #expect(zonos3.license.commercialUseAllowed)

        for mingID in ["ming-3-05b-8bit", "ming-3-tiny-4bit"] {
            let ming = try #require(models[mingID])
            #expect(ming.capabilities.voiceDescription)
            #expect(ming.capabilities.voiceCloning)
            #expect(ming.capabilities.presetVoices)
        }

        let voxcpm2 = try #require(models["voxcpm2-4bit"])
        #expect(!voxcpm2.capabilities.streaming)
        #expect(!voxcpm2.capabilities.languageSelection)

        for autoLangID in ["vibevoice-15b", "higgs-audio-v3-tts-4b"] {
            let entry = try #require(models[autoLangID])
            #expect(!entry.capabilities.languageSelection)
        }
    }
}
