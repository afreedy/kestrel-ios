# Kestrel on iPhone and iPad with a Windows PC

You need Windows 11, Kestrel for Windows, a cable, and an iPhone or iPad on iOS / iPadOS 27 or later. A free Apple account is enough. It has been used with one iPad and one PC so far. An iPhone or iPad that has never been used with Xcode may not show Developer Mode, which Kestrel needs. See [No Developer Mode](Troubleshooting.md#no-developer-mode).

## 1. Let the PC plan

1. Install [Kestrel for Windows](../Windows/README.md) and sign in to Codex, Claude Code or Antigravity on the PC.
2. Open Kestrel's **Settings** and turn on **iPhone & iPad**. If Windows asks about connections, choose **Allow**.

## 2. Install the app

1. Install [iTunes](https://apple.co/ms) and [iloader](https://github.com/nab138/iloader/releases) on the PC.
2. Connect the iPhone, unlock it and tap **Trust**.
3. In iloader, sign in with your Apple account, choose to import an IPA and pick `Kestrel.ipa`. If it asks about extensions, keep them. The Control Center button is one.
4. On the iPhone, open Settings → General → VPN & Device Management and trust your developer certificate.
5. Install **Clash Mi** from the App Store, import [`loopback.yaml`](loopback.yaml), choose **Built-in - no Overwrite** and connect. Leave it connected while you use Kestrel.

There is no download of `Kestrel.ipa` yet. `IPA=1 bash Tools/personal.sh` makes it on a Mac, without an Apple account.

With a free account the app stops opening after seven days, and you can have three such apps at a time. Import the IPA again to renew it. Your pairing and settings stay.

## 3. Pair and connect

1. Open Kestrel and [pair the iPhone](Setup.md#3-pair-the-iphone).
2. On the PC, choose **Show code** under **iPhone & iPad** and scan it with the iPhone's camera. Check the address, then tap **Connect**. Treat the code like a password.

The PC has to be awake with Kestrel running, on the same Wi-Fi as the iPhone. [Shared memory](Planner.md#shared-memory) and [use from anywhere](Planner.md#from-anywhere) still need a Mac.
