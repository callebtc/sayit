---
name: sayit-add-model
description: End-to-end workflow and checklist for adding new local TTS models to Say It. Use when evaluating, integrating, or updating TTS models (MLX via mlx-audio-swift or native ONNX/Swift engines), wiring voice cloning, voice design, native speaking pace, voice tuning, catalog metadata, and running real-model E2E verification.
metadata:
  compatibility: Requires the Say It repository, macOS 15+ on Apple silicon, Xcode, XcodeGen, Python 3, and afconvert.
---

# Adding a New TTS Model to Say It

Follow this workflow whenever integrating a new TTS model architecture or adding
a new checkpoint to `ModelCatalog.json`. Every step exists to prevent silent
no-op UI controls, cancellation races, cache leaks, or incomplete snapshots.

See [integration-checklist.md](references/integration-checklist.md) for the exact
file-by-file checklist and catalog schema constraints.

## 1. Audit the upstream implementation first

Never infer capabilities solely from a Hugging Face README or protocol defaults.
Read the actual Swift implementation in `mlx-audio-swift` (or `swift-tts` /
custom engine) before editing any Say It files, and record:

1. **Model type & config keys** — Exact `model_type` / `architecture` /
   `model_version` values in `config.json` vs the loader type expected by
   `TTS.loadModel`.
2. **Sample rate** — Exact output Hz (`24_000`, `44_100`, `48_000`). This
   determines `VoiceReferenceFormat.sampleRate(forModelType:)`.
3. **True streaming vs offline** — Inspect `generateStream(...)`. If it simply
   awaits `generate(...)` and emits a single `.audio` event at the end, set
   `capabilities.streaming: false` and `playbackMode: "buffered"`.
4. **Language handling** — Check whether `language` is actually consumed inside
   `generate`. If ignored (auto-detected from text), set
   `capabilities.languageSelection: false` so Settings does not render a no-op
   Language picker.
5. **Voice cloning & reference conditioning** — Check whether `refAudio` is
   supported, whether `refText` (transcript) is required, duration limits
   (maximum must be `<= 60` s for `VoiceRecordingProcessor`), and whether the
   upstream model exposes reusable speaker/reference encoding APIs (e.g.,
   `extractSpeakerEmbedding`, `encodeReferenceAudio`,
   `prepareReferenceConditioning`) that should be cached in `SynthesisActor`.
6. **Voice Design (`voiceDescription`)** — Check whether free-form style
   descriptions are supported and how they interact with preset voices. Remember
   `SayItBackendService.resolveVoice` treats `.automaticStable` with a non-empty
   `voiceDescription` as custom voice design (`preset: nil`) and falls back to
   `model.defaultVoice` when empty.
7. **Native speaking pace** — Check whether the model exposes a real `speed` /
   `rate` generation option. Only advertise `supportsNativeSpeakingPace` when
   verified end-to-end (`0.75×` vs `1.5×` produces measurably different audio
   durations).
8. **Real tuning knobs** — Verify every parameter inside `generate(...)` before
   adding it to `VoiceTuningSpace`. Do **not** expose `temperature` or other
   sliders if the upstream model ignores them (e.g. `VoxCPM2Model` ignores
   `generationParameters.temperature`; `VibeVoiceTTSModel` ignores it unless
   `sampleControlTokens` is enabled, using `guidanceScale` and `diffusionSteps`
   instead).
9. **Per-chunk context/step limits** — Check for hard decode step or position
   caps (like Orpheus's 1,200 audio tokens or Ming 3.0's 250 steps / 512
   positions) that require a bounded `TextChunker` in `SynthesisActor`.
10. **Snapshot file layout & auxiliary weights** — Check all file extensions
    required on disk (`.safetensors`, `.npz`, `.json`, `.jinja`, `.onnx`,
    `campplus.safetensors`, `voices/*`, `voice_embedding/*`, `voice_styles/*`)
    against `ModelManager.shouldInstall`, `ModelManager.voiceFile`, and
    `ModelManager.validateSnapshot`.
11. **License & gating** — Record exact license identifier, canonical URL,
    `commercialUseAllowed`, `requiresAcceptance`, and whether the repo is gated
    on Hugging Face.

## 2. Dependency upgrades (if needed)

If adding the model requires bumping `mlx-audio-swift`, `mlx-swift`,
`mlx-swift-lm`, `swift-transformers`, or `swift-tts`:

1. **Benchmark before and after any `mlx-swift` bump** — Measure warm Metal RTF
   on `qwen3-06b-base-8bit` and `phonon-31m-en` before and after upgrading to
   catch core Metal throughput regressions early.
2. **Keep both manifests and both lockfiles aligned:**
   - Update `Package.swift` and `project.yml` together.
   - Regenerate `SayIt.xcodeproj` with `xcodegen generate --spec project.yml`.
   - Keep root `Package.resolved` resolved for `Package.swift` (it includes the
     OpenAPI packages used by SPM) and
     `SayIt.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`
     resolved for `SayIt.xcodeproj`. Do not blindly overwrite root
     `Package.resolved` with Xcode's file or vice versa.
