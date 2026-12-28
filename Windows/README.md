# Kestrel for Windows

Talk or type to your PC, and Kestrel does it: it sees the screen, clicks, types, uses menus and tells you what it found. It does what Kestrel for Mac does, written natively for Windows 11 (x64).

## Use it

1. Unzip `Kestrel-Windows.zip`, right-click `Install.ps1` and choose **Run with PowerShell**.
2. Open Kestrel from the Start menu. Setup downloads the speech and voice files (about 170 MB) and checks the rest.
3. Press **Ctrl+Alt+K** to start or end a call. Say what you want, or press the keyboard button and type it.

You need [Node.js](https://nodejs.org) 20 or newer and one of these, signed in on the PC: Codex, Claude Code, or Antigravity's command line (`agy`).

Say "wait", "continue" or "stop" at any time. Moving the mouse or clicking while Kestrel works pauses it. Press Esc twice to end the call.

## Use its AI on an iPhone or iPad

Turn on **iPhone & iPad** in Settings, choose **Show code** and scan it with the iPhone's camera. Kestrel on the iPhone then plans with the account you're signed in to on this PC. The PC has to be awake with Kestrel running, on the same Wi-Fi. See [the full guide](../Docs/Windows.md).

The code holds a key, so treat it like a password. To make a new one, turn the switch off, delete `%LOCALAPPDATA%\Kestrel\Phone\bridge.json` and turn it on again.

## What stays on the PC

Listening and the voices run on the PC. Each request sends a picture of the screen and the words on it to the AI account you picked. Kestrel's own windows are left out of that picture.

Windows doesn't let an ordinary app control one that runs as administrator, or the secure screen that asks for permission. Kestrel says so and leaves that part to you. It never types into password fields.

## Build and test

```sh
Windows/build.sh                 # build/Kestrel-Windows.zip, also from a Mac
dotnet test Windows/Tests        # steps, finding, steering, the call
node --test Bridge/*.test.mjs    # the link to the AI
```

`Core` has everything that doesn't need Windows. `App` has the eyes, hands, sound and windows. `Check` speaks lines with the voices and listens to them again.

Flags for testing: `--demo`, `--demo-phase <name>`, `--demo-typing`, `--idle`, `--first-run`, `--settings`, `--show-in-captures`, `--ask "<request>"` and `--log <file>`. A log holds what was said, typed and read, so don't share one.
