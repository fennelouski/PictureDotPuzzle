# Circles 2.0: what was built and what was checked

Historical evidence written 2026-12-11 after the rebuild session. At that time the work was not committed, uploaded or submitted. The rebuild subsequently became commit `6cf2df99c02ca758c8a622c77f5862fb6caa21d2` on both remote main and master. The checks below describe that exact earlier source state, not the January successor.

## What changed

The Objective-C app (one `UIView` per dot) is replaced by a Swift app. The old sources were deleted
from the working tree and are still in git history on `main`.

- `project.yml` generates `Circles.xcodeproj` with XcodeGen. Targets: app `Circles`, share extension
  `CirclesShare`, UI tests `CirclesUITests`. Bundle id, team and App Store record are unchanged.
  Version 2.0, build 6. Minimum iOS 18 (same devices as iOS 17). Mac Catalyst is on.
- `Packages/` holds 16 local Swift packages so each part builds and tests alone:
  - `CirclesCore`: quadtree, canvas grids for six proportions, reveal planner, replay log, export presets.
  - `CirclesRender`: Metal renderer. Dots are instanced quads. Colors come from the picture's mip
    chain on the GPU, so a photo, a video frame or a camera frame all work, and two pictures cross-fade
    with one number. Ten shapes, six styles, six color filters, four backdrops.
  - `CirclesCanvas`: the touchable canvas (multi-touch brush, pointer hover, keyboard, VoiceOver
    adjustable), automatic reveal, photo-to-photo morph, live video and camera frames.
  - `CirclesExport`: MP4 (H.264 or HEVC, with the popping sounds), GIF and PNG in social sizes.
  - `CirclesMedia`: image decoding, EXIF/GPS/depth metadata, palette, saliency, suggestions.
  - `CirclesContent`: emoji renderer, drawn sample art, journey packs, emoji game data, link fetcher.
  - `CirclesSound`, `CirclesPlatform` (design kit, haptics, iPhone Duo fold support), `CirclesCamera`,
    `CirclesInbox` (App Group inbox shared with the extension), `CirclesModel` (settings, saved pieces,
    stats, router).
  - `FeatureHome`, `FeaturePlay`, `FeatureShare`, `FeatureSources`, `FeatureGuess`: the screens.

## Checked on this Mac (Xcode 27.2)

Run `scripts/test.sh` to repeat the package tests and both app builds.

| Check | Result |
| --- | --- |
| Package tests, headless | Core 16, Render 11, Canvas 10, Export 9, Model 6, Platform 44, Media 41, Content 39, Inbox 17, Sound 13, Camera 11, Guess 6, Home 1. All pass (one Content test and the sample-export helper skip by design). |
| Renderer speed | 262,144 dots at 1080 x 1080 in 1.7 ms per frame (offscreen, this Mac). |
| Export speed | 1080 x 1920 video at 117 frames per second (this Mac). |
| Export format, read with ffprobe | 1080 x 1920, 1080 x 1350 and 1080 x 1080: H.264 High, yuv420p, BT.709 tags, square pixels, constant 30 fps, AAC-LC 44.1 kHz stereo, moov atom first. GIF 480 x 480, 119 frames, 2.2 MB. PNG 2160 x 2160. |
| App build | iOS Simulator and Mac Catalyst both succeed (unsigned). |
| UI tests, iPhone 17 Pro simulator, iOS 27.2 | 6 of 6 pass with real touches: home and sources, tap and drag reveal then finish then next picture, share sheet exporting a video, emoji composer, a Guess the emoji round, a setting surviving a relaunch. |
| Screens looked at | iPhone 17 Pro, iPhone SE (375 points wide), iPhone Duo outer screen, iPad mini, and the Duo inner screen at 669 x 951 with a pretend book fold and laptop fold. Contact sheets are in `Release/verification-2026-12-11/`. |
| Mac Catalyst | Launched in the background, ran 21 seconds without crashing, quit. Its window was not looked at. |

