#!/bin/bash
# The checks that need a Mac. GitHub and Tools/mac-check.sh both run them from here.
#   bash Tools/apple-checks.sh <step> ...     steps: host ipa app ui native mac-tests mac-app
# In that order: app, ui and native use what the earlier ones prepared.
set -euo pipefail
cd "$(dirname "$0")/.."
export FLIGHT_FETCH_LOCKED=1

[[ "$(xcodebuild -version)" == "Xcode 27.3"$'\n'* ]] || { echo "Kestrel is built with Xcode 27.3. Choose it with DEVELOPER_DIR." >&2; exit 1; }

host() { make test; }

# As a release does it. The script looks for the builder's home folder in the result. Some
# libraries were built on GitHub too and name its usual one, so there it looks for this build's.
ipa() {
    if [[ -n "${GITHUB_WORKSPACE:-}" ]]; then
        CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}" RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}" \
            HOME="$(dirname "$GITHUB_WORKSPACE")" IPA=1 bash Tools/personal.sh
    else
        IPA=1 bash Tools/personal.sh
    fi
}

# Every target, including the VPN extension that the .ipa leaves out.
app() {
    bash Tools/prepare.sh
    xcodebuild -project build/TestFlight/src/MobileDive.xcodeproj -scheme MobileDive -configuration Debug \
        -destination generic/platform=iOS -derivedDataPath build/ci CODE_SIGNING_ALLOWED=NO build >build/app.log 2>&1 \
        || { grep -E 'error:|BUILD FAILED' build/app.log | sort -u | head -40; exit 1; }
    local built=build/ci/Build/Products/Debug-iphoneos/MobileDive.app
    [[ -d "$built/PlugIns/MobileDiveRoute.appex" && -d "$built/PlugIns/DiveControls.appex" ]] \
        || { echo "An extension is missing from $built" >&2; exit 1; }
}

ui() { bash Tests/Flight/run.sh --build; }

native() {
    cargo fetch --locked --manifest-path build/TestFlight/engine/RoamRun/RoamRunDevice/Cargo.toml
    make extended
}

# One at a time: many of them wait on the clock, and GitHub's Macs have three cores.
mac_tests() { (cd Mac && swift test --no-parallel); }

mac_app() { ADHOC=1 bash Mac/Tools/bundle.sh; }

[[ $# -gt 0 ]] || { sed -n '3,4p' "$0" >&2; exit 2; }
for step in "$@"; do
    case "$step" in
        host|ipa|app|ui|native|mac-tests|mac-app) ;;
        *) echo "Unknown step: $step" >&2; exit 2;;
    esac
done
for step in "$@"; do
    began=$SECONDS
    echo "== $step"
    "${step//-/_}"
    echo "== $step passed in $((SECONDS - began))s"
done
