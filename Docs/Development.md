# Development

To install the app on your iPhone, follow [Setup](Setup.md). This page is for changing the code. Internal names such as `MobileDive` and `Flight` stay because the pairing, saved settings and build depend on them.

Use Xcode 27.3 with its iOS SDK, XcodeGen, Rust 1.95.0, Python 3 and a signing team supporting Network Extensions for the app and the route. For a first build on macOS from the repository root, run

```sh
rustup toolchain install 1.95.0
rustup target add --toolchain 1.95.0 aarch64-apple-ios
FLIGHT_FETCH_LOCKED=1 bash Tools/prepare.sh
open build/TestFlight/src/MobileDive.xcodeproj
```

The script checks the WebRTC 159 binary download against SHA-256, stages the vendored Rust sources with the pinned lockfile and generates a physical iPhone project. Later builds use the local crate cache. Edit iOS sources, then rerun preparation. Generated files are disposable. Internal Flight type names and existing storage keys remain for compatibility.

For your own copy change the three identifiers in iOS/project.yml. For a release also change them in Tests/Flight/archive.py. Use your own signing team. Do not share signing keys, tokens or pairing material.

## Adding a failure

Give it a new code in `FlightFault.swift`, a title of at most 38 characters, one or two sentences and the steps that fix it. Add the same code and title to `Docs/Troubleshooting.md`. Codes are never reused. `Tests/Flight/receipts.sh` checks both.

## Checks

Changes to the planner or the hands also have to fit the [latency budget](LatencyBudget.md).

- `make test` runs isolated input format, session continuity, control response, route and startup tests on macOS in about 20 seconds. Run it before every release.
- `node --test Bridge/*.test.mjs` runs the offline Node.js bridge tests on macOS, Linux, or Windows.
- `dotnet test Windows/Tests/Kestrel.Tests.csproj` and `dotnet build Windows/App/Kestrel.csproj -c Release` test and compile Kestrel for Windows with the .NET 10 SDK.
- `(cd Away && go vet ./... && go build -o /dev/null .)` checks `kestrel-away` (or use `bash Tools/away.sh go vet ./...` on Apple Silicon macOS).
- `python3 Tools/hygiene-check.py` checks tracked files for broken symlinks, personal paths, leaked secrets, shell scripts that don't parse, unpinned actions, and `FlightFault.swift` sync with `Docs/Troubleshooting.md`.
- GitHub Actions runs these on every pull request, except `make ui`, which it only compiles with `bash Tests/Flight/run.sh --build`. It also builds the iPhone app with both extensions and the three downloads the way a release does, with the Mac app signed ad hoc. `main` requires the one check named **All checks**, which fails unless every job passed. List a new job under its `needs` in `.github/workflows/ci.yml`.
- `Tools/needs-mac.py` leaves out the Mac jobs when a pull request changes only documentation, design or Windows files, and on `main` when the pull request already passed with exactly the same files. If an Apple build or test starts reading one of those files, take it off the list there. `Tools/retry-macs.py` reruns jobs that GitHub had no Mac for.
- `bash Tools/mac-check.sh <pull request number>` is for the maintainer. It runs the same Mac jobs on this Mac, on the merged result in a clean checkout, and prints the merge command if they and GitHub's other jobs passed. It refuses pull requests from forks.
- The macOS jobs use GitHub's `xcode-27` runner. GitHub has few of them and cancels a job that waits 15 minutes for one, so there are only two, one for the iPhone and one for the Mac. Rerun a job that never started instead of merging without it.
- `make ui` creates a disposable iOS 27 simulator and exports screenshots under build/TestFlight. It uses local service doubles and never signs in.
- `cd Mac && swift test` runs the Mac app's tests. See [Kestrel on a Mac](Mac.md).
- `make extended` after preparation runs the remaining asset, application name, native preparation and native connection checks. Offline host tests require a populated Cargo cache.
- `bash Tests/Flight/run.sh --preview fault-31 fault-42` captures any failure screen by its code.
- Debug builds can check a paired iPhone or iPad from the command line. With the planner selected and Instant commands enabled, `-selfcheck commands` opens Settings, scrolls, checks the General, Battery and Siri pages and opens Calculator. It starts with empty temporary action memory and disables planner fallback. Check every command and the planner turn count in `Documents/selfcheck.json`. `-selfcheck link` measures the port lookup, a silent port, a replaced connection and the full port search. `-selfcheck check` runs Check connection. `-selfcheck tap` runs the one-tap test. `-selfcheck speed` times taps, scrolls, typing, lookups on a heavy web page, and one trip to the Home Screen and back. Results are numbers in `Documents/selfcheck.json`. Release builds don’t contain this code. `-selfcheck pages` times the button list and opens every Settings page Kestrel knows by address. iOS gives it about 30 seconds, so a number at the end picks the page to start from.

  ```sh
  xcrun devicectl device process launch --terminate-existing --device <device> <bundle id> -- -selfcheck link
  ```

## Release

Increment CURRENT_PROJECT_VERSION in iOS/project.yml, which all three targets share. Keep MARKETING_VERSION at 1.0 for this beta. Archive the MobileDive scheme with Release and a generic iOS destination. Run `python3 Tests/Flight/archive.py path/to/MobileDive.xcarchive`, export using App Store Connect signing with automatic build renumbering off, and verify the signatures of the app and both extensions. Preserve the camera purpose string for the linked WebRTC SDK even though the app does not request camera access.

Upload only with authorization. Check processing and the account holder’s export declaration before requesting external review. Describe the independent login, device control, local tunnel and developer support flow accurately. An accepted upload does not establish on-device behavior.

### Downloads on GitHub

```sh
bash Mac/Tools/dmg.sh        # build/Kestrel-Mac.dmg
bash Windows/build.sh        # build/Kestrel-Windows.zip, needs the .NET 10 SDK
IPA=1 bash Tools/personal.sh # build/Kestrel.ipa
bash Tools/release.sh v1.0-alpha.6 # SHA256SUMS.txt and update.json, from the three above
```

The version comes from `VERSION`. Node.js is pinned in `Tools/node.sh` with its hash and travels with the Mac and Windows apps. `Tools/away.sh` builds `Away`, which gives a computer its internet address, with a Go pinned the same way. The Mac and Windows scripts stop if the result contains your home folder. Attach all five files to one release, as a draft first, and publish only with authorization. Not as a pre-release: the apps ask for the latest release.

`update.json` tells the apps about the new version. They only take one that is signed with `update-key.pem` in `~/Library/Application Support/Kestrel Release` and has a higher build number, so raise `CURRENT_PROJECT_VERSION` every time. **Keep a backup of that folder.** Without the key, no installed copy can update itself again. To try an update before it is out, sign one with `RELEASE_URL=http://127.0.0.1:8000`, serve `build` there and start Kestrel with `KESTREL_UPDATES` set to the address of `update.json`. On a Mac, use `file://` addresses.

## Free Apple account

`TEAM=<team id> DEVICE=<udid> bash Tools/personal.sh` signs and installs a build without the VPN extension, which free accounts can't sign. `CONFIG=Debug` builds faster. The app stops opening after seven days. Run the command again then.

The build borrows any VPN that returns `10.7.0.1` to the phone. Clash Mi can, with [loopback.yaml](loopback.yaml): import it, choose **Built-in - no Overwrite**, and connect. That profile routes one address. Name lookups also go through it, to Cloudflare or Google, while it is connected.
