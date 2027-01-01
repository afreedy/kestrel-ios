#!/bin/bash
# Records what the pages of Settings are called, in a simulator of its own that is
# deleted afterwards. Nothing is switched and no device is used. Needs xcodegen.
#   bash Tools/guides/record.sh iphone out.jsonl ["General|Camera"] [depth] [seconds]
#   bash Tools/guides/record.sh ipad out.jsonl
# Then: python3 Tools/guides/pack.py VERSION out.jsonl --ipad pad.jsonl --windows launch-settings.md
# Don't commit a recording: the About page is in it.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[[ $# -ge 2 ]] || { sed -n '4,7p' "$0" >&2; exit 2; }
touch "$2"; out=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")
case "$1" in
    iphone) kind=com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro;;
    ipad) kind=$(xcrun simctl list devicetypes | grep -oE 'com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11[^)]*' | tail -1);;
    *) echo "iphone or ipad" >&2; exit 2;;
esac
runtime=$(xcrun simctl list runtimes | grep -oE 'com.apple.CoreSimulator.SimRuntime.iOS-[0-9-]+' | tail -1)
work=$(mktemp -d "${TMPDIR:-/tmp}/kestrel-guides.XXXXXX"); sim=
trap '[[ -z "$sim" ]] || { xcrun simctl shutdown "$sim" >/dev/null 2>&1 || true; xcrun simctl delete "$sim"; }; rm -rf "$work"' EXIT
trap 'exit 1' INT TERM
cp "$here"/{Walk.swift,Host.swift,project.yml} "$work/"
cd "$work"
xcodegen generate >/dev/null
sim=$(xcrun simctl create "Kestrel guides" "$kind" "$runtime")
xcrun simctl bootstatus "$sim" -b >/dev/null
TEST_RUNNER_GUIDES_OUT="$out" TEST_RUNNER_GUIDES_ONLY="${3:-}" TEST_RUNNER_GUIDES_DEPTH="${4:-2}" TEST_RUNNER_GUIDES_SECONDS="${5:-480}" \
    xcodebuild -project Guides.xcodeproj -scheme Walk -destination "platform=iOS Simulator,id=$sim" -derivedDataPath Derived \
    -collect-test-diagnostics never test > log 2>&1 || { grep -E 'error:|FAILED' log | sort -u | head -20; exit 1; }
echo "$(grep -c . "$out") pages in $out"
