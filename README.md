# BiliSubs

iPadOS 17+ SwiftUI player with SRT/VTT subtitles and Picture in Picture.

## Layout
    project.yml                    XcodeGen spec
    .github/workflows/build.yml    CI: builds an unsigned IPA
    Sources/BiliSubs/*.swift

## Build (macOS with Xcode)
    brew install xcodegen
    xcodegen generate
    xcodebuild -project BiliSubs.xcodeproj -scheme BiliSubs \
      -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build

## IPA
Push this folder to the root of a GitHub repo, open Actions, and download the
BiliSubs-unsigned-ipa artifact. It must be signed before it will install
(for example with AltStore or Sideloadly and your own Apple ID).

## Limits
- No translation: you supply the English SRT/VTT.
- BV links use unofficial Bilibili web endpoints (no login, single-file MP4 only).
- Streams that require a custom Referer header will not play. DRM video will not render.
- PiP does not run in every simulator; test on a real iPad.
- Subtitles are drawn into frames during PiP. Video rotation metadata is not applied.