3. **Linkage & framework rules** — If linking a new product from `swift-tts`
   (or another package with binary xcframeworks like ONNX Runtime), verify the
   Release bundle with `./Scripts/validate-package-linkage.sh` via
   `./Scripts/build-app.sh`.

## 3. Implement across Say It layers

Work through every applicable item in
[integration-checklist.md](references/integration-checklist.md):

1. `SupportedModelTypes.swift` — Register aliases and `loaderType(for:)`.
2. `ModelCatalog.json` — Pin an exact 40-character Hugging Face commit SHA,
   accurate `estimatedDiskBytes` / `estimatedPeakMemoryBytes`, `hardwareTier`
   (`base`, `mid`, or `high`), valid `experience.speed`, contiguous
   `recommendationRank`, and start new models with `"stability": "experimental"`
   until hands-on audio review promotes them to `"recommended"`.
3. `ModelDescriptor.swift` & `VoiceReferenceFormat.swift` — Wire native pace
   and reference audio sample rate.
4. `VoiceTuningSpace.swift` — Expose only verified knobs with bounded
   `.faithful` / `.natural` / `.expressive` defaults.
5. `SynthesisActor.swift` — Wire loading, preload warmup, reference/speaker LRU
   caching, `ManagedSampleStream` cancellation safety (or direct
   `generateSamples` for offline models), `performVoiceSampleGeneration` parity,
   model-specific tuning, speaking pace, fast-start thresholds, and bounded
   chunking.
   - **Cache retention & isolation:** Every LRU entry keyed by
     `ObjectIdentifier(referenceAudio)` must strongly retain `referenceAudio`
     and be cleared in `releaseLoadedModel()`. For models with
     `randomVoiceSampling: true`, persist only `.savedProfile` references to
     the LRU cache and keep a request-scoped ephemeral cache for
     `.automaticStable` self-anchoring so random articles cannot evict saved
     user profiles.
6. `ModelManager.swift` & `CommunityModelResolver.swift` — Support any new file
   extensions, voice file paths, custom snapshot layouts, and community/local
   import detection (`resolve` and `resolveLocal`).
7. **UI badges** — `ModelRowView` automatically displays `Voice cloning`
   (`.indigo`) when `capabilities.voiceCloning` is true and `Multilingual`
   (`.secondary`) when `languages.count > 1`; no manual UI list edits are
   needed unless a new badge type is requested.

## 4. Verify with unit tests, real E2E audio, and Release build

1. **Catalog & metadata validation:**
   ```sh
   ./Scripts/validate-catalog.sh
   ```
2. **Unit test suites (both Xcode and SPM):**
   - Update and run `ModelCatalogTests`, `VoiceRecordingProcessorTests`,
     `VoiceTuningSpaceTests`, `VoiceTuningPolicyTests`, `SynthesisActorTests`,
     `ModelManagerTests`, `CommunityModelResolverTests`,
     `BackendServiceCommandTests`, and `PhononModelPresentationTests`.
   - Run the full Xcode unit suite (`-skip-testing:SayItUITests`) and
     `swift test --disable-sandbox`.
3. **Real-model end-to-end verification (Release build with `ENABLE_TESTABILITY=YES`):**
   - Download the pinned snapshot under ignored `Build/ModelAudit/models/<id>/<rev>/`.
   - Run `InstalledModelSmokeTests` via a patched `.xctestrun` plist (matching
     `Scripts/audit-swift-model.py`; bare env vars are stripped by `xcodebuild`).
   - Verify:
     - Default/preset synthesis: finite, non-silent audio, RTF, peak memory,
       first-audio latency.
     - **Voice cloning** (if supported): run
       `.agents/skills/sayit-voice-cloning-test/scripts/compare-voice-cloning.py --models <id> --preload`
       using the shared `zonos3-mini.wav` fixture and multi-sentence text.
     - **Voice Design** (if supported): pass `SAYIT_MODEL_AUDIT_VOICE_DESCRIPTION`
       with `SAYIT_MODEL_AUDIT_VOICE` unset.
     - **Native speaking pace** (if supported): compare `SAYIT_MODEL_AUDIT_SPEAKING_PACE=0.75`
       vs `1.5` and confirm duration scales cleanly.
     - Convert Float32 output WAVs with `afconvert -f WAVE -d LEI16` before
       presenting sample audio for listening review.
4. **Release app & linkage validation:**
   ```sh
   ./Scripts/build-app.sh
   ```
   Confirm strict deep codesign, selection bundle validation, package linkage
   validation, and updater validation all pass. Keep all downloaded weights and
   test outputs under ignored `Build/` and never commit user data or PII.
