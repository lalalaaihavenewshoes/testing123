# BiliSubs

Live transcription and translation from the iPad microphone. iOS / iPadOS 18+.
Everything runs on the device with Apple frameworks.

## Layout
    project.yml                    XcodeGen spec (single target)
    .github/workflows/build.yml    builds an unsigned IPA
    BiliSubs/                      app source
The old `Sources/` folder and `BiliSubs.zip` are not used by the build.

## Install
Download the BiliSubs-unsigned-ipa artifact and sign it with AltStore, SideStore or
Sideloadly.

## First run
1. Allow Speech Recognition and Microphone.
2. Add a keyboard for the spoken language and enable Dictation.
3. Tap the download button to get the translation languages.

## Using it with another app
Tap Start PiP, then open the other app and play its sound through the speaker.
The microphone cannot hear audio that goes to headphones.
