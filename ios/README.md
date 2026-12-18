# Pocket Fold (iOS)

Pocket Fold is an iPhone and iPad app for following and answering the Claude Code sessions you run in
[herdr](https://github.com/herdrdev/herdr): see what each session is doing, answer its questions
and permission prompts, send it a message or a photo, and start new sessions or quests.

The app is only a remote. It needs **pocketfold**, the backend in this repository, running on
the computer where herdr runs, and reachable from your phone over your own Tailscale network. Set
that up first: [`../docs/install.md`](../docs/install.md). The app talks only to the one host you
enter on its setup screen.

Design: [`../docs/design.md`](../docs/design.md). API contract: [`../docs/api/openapi.json`](../docs/api/openapi.json).

## Build and run on your device

Needs a Mac with Xcode (Swift 6) and an iPhone or iPad on iOS 18 or later. The app isn't on
TestFlight or the App Store yet.

1. Put your Apple team id in `Signing.local.xcconfig` next to `Signing.xcconfig` (git ignores
   it), once:

   ```sh
   echo 'DEVELOPMENT_TEAM = ABCDE12345' > Signing.local.xcconfig
   ```

   The project reads it through `Signing.xcconfig`, so every build after that signs with your
   team. Without the file the app still builds for the simulator. Your team id is under
   Membership details on developer.apple.com. Run the line in `ios/`. Don't pick the Team in
   Xcode's Signing & Capabilities: that writes it into the project file, which is shared.
2. Open `PocketFold.xcodeproj`. For the **PocketFold** target, under Signing & Capabilities,
   change the **Bundle Identifier** to one of your own (for example `com.yourname.pocketfold`).
   Do the same for **PocketFoldTests** if you run the tests on a device.
3. Connect the device, pick it as the run destination and Run. The first time, the device asks
   you to turn on Developer Mode (Settings ▸ Privacy & Security) and to trust your developer
   certificate (Settings ▸ General ▸ VPN & Device Management).
4. The app opens with a short guide (Tailscale, your computer, scan). With Tailscale on,
   enter your computer's tailnet name on its last step, for example `mybox.tail1234.ts.net`. Or
   let it fill itself in: Pocket for Mac's last setup window and its "Pairing code…", and
   `pocketfold setup` and `pocketfold pair` in a terminal, show a QR code
   (`pocketfold://add?host=…`); point the iPhone's Camera at it, or tap **SCAN QR CODE** on the
   guide's last step, and confirm "Add mybox?".

From the command line, the same overrides work without touching the project:

```sh
xcodebuild -project PocketFold.xcodeproj -scheme PocketFold \
  -destination 'generic/platform=iOS' \
  DEVELOPMENT_TEAM=ABCDE12345 PRODUCT_BUNDLE_IDENTIFIER=com.yourname.pocketfold build
```

## Try it with the demo backend

The backend has a demo mode with canned sessions, a permission prompt, a quest and stats. It
needs no herdr, Claude Code or Tailscale, and works with the simulator.

```sh
# repo root
cat > config.local.toml <<'EOF'
listen = "127.0.0.1:8742"
allowed_logins = ["dev"]
EOF
cargo run -p pocket-server -- run --config config.local.toml --demo
```

Run the app on an iPhone or iPad simulator and choose "Use local demo" on the setup screen. That
button exists in Debug builds only; they then send `Tailscale-User-Login: dev`, and only to
`127.0.0.1`.

Debug launch arguments: `-host 127.0.0.1:8742` skips setup, and `-openRoute answer:<id>` or
`-openRoute session:<id>` opens a screen directly. `-pairingLink "pocketfold://add?host=…"` takes the pairing
link without the system's "Open in "Pocket Fold"?" prompt; `xcrun simctl openurl booted "pocketfold://add?host=…"`
goes through that prompt like a real link. Debug builds accept 127.0.0.1 from a link, Release
builds don't. `-openRoute settings` opens Settings, `-openRoute add` the setup screen from
Settings ▸ Computers ▸ + Add computer, and `-openRoute links` the header's list of computers;
`-host 127.0.0.1:8743,127.0.0.1:8746` runs with two computers for one launch (two demo backends
on different ports; give each a `name` in its config); `-pairingDelay 3` holds the pairing link back so it arrives over
an open sheet; `-setupHost <host>` types a host on the guide's step 3 and presses CONNECT.
`-guideStep <screen>` opens a screen of the first-start guide (`welcome`, `firstOnComputer`,
`tailscale`, `computer`, `scan`; the old `install` and `setup` open `computer` on its LINUX tab);
`-guideTab <tab>` picks step 2's tab (`mac`, `linux`), and opens step 2 when `-guideStep` isn't
given; `-guideScrollEnd YES` scrolls the guide's screen to its end, for screenshots of a long
one (the LINUX tab); `-welcomeOpen <row>` opens a POCKET NEEDS row on
Welcome (`claudeCode`, `tailscale`, `program`); `-guideTrouble <case>` shows the guide's "It
doesn't connect" screen without a real error (`notFound`, `noAnswer`, `refused`, `insecure`,
`backendDown`, `forbidden`, `somethingElse`).

