# Say It

Private, local text-to-speech for Apple silicon Macs. Say It turns selected or
copied text into speech with open models running through
[MLX Audio](https://github.com/Blaizzy/mlx-audio)—your text and generated audio
stay on your Mac.

<table>
  <tr>
    <td width="46%"><img src="public/resources/player.png" alt="Say It menu-bar player"></td>
    <td width="54%"><img src="public/resources/models.png" alt="Say It model library"></td>
  </tr>
</table>

<p align="center">
  <a href="public/resources/introducing.mp4">Watch the introduction</a>
</p>

## Highlights

- **Speak from anywhere.** Select text in another app and press the configurable
  selection hotkey, choose **Services → Say It**, or use the separate clipboard
  hotkey.
- **A native menu-bar player.** Read the clipboard, pause, seek, change playback
  speed, follow the spoken text, and revisit history without leaving your
  current app.
- **Hear speech over your music.** Optionally lower every other app while Say It
  speaks, to a level you choose, with **Settings → General → Lower other audio
  while speaking**.
- **Open models from Hugging Face.** Download supported MLX models in the app,
  including [Qwen3 TTS](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-0.6B-Base-8bit),
  [Kokoro](https://huggingface.co/mlx-community/Kokoro-82M-bf16),
  [Chatterbox](https://huggingface.co/mlx-community/Chatterbox-TTS-fp16), and
  [OmniVoice](https://huggingface.co/mlx-community/OmniVoice). Compatible
  community models can be added by Hugging Face repository ID.
  [Phonon 31M English](https://huggingface.co/gradium/phonon-31m-en) is the first
  recommended model and the default onboarding choice, with 37 English preset
  voices, a default voice, and offline streaming playback. Import custom Phonon
  `.safetensors` voice files in Settings → Voices; Say It keeps a local copy.
  Cloning and voice design for Phonon happen in Gradium Studio before export.
  New model downloads include all presets. Existing installations can get the
  voice pack with **Update Voices**
  in Settings → Models or Settings → Voices, without downloading the model again.
- **Experimental Drama 3.** The standard Q4 checkpoint streams locally through
  the upstream Swift library. See [details and memory requirements](docs/drama3.md).
- **Create voices.** Models expose the features they support, from built-in
  voices and voice descriptions to random voice discovery and voice cloning.
- **Efficient model loading.** Only one model is kept in memory, and it is
  automatically unloaded after a configurable period of inactivity (ten
  minutes by default).
- **Local by design.** Synthesis works offline after model download. There is no
  analytics, cloud inference, or passive clipboard monitoring.
- **Hear your coding agent work.** The bundled
  [Say It agent skill](skills/sayit/SKILL.md) provides live, hands-free spoken
  progress updates while an agent works.

## Clone your voice

For models with voice-cloning support, Voice Studio guides you through recording
or importing a clean reference sample, checks its quality, and saves it as a
reusable voice profile. You stay in control of the recording: voice samples and
profiles remain on your Mac, and cloning runs locally.

Only clone a voice when you have the speaker's permission.

## Getting started

Say It requires macOS 15 or later on an Apple silicon Mac.

1. Install and launch Say It.
2. Download Phonon, the default onboarding recommendation, or choose another model.
3. Optionally allow Accessibility access, select text in another app, and press
   **Control–Option–S**. You can also copy text and press
   **Control–Option–V**, or choose **Services → Say It**.

Both shortcuts can be changed in Settings. Say It queries the current selection
or reads clipboard text only when you explicitly invoke the matching action.

### Open the app window

Open Say It from Spotlight, Finder, or the Dock to show its main window. The
sidebar provides access to General, Voices, Models, Speech, and the other
settings. Reopening the app brings back the same window and selected section.
Closing the window keeps Say It running so its reading shortcuts remain
available. Use **Say It → Quit** to stop the app.

The menu-bar **Settings…** button and **Command–comma** open the same window.
Local builds are named **Say It Local** and keep their settings and model
library separate from the official app.

### Terminal

The app includes a `sayit` CLI for speech, playback, models, voices, and
automation:

```sh
sayit "Read this aloud"
printf 'Read standard input' | sayit
sayit status
sayit pause
sayit resume
sayit speak "Save this speech" --output ./speech.wav
sayit speak "Generate silently at 1.2×" --output ./speech.wav --export-rate 1.2 --no-play
sayit skill path
```

Run `sayit --help` to see all commands and options.

`--output` (or `-o`) writes a WAV to a new file in an existing directory and
waits until it is saved. It cannot be combined with `--detach`. Add `--no-play`
to generate silently. Existing files are never overwritten.

`--export-rate` changes only the saved WAV's speed, preserving pitch; it defaults
to 1× and requires `--output`. `--rate` continues to control playback only.
`--pace` changes native delivery on supported models and is already part of the
generated audio, so an export rate applies on top of that pace. History keeps
the original generated audio, and exporting never changes the player's speed.

### Coding-agent voice mode

Ask a compatible coding agent to load the skill file returned by:

```sh
sayit skill path
```

A good generic prompt is:

```text
Load the Say It skill and use it for live spoken updates. Run `sayit skill path` to get the skill path.
```

The [Say It agent skill](skills/sayit/SKILL.md) narrates meaningful progress
and the final handoff without blocking the underlying task, while keeping
concise written updates for details you may need to copy. Resolve the path
again after upgrading Say It so the guidance stays aligned with the installed
CLI.

## Architecture

The native SwiftUI frontend is separate from a per-user backend service that
owns model downloads, synthesis, playback, and history. The app and CLI talk to
that service over XPC. A narrowly scoped accessibility helper retrieves the
frontmost app's selection only when requested. The CLI writes exported files
using normal terminal file permissions; the background service stays sandboxed.
An optional, token-protected HTTP
server exposes the same synthesis engine to other local apps through a
versioned REST API bound to `127.0.0.1`.

The synthesis layer is built primarily on
[MLX Audio](https://github.com/Blaizzy/mlx-audio), with the native Swift
integration provided by
[mlx-audio-swift](https://github.com/Blaizzy/mlx-audio-swift).

## Build from source

Install Xcode with Swift 6.3 or later and
[XcodeGen](https://github.com/yonaskolb/XcodeGen), then run:

```sh
brew install xcodegen
./Scripts/build-app.sh
```

Local builds compile independent targets and Swift source batches in parallel,
using all available logical CPUs by default. Set `SAYIT_BUILD_JOBS` to cap the
number of concurrent build operations. Signed release builds keep whole-module
optimization; set `SAYIT_SWIFT_COMPILATION_MODE=wholemodule` to reproduce that
behavior in an ad-hoc local build.

Local builds are written to `Build/DerivedData-Local`; signed builds use
`Build/DerivedData-Release`. The build stops if the app at its selected output
path is still running, so quit Say It before rebuilding it.

For a stable Accessibility grant across Debug rebuilds, set
`SAYIT_SELECTION_SIGN_IDENTITY` to the same Apple Development signing identity
used for the app. The build does not select a certificate from your keychain
automatically.

Tests run with `swift test --disable-sandbox`.

Run the launch, reopen, and onboarding UI tests with `./Scripts/test-windows.sh`.
This builds and signs a local app and test runner; it requires a macOS desktop
session with Xcode UI testing available. To run one test, pass an Xcode filter,
for example `-only-testing:SayItUITests/SayItUITests/testLaunchOpensMainWindow`.

## More screenshots

[Voice cloning](public/resources/cloning.png)

## License

Say It is available under the [MIT License](LICENSE). Models are distributed
under their own licenses; review the model card before downloading or using one.

### Software updates

Say It checks daily and offers **Update Now** or **Later**. Update Now downloads,
installs, and restarts Say It and its helpers. Later postpones reminders for
24 hours; automatic checks can be disabled in Settings. See
[software update and release details](docs/updates.md).
