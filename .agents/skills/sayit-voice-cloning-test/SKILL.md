---
name: sayit-voice-cloning-test
description: Run reproducible voice-cloning tests and side-by-side comparisons across Say It TTS models using a shared reference clip. Use when testing voice cloning regressions, evaluating newly integrated cloning-capable models, comparing speaker fidelity and RTF across models, or verifying reference/speaker-embedding caching.
metadata:
  compatibility: Requires the Say It repository, macOS on Apple silicon, Xcode, Python 3, afconvert, and locally installed model snapshots.
---

# Say It Voice Cloning Test

Use this skill to synthesize the **same target voice** across multiple Say It
models so speaker similarity, naturalness, latency, and RTF can be compared
apples-to-apples through the production `SynthesisActor` pipeline.

## Shared reference fixture

This skill bundles a clean, self-contained synthetic reference clip so tests
never depend on user recordings or external downloads:

- Audio: `resources/zonos3-mini.wav` (16-bit PCM mono, 44.1 kHz, 8.53 s)
- Exact transcript: `resources/zonos3-mini.txt`
  > Hello from Say It. This sample was generated completely locally on Apple silicon, with natural pacing and clear pronunciation.

The 8.53 s duration satisfies the recommended 5–10 s cloning window for all
cloning-capable models in `ModelCatalog.json` (including OmniVoice's 10 s cap,
Qwen3, ZONOS3-Mini, VoxCPM2, Ming 3.0 Dense & Tiny, VibeVoice 1.5B, Higgs Audio
v3, DramaTTS, Chatterbox, Fish Speech, and Pocket TTS).

## Quick start

1. Build the Release test bundle once (or pass `--build`):

   ```sh
   python3 .agents/skills/sayit-voice-cloning-test/scripts/compare-voice-cloning.py \
     --build \
     --models zonos3-mini voxcpm2-4bit ming-3-05b-8bit ming-3-tiny-4bit vibevoice-15b higgs-audio-v3-tts-4b
   ```

2. Re-run against any subset of installed cloning-capable models without rebuilding:

   ```sh
   python3 .agents/skills/sayit-voice-cloning-test/scripts/compare-voice-cloning.py \
     --models zonos3-mini qwen3-06b-base-8bit higgs-audio-v3-tts-4b \
     --preload
   ```

3. Omit `--models` to automatically discover and test **every** cloning-capable
   model currently installed in `--models-root`.

## Key options

- `--models <id ...>` — Specific catalog IDs to compare (must have `voiceCloning: true`).
- `--models-root <dir>` — Snapshot directory containing `<model-id>/<revision>/`.
  Auto-detects `Build/ModelAudit/models`, `~/Library/Application Support/Say It Service (Debug)/Models`,
  or the production App Group `Models` folder.
- `--text "<prompt>"` — Custom target text (use multi-sentence text to test
  multi-chunk speaker consistency and cached reference conditioning).
- `--language <code>` — Language code for multilingual models (default: `en`).
- `--preload` — Runs `SynthesisActor.preloadModel` before synthesis so you can
  verify warm speaker-embedding / reference-encoding caches (e.g. Qwen3,
  ZONOS3-Mini, Higgs Audio v3, DramaTTS, Pocket TTS).
- `--output-dir <dir>` — Output folder for 16-bit PCM WAVs and `summary.json`
  (default: `Build/VoiceCloningComparison`, which is gitignored under `Build/`).
- `--reference <wav>` / `--transcript "<text>"` — Override the bundled reference
  clip when testing another speaker.

## Comparing and presenting results

- Every output clip is converted from Float32 WAV to 16-bit PCM WAV
  (`<output-dir>/<model-id>-clone.wav`) for universal audio playback.
- Always present:
  1. A comparison table with audio duration, generation time, RTF, time-to-first-audio,
     and RMS for each model.
  2. Direct playback links or embedded audio for the reference clip alongside each
     cloned output so the user can listen and compare speaker similarity.
- Keep generated comparison outputs under `Build/` (never commit test outputs to Git).
- If testing offline when `microsoft/onnxruntime-swift-package-manager` cannot be
  reached during `--build`, point Git to the cached local mirror in
  `Build/SourcePackages/repositories/` using `GIT_CONFIG_COUNT` / `insteadOf`.
