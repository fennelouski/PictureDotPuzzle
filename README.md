# Circles

A picture hides behind one big dot. Touch it and it splits into four. Keep going and the picture
appears. App Store name: Circles to the Max.

## Build

The Xcode project is generated. After adding or removing files run:

```sh
xcodegen generate
open Circles.xcodeproj
```

Scheme `Circles` builds the app with its share extension for iPhone, iPad and Mac Catalyst.

## Localization

Circles and its share extension support 57 locales. Each target checks its bundled translations before building.
Run `scripts/check-localizations.py` to check coverage and `scripts/localization-smoke.sh` to exercise Foundation language selection, formatting and compact label widths on a Mac.

## Test

```sh
scripts/test.sh              # every package's tests, then iOS Simulator and Catalyst builds
scripts/screenshots.sh out   # main screens on each "Circles ..." simulator
xcodebuild test -project Circles.xcodeproj -scheme Circles \
  -destination 'platform=iOS Simulator,name=Circles iPhone 17 Pro' CODE_SIGNING_ALLOWED=NO
```

## Layout

- `App/` app entry point and presentation.
- `ShareExtension/` accepts images and web links from other apps.
- `Packages/` sixteen small Swift packages: engine (`CirclesCore`, `CirclesRender`, `CirclesCanvas`,
  `CirclesExport`), services (`CirclesMedia`, `CirclesContent`, `CirclesSound`, `CirclesCamera`,
  `CirclesInbox`, `CirclesPlatform`, `CirclesModel`) and screens (`Feature*`).
- `UITests/` simulator UI tests.
- `Release/` store metadata draft and `VALIDATION.md`, which lists what has and has not been checked.
