#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/flight-mics.XXXXXX")
trap 'rm -r "$work"' EXIT
swiftc -swift-version 5 -parse-as-library iOS/App/OwnMic.swift Tests/Flight/Mics.swift -o "$work/mics"
"$work/mics"
