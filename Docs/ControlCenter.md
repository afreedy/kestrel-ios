# Control Center

A button that starts a call from any app and ends it. The app stays in the background, so the call begins on the screen you were on.

## Set it up

Finish setup in Kestrel first. Then open Control Center, tap **+**, **Add a Control** and choose **Kestrel**.

1. Press the button and close Control Center if it stays open.
2. Kestrel presses **Share Entire Screen** for you once its link is up. That needs a VPN that already carries the local route. Otherwise, or with **Share the screen for me** off in Settings, turn on the microphone and choose it yourself. Cancel leaves your VPN and everything else as it was.
3. Talk once the timer runs in the Live Activity.
4. End the call with the button, the Live Activity or iOS’s own sharing indicator.

The same button works on the Lock Screen and on the Action button, under Settings → Action Button → Controls. The shortcut **Start a Call** and “Hey Siri, start Kestrel” can open the app for unfinished setup or the cellular shortcut.

If setup isn’t finished, a notification says so. If Kestrel is already on screen, it starts the call as usual.

**Replace another VPN** in Settings is on by default. A VPN that can’t carry the local connection is replaced once you have approved sharing, as in the app, and you reconnect it afterward. Turned off, the call ends with MD-32 instead.

## Start a call on cellular

Set up **Kestrel Cellular Start** once on each device. The existing **Start a Call** shortcut can stay assigned to your Action button. On cellular, it opens Kestrel. If Kestrel tries to connect and hits the cellular restriction, it runs the helper automatically. The Kestrel app's **Talk** button also runs the helper when needed.

In Apple's Shortcuts app, create a shortcut named **Kestrel Cellular Start** with these actions:

1. Add **Confirm Kestrel Cellular Start**. Choose **Shortcut Input** for **Call Ticket**. This gives the shortcut permission to change Airplane Mode for the current call.
2. Add **If** and use the result of **Confirm Kestrel Cellular Start** as its condition. Put the remaining actions inside the true branch.
   1. **Set Airplane Mode** to **On**.
   2. Add **Wait for Kestrel Controls**. Choose **Shortcut Input** for **Call Ticket**.
   3. **Set Airplane Mode** to **Off**. Keep this action directly after the wait so it runs when controls connect, when Kestrel stops, or when the wait times out.
   4. Add **Finish Kestrel Cellular Start**. Choose **Shortcut Input** for **Call Ticket**.
3. In **Kestrel → Settings → Starting and stopping**, turn on **Start on cellular with Shortcuts**.
4. Start the first call with the device unlocked and approve any Shortcuts prompts. If you stop the Shortcut itself before it reaches the **Off** action, turn Airplane Mode off in Control Center.

The Shortcut is separate from Kestrel’s Control Center control. On cellular, start from the app or use the **Start a Call** shortcut.

## How it works

- `DiveControls` is a WidgetKit extension with the button and the Live Activity. The intent needs an unlocked iPhone and always runs in the app, never in the extension.
- Order: sharing panel, screen and microphone samples, local route, controls, service. Nothing touches the VPN or the service before the owner approves. The microphone comes only from the approved share.
- Input starts after the same app has been in front for 280 ms without a gap, checked again right before the first command. Port searches, network changes and repairs still need the app.
- The button reads one Keychain item with the state of the call and its time. The group can’t reach the pairing or sign-in. A second item with one byte tells the app whether the button has seen the call end, so it can ask again. A state expires by itself if the app is gone.
- The Live Activity shows the state and the time, nothing from the call.
- With Speak replies on, the voice gets its audio session before the panel appears. If iOS refuses, the system voice reads instead.
- The symbol needs the three glyphs `Ultralight-S`, `Regular-S` and `Black-S`. With only `Regular-M` the button stayed blank on iOS 27.2.

For a fork, give `DiveControls` your bundle identifier with the suffix `.Controls`.
