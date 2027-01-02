# Privacy

Kestrel for iPhone has no server of its own, no analytics and no accounts. What you share goes to the AI you choose.

## During a call

| What | Where it goes |
| --- | --- |
| Your voice | Turned into text on the iPhone. The sound isn't sent. |
| Your words, as text | The AI you chose |
| Pictures of the whole screen, including notifications | The AI you chose |
| Your local time and time zone, with each request | The AI you chose |
| On Mac and Windows, text you have selected (up to 4,000 characters, never from a password field) and the names of open apps and displays, with each request | The AI you chose |
| The labels and positions of the controls in that picture | The AI you chose |
| What was done so far in the request | The AI you chose |

If you set a backup, it gets the same when it takes over. With **Your computer**, everything goes sealed to your own Mac or PC first, then to the service that Claude Code, Codex or Antigravity uses. Each service has its own rules on keeping and training on data.

The code also contains two older ways to run a call, Skydive and an OpenRouter mix. They are hidden in the app. With those, your voice leaves the iPhone too, to OpenAI or ElevenLabs.

## On the iPhone and iPad

- The pairing, keys and sign-ins are in the Keychain.
- Workflow memory holds app names, UI labels, action types and checks from completed requests. Kestrel keeps it on the device, or between your iPhone and iPad with [Shared memory](#shared-memory) on, and uses it as context for the chosen AI when a matching request needs planning. It omits screenshots, coordinates, typed text, URLs and final replies.
- Kestrel looks up its [guides](Docs/Planner.md#what-it-goes-by) on the device. It counts there which of them worked, by name and system version, and sends the count nowhere. The PC does the same.
- With **Use names from Contacts** on, which it isn't at first, Kestrel reads the names in Contacts to write them right when you say them. It keeps no copy and sends the list nowhere. A name you say is part of your words.
- Reports you copy from **Details** hold fixed words and numbers, not names, screen contents or what you typed.

## Other connections

- **Anthropic, OpenAI or Google** serve their own program to your Mac or PC if you choose **Sign in** and it isn't there, and run the sign-in in your browser. Kestrel never sees your password. The sign-in stays on the computer, in Kestrel's folder or, on a Mac, the Keychain.
- **Apple** gets device details if its control files have to be approved for your iPhone. The files come from a community mirror on GitHub, or jsDelivr if GitHub is blocked.
- **GitHub** is asked a few times a day whether there is a new version, and serves it. It sees your internet address, and Kestrel sends nothing about you. On a Mac or PC you can turn that off under **Settings → Updates**.
- **Hugging Face** serves the voice for spoken replies, once, and on a PC the speech files.
- **Tailscale** carries sealed traffic if you turn on [access from anywhere](Docs/Planner.md#from-anywhere). The address appears in public certificate logs.
- **Your VPN app**, with a free Apple account. The supplied profile sends name lookups to Cloudflare or Google while it is connected.

## On the Mac

The Mac app keeps learned workflows in `~/Library/Application Support/Kestrel/routes.json`. Each device indexes routes by a fingerprint of your normalized request. It saves the same workflow details as the iPhone and iPad and supplies them to the chosen AI when needed. Mac workflows stay on the Mac. iPhone and iPad share theirs only while Shared memory is on.

To find the right command, Kestrel reads the names of the settings on your Mac and the menus of the app in front. That happens on the Mac. Menus that list your own things, such as History, Bookmarks and recent files, are left out. Up to three names that fit your request go to the AI with it.

The bridge keeps its key, and one key for each paired device with its name, in `~/Library/Application Support/Mobile Dive`. On a PC that is `%LOCALAPPDATA%\Kestrel\Phone`. The iPhone gets the names, email addresses and plans of your signed-in accounts so you can pick one. It never gets their tokens.

### Shared memory

[Shared memory](Docs/Planner.md#shared-memory) is off by default. When it is on, facts you tell Kestrel are kept in `memory.json` in that same folder on the computer, readable by your user there, with a copy on each paired iPhone and iPad. They travel over the sealed pairing connection. **The AI you chose gets the saved facts with your requests**, so it can use them, and it decides what is worth saving. It is told never to save passwords, card numbers or codes. No pictures or sound are saved.

The same file holds workflows learned on your iPhone and iPad, in the form described above, so that one can use what the other learned.

Every device paired to that computer can read, add and remove facts. Remove one under **Settings → Shared memory** on an iPhone or iPad, or tell Kestrel to forget it. “Forget everything about me” clears the facts.

To remove everything, see [Remove](Docs/Setup.md#remove).
