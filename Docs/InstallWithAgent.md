# Install Kestrel on an iPhone or iPad with an agent

For an agent such as Claude Code or Codex, on the owner's Mac or Windows PC. The owner can also follow it by hand. No Xcode and no paid Apple account needed.

## Rules for the agent

- Never ask for the Apple password or a verification code. The owner types those into iloader themselves.
- Kestrel's pairing code and link work like a password until they are used. Don't read, print, save or send them.
- Say one thing at a time when the owner has to do something, and wait until they say it's done.
- If a step fails, stop and say what you saw. Don't try other signing tools or websites.

## 1. Check first

Ask the owner to confirm:

- The iPhone or iPad runs iOS / iPadOS 27 or later (Settings → General → About).
- They have a cable, and the device and the computer are on the same Wi-Fi.
- They have an Apple account. A free one works, with three limits: the app has to be installed again every 7 days, three such apps fit on a device at a time, and it needs the free app Clash Mi. Clash Mi isn't in every country's App Store.

## 2. Get the files

Download these from the [latest release](https://github.com/afreedy/kestrel-ios/releases/latest) into a new folder: `Kestrel.ipa` and `SHA256SUMS.txt`. Check the file.

```bash
# Mac
curl -fLO https://github.com/afreedy/kestrel-ios/releases/latest/download/Kestrel.ipa
curl -fLO https://github.com/afreedy/kestrel-ios/releases/latest/download/SHA256SUMS.txt
shasum -a 256 -c SHA256SUMS.txt --ignore-missing
```

```powershell
# Windows
curl.exe -fLO https://github.com/afreedy/kestrel-ios/releases/latest/download/Kestrel.ipa
curl.exe -fLO https://github.com/afreedy/kestrel-ios/releases/latest/download/SHA256SUMS.txt
(Get-FileHash Kestrel.ipa).Hash; Select-String Kestrel.ipa SHA256SUMS.txt
```

Then install [iloader](https://github.com/nab138/iloader/releases/latest), the open source tool that signs the app with the owner's own Apple account:

- **Mac:** the `.dmg`. Move iloader to Applications and open it.
- **Windows:** the `.msi`. It also needs [iTunes](https://apple.co/ms), for the driver.

iloader has no command line, so the owner does the next part.

## 3. The owner installs the app

Tell the owner:

1. Connect the device by cable, unlock it and tap **Trust**.
2. In iloader, sign in with your Apple account. The password goes to Apple, not to this chat.
3. Pick your device, choose **Import IPA** and select `Kestrel.ipa`. If it asks about extensions, keep them.
4. On the device, open Settings → General → VPN & Device Management and trust your own developer certificate.

## 4. Pair

Stay on Wi-Fi and keep the device unlocked.

1. Open Kestrel, tap **Pair this iPhone** (or iPad) and allow Local Network.
2. Go to Settings → Privacy & Security → Developer Mode, turn it on if it's off, restart and confirm. Then tap Pair again, go back there, choose **Kestrel** and approve.

Developer Mode can be missing on a device that was never used with Xcode. It can appear about 10 seconds after tapping Pair, once Settings is closed and opened again. If it doesn't, this may show it, over the cable. We haven't tested it with Kestrel:

```bash
pipx run pymobiledevice3 amfi reveal-developer-mode
```

## 5. Clash Mi

Kestrel stops at **Turn on Clash Mi** the first time. Its buttons do most of this:

1. **Get Clash Mi**, and install it.
2. Back in Kestrel, **Add Kestrel's profile**. Choose **Built-in - no Overwrite**. The profile is [`loopback.yaml`](loopback.yaml) from this repository.
3. Connect in Clash Mi and allow the VPN. Go back to Kestrel, which carries on by itself.

Leave Clash Mi connected while using Kestrel. The profile sends one address, the device itself, through the VPN, plus name lookups, which go to Cloudflare or Google.

## 6. Connect the AI on this computer

1. Install Kestrel on the computer if it isn't there: [Mac](Mac.md) or [Windows](../Windows/README.md). The owner chooses **Sign in** next to Claude Code, Codex or Antigravity in its setup, or under **Settings → AI accounts**. The device needs no sign-in of its own.
2. In Kestrel on the computer, open **Settings**, turn on **iPhone & iPad** and choose **Show code**.
3. On the device, tap **Use the AI on my computer**, scan the code with the Camera app, open the link and tap **Connect**.

Before the first call, tell the owner: the AI sees the whole screen during a call, notifications included, and Kestrel sends, buys and deletes what it's asked to without a second confirmation.

A good first try is “Open Calculator and multiply 47 by 29.” The answer is 1,363.

## 7. Away from home (optional)

Ask the owner whether they want to use Kestrel on other networks. If so, in Kestrel on the computer, under **iPhone & iPad**:

1. The owner turns on **Use it away from home**, chooses **Sign in** and signs in to Tailscale or makes a free account. If it then shows **Allow**, they choose that too.
2. When it says **On**, they open Kestrel on the device once, on the same Wi-Fi. **Your AI → Your computer** then says **Away from home: Ready**.
3. For calls on cellular without Wi-Fi, they also need [a shortcut](CellularShortcut.md).

Tell them first: the computer gets a public internet address, and only devices they connected get an answer.

## Update

Kestrel shows a banner when a new version is out. iOS doesn't let an app installed this way update itself, so do steps 2 and 3 again with the new `Kestrel.ipa`. Leave the old copy on the device: the new one replaces it, and the pairing and settings stay.

## Every 7 days

With a free account the app stops opening after 7 days. Kestrel reminds the owner the day before, if notifications are on. Do steps 2 and 3 again with the newest `Kestrel.ipa`. The pairing and settings stay.

## If iloader doesn't work

Try its newest version first. [Sideloadly](https://sideloadly.io) does the same job but isn't open source, and we haven't tested Kestrel with it. Building the app with [Xcode](Setup.md) always works on a Mac.
