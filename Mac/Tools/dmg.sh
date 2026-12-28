#!/bin/bash
# Builds the public build/Kestrel-Mac.dmg. Apple hasn't checked it (that takes a paid
# account), so people allow it once under Privacy & Security. Docs/Mac.md says how.
set -euo pipefail
cd "$(dirname "$0")/../.."
RELEASE=1 bash Mac/Tools/bundle.sh
app="$PWD/Mac/build/Kestrel.app"; out="$PWD/build/Kestrel-Mac.dmg"
# Nothing about who built it may go out with it.
if codesign -dvvv "$app" 2>&1 | grep -E '^Authority=' | grep -vqx 'Authority=Kestrel'; then echo "Signed by the wrong certificate" >&2; exit 1; fi
if grep -rqaF "$HOME" "$app/Contents/MacOS/Kestrel" "$app/Contents/Resources"; then echo "The app has your home folder in it" >&2; exit 1; fi
stage=$(mktemp -d); trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/Kestrel.app"; ln -s /Applications "$stage/Applications"
mkdir -p build; rm -f "$out"
hdiutil create -quiet -volname Kestrel -srcfolder "$stage" -fs HFS+ -format ULFO "$out"
hdiutil verify -quiet "$out"
echo "Built $out"
