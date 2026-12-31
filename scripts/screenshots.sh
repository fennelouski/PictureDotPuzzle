#!/bin/bash
# Builds Circles for the iOS Simulator, launches it on each "Circles ..." simulator with a demo
# screen, and saves a screenshot. Usage: scripts/screenshots.sh <output dir> [demo ...]
# Demos: home play photo emoji settings link camera video guess (default: home play photo guess).
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
/usr/bin/python3 -IB "$repo/scripts/check-localizations.py" || exit 1
out="${1:?output directory}"; shift || true
demos=("$@"); [ ${#demos[@]} -eq 0 ] && demos=(home play photo guess)
dd="${CIRCLES_DD:-/tmp/circles-dd-app}"
bundle=com.nathanfennel.circlestothemax
mkdir -p "$out"
if [ "${CIRCLES_SKIP_BUILD:-0}" != 1 ]; then
  xcodebuild -project "$repo/Circles.xcodeproj" -scheme Circles -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$dd" -quiet build CODE_SIGNING_ALLOWED=NO
fi
app="$dd/Build/Products/Debug-iphonesimulator/Circles.app"
shoot() { # device, name, display flag, extra launch args...
  local device="$1" name="$2" display="$3"; shift 3
  xcrun simctl terminate "$device" "$bundle" >/dev/null 2>&1 || true
  xcrun simctl launch "$device" "$bundle" "$@" >/dev/null
  sleep "${CIRCLES_SETTLE:-5}"
  xcrun simctl io "$device" screenshot $display "$out/$name.png" >/dev/null 2>&1
  echo "$out/$name.png"
}
for device in "Circles iPhone 17 Pro" "Circles iPhone SE" "Circles iPhone Duo" "Circles iPad mini"; do
  xcrun simctl list devices | grep -q "$device (" || continue
  xcrun simctl boot "$device" >/dev/null 2>&1 || true
  xcrun simctl bootstatus "$device" >/dev/null
  xcrun simctl install "$device" "$app"
  slug="$(echo "$device" | sed 's/Circles //; s/ /-/g' | tr '[:upper:]' '[:lower:]')"
  display=""; [ "$device" = "Circles iPhone Duo" ] && display="--display=1"   # outer screen; the inner one cannot be opened from the command line
  for demo in "${demos[@]}"; do
    args=(); [ "$demo" != home ] && args=(-CirclesDemo "$demo")
    # Play screens are captured part-way through an automatic reveal.
    { [ "$demo" = play ] || [ "$demo" = photo ]; } && args+=(-CirclesDemoAuto 1)
    shoot "$device" "$slug-$demo" "$display" ${args[@]+"${args[@]}"}   # bash 3.2 treats an empty array as unset
  done
  if [ "$device" = "Circles iPad mini" ]; then
    # The open iPhone Duo's inside screen, framed at its real size with a pretend fold.
    for fold in book laptop; do
      shoot "$device" "duo-inner-$fold-play" "" -CirclesDemo play -CirclesDemoAuto 1 -CirclesCanvasSize 669x951 -CirclesSimulatedFold "$fold"
    done
  fi
done
