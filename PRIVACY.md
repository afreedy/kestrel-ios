# Privacy

Kestrel for iPhone has no server of its own, no analytics and no accounts. What you share goes to the AI you choose.

## During a call

| What | Where it goes |
| --- | --- |
| Your voice | Turned into text on the iPhone. The sound isn't sent. |
| Your words, as text | The AI you chose |
| Pictures of the whole screen, including notifications | The AI you chose |
| What was done so far in the request | The AI you chose |

The microphone is on only while you share it for a call. On iPads and older iPhones Kestrel then opens it itself, so that music and videos don't drown you out. That sound is treated the same and closes with the call.

If you set a backup, it gets the same when it takes over. With **Your Mac**, everything goes sealed to your own Mac first, then to the service that Claude Code, Codex or Antigravity uses. Each service has its own rules on keeping and training on data.

The code also contains two older ways to run a call, Skydive and an OpenRouter mix. They are hidden in the app. With those, your voice leaves the iPhone too, to OpenAI or ElevenLabs.

## On the iPhone

- The pairing, keys and sign-ins are in the Keychain.
- Remembered routes hold the steps of tasks that worked. Text you had it type is never remembered.
- Reports you copy from **Details** hold fixed words and numbers, not names, screen contents or what you typed.

## Other connections

- **Apple** gets device details if its control files have to be approved for your iPhone. The files come from a community mirror on GitHub, or jsDelivr if GitHub is blocked.
- **Hugging Face** serves the voice for spoken replies, once.
- **Tailscale** carries sealed traffic if you turn on [access from anywhere](Docs/Planner.md#from-anywhere). The address appears in public certificate logs.
- **Your VPN app**, with a free Apple account. The supplied profile sends name lookups to Cloudflare or Google while it is connected.

## On the Mac

The Mac app keeps learned Settings routes in `~/Library/Application Support/Kestrel/routes.json`. Each device indexes routes by a fingerprint of your normalized request. The steps can include Settings labels and switch states. Routes stay on that device.

The bridge keeps its key in `~/Library/Application Support/Mobile Dive`. The iPhone gets the names, email addresses and plans of your signed-in accounts so you can pick one. It never gets their tokens.

To remove everything, see [Remove](Docs/Setup.md#remove).
