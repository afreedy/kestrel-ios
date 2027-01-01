#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MAC_DIR="$ROOT/Mac"
BUILD_DIR="$MAC_DIR/build"
APP_DIR="$BUILD_DIR/Kestrel.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "Building Kestrel (release)..."
# RELEASE=1 makes a copy for other people: no paths from this Mac, and signed with a certificate that names nobody.
FLAGS=(); [[ "${RELEASE:-0}" != 1 ]] || FLAGS=(-Xswiftc -file-prefix-map -Xswiftc "$ROOT=." -Xswiftc -gnone -Xlinker -S)
(cd "$MAC_DIR" && swift build -c release --product Kestrel ${JOBS:+-j "$JOBS"} ${FLAGS[@]+"${FLAGS[@]}"})
BIN_PATH="$(cd "$MAC_DIR" && swift build -c release --product Kestrel ${JOBS:+-j "$JOBS"} ${FLAGS[@]+"${FLAGS[@]}"} --show-bin-path)/Kestrel"
VERSION="${VERSION:-$(cat "$ROOT/VERSION")}"
NUMBER="$(sed -n 's/.*CURRENT_PROJECT_VERSION: //p' "$ROOT/iOS/project.yml")"

if [[ ! -x "$BIN_PATH" ]]; then
    echo "Release binary not found at $BIN_PATH" >&2
    exit 1
fi

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR" "$RES_DIR/Licenses"

cp "$BIN_PATH" "$MACOS_DIR/Kestrel"
# The bridge to Claude Code, Codex and Antigravity runs on it. Its own signature stays.
NODE="$(bash "$ROOT/Tools/node.sh" mac)"
cp "$NODE/bin/node" "$MACOS_DIR/node"
cp "$NODE/LICENSE" "$RES_DIR/Licenses/Node-LICENSE.txt"
# Lets paired phones in from other networks, once the owner turns that on.
AWAY="$(bash "$ROOT/Tools/away.sh" mac)"
cp "$AWAY/kestrel-away" "$MACOS_DIR/kestrel-away"
cp "$AWAY/Away-LICENSES.txt" "$RES_DIR/Licenses/"

# Compile Metal shaders into Resources/default.metallib
echo "Compiling KestrelSky.metal..."
xcrun -sdk macosx metal -c "$ROOT/iOS/App/KestrelSky.metal" -o "$TMP_DIR/KestrelSky.air"
xcrun -sdk macosx metallib "$TMP_DIR/KestrelSky.air" -o "$RES_DIR/default.metallib"

# Build AppIcon.icns from the iOS app icon
echo "Building AppIcon.icns..."
ICON_SRC="$ROOT/iOS/App/Assets.xcassets/AppIcon.appiconset/Icon.png"
ICONSET="$TMP_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    double=$((size * 2))
    sips -z "$size" "$size" "$ICON_SRC" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z "$double" "$double" "$ICON_SRC" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$RES_DIR/AppIcon.icns"

# Copy art, fonts, Mac resources, Bridge, and licenses/NOTICE
cp "$ROOT/iOS/App/Art/bird.webp" "$RES_DIR/"
cp "$ROOT/iOS/App/Planner/SpeechSense.bin" "$RES_DIR/"
cp "$ROOT/iOS/App/Guides/guides-mac.json" "$RES_DIR/"
cp "$ROOT/iOS/App/Art/sky.jpg" "$RES_DIR/"
cp "$ROOT/iOS/App/Art/grass.webp" "$RES_DIR/"
cp "$ROOT/iOS/App/Fonts/"*.ttf "$RES_DIR/"
if [[ -d "$MAC_DIR/Resources" ]]; then
    cp -R "$MAC_DIR/Resources/." "$RES_DIR/"
fi
mkdir "$RES_DIR/Bridge"; for f in "$ROOT/Bridge/"*.mjs; do [[ "$f" == *.test.mjs ]] || cp "$f" "$RES_DIR/Bridge/"; done
cp "$ROOT/NOTICE" "$RES_DIR/NOTICE"
cp "$ROOT/LICENSE" "$RES_DIR/LICENSE"
cp "$ROOT/iOS/App/DiveVoice-LICENSES.txt" "$RES_DIR/Licenses/"
cp "$ROOT/iOS/App/Apache-2.0.txt" "$RES_DIR/Licenses/"
if [[ -d "$ROOT/Docs/Licenses" ]]; then
    cp -R "$ROOT/Docs/Licenses/." "$RES_DIR/Licenses/"
fi

# Write Info.plist
cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Kestrel</string>
    <key>CFBundleExecutable</key>
    <string>Kestrel</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>io.github.afreedy.kestrel.mac</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Kestrel</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>KestrelUpdates</key>
    <$([[ "${RELEASE:-0}" == 1 ]] && echo true || echo false)/>
    <key>NSContactsUsageDescription</key>
    <string>Kestrel uses the names to write them right when you say them. They stay on this Mac.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Kestrel listens for your voice requests while a call is active.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Kestrel turns your voice into text on this Mac.</string>
</dict>
</plist>
PLIST

# Sign with the first Apple Development identity when available, otherwise ad hoc. ADHOC=1 never looks for one.
if [[ "${RELEASE:-0}" == 1 ]]; then
    read -r IDENTITY CHAIN <<<"$(bash "$MAC_DIR/Tools/identity.sh")"
    codesign --force --sign "$IDENTITY" --keychain "$CHAIN" --identifier "io.github.afreedy.kestrel.mac" --timestamp=none "$APP_DIR"
    codesign --verify --strict "$APP_DIR"
    echo "Bundled: $APP_DIR"; exit
fi
IDENTITY=""
[[ "${ADHOC:-0}" == 1 ]] || IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ { print $2; exit }')"
if [[ -n "$IDENTITY" ]]; then
    echo "Signing with: $IDENTITY"
    codesign --force --sign "$IDENTITY" --identifier "io.github.afreedy.kestrel.mac" --timestamp=none "$APP_DIR"
else
    echo "Signing ad hoc."
    codesign --force --sign - --identifier "io.github.afreedy.kestrel.mac" "$APP_DIR"
fi

codesign --verify --strict "$APP_DIR"
echo "Bundled: $APP_DIR"
