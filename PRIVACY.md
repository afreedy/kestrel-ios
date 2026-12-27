# Privacy

Kestrel for iPhone has no server of its own, no analytics and no accounts. What you share goes to the AI you choose.

## During a call

| What | Where it goes |
| --- | --- |
| Your voice | Turned into text on the iPhone. The sound isn't sent. |
| Your words, as text | The AI you chose |
| Pictures of the whole screen, including notifications | The AI you chose |
| What was done so far in the request | The AI you chose |

If you set a backup, it gets the same when it takes over. With **Your Mac**, everything goes sealed to your own Mac first, then to the service that Claude Code, Codex or Antigravity uses. Each service has its own rules on keeping and training on data.

The code also contains two older ways to run a call, Skydive and an OpenRouter mix. They are hidden in the app. With those, your voice leaves the iPhone too, to OpenAI or ElevenLabs.

## On the iPhone and iPad

- The pairing, keys and sign-ins are in the Keychain.
- Workflow memory holds app names, UI labels, action types and checks from completed requests. Kestrel keeps it on the device and uses it as context for the chosen AI when a matching request needs planning. It omits screenshots, coordinates, typed text, URLs and final replies.
- Reports you copy from **Details** hold fixed words and numbers, not names, screen contents or what you typed.

## Other connections

- **Apple** gets device details if its control files have to be approved for your iPhone. The files come from a community mirror on GitHub, or jsDelivr if GitHub is blocked.
- **Hugging Face** serves the voice for spoken replies, once.
- **Tailscale** carries sealed traffic if you turn on [access from anywhere](Docs/Planner.md#from-anywhere). The address appears in public certificate logs.
- **Your VPN app**, with a free Apple account. The supplied profile sends name lookups to Cloudflare or Google while it is connected.

## On the Mac

The Mac app keeps learned workflows in `~/Library/Application Support/Kestrel/routes.json`. Each device indexes routes by a fingerprint of your normalized request. It saves the same workflow details as the iPhone and iPad and supplies them to the chosen AI when needed. There is no sync between devices.

The bridge keeps its key in `~/Library/Application Support/Mobile Dive`. The iPhone gets the names, email addresses and plans of your signed-in accounts so you can pick one. It never gets their tokens.

### Shared memory

[Shared memory](Docs/Planner.md#shared-memory) is off by default. When you enable it, the Mac bridge stores the facts and dated activities you tell Kestrel to remember in `~/Library/Application Support/Mobile Dive/memory.sqlite`. The database is readable by your Mac user. The bridge sends memory requests and replies over the sealed pairing connection. It does not send them to an AI or save screen pictures or audio with them.

All devices paired to that bridge have access to the same memory. On Windows, Kestrel protects the pairing link with Windows Data Protection for your user account. Disconnect a PC in **Settings → Shared memory**. To remove saved facts on the Mac, say “Forget all my shared memories” to a paired device while memory is enabled.

To remove everything, see [Remove](Docs/Setup.md#remove).
