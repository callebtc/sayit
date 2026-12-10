# Pronunciation Dictionary Provenance

The bundled developer pronunciation dictionaries (`pronunciation-base.json` and
`pronunciation-pack-typescript.json`) are derived from SpeakIt:

- Source: https://github.com/cesarnml/speakit
- Evaluated revision: `736221b71b8af68bef84885c48f0267fa21c6375`
- License: MIT License (`Copyright (c) 2026 CesarNML`)

Engine-specific Kokoro workarounds (such as `"copied": "copy'd"`, `"Nice": "nice"`,
and `"* live"` phrase overrides) were intentionally omitted from the shared base
layer so pronunciation rewriting remains neutral across all neural TTS engines
supported by Say It.

See `Sources/SayIt/Resources/ThirdPartyNotices.txt` for the full MIT license text.
