# BiliSubs

Live transcription and translation from the iPad microphone. iOS / iPadOS 18+.

## Engines (Settings)
- Apple Legacy: SFSpeechRecognizer, on-device when the language supports it.
- Apple SpeechAnalyzer: iPadOS 26+.
- Whisper Local: whisper.cpp on the CPU with a model downloaded in the app.
  An unavailable engine falls back to Apple Legacy.

## Build
Push to GitHub; Actions produces BiliSubs-unsigned-ipa. Sign it with AltStore,
SideStore or Sideloadly. To build locally: `xcodegen generate` (without Whisper), or put
whisper.xcframework in Vendor/ and run `xcodegen generate --spec whisper.yml`.

## Layout
    BiliSubs/            app source
    BiliSubs/Engines/    ASRProvider and the three engines
    Tests/               logic tests, run in CI
The old `Sources/` folder and `BiliSubs.zip` are not used.
