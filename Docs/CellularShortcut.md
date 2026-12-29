# Start Kestrel on cellular

iOS only opens the controls Kestrel needs on Wi-Fi or in Airplane Mode, never on cellular alone. Once a call has started, it keeps working on cellular. This shortcut turns Airplane Mode on for a moment at the start of a call and off again.

You don't need it on Wi-Fi. It takes about five minutes and works the same on an iPhone and a cellular iPad.

## Before you start

- **Make one normal call on Wi-Fi first**, so pairing and everything else is known to work.
- **Your AI has to be reachable away from home.** If you use the AI on your Mac or PC, turn on **Use it away from home** in Kestrel's Settings there. See [From anywhere](Planner.md#from-anywhere). A ChatGPT plan or an API key works anywhere.

## 1. Make the shortcut

Open Apple's **Shortcuts** app, tap **+** and name the new shortcut exactly **Kestrel Cellular Start**. Add these actions in order. Search for each by name.

| | Action | Set it to |
| --- | --- | --- |
| 1 | **Confirm Kestrel Cellular Start** | Call Ticket: **Shortcut Input** |
| 2 | **If** | the result of action 1 |
| 3 | **Set Airplane Mode** | **On** |
| 4 | **Wait for Kestrel Controls** | Call Ticket: **Shortcut Input** |
| 5 | **Set Airplane Mode** | **Off** |
| 6 | **Finish Kestrel Cellular Start** | Call Ticket: **Shortcut Input** |
| 7 | **End If** | |

- Actions 3 to 6 go inside **If**, above **End If**. Delete **Otherwise** if Shortcuts adds it.
- For **Shortcut Input**, tap the empty Call Ticket field and pick it from the variables above the keyboard.
- Keep action 5 right after action 4. It turns Airplane Mode off whether Kestrel connected, stopped or ran out of time.

We can't share a ready-made copy. Your Kestrel is signed with your own Apple account, so the shortcut has to use the actions from your copy.

## 2. Turn it on in Kestrel

Open Kestrel's **Settings → Starting and stopping** and turn on **Start on cellular with Shortcuts**.

## 3. Test it

1. Turn Wi-Fi off, with cellular on and the device unlocked.
2. In Kestrel, tap **Talk**.
3. Approve what Shortcuts asks the first time. Choose **Always Allow** where it's offered.
4. Airplane Mode comes on, Kestrel connects, and Airplane Mode goes off again. Say something harmless, such as “Open Calculator.”

After that, start from Kestrel's **Talk** button or the **Start a Call** shortcut. The button in Control Center can't run this shortcut.

## If it stops halfway

**Check Airplane Mode first.** If the shortcut was stopped before action 5, it is still on: open Control Center and tap the airplane.

| What you see | Try |
| --- | --- |
| Nothing happens | The name has to be exactly **Kestrel Cellular Start**, and the switch in Kestrel has to be on |
| Airplane Mode comes on and Kestrel never connects | Make a call on Wi-Fi once more. If that fails too, look up its [code](Troubleshooting.md) |
| It connects, but the AI can't be reached | Your computer isn't reachable from outside. See [From anywhere](Planner.md#from-anywhere) |
| The Kestrel actions are missing or show an error | Open Kestrel once. After installing Kestrel with another Apple account, delete those actions and add them again |
