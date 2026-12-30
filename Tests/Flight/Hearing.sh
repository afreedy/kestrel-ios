#!/bin/bash
# Names, the second hearing and signed releases.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/flight-hearing.XXXXXXXX")
trap 'rm -r "$work"' EXIT
openssl ecparam -name prime256v1 -param_enc named_curve -genkey -noout -out "$work/key.pem"
printf '{"build":99,"version":"1.0 alpha 9","mac":{"url":"https://example.com/a.dmg","sha256":"00","size":5}}' >"$work/release.json"
openssl dgst -sha256 -sign "$work/key.pem" -out "$work/signature" "$work/release.json"
sealed=$(python3 -c 'import base64,json,sys; d=sys.argv[1]; print(json.dumps({"release":open(d+"/release.json").read(),"signature":base64.b64encode(open(d+"/signature","rb").read()).decode()}))' "$work")
swiftc -swift-version 5 -parse-as-library iOS/App/Planner/{NameRepair,SecondHearing,VoiceGate,SpeechSense}.swift iOS/App/Updates/NewRelease.swift Tests/Flight/Hearing.swift -o "$work/check"
"$work/check" "$sealed" "$(openssl pkey -in "$work/key.pem" -pubout -outform DER | base64 | tr -d '\n')" ${DEVICE_NAMES:+"$DEVICE_NAMES"}