## TestFlight

Versions are 1.0 (build 10): the phone app has its own version for the store, apart from the backend and Pocket for Mac (0.3.x); raise `CURRENT_PROJECT_VERSION` for every upload. `Info.plist` sets
`ITSAppUsesNonExemptEncryption = NO` (standard HTTPS only), and `PrivacyInfo.xcprivacy` declares
the one required-reason API, UserDefaults (CA92.1), with no tracking and no collected data. Archive
with Product ▸ Archive (or `xcodebuild archive -configuration Release -destination
'generic/platform=iOS'`) and upload from the Organizer.

## Tests

Unit tests (Swift Testing) cover the pure logic: home grouping, tool-call pairing, quests, the
overview numbers.

```sh
xcodebuild -project PocketFold.xcodeproj -scheme PocketFold \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```

UI tests (`PocketFoldUITests`, scheme `PocketFoldUI`) walk the built-in demo the way App Review
would: Welcome, the demo, answering, sending, a photo, a pairing link, Settings ▸ Computers, END
DEMO and a relaunch. The scheme tests the **Release** build, which is what a reviewer gets; add
`-configuration Debug` for Debug. They need a simulator where the app has no computer added
(`xcrun simctl uninstall <device> io.github.cmdknl.pocketfold` first). Screenshots go to the folder
in `TEST_RUNNER_SHOTS_DIR`:

```sh
TEST_RUNNER_SHOTS_DIR=/tmp/shots xcodebuild -project PocketFold.xcodeproj -scheme PocketFoldUI \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:PocketFoldUITests/DemoUITests/testDemoWalkthrough test
```

The App Store screenshots come from `testAppStoreScreens`, on the iPhone 17 Pro Max simulator
(6.9", 1320 × 2868) and the iPad Pro 13-inch simulator (2064 × 2752), in dark mode
(`xcrun simctl ui <device> appearance dark`) with a clean status bar (`xcrun simctl status_bar
<device> override --time 9:41 --batteryState charged --batteryLevel 100`). Put them in
`AppStoreScreenshots/`, which git ignores.

## Layout

- `API/`: wire types, HTTP client, WebSocket stream
- `State/`: app and screen models, plus pure logic (home grouping, tool-call pairing, quests, stats)
- `Theme/`: colour tokens, bundled fonts (DotGothic16, JetBrains Mono, both OFL), shared components
- `Views/`: screens. One universal target: iPad layouts switch on size class, so a regular width
  gets two columns and the Party overview, and a compact width gets the phone layout.
- `PocketFoldTests/`: unit tests
- `PocketFoldUITests/`: UI tests of the built-in demo

The project uses folder-synced groups: new files in these folders need no project edits.
