# Security

Report security issues through [GitHub private reporting](https://github.com/afreedy/kestrel-ios/security/advisories/new). Include the build, iOS version and the smallest steps that show it, with made-up content. Never share pairing records, bridge links, device identifiers, tokens, screen recordings or login codes.

Kestrel can control the whole iPhone during a call. Asking for something counts as permission for it: sends, deletions, purchases and payments you name go through without a second confirmation. The AI is told to leave out ones you didn't ask for, which is an instruction and not a hard limit. Kestrel doesn't filter screen content or actions by app, and the AI can pick the wrong target or follow misleading text on the screen. Use only your own unlocked phone, stay with it, and stop before passwords, payments or anything you can't undo.

The bridge link gives its holder use of the AI accounts on your Mac. If it leaks, delete `~/Library/Application Support/Mobile Dive/bridge.json`, restart the bridge and pair again. [How the bridge is protected](Docs/Planner.md#the-bridge) · [Privacy](PRIVACY.md)