Two real bugs were found by these checks and fixed: the video writer stalled forever at about 98
percent at full size (sound track never marked finished), and progress read 4 percent on a picture
that looked half revealed.

## Not checked

- **A real iPhone Duo, and its inner screen in the Simulator.** `simctl` cannot unfold the device, so
  the inner layouts were driven with `-CirclesCanvasSize 669x951 -CirclesSimulatedFold book|laptop` on
  an iPad. The real fold region, hinge and camera behavior need hardware or the Device Hub buttons.
- **Camera.** The Simulator has no camera. The screen shows its "No camera here" state there. Live
  camera dots, the shutter and lens switching have not run on a device.
- **Share extension at run time.** It builds and is embedded, and the inbox and link parsing have
  unit tests. Sharing a photo or link from another app into Circles was not exercised. Simulator
  builds here were unsigned, so the App Group entitlement was not active in them.
- **Link import over the network, video import, Memoji sticker capture, Save to Photos, drag and
  drop, paste.** Code paths exist and the fetcher has stubbed tests. None was run by hand.
- **The `circles://` link.** The scheme is registered and its handling is unit tested. In the
  Simulator the system asked "Open in Circles to the Max?" and the prompt was not confirmed.
- **Sound and haptics** cannot be judged in a Simulator.
- **VoiceOver, largest text sizes, dark mode.** Labels and the adjustable canvas are in place. No
  pass was made with them switched on.
- **Signing, archive, upload.** Not attempted. The App Group needs to be registered for the team.
- **Code review.** The second review pass over the six early packages was cut short by usage limits.
  The canvas, exporter and five screen packages had no independent review at all.

## Debug switches

Launch arguments that work in any build:

- `-CirclesDemo play|photo|emoji|settings|link|camera|video|guess` opens that screen.
- `-CirclesDemoAuto 1` starts the automatic reveal.
- `-CirclesCanvasSize 669x951` frames the app at that size.
- `-CirclesSimulatedFold book|bookFlat|laptop|laptopFlat` and `-CirclesSimulatedHinge <degrees>`.

`scripts/screenshots.sh <dir>` captures the main screens on every `Circles ...` simulator.


## January source successor (December 29, 2026)

- Removed the unsupported Share extension responder-chain application launch; explicit Done and the inbox handoff are now the supported flow. Require app-extension-safe APIs in the generated and checked-in Debug/Release configuration. Initial scene activation checks the inbox, with a guard against duplicate concurrent drains.
- Refuse credential-bearing picture links in both the App Group/deep link parser and actual network transport validator, including redirect destinations. Existing valid encoded path/query and plain public link behavior preserved. Link/camera disclosure text and metadata now match source behavior.
- Added `testStoreGallery` for real app interactions, full-display attachments, and an export result; updated the current Required Device Sizes and 2.3.3 replacement protocol. This new UI test has only been syntax-parsed, not run; no new screenshots are claimed.
- Existing public privacy URL responded HTTP 200 on this date but only described the old, in-memory workflow. A release-matched draft is included under `Release/privacy-2.0-draft.html`; it is not deployed.

Actual checks on the January successor: CirclesInbox Swift package **18/18** tests pass (including credentialed/encoded links and shared inbox). Direct Swift harness against the production `RemoteImageFetcher` **15/15** URL/redirect cases pass with no network request started. Swift frontend syntax checks of app, extension, routing, link view and the new UI test passed; six privacy/entitlement/info plists parse, camera source/metadata agree, both extension configurations require safe API use, `git diff --check` passes. These are source/host checks, not a native release archive or mounted device verification. No large simulator/native build was started while Studio storage approached the user's 40 GB floor.

Still required: exact signed 2.0 archive and live App Store build-number readback; existing approved App Group and both targets' matching distribution profiles; physical camera permission and share inbox across foreground/cold launch; current source UI test/gallery on required native iPhone/iPad sizes and visual review; publish and read back version-matched public privacy policy; select/sign/upload and submit only when separately authorized. Do not lose old app data by uninstalling; original predecessor worktree remains untouched.
