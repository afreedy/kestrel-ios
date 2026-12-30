# Build Kestrel for iPhone & iPad with Xcode

To install the finished app instead, from a Mac or a Windows PC, follow [Install Kestrel on an iPhone or iPad](InstallWithAgent.md).

Four parts: prepare the Mac, install the app, pair the device, connect your AI. The first build compiles everything and took about five minutes on an M-series Mac with 10 cores.

## What you need

- An Apple Silicon Mac with [Xcode 27.3](https://developer.apple.com/xcode/), opened once so it can finish installing
- [Homebrew](https://brew.sh)
- An iPhone or iPad on iOS / iPadOS 27 or later, and a cable
- An Apple account. A free one works with [one extra app](#free-apple-account)
- An AI to plan with: Claude Code, Codex or Antigravity on your Mac, a ChatGPT plan, an API key, or your own server

## 1. Prepare the Mac

```bash
git clone https://github.com/afreedy/kestrel-ios.git
cd kestrel-ios
brew install xcodegen node rustup
export PATH="$(brew --prefix rustup)/bin:$HOME/.cargo/bin:$PATH"
rustup toolchain install 1.95.0
rustup target add --toolchain 1.95.0 aarch64-apple-ios
```

If you already have rustup, leave it out of the `brew` line. The bridge was tested with Node.js 24.

## 2. Install the app

Connect the iPhone by cable, unlock it and tap **Trust**.

**Sign in to Xcode.** Open Xcode → Settings → Accounts and add your Apple account. Select your team, choose **Manage Certificates** and add an **Apple Development** certificate if there isn't one.

**Find your team ID.** It is the ten characters after `OU=`.

```bash
security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject
```

**Find your iPhone.** Use the value in the Identifier column.

```bash
xcrun devicectl list devices
```

Then follow the part for your account.

### Free Apple account

```bash
FLIGHT_FETCH_LOCKED=1 TEAM=<team id> DEVICE=<device id> bash Tools/personal.sh
```

This builds, signs and installs Kestrel. `FLIGHT_FETCH_LOCKED=1` downloads the Rust packages and is needed the first time only.

Free accounts can't sign VPN extensions, so this build leaves out Kestrel's own and borrows one from another app:

1. Kestrel stops at **Turn on Clash Mi** the first time. Tap **Get Clash Mi** and install it from the App Store.
2. Tap **Add Kestrel's profile** and choose **Built-in - no Overwrite**. The profile is [`loopback.yaml`](loopback.yaml).
3. Connect it, and leave it connected while you use Kestrel.

That profile routes one address, the iPhone itself. Name lookups also go through it, to Cloudflare or Google. [Other VPN apps](Troubleshooting.md#keep-your-own-vpn) can do the same.

The app stops opening after seven days. Kestrel reminds you the day before if notifications are on. Run the command again to renew it. Your pairing and settings stay.

### Paid developer account

Your team needs to support Network Extensions. This build includes Kestrel's own local VPN, so you don't need Clash Mi. We have compiled it but not yet run a signed copy on an iPhone.

1. In `iOS/project.yml`, replace `io.github.afreedy.mobiledive` with your own identifier in all three places. Keep the endings `.route` and `.Controls`.
2. Prepare and open the project.

   ```bash
   FLIGHT_FETCH_LOCKED=1 bash Tools/prepare.sh
   open build/TestFlight/src/MobileDive.xcodeproj
   ```

3. Choose your team for all three targets, select your iPhone and press Run.

`build` is generated. Edit the files under `iOS` and run `Tools/prepare.sh` again to change the app.

### If the app won't open

On the iPhone, open Settings → General → VPN & Device Management and trust your developer certificate. If iOS asks for Developer Mode, turn it on under Settings → Privacy & Security, restart and confirm.

## 3. Pair the iPhone

Stay on Wi-Fi you trust and keep the iPhone unlocked.

1. Open Kestrel, tap **Pair this iPhone** and allow Local Network.
2. Go to Settings → Privacy & Security → Developer Mode, choose **Kestrel** and approve.
3. Back in Kestrel, continue the setup guide. Allow the local VPN if asked. If iOS needs Apple's control files, Kestrel downloads 20.5 MB and installs them.
4. Use **Test one tap**. It checks control without using your AI.

## 4. Connect your AI

Open Settings in Kestrel (top right), then **Your AI**.

### Your computer

Uses the Claude Code, Codex and Antigravity accounts signed in to Kestrel on your Mac or PC. In Kestrel on the computer, open **Settings**, turn on **iPhone & iPad**, choose **Show code** and scan it with the iPhone's camera.

Without the Mac app, run the bridge on its own in the repository:

```bash
node Bridge/mac.mjs --copy
```

The link is now on the Mac's clipboard. On the iPhone, open **Your computer** and paste it. Universal Clipboard works if both use the same Apple account. **Treat the link like a password** until it is used. It works once, for ten minutes, so run the command again for each device.

Keep that window open while you use Kestrel, with both devices on the same Wi-Fi. If macOS asks about incoming connections, allow them.

To keep the bridge running by itself and reach it from any network, see [From anywhere](Planner.md#from-anywhere). To use more than one account, see [The bridge](Planner.md#the-bridge).

### ChatGPT plan, API key or your own server

Choose it under **Your AI**, then sign in, or enter the key or address. For **OpenCode Go**, copy the API key from the [OpenCode Console](https://opencode.ai/console). These don't need the Mac. They have passed offline tests but haven't been tried on a real iPhone.

## 5. Make the first call

Kestrel doesn't ask again before it sends, deletes or buys something you asked for. Start with something harmless.

1. Tap **Talk**. Turn on the microphone, choose **Share Entire Screen** and close the panel.
2. Go to the Home Screen and say “Open Calculator and multiply 47 by 29.” The answer is 1,363.
3. Say “stop” to drop a task. End the call from iOS's sharing indicator, or in Kestrel with **Stop**.

To start without opening the app, add Kestrel to [Control Center or the Action button](ControlCenter.md). To start calls away from Wi-Fi, set up [the cellular shortcut](CellularShortcut.md).

## Update

Kestrel shows a banner when a new version is out.

```bash
git pull
TEAM=<team id> DEVICE=<device id> bash Tools/personal.sh
```

Add `FLIGHT_FETCH_LOCKED=1` if the build says a package is missing. Restart the bridge as well.

## Remove

1. In Kestrel, open Settings and remove the pairing, then delete the app.
2. Under Settings → Privacy & Security → Developer Mode, remove Kestrel from the paired devices.
3. If you set up access from anywhere, run `bash Tools/anywhere.sh off`, then

   ```bash
   launchctl bootout gui/$UID/io.github.afreedy.mobiledive.bridge
   launchctl bootout gui/$UID/io.github.afreedy.mobiledive.tailscale
   rm ~/Library/LaunchAgents/io.github.afreedy.mobiledive.{bridge,tailscale}.plist
   ```

4. The bridge keeps its key, and any extra accounts you added, in `~/Library/Application Support/Mobile Dive`. Delete that folder to remove them.

## Something went wrong

The app shows a code such as **MD-31**. Look it up in [Troubleshooting](Troubleshooting.md).

| On the Mac | Try |
| --- | --- |
| `cargo: command not found` | Run the `export PATH` line from step 1 again |
| `no matching package` or `--offline` in the error | Add `FLIGHT_FETCH_LOCKED=1` |
| `No profiles` or `requires a development team` | Check the team ID, and that Xcode is signed in |
| Any other build error | Read `build/personal.log` or `build/TestFlight/flight-core.log` |
