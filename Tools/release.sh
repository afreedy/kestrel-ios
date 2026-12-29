#!/bin/bash
# Makes build/SHA256SUMS.txt and build/update.json for a release, from the three files
# already in build/. Kestrel reads update.json to know that there is a new version.
#   bash Tools/release.sh v1.0-alpha.4
# The key that signs it is made the first time. Apps only take updates signed with the
# key they were built with, so without it nobody gets another one: keep a backup.
set -euo pipefail
cd "$(dirname "$0")/.."
tag="${1:?The tag of the release, such as v1.0-alpha.4}"
[[ "$tag" =~ ^v[0-9]+(\.[0-9]+)*(-[a-z]+\.[0-9]+)?$ ]] || { echo "Odd tag: $tag" >&2; exit 2; }
home="${KESTREL_SIGNING:-$HOME/Library/Application Support/Kestrel Release}"; key="$home/update-key.pem"
base="${RELEASE_URL:-https://github.com/afreedy/kestrel-ios/releases/download/$tag}"
build="$(sed -n 's/.*CURRENT_PROJECT_VERSION: //p' iOS/project.yml)"
if [[ ! -f "$key" ]]; then (umask 077; mkdir -p "$home"; openssl ecparam -name prime256v1 -param_enc named_curve -genkey -noout -out "$key"); fi
public="$(openssl pkey -in "$key" -pubout -outform DER | base64 | tr -d '\n')"
for f in iOS/App/Updates/NewRelease.swift Windows/Core/NewRelease.cs; do
    grep -qF "\"$public\"" "$f" || { echo "$f has another public key. This one is $public" >&2; exit 1; }
done
work=$(mktemp -d); trap 'hdiutil detach -quiet "$work/drive" 2>/dev/null || true; rm -rf "$work"' EXIT
cd build
# A file left over from the last release would be offered again and again.
mkdir "$work/drive"; hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/drive" Kestrel-Mac.dmg
mac=$(plutil -extract CFBundleVersion raw "$work/drive/Kestrel.app/Contents/Info.plist"); updates=$(plutil -extract KestrelUpdates raw "$work/drive/Kestrel.app/Contents/Info.plist")
unzip -qp Kestrel.ipa Payload/Kestrel.app/Info.plist >"$work/ios.plist"; ios=$(plutil -extract CFBundleVersion raw "$work/ios.plist")
unzip -qp Kestrel-Windows.zip Kestrel-Windows/Kestrel.dll >"$work/Kestrel.dll"
[[ "$mac" == "$build" && "$updates" == true ]] || { echo "Kestrel-Mac.dmg is build $mac, not $build" >&2; exit 1; }
[[ "$ios" == "$build" ]] || { echo "Kestrel.ipa is build $ios, not $build" >&2; exit 1; }
grep -qaE "[0-9]\+$build([^0-9]|$)" "$work/Kestrel.dll" || { echo "Kestrel-Windows.zip isn't build $build" >&2; exit 1; }
shasum -a 256 Kestrel-Mac.dmg Kestrel-Windows.zip Kestrel.ipa >SHA256SUMS.txt
python3 - "$tag" "$build" "$base" "$work/release.json" <<'P'
import json, os, sys
tag, build, base, out = sys.argv[1:]
sums = dict(reversed(line.split()) for line in open("SHA256SUMS.txt"))
file = lambda name: {"url": f"{base}/{name}", "sha256": sums[name], "size": os.path.getsize(name)}
release = {"build": int(build), "version": tag[1:].replace("-", " ").replace("alpha.", "alpha ").replace("beta.", "beta "),
           "mac": file("Kestrel-Mac.dmg"), "windows": file("Kestrel-Windows.zip"), "ios": file("Kestrel.ipa")}
open(out, "w").write(json.dumps(release, separators=(",", ":")))
P
openssl dgst -sha256 -sign "$key" -out "$work/signature" "$work/release.json"
openssl pkey -in "$key" -pubout -out "$work/public.pem"
openssl dgst -sha256 -verify "$work/public.pem" -signature "$work/signature" "$work/release.json" >/dev/null
python3 - "$work" <<'P'
import base64, json, sys
work = sys.argv[1]
json.dump({"release": open(work + "/release.json").read(), "signature": base64.b64encode(open(work + "/signature", "rb").read()).decode()}, open("update.json", "w"))
P
echo "Wrote build/update.json for build $build"
