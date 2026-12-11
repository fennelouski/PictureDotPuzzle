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
