# Pocket Fold for Mac

A menu bar app, "Pocket Fold.app", that sets up `pocketfold` in windows and turns it on and off.
Design: [`../docs/mac-app.md`](../docs/mac-app.md). The commands it drives:
[`../docs/cli-json.md`](../docs/cli-json.md).

First version. A build from Xcode is signed to run on the Mac that made it; `scripts/release.sh`
makes the download for other Macs. No self-update. macOS 15 or later, Apple silicon.

## Build and run

Needs Xcode and cargo. Open `PocketFold.xcodeproj` and Run, or:

```sh
cd macos
xcodebuild -project PocketFold.xcodeproj -scheme PocketFold -derivedDataPath build build
open build/Build/Products/Debug/Pocket\ Fold.app
```

The build phase "Build pocketfold" (`scripts/build-backend.sh`) runs `cargo build --release`
on `../crates` and puts the program at `Pocket Fold.app/Contents/MacOS/pocketfold`, signed like the
app. Cargo's build folder is inside Xcode's, not the repository's `target/`.

**Before turning it on for real (step 3), move the app out of the build folder.** The service
runs the program at the path the app is at, so a service started from a build folder breaks when
that folder is cleaned:

```sh
ditto build/Build/Products/Debug/Pocket\ Fold.app /Applications/Pocket\ Fold.app
open /Applications/Pocket\ Fold.app
```

A build opened without the arguments below acts for real: where setup is done and the server is
stopped, opening it starts the server, like the installed app.

## Looking without changing anything (Debug)

Launch arguments, in the scheme or on the command line
(`"build/Build/Products/Debug/Pocket Fold.app/Contents/MacOS/Pocket Fold" -demoStep check`):

- `-demoStep <step>`: a setup step with canned data; no program runs. With `-demoCase <case>`:

  | Step | Cases |
  |---|---|
  | `welcome`, `move` (instead of setup, for a copy that must be moved first) | |
  | `check` | `notSignedIn`, `notConnected`, `notRunning`, `starting`, `needsApproval`, `unknown`, `nothing`, `herdrOff`, `httpsOff`, `tagged`, `earlier`, `tooOld` |
  | `who` | `badName`, `full` (two accounts, ten folders, an error) |
  | `turnOn` | `working`, `approval`, `taken`, `portBusy`, `herdrOff`, `serverOnly` (the login switch half on) |
  | `phone`, `pairing` (the small window) | `warning`, `notReady` |

- `-demoMenu ok|stopped|starting|serverOnly|needsYou|tooOld|setUp`: the menu bar item in that state; add
  `-demoOpenMenu YES` to open the menu.
- `-readOnly YES`: the real program, but only `check`, `status` and `pair`. Everything that
  changes this Mac is refused, and nothing is remembered. Setup can be clicked through to the end:
  its steps go on as if `configure`, `serve` and `service install` had worked, and a line at the
  bottom of the window says it's a read-only run. Since nothing is written, step 2 accepts any
  entry, and step 4 shows the pairing code for the settings this Mac has now. With `-openStep <step>` it opens on
  that step; with `-setupDone YES -demoOpenMenu YES` it opens the menu.

## Tests

```sh
xcodebuild -project PocketFold.xcodeproj -scheme PocketFold -derivedDataPath build test
```

They use `StandIn` (canned JSON) or a shell script in the program's place. The app the tests run
in does nothing itself.

Trying `configure` by hand with a scratch `--config` is safe on a Mac that runs the service: since
0.2.1 it restarts the service only when it wrote the config the service reads.

## Release

```sh
scripts/release.sh pocket-notary
```

It makes a clean Release build of what is committed and ends with a signed, notarized and stapled
`build/release/PocketFold.dmg` and macOS's verdict on it. The file name has no version, because
the phone's guide links to `releases/latest/download/PocketFold.dmg`; the version is in the
volume's name ("Pocket Fold 0.3.0"), the dSYM's name and the run's last lines, with the commit.
Apple usually answers in minutes; the very first time took longer. If a run stops while it waits,
`xcrun notarytool history --keychain-profile pocket-notary` shows what became of it.

The app and the backend move together, so a release carries one number: `MARKETING_VERSION` in
the project is the `version` in `crates/server/Cargo.toml`. Change both in the same commit; the
script stops when the app's version isn't what its `pocketfold version` says.

The download carries no build paths (they hold the home folder and user name): the script strips
the app's debug map before signing and stops if any file in the app still contains one. The
function names stay, so a crash log is readable as is. For file and line, the dSYM of each run is
kept in `build/dsyms/PocketFold-<version>-<commit>.dSYM.zip`, which the next run doesn't clear. It
holds the paths too, so keep it out of the release. Symbolicate with
`atos -o "Pocket Fold.app.dSYM" -arch arm64 -l <load address> <address>`. On a Mac that has the dSYM, the
Console finds it by UUID.

It needs, once per Mac:

- a "Developer ID Application" certificate with its private key, in the login keychain. The script
  signs as that certificate's team, so the team id isn't in the repo. With certificates of more
  than one team in the keychain, it stops and asks which one:
  `POCKET_TEAM_ID=<TEAM ID> scripts/release.sh pocket-notary`;
- a notarytool profile, whose name is the script's argument. This asks for an app-specific password
  (account.apple.com):
  `xcrun notarytool store-credentials pocket-notary --team-id <TEAM ID> --apple-id <Apple ID>`.
  The team id is the ten characters in brackets after the certificate's name in
  `security find-identity -v -p codesigning`.

If macOS asks whether codesign may use the key, choose Always Allow. When signing fails with
`errSecInternalComponent`, that question wasn't answered.

Why a DMG: the notarization ticket can be attached to it, which a zip can't, and it shows the app
next to Applications, where it has to go before step 3.

### Later: on GitHub

Not built yet. What a job in `.github/workflows/release.yml` will need:

- **Runner:** an Apple silicon one with Rust. The project's format needs Xcode 16 or later, but it has
  only been built with 27.2, so take the newest `macos-*` image and try a build first. macOS minutes
  count 10x on a private repository.
- **Secrets**, in an environment that only `v*` tags may use, so a pull request never sees them:

  | Secret | What |
  |---|---|
  | `MACOS_CERTIFICATE_P12` | the Developer ID Application certificate with its key, exported from Keychain Access as .p12, in base64 |
  | `MACOS_CERTIFICATE_PASSWORD` | the password chosen at that export |
  | `NOTARY_KEY_P8`, `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID` | an App Store Connect API key for notarytool. Better there than the Apple ID with an app-specific password: it can be revoked by itself |

- **Steps:** make a temporary keychain with a random password, make it the default, unlock it and
  import the .p12 into it; `security set-key-partition-list -S apple-tool:,apple: -s -k <password>`
  on it, or codesign waits for a dialog nobody sees; `notarytool store-credentials` with the API key
  under a profile name; `scripts/release.sh <profile>`; upload the DMG as an artifact, and the dSYM
  zip as a short-lived one (not to the release); delete the keychain, also when a step failed.
- **The release job:** `needs` this one too, and its `SHA256SUMS` must include `*.dmg`, not only
  `*.tar.gz`.
- **Time:** notarization runs twice and can take long. Set `timeout-minutes` with room for that.

## Layout

- `App/`: the menu bar item, windows, login item
- `Backend/`: `ProgramRunner`, the only way the app starts a program, and the answers' shapes
- `State/`: what the steps and the menu show and allow, without any UI
- `Theme/`: the phone app's palette, fonts and components, copied from `ios/`
- `Views/`: the windows
- `Debug/`: the stand-in and the demo screens, left out of Release builds
