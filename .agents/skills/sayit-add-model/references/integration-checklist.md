# New Model Integration Checklist

File-by-file reference for adding a TTS model to Say It.

## Core & Protocol

| File | What to update / verify |
|---|---|
| `Sources/SayItCore/Resources/ModelCatalog.json` | Add model entry with 40-char `revision`, accurate `estimatedDiskBytes` / `estimatedPeakMemoryBytes`, `hardwareTier` (`"base"`, `"mid"`, or `"high"`), valid `experience.speed` (`"fast"`, `"medium-fast"`, `"medium"`, `"medium-slow"`, `"slow"`), contiguous unique `experience.recommendationRank`, honest `capabilities` (`streaming`, `languageSelection`, `voiceCloning`, `voiceDescription`, `voiceDiscovery`, `randomVoiceSampling`, `voiceCloneRequirements`), `playbackMode` (`"progressive"`, `"adaptive"`, `"buffered"`, `"completeFirst"`), `license`, and `"stability": "experimental"` until hands-on listening approves `"recommended"`. |
| `Sources/SayItCore/Models/ModelDescriptor.swift` | Add `modelType` aliases to `supportsNativeSpeakingPace` only if the engine exposes a verified speed/rate knob. Add `inferredLanguage(forPresetVoice:)` only if preset prefixes encode language. |
| `Sources/SayItCore/Voices/VoiceReferenceFormat.swift` | Add `modelType` aliases to `sampleRate(forModelType:)` whenever the model's native sample rate is not `24_000` Hz (e.g. `44_100` or `48_000`). |
| `Sources/SayItProtocol/VoiceTuningSpace.swift` | Add `parameters(modelType:)` and `.faithful` / `.natural` / `.expressive` `defaults(modelType:preset:)` **only** for knobs confirmed to be read by the upstream `generate` implementation. Every default must lie inside its parameter's `range`. |

## Backend & Synthesis

| File | What to update / verify |
|---|---|
| `Sources/SayItBackend/Models/SupportedModelTypes.swift` | Add canonical type + `config.json` aliases to `aliases`, and map any non-canonical `config.json` `model_type` to the `mlx-audio-swift` loader key in `loaderType(for:)`. |
| `Sources/SayItBackend/Models/ModelManager.swift` | Verify `shouldInstall(_:)` allows every required file extension (`.json`, `.safetensors`, `.onnx`, `.jinja`, `.npz`, `.model`, `.txt`, `.tiktoken`, `.py`, `.wav`). Update `voiceFile(for:in:)` if voices are pinned in `files` under a custom path. Update `validateSnapshot(at:model:files:)` if the model does not ship a standard `config.json` + `.safetensors` layout (e.g., ONNX models). |
| `Sources/SayItBackend/Models/CommunityModelResolver.swift` | Update both `resolve(...)` and `resolveLocal(...)` with the new type's `defaultVoice`, `progressive` / `streaming`, `voiceCloning`, `voiceDescription`, and `languageSelection` flags. |
| `Sources/SayItBackend/Synthesis/SynthesisActor.swift` | Wire: (1) `ensureModelLoaded` (only if using a custom wrapper like `SupertonicLibraryModel` or `DramaLibraryModel`), (2) `performPreload` warmup for reusable speaker/reference encoders, (3) LRU caches retaining backing `MLXArray` and cleared in `releaseLoadedModel()`, (4) persistent vs ephemeral cache separation when `randomVoiceSampling` is enabled, (5) `ManagedSampleStream` (`waitForCompletion` / `cancelAndWait`) for streaming models or direct `generateSamples` for offline models, (6) `performVoiceSampleGeneration` parity for Voice Lab previews, (7) `applyModelSpecificTuning`, (8) `applySpeakingPace`, (9) `fastStartThresholds`, and (10) bounded `TextChunker` if the model has short step/position budgets. |
| `Sources/SayItBackend/Service/SayItBackendService.swift` | Usually requires no edits; verify `resolveVoice` and `speak` handle preset vs custom `voiceDescription` vs cloned `.profile` cleanly for the model's capability combination. |

