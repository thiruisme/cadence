# Cadence

A music player for iPhone, drawn as a poster. It plays your own files and the songs in the phone's Music library, and every song prints its own pattern, in the colours of its cover, on its own beat.

Swift, SwiftUI and Metal. No dependencies. iPhone only, iOS 26.

## Build

1. In `Signing`, make a file called `Mine.xcconfig` with one line in it: `DEVELOPMENT_TEAM = <your team ID>`. Git ignores it. The Simulator does not need it.
2. Open `Cadence.xcodeproj` and run it. For your own phone, change the bundle identifier in `project.yml` first.

The project file is made from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen): run `xcodegen` after adding or removing files.

## Music

Put audio files into Cadence's folder with Finder or the Files app. Folders stay folders.

## Privacy

See [PRIVACY.md](PRIVACY.md).

## Fonts

Coiny, Oi and Mochiy Pop P One are used under the SIL Open Font License. The licences are in `Cadence/Fonts`.
