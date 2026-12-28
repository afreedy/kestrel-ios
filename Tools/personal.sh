#!/bin/bash
# Build and install on your own iPhone with a free Apple account.
#   TEAM=ABCDE12345 DEVICE=<udid> bash Tools/personal.sh
# Free accounts can't sign Network Extensions, so this leaves the VPN out and
# borrows one from another app. See "Free Apple account" in Docs/Development.md.
# IPA=1 needs neither: it makes build/Kestrel.ipa, which each person signs for
# themselves with iloader, on Windows too.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${IPA:-0}" == 1 ]]; then TEAM=KESTRELIPA BUNDLE=io.github.afreedy.kestrel DEVICE=""; fi
: "${TEAM:?Your Apple team id}"
repo="$PWD"
bash Tools/prepare.sh
src="$repo/build/TestFlight/src"
small=$(tr 'A-Z' 'a-z' <<<"$TEAM")
/usr/bin/ruby -ryaml - "$src/project.yml" "$src/personal.yml" "$TEAM" "${BUNDLE:-dev.mobiledive.$small}" <<'R'
from, to, team, bundle = ARGV
p = YAML.load_file(from)
base = p["settings"]["base"]
base["DEVELOPMENT_TEAM"] = team
p["name"] = "Personal"
p["targets"].delete("MobileDiveRoute")
app, controls = p["targets"].values_at("MobileDive", "DiveControls")
app["dependencies"].reject! { |d| d["target"] == "MobileDiveRoute" }
app["entitlements"]["properties"].delete("com.apple.developer.networking.networkextension")
app["entitlements"]["path"] = "Personal.entitlements"
set = app["settings"]["base"]
set["PRODUCT_BUNDLE_IDENTIFIER"] = bundle
set["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] += " DIVE_BORROWED_VPN"
controls["settings"]["base"]["PRODUCT_BUNDLE_IDENTIFIER"] = bundle + ".Controls"
File.write(to, YAML.dump(p))
R
cd "$src"
xcodegen generate --spec personal.yml >/dev/null
log="$repo/build/personal.log"
dest="generic/platform=iOS"
[[ -z "${DEVICE:-}" ]] || dest="id=$DEVICE"
data="$repo/build/personal"; signing=(-allowProvisioningUpdates)
# Each target's own groups, for the signing tool to carry over with the right team.
[[ "${IPA:-0}" != 1 ]] || { data="$repo/build/ipa"; signing=(CODE_SIGNING_ALLOWED=NO "AppIdentifierPrefix=$TEAM." "MARKETING_VERSION=$(cat "$repo/VERSION")"); }
xcodebuild -project Personal.xcodeproj -scheme MobileDive -configuration "${CONFIG:-Release}" \
    -destination "$dest" -derivedDataPath "$data" "${signing[@]}" build >"$log" 2>&1 || { grep -E "error:|requires|No profiles" "$log" | sort -u | tail -20; exit 1; }
app="$data/Build/Products/${CONFIG:-Release}-iphoneos/MobileDive.app"
if [[ "${IPA:-0}" == 1 ]]; then
    groups() { printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>keychain-access-groups</key><array>'; printf '<string>%s</string>' "$@"; printf '</array></dict></plist>'; }
    out="$repo/build/ipa/out"; rm -rf "$out"; mkdir -p "$out/Payload"
    ditto "$app" "$out/Payload/Kestrel.app"; app="$out/Payload/Kestrel.app"
    groups "$TEAM.$BUNDLE" "$TEAM.$BUNDLE.Controls" >"$out/app.plist"; groups "$TEAM.$BUNDLE.Controls" >"$out/controls.plist"
    # Debug symbols name the folders of whoever built it.
    strip -S "$app/MobileDive" "$app/PlugIns/DiveControls.appex/DiveControls" 2>/dev/null
    # No identity. It only holds the groups until someone signs it.
    for item in "$app"/Frameworks/*; do codesign -f -s - "$item"; done
    codesign -f -s - --entitlements "$out/controls.plist" "$app/PlugIns/DiveControls.appex"
    codesign -f -s - --entitlements "$out/app.plist" "$app"
fi
codesign --verify --deep --strict "$app"
if [[ "${IPA:-0}" == 1 ]]; then
    rm -f "$repo/build/Kestrel.ipa"
    # Nothing about who built it may go out with it.
    if grep -rqaF "$HOME" "$app"; then echo "The app has your home folder in it:" >&2; grep -rlaF "$HOME" "$app" >&2; exit 1; fi
    (cd "$out" && COPYFILE_DISABLE=1 zip -qryX "$repo/build/Kestrel.ipa" Payload)
    echo "Built $repo/build/Kestrel.ipa"; exit
fi
echo "Built $app"
[[ -z "${DEVICE:-}" ]] || xcrun devicectl device install app --device "$DEVICE" "$app" | grep -E "installed|bundleID|ERROR"
