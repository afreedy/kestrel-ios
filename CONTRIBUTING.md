# Contributing to Kestrel

Start with [Development](Docs/Development.md) to set up your build environment.
All contributions are subject to our [Code of Conduct](CODE_OF_CONDUCT.md) and licensed under [Apache License 2.0](LICENSE).

## Workflow

`main` is protected. Direct pushes and force pushes are blocked. Every change lands through a pull request reviewed and merged by the repository maintainer (`@afreedy`).

1. Fork `afreedy/kestrel-ios` and create a feature branch off `main`.
2. Keep each branch focused on one problem. Rebase into small, landable commits and keep unrelated work out of the diff.
3. Run the offline checks for every area you touch.
4. Open a pull request against `main` using the pull request template.

## Where code lives

- `iOS/` holds the iPhone and iPad app, local route, voice package, and vendored Rust crates.
- `Mac/` holds the macOS app. Files in `Mac/Sources/KestrelMac/Shared/` are symlinks to `iOS/App/`, so edits there affect both apps.
- `Windows/` holds the native Windows 11 app (`App`), cross-platform logic (`Core`), and tests (`Tests`).
- `Bridge/` holds the Node.js bridge for Claude Code, Codex, and Antigravity.
- `Away/` holds the Go Tailscale Funnel helper (`kestrel-away`).
- `Tests/` holds iOS host, route, UI, and live test suites.
- `Docs/` holds user and developer guides.

## Checks to run locally

Run the checks that match your changes before opening a pull request.

```sh
python3 Tools/hygiene-check.py
node --test Bridge/*.test.mjs
dotnet test Windows/Tests/Kestrel.Tests.csproj
dotnet build Windows/App/Kestrel.csproj -c Release
(cd Away && go vet ./... && go build -o /dev/null .)
```

On macOS, also run the Apple platform suites when you touch `iOS/`, `Mac/`, `Bridge/`, or `Tests/`:

```sh
make test
(cd Mac && swift test)
```

For iOS interface changes, run `make ui` (GitHub only compiles these tests) and attach simulator screenshots made with synthetic data. After `Tools/prepare.sh`, run `make extended` if you touch native Rust code or assets.

GitHub Actions runs all of these on every pull request, except that changes to only documentation, design or `Windows/` files skip the Mac jobs. It also builds the iPhone app with both extensions, `Kestrel.ipa`, the Mac app and `Kestrel-Windows.zip`, and compiles the UI tests. **All checks** has to pass before a merge, on a branch that is up to date with `main`. If this is your first contribution, the checks start once the maintainer approves the run. GitHub has few Macs with Xcode 27, so those jobs can wait a while. If none turns up in 15 minutes, `Retry Macs` asks again by itself.

Hosted checks can't run the UI tests or use a real iPhone, so say in the pull request what you tried yourself.

## Writing a pull request

Make the pull request easy to review in under a minute.

- Use the title format `type(scope): subject`, naming a real symbol when one carries the change (for example, `fix(planner): guard empty choices in Provider.select`).
- Keep the pull request body under 40 lines with these `##` headings in order, dropping empty ones: `## Why`, `## What changed`, `## Scope`, `## Tradeoffs` (only rejected alternatives a reviewer would otherwise ask about), `## Blast Radius`, and `## Verification`.
- Open `## Why` with the user goal or bug.
- Separate offline checks from physical device checks under `## Verification`, and state what you did not test.
- Include a small reproducible test for bug fixes and note which iOS, macOS, Windows, or connection states changed.

## Privacy, safety, and dependencies

- Use synthetic data only. Never commit or post credentials, API keys, pairing records, bridge links, device identifiers, `--log` files, personal captures, or developer support payloads.
- Preserve owner consent, foreground checks, local tunnel boundaries, and password-field protections.
- Keep native or third-party dependency changes in their own pull request, and update `NOTICE`, license files, checksums, and lockfiles together.
- When you add a failure code in `iOS/App/FlightFault.swift`, add the matching section to `Docs/Troubleshooting.md`.
- Report security issues privately as described in [Security](SECURITY.md) instead of opening a public issue or pull request.
