# Native verification and screenshot plan for 2.0

Use the actual Circles 2.0 build on current hardware. Simulator captures in
`Release/verification-2026-12-11/` are development evidence, not store screenshots.

1. Home: Play is visible without scrolling on the smallest phone. Open each source: Photos, Camera,
   Emoji, Link, Video, Files, Paste.
2. Play: touch and drag to split dots, change shape and style, open More, run the automatic reveal,
   finish a picture, let a journey morph to the next one, start over.
3. Share: export each video size, the GIF and a picture. Open the file in the target app
   (Instagram, TikTok, Messages) and confirm it fills the frame and plays with sound.
4. Camera on a device: live dots, lens switch, shutter. Deny permission once and check the message.
5. Share extension: share a photo and a web link from Safari and Photos into Circles.
6. Guess the emoji: play five rounds, check the result card and its share text.
7. iPhone Duo: closed portrait and landscape, open portrait and landscape, half-folded like a book
   and like a laptop. The canvas must stay on one side of the fold. Fold and unfold mid-reveal and
   confirm nothing resets.
8. iPad split view and Mac window resizing. Pointer hover reveal on Mac.
9. VoiceOver, largest text size, Reduce Motion, dark mode.

Store screenshot sizes are listed in `metadata-draft.json`. iPhone Duo sets are optional now and
required from April 2027.

## January relaunch correction: 2.3.3 Accurate Metadata

App Store Connect record 1071902904 was rejected on October 23, 2026 for the prior gallery's lack of authentic app usage (not an issue with the original 2016 listing alone). The Dec 11 contact sheets show historical UI verification, not upload-ready frames. The current [Apple screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications) require a Dynamic Island **medium** iPhone set (1206 × 2622 or 1179 × 2556 portrait) and a 13-inch iPad set (2064 × 2752 or 2048 × 2732 portrait). An additional large Dynamic Island iPhone set can replace the old 6.7-inch gallery. Apple's [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/#accurate-metadata) require screenshots that show actual use. Duo sets become required in April 2027 for iOS 27.1 SDK or newer; the simulated inner screen is not native evidence.

Use a clean, dedicated simulator per required size, with a known device UUID and the current source checkout. Do not reuse the customer's simulator or physical device, uninstall an existing app, or run this against a personal library. `testStoreGallery` uses normal Home → Play, actual drags, shape/style controls, Finish, Share, and the actual completed export. It attaches six full-device, uncomposited captures. No demo routing or mocked UI is used. It must be run independently for each set, after checking active build owners and storage.

```sh
# Example: select a dedicated simulator UUID and new output paths before running; no personal device.
xcodebuild test -project Circles.xcodeproj -scheme Circles \
  -destination "platform=iOS Simulator,id=$CIRCLES_SCREENSHOT_UDID" \
  -only-testing:CirclesUITests/CirclesUITests/testStoreGallery \
  -parallel-testing-enabled NO -jobs 1 -resultBundlePath "$CIRCLES_RESULT" \
  CODE_SIGNING_ALLOWED=NO
xcrun xcresulttool export attachments --path "$CIRCLES_RESULT" \
  --output-path "$CIRCLES_ATTACHMENTS"
```

Keep the original attachments with manifest, exact tested source and binary hash, runtime/device and native pixel dimensions. Visually inspect all six; only use genuine opaque frames with app controls visible in the majority. If the PNG has an opaque alpha channel, strip only that channel while preserving native pixel dimensions and visual content; do not resize a smaller-device image. Replace all rejected legacy size/locale overrides rather than leaving promotional-only panels visible. No upload or submission from this source-only lane.

Live privacy URL returned HTTP 200 on December 29; it is still the September policy for the old workflow. `privacy-2.0-draft.html` reflects the current source including local original/photo-metadata storage, camera, selected video, App Group inbox, link traffic, retention and explicit exports. Publish the release-matched policy at the existing URL only in the separately authorized web release; verify actual public response before submitting. Do not claim that draft is live.
