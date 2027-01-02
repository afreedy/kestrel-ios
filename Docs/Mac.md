# Kestrel on a Mac

Press a shortcut, say what you want, and Kestrel clicks, types and switches apps on your Mac. It is the same bird and the same planner as on the iPhone. It lives in the menu bar and shows a small floating overlay during a call.

**Early developer alpha.**

This is not the [Kestrel MCP tool](https://github.com/afreedy/kestrel), which lets an agent on your Mac use an iPhone.

## Draw on screen

During a call, try “circle File”, “highlight Save”, “circle the sun image” or “sketch a cat on my screen”. Kestrel draws in blue and leaves the app underneath clickable. Say “clear drawings” to remove the ink early. For a drawing you want to keep, name the app or document to draw in.

Kestrel looks up short labels locally first. Visual descriptions and sketches use the planner.

## Install it

You need an Apple Silicon Mac on macOS 26 or later, and a Claude, ChatGPT or Google account to plan with.

1. Download **Kestrel-Mac.dmg** from the [latest release](https://github.com/afreedy/kestrel-ios/releases/latest), open it and drag Kestrel to Applications.
2. Open Kestrel. Apple hasn't checked this app, because that takes a paid developer account, so macOS stops it the first time. Open System Settings → Privacy & Security, scroll down and choose **Open Anyway**.
3. Go through setup. Choose **Sign in** next to Claude Code, Codex or Antigravity and finish in your browser. If its program isn't on the Mac, Kestrel gets it from its maker first.

Kestrel only uses accounts you sign in to inside it. **Settings → AI accounts** adds more and signs out.

## Updates

From 1.0-alpha.4 on, Kestrel updates itself. It looks on GitHub a few times a day, checks that the new version was signed by the same project, and starts again with it once you haven't used Kestrel or the Mac for a while. **Settings → Updates** shows how that is going, looks right away and turns it off.

Earlier versions can't do this, so drag alpha 4 over the old one once. Your permissions and settings stay. Coming from 1.0-alpha.1, sign in once in Kestrel.

## Connect an iPhone or iPad

Open **Settings** in Kestrel and turn on **iPhone & iPad**.

1. **Copy prompt** gives you words for Claude Code or Codex, which then [installs Kestrel on the device](InstallWithAgent.md).
2. **Show code** shows a code to scan with the device's camera. It works once, for ten minutes, so show a new one for each device.

**Remove** next to a device cuts it off and leaves the others alone. The Mac has to be awake with Kestrel open, on the same Wi-Fi, or on any network once you turn on [Use it away from home](Planner.md#from-anywhere).

To move tasks back and forth between this Mac and a paired iPhone or iPad (“continue on my Mac”, “continue on my phone”, “hand this off to my iPad”), also turn on **Device handoff** in Settings. It stays off by default. Incoming tasks from iPhone or iPad only run while the Mac is unlocked and not already in a call; outgoing tasks open Kestrel automatically on an unlocked paired iPhone or iPad over Wi-Fi/USB (or wait on the bridge for up to 10 minutes if locked or away). See [Device handoff](Planner.md#device-handoff-early-poc).

## Build it

You need an Apple Silicon Mac on macOS 26 or later, Xcode, [Node.js](https://nodejs.org) and an AI to sign in to.

```bash
git clone https://github.com/afreedy/kestrel-ios.git
cd kestrel-ios
bash Mac/Tools/bundle.sh
open Mac/build/Kestrel.app
```

The script signs with your Apple Development certificate if there is one. Without it macOS may ask for the permissions again after every build.

After a new build macOS needs up to half a minute to prepare its precise text reading. Kestrel does that in the background and works meanwhile, but may miss small text or text in Chinese, Japanese or Korean until it's done.

A copy you build yourself doesn't update itself.

`bash Mac/Tools/dmg.sh` makes the public download. It signs with a certificate of its own that names nobody, which it creates in `~/Library/Application Support/Kestrel Release`. Keep a backup of that folder: with another certificate, everyone has to give the permissions again.

On first run Kestrel asks for four permissions:

| Permission | Why |
| --- | --- |
| Microphone | To hear you during a call |
| Speech Recognition | To turn your voice into text on this Mac |
| Accessibility | To read controls, click and type |
| Screen Recording | To see the screen during a call |

**Use names from Contacts** in Settings is off until you turn it on. Kestrel then also asks for Contacts, so that it writes people's names right.

## Use it

- **Control + Option + K** starts a call. Press it again to end it. You can change it in Settings.
- Say "wait", "continue" or "stop" at any time. These work without the AI.
- **Press Esc twice** to end the call.
- **Move the mouse** or click while Kestrel is working and it pauses. Choose Continue to hand the Mac back.
- To type instead of talk, use the keyboard button in the overlay or **Type a request** in the menu bar.

Choose the AI model, how hard it thinks, normal or fast mode (when the chosen model supports it), and spoken replies in Settings. With several accounts for one service, you can also pick the one to use there. **AI accounts** adds one.

**Voices.** Replies are read by one of eight voices, the same as on the iPhone. Pick one under **Who speaks** and it says a few words. They are fetched once from Hugging Face (136 MB) when the app opens with **Speak replies** on, and then work on this Mac alone. Until they are here, and for languages they don't have, the Mac's own voice speaks.

## Before you use it

- **Your AI sees the display you are working on during a call**, notifications included. Kestrel's own overlay is left out.
- **It doesn't ask before it acts.** If you ask it to send, delete or buy something, it does so without a second confirmation.
- It doesn't type into password fields.
- Your voice stays on the Mac. The AI you chose gets your words as text, pictures of the screen, and what was done so far.

## How it works

`Mac/Sources/KestrelMac` has three parts, joined by `Contracts.swift`:

| Part | Does |
| --- | --- |
| `Voice` | Listens, plans through the [bridge](Planner.md#the-bridge), runs the call and speaks |
| `Hands` | Takes the picture, reads the accessibility tree and on-screen text, clicks and types |
| `Overlay` | The bird, the floating overlay, the pointer, the shortcut, the menu bar item and Settings |

For where things are, the Mac looks at itself: the settings its System Settings can search for and the menus of the app in front. [What it goes by](Planner.md#what-it-goes-by) explains how the planner uses them.

`Shared` holds links to the iPhone app's own files, so a fix there reaches both. If a bridge is already running, Kestrel uses it. If not, it starts one and keeps it for ten minutes after a call, so the next call finds it signed in. Claude Code, Codex and Antigravity themselves are closed after ten minutes without use and started again when needed, and the bridge ends whenever the app does. With **iPhone & iPad** or **Shared memory** on, it runs as long as Kestrel does. Quitting Kestrel stops it.

Run the tests with `cd Mac && swift test`. `Kestrel --demo` shows every state of the overlay without a microphone or an AI. `Kestrel --ask "open Notes"` runs one real typed request with the microphone muted and prints each step with its time. `KestrelHandsCheck` runs single steps on the real screen, and `KestrelCallCheck` checks the planner, accounts, speech, microphone and voices.
