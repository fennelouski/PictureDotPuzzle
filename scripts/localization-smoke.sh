#!/bin/bash
# Local Foundation test. No SDK builds, account, simulator, or network needed.
set -euo pipefail
cd "$(dirname "$0")/.."
/usr/bin/python3 -IB scripts/check-localizations.py
scratch="$(mktemp -d "${TMPDIR:-/tmp}/circles-locales.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
app="$scratch/Probe.app/Contents"
ext="$scratch/Share.bundle/Contents"
mkdir -p "$app/MacOS" "$app/Resources" "$ext/Resources"
cp -R App/Resources/*.lproj "$app/Resources/"
cp -R ShareExtension/Resources/*.lproj "$ext/Resources/"
for folder in "$app" "$ext"; do
  /usr/bin/plutil -create xml1 "$folder/Info.plist"
  /usr/bin/plutil -insert CFBundleDevelopmentRegion -string en "$folder/Info.plist"
done
/usr/bin/plutil -insert CFBundleExecutable -string Probe "$app/Info.plist"
swiftc -j 1 -module-cache-path "$scratch/Cache" -parse-as-library Packages/CirclesCore/Sources/CirclesCore/CirclesText.swift \
    scripts/LocalizationSmoke.swift -o "$app/MacOS/Probe"
locales="$(/usr/bin/python3 -IB - <<'PY'
import json
with open('scripts/localization-matrix.json') as stream:
    matrix = json.load(stream)
print(' '.join(sorted(list(matrix['storeToApp'].values()) + matrix['additionalAppLocales'])))
PY
)"
for locale in $locales; do
  "$app/MacOS/Probe" "$locale" "$scratch/Share.bundle" "$PWD/scripts/localization-matrix.json" \
      -AppleLanguages "($locale)" -AppleLocale "$locale"
done