## Build & Packaging (if dependencies changed)

| File | What to update / verify |
|---|---|
| `Package.swift` & `project.yml` | Keep dependency versions/revisions and target products identical across both manifests. Run `xcodegen generate --spec project.yml`. |
| `Package.resolved` & `SayIt.xcodeproj/.../Package.resolved` | Resolve root `Package.resolved` via `swift package resolve` (preserving OpenAPI pins) and Xcode's `Package.resolved` via `xcodebuild`. Never overwrite one with the other. |

## Tests to Update

| Test Suite | Coverage to add |
|---|---|
| `Tests/SayItCoreTests/ModelCatalogTests.swift` | Catalog count, revision length, `testedMLXAudioVersion`, `supportsNativeSpeakingPace`, `recommendedModelsAndRanking`, and capability assertions for the new entry. |
| `Tests/SayItCoreTests/VoiceRecordingProcessorTests.swift` | Reference recording sample rate assertion if `VoiceReferenceFormat` changed. |
| `Tests/SayItProtocolTests/VoiceTuningSpaceTests.swift` | Add new tunable `modelType` to `modelTypes` (tests anchor interpolation, clamping, and randomization). |
| `Tests/SayItBackendTests/VoiceTuningPolicyTests.swift` | Add new tunable `modelType` to `presetDefaults` and `generatedTuningsValidate`. |
| `Tests/SayItBackendTests/SynthesisActorTests.swift` | Test custom chunker bounds, language normalization, or caching policies added for the model. |
| `Tests/SayItBackendTests/ModelManagerTests.swift` | Test custom snapshot validation or voice file lookup if `ModelManager` changed. |
| `Tests/SayItBackendTests/CommunityModelResolverTests.swift` | Test remote and local resolution capabilities for the new `model_type`. |
| `Tests/SayItBackendTests/BackendServiceCommandTests.swift` | Test voice/description/language routing if new capability combinations were introduced. |
| `Tests/SayItBackendTests/InstalledModelSmokeTests.swift` | Run real-model E2E checks via `.xctestrun` (preset, voice cloning with `--preload`, voice design, and `0.75×` vs `1.5×` speaking pace as applicable). |

## Common Pitfalls

- **`ModelCatalog.json` enum mismatches:** `HardwareTier` only accepts `"base"`, `"mid"`, `"high"` (not `"low"`). `ModelExperience.Speed` only accepts `"fast"`, `"medium-fast"`, `"medium"`, `"medium-slow"`, `"slow"` (not `"very-fast"`).
- **No-op Settings controls:** Never set `languageSelection: true` if upstream ignores `language`, never set `streaming: true` if `generateStream` buffers the whole waveform, and never add a `VoiceTuningSpace` slider that upstream doesn't read.
- **Stale mutable options on model instances:** Models with mutable `options` / `generationOptions` properties (`MingDenseModel`, `VoxtralTTSModel`, `VibeVoiceTTSModel`, `ChatterboxModel`) must reset to fresh defaults before every request so tuning or voice-design instructions never leak across requests.
- **Region-qualified language codes:** Normalize tags like `"en-US"` or `"zh-CN"` when an upstream model only maps primary ISO-639 codes (`"en"`, `"zh"`).
- **E2E `xcodebuild` env stripping:** `xcodebuild test-without-building` strips arbitrary environment variables; inject `SAYIT_MODEL_AUDIT_*` into a copy of the `.xctestrun` plist (as done in `Scripts/audit-swift-model.py` and `.agents/skills/sayit-voice-cloning-test/scripts/compare-voice-cloning.py`).
- **Float32 WAV compatibility:** `AudioArchive.writeWAV` writes 32-bit float WAVs; convert sample audio with `afconvert -f WAVE -d LEI16 <in.wav> <out.wav>` before sharing for playback.
