#!/bin/bash
# What Kestrel learns: matching, saving, commands, reviews and sharing, against a pretend computer.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/flight-skills.XXXXXX")
trap 'rm -r "$work"' EXIT
cp iOS/App/KeyboardLayouts.json "$work/"
# Handing a task over needs the network. What a handoff is doesn't.
sed '/^enum HandoffClient/,/^}$/d' iOS/App/Planner/TaskHandoff.swift > "$work/TaskHandoff.swift"
swiftc -swift-version 5 -parse-as-library iOS/App/{LaunchName,Channel,TypingLayout,FlightPolicy,PhoneMove,ScreenPatch,ScreenPose}.swift \
    iOS/App/Planner/{PlanStep,Skills}.swift "$work/TaskHandoff.swift" Tests/Flight/SkillChecks.swift -o "$work/skills"
"$work/skills" Tests/Learn/merge.json
