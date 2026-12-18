# A menu bar item on macOS (proposal)

Status: **parked**, 2026-12-08. The maintainer's decision: only for a full public release, and then as a
"Pocket for Mac" app the way Rex does it (a Swift app, Developer ID signed and notarized, the server
bundled in `Contents/Helpers`, Sparkle for updates), looked into separately. Until then,
`pocketfold status`, `start`, `stop` and `restart` (0.1.6) cover seeing and controlling the
backend from the terminal.

## Why

After setup the backend is invisible: a launchd agent with a log file. On Linux the maintainer has a
keybind; someone new to all this has no way to see whether it runs, and `launchctl` and `curl` are
not things they should need. Tailscale's own menu bar icon is the model: always visible, one click
for the state and the few actions that matter.

## What it would do

- **An icon** that shows the state: running, not running, or running without a phone ever
  connected. It checks `http://127.0.0.1:8742/healthz` every few seconds, as setup does now.
- **Start / Stop / Restart:** the launchd agent setup installs (`launchctl bootstrap`, `bootout`,
  `kickstart -k`). It doesn't run the backend itself, so the agent stays the one thing that does.
- **Show the pairing code:** a small window with the QR code, drawn by macOS (CoreImage) from the
  same link `pocketfold pair` prints. The backend would get `pocketfold pair --link`, which
  prints only the link, so the link is made in one place.
- **Open the log**, and **Open setup** (a Terminal window running `pocketfold setup`).
- **Starts at login** (macOS's own login items), and can be quit.

Nothing else: no settings of its own, no network access beyond 127.0.0.1.

## How: three options

1. **A small Swift app (recommended).** SwiftUI's `MenuBarExtra`, no Dock icon, about 300–500
   lines. Built on the Mac, like the iOS app, so it fits how we already work.
   - Getting it to people is the real cost. Downloaded with `gh` (as install.md does), it gets no
     quarantine flag and simply runs, like `pocketfold` now. Downloaded with a browser, macOS
     blocks it unless it's signed with a Developer ID and notarized by Apple. The developer account
     used for TestFlight can do that, by hand on the Mac or in GitHub Actions (with the
     certificate and an app password stored as secrets).
   - Estimate: one or two Mac sessions for the app, one more for signing and the release job.
2. **Built into `pocketfold`** (Rust, with the `tray-icon` crate). One file to install, built
   by the release job we already have. But a menu bar app on macOS wants to be an app bundle on the
   main thread; from a command-line binary that means working around the platform, and the QR
   window is more work than in Swift. Cheaper to ship, dearer to get right.
3. **A SwiftBar or xbar plugin**: a shell script of about 30 lines. Quickest, but every user first
   installs SwiftBar, which is one more step for exactly the people this is for.

## Where it lives

In this repo, under `macos/`, owned by the Mac session like `ios/`. It is tied to the backend
(the launchd label, the pairing link, the health check), so it should be released with the same
version, as a `pocketfold-menubar-macos.zip` next to the binaries.

Linux is left out for now: a Waybar module or a keybind does the same there, and the people who
need a visible icon are on Macs.

## Suggested order

After multi-host step 3, so the Mac session isn't doing two things at once. First the app with
`gh`-downloaded installs only (no signing), tried on a second Mac; signing and notarizing once it has
proven useful.
