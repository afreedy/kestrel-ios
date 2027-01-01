# Kestrel for Windows

Talk or type to your PC, and Kestrel does it: it sees the screen, clicks, types, uses menus and tells you what it found. It does what Kestrel for Mac does, written natively for Windows 11 (x64).

## Use it

1. Download `Kestrel-Windows.zip` from the [latest release](https://github.com/afreedy/kestrel-ios/releases/latest) and unzip it. Then right-click `Install.ps1` and choose **Run with PowerShell**.
2. Open Kestrel from the Start menu. Setup downloads the speech and voice files (about 140 MB), and about 670 MB more for listening twice, which you don't have to wait for. Choose **Sign in** next to Claude Code, Codex or Antigravity and finish in your browser.
3. Press **Ctrl+Alt+K** to start or end a call. Say what you want, or press the keyboard button and type it.

If SmartScreen stops Kestrel, choose **More info → Run anyway**.

If the AI's program isn't on the PC, Kestrel gets it from its maker first. It only uses accounts you sign in to inside Kestrel, so if you used an earlier version, sign in once after updating. **Settings → AI accounts** adds more accounts and signs out.

Kestrel hears each sentence twice when it can: quickly while you speak, then once more as a whole, which gets more words right. The second time needs about 1 GB of memory during calls, so on a PC with less than 8 GB, or on a metered connection, it only downloads if you choose **Settings → Listen twice**.

Say "wait", "continue" or "stop" at any time. Moving the mouse or clicking while Kestrel works pauses it. Press Esc twice to end the call.

## Draw on screen

During a call, try “circle File”, “highlight Save”, “circle the sun image” or “sketch a cat on my screen”. Kestrel draws in blue and leaves the app underneath clickable. Say “clear drawings” to remove the ink early. For a drawing you want to keep, name the app or document to draw in.

Kestrel looks up short labels locally first. Visual descriptions and sketches use the planner.

## Updates

From 1.0-alpha.4 on, Kestrel updates itself. It looks on GitHub a few times a day, checks that the new version was signed by the same project, and starts again with it once you haven't used Kestrel or the PC for a while. **Settings → Updates** shows how that is going, looks right away and turns it off. To move to alpha 4 from an earlier version, unzip it and run `Install.ps1` once.

## Use its AI on an iPhone or iPad

Turn on **iPhone & iPad** in Settings, choose **Show code** and scan it with the iPhone or iPad's camera. **Copy prompt** gives your agent what it needs to install Kestrel on the device first. Kestrel on the device then plans with the accounts signed in to Kestrel on this PC, so there is nothing to sign in to on the device. The PC has to be awake with Kestrel running, on the same Wi-Fi, or on any network with **Use it away from home** on. See [the full guide](../Docs/Windows.md).

Each code works once, for ten minutes. Treat it like a password until then. **Remove** next to a device cuts it off and leaves the others alone.

**Shared memory**, off until you turn it on, lets Kestrel remember what you tell it on this PC and on the devices connected to it. See [Shared memory](../Docs/Planner.md#shared-memory).

**Learned skills** shows what Kestrel worked out how to do. To share them with a Mac, copy a link on the Mac and choose **Paste link** here. See [Learned skills](../Docs/Planner.md#learned-skills).

## What stays on the PC

Listening and the voices run on the PC. The names of your apps are used there to write them right. Each request sends a picture of the screen and the words on it to the AI account you picked. Kestrel's own windows are left out of that picture.

Windows doesn't let an ordinary app control one that runs as administrator, or the secure screen that asks for permission. Kestrel says so and leaves that part to you. It never types into password fields.

## Build and test

```sh
Windows/build.sh                 # build/Kestrel-Windows.zip, also from a Mac
dotnet test Windows/Tests        # steps, finding, steering, the call
node --test Bridge/*.test.mjs    # the link to the AI
```

`Core` has everything that doesn't need Windows. `App` has the eyes, hands, sound and windows. `Check` speaks lines with the voices and listens to them again.

Flags for testing: `--demo`, `--demo-phase <name>`, `--demo-typing`, `--idle`, `--first-run`, `--settings`, `--show-in-captures`, `--ask "<request>"` and `--log <file>`. A log holds what was said, typed and read, so don't share one.
