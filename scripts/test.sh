#!/bin/bash
# Runs every package's tests on this Mac (headless, no Simulator), then builds the app for the
# iOS Simulator and Mac Catalyst. Usage: scripts/test.sh [--packages-only]
set -uo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
failed=()
/usr/bin/python3 -IB "$repo/scripts/check-localizations.py" || exit 1
for package in "$repo"/Packages/*/; do
  name="$(basename "$package")"
  [ -d "$package/Tests" ] || continue
  # Screen packages are UIKit only; their tests (if any) cover pure logic that also builds on the Mac.
  if (cd "$package" && swift test >/tmp/circles-test-$name.log 2>&1); then
    # XCTest packages also print an empty Swift Testing summary; show whichever line counted tests.
    echo "ok    $name  $(grep -E "Test run with [1-9]|Executed [1-9][0-9]* tests?" /tmp/circles-test-$name.log | tail -1 | sed 's/^[^A-Za-z]*//')"
  else
    echo "FAIL  $name  (see /tmp/circles-test-$name.log)"; failed+=("$name")
  fi
done
if [ "${1:-}" != "--packages-only" ]; then
  (cd "$repo" && xcodegen generate >/dev/null)
  for destination in 'generic/platform=iOS Simulator' 'generic/platform=macOS,variant=Mac Catalyst'; do
    if xcodebuild -project "$repo/Circles.xcodeproj" -scheme Circles -destination "$destination" \
        -derivedDataPath /tmp/circles-dd-check -quiet build CODE_SIGNING_ALLOWED=NO >/tmp/circles-build.log 2>&1; then
      echo "ok    app build: $destination"
    else
      echo "FAIL  app build: $destination (see /tmp/circles-build.log)"; failed+=("build $destination")
    fi
  done
fi
[ ${#failed[@]} -eq 0 ] || { echo "Failed: ${failed[*]}"; exit 1; }
