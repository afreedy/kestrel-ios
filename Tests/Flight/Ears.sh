#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/flight-ears.XXXXXX")
trap 'rm -r "$work"' EXIT
index=0
for words in "Turn on dark mode." "How much storage do I have left?" "Open Maps."; do
    index=$((index + 1))
    say -v Samantha -r 175 -o "$work/$index.wav" --data-format=LEI16@48000 "$words"
done
echo 'protocol VoiceInput: AnyObject { func pushPCM(_ pcm: Data); var deliveredFrames: UInt { get }; var droppedFrames: UInt { get } }' > "$work/Voice.swift"
sed -i '' '1s/^/import Foundation\n/' "$work/Voice.swift"
# Only what tells "stop" from a request.
{ echo 'import Foundation'; sed -n '/^enum Steer/,/^}$/p' iOS/App/Planner/Steering.swift; } > "$work/Steer.swift"
swiftc -swift-version 5 -parse-as-library iOS/App/{LiveVoice,LaunchName,Channel,TypingLayout,FlightPolicy,PhoneMove,ScreenPose,ScreenPatch,ThermalEnvelope}.swift iOS/App/Planner/{VoiceGate,SpeechSense,NameRepair,SecondHearing,LocalEars}.swift "$work/Steer.swift" "$work/Voice.swift" Tests/Flight/Ears.swift -o "$work/ears"
"$work/ears" "$work"/[123].wav
