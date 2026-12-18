# Pocket Fold for Mac (design, first version)

Status: **designed 2026-12-14; first version built 2026-12-15 in `macos/`** (see its README). It supersedes docs/menu-bar.md, which stays as the
earlier proposal.

## What it is

A Mac app that replaces the terminal for Mac users: it sets up the backend in windows and then
lives in the menu bar, where the server is turned on and off. Underneath it runs the same
`pocketfold`, through the commands in docs/cli-json.md (backend 0.2.0). No Terminal window
opens. herdr and Claude Code still run in the user's own terminal.

The phone's guide (docs/design.md section 17) ends where this app's last window begins: the phone
scans the code this app shows.

Names (0.3.0): the app is "Pocket Fold.app", and Finder, the Dock and the app menu (About, Hide,
Quit Pocket Fold) say "Pocket Fold". In its windows and the menu bar item's menu it says "Pocket"
and "Pocket for Mac", as the short form. Bundle id `io.github.cmdknl.pocketfold.mac`; the server
program is `Contents/MacOS/pocketfold`; the service label, paths and pairing link are the
backend's (docs/cli-json.md, "The rename"). The download is `PocketFold.dmg`, without a version
in the name, because the phone's guide links to the latest release's `PocketFold.dmg`.

## Steps of work

1. **First version, run from Xcode on the developer's Mac** (this document). Not signed for
   others. The backend program is built from `crates/` and placed inside the app.
2. **Later, with the public release:** Developer ID signing and notarization, self-update, a
   download. Not part of the first version.

## Rules

- Same look as the phone in the setup windows: DotGothic16 and JetBrains Mono (bundled), the Grey
  brick dark theme of docs/design.md section 2, double-bordered boxes, short plain sentences. No
  red anywhere: red means "a session needs you" on the phone and nothing in this app is that.
  States that need the user are an inverted badge (`fg` fill, `bg` text).
- The menu is a normal macOS menu. The menu bar icon is a template image (the menu bar's own
  single colour).
- The app talks only to the local `pocketfold` program and to `127.0.0.1`. No analytics, no
  account. It stores nothing of its own beyond "setup is done", the path of the copy that did it,
  whether the server was last turned off with "Turn off", and the window position; the settings
  live in the backend's config file.
- It never installs herdr, Claude Code or Tailscale. It says which is missing and where to get it.
- No Dock icon while only the menu bar item shows (an agent app); the setup window brings one
  while it is open, if that is the simplest way to get a normal window.

## Setup window

One window, about 600 × 720, fixed size. A header line: `POCKET FOR MAC` left, and right the steps
`1 CHECK · 2 WHO · 3 TURN ON · 4 PHONE` with the current one inverted. ◀ (bordered) and the
primary button sit in the bottom row. It opens by itself the first time, and from the menu's
"Settings…" afterwards (then it starts at step 1 with the current values filled in).

**Welcome** (first time only)
- `POCKET` / `ポケット · for Mac`, the sheep to the right.
- "Pocket for Mac keeps a small server running on this Mac, so Pocket on your phone can follow and
  answer your Claude Code sessions."
- Box WHAT IT DOES: "· Runs the server while you are logged in, and starts it again if it stops."
  "· Sits in the menu bar, where you turn it on and off." "· Shows the code your phone scans to
  connect."
- Muted: "It listens only on your own Tailscale network. There is no account, and nothing goes
  through anyone else's server." and "About five minutes."
- Primary: "SET UP THIS MAC ▶"

**MOVE POCKET FIRST** (instead of everything else, menu bar item included)
- For a copy that runs from a place that goes away, since the service runs the program inside the
  app:
  - the temporary path macOS gives a downloaded app until it is moved (`AppTranslocation`);
  - anything under `/Volumes`: the disk image, or a disk that may not be there at login;
  - Downloads and Desktop in the home folder: downloads land there, and get cleaned up.
- Every other place is fine. It never shows for a copy that setup was done with at that same path,
  and never in a Debug build.
- The sheep to the right. "Move Pocket to your Applications folder, then open it again. Pocket's
  server runs from where the app is."
- Primary: "QUIT". It only quits, and so does closing the window: a server that another copy of
  Pocket runs goes on. Pocket doesn't move itself.

**1 CHECK: WHAT THIS MAC NEEDS** (from `check --json`)
- Muted: "Pocket looked for these. Everything stays on this Mac."
- A box with one row per item: a mark (`✓`, `!`, `·`), the name, and the state at the right. A
  row that needs the user opens with the backend's sentence and one button.
  - Claude Code: `found` / badge `NOT FOUND`, "Install Claude Code and start it once." link
    `claude.com/claude-code`
  - herdr: `running` / badge `NOT RUNNING`, "Start herdr in a terminal." / badge `NOT FOUND`, link
    `github.com/herdrdev/herdr`. Neither blocks CONTINUE (setup allows it too), but the
    server doesn't answer until herdr runs, so both rows say "You can go on. The server starts
    answering once herdr runs."
  - Tailscale: `connected as <login>` / badge `NOT INSTALLED`, link `tailscale.com/download` /
    badge `NOT SIGNED IN`, "Open Tailscale and sign in. Use the same account as on your phone."
    button "OPEN TAILSCALE" / badge `NOT CONNECTED`, "Tailscale is off. Open Tailscale and
    switch it on." (also when the Tailscale app is quit: its tool then answers the same as when it's
    switched off; when the tool says it isn't running: "Open Tailscale."; while it is connecting: the backend's sentence) with
    the same button / badge `NEEDS APPROVAL`, the backend's sentence. Which one follows from the
    `problems` codes of `check`; for a code the app doesn't know, badge `NEEDS YOU` and the
    backend's sentence.
  - Secure connection (HTTPS certificates): `on` / badge `OFF`, the backend's sentence, button
    "OPEN THE ADMIN CONSOLE ↗" / `checked after Tailscale` while Tailscale isn't ready.
  - A tagged computer: the backend's sentence, and CONTINUE stays off.
- Buttons: "CHECK AGAIN" (also runs by itself every few seconds while the window is in front),
  "CONTINUE ▶" (off until Claude Code, Tailscale and the secure connection are ok).
- An older terminal install (the service runs another program than the app's): a muted line under
  the box, "This Mac already runs Pocket's server from an earlier install. Pocket for Mac takes it
  over in step 3; your settings stay."

**2 WHO: WHO MAY USE IT** (prefilled from `check`, written with `configure --json`)
- Label PHONES SIGNED IN TO TAILSCALE AS; a box with the login (mono) and "this Mac's account",
  and "+ Add another account" (a text field; the backend checks it).
- Label THIS MAC'S NAME IN THE APP; a field, prefilled with the config's name or the suggested one.
- Label START NEW SESSIONS FROM THE PHONE (OPTIONAL); muted: "Pocket shows every Claude Code
  session on this Mac either way. Tick the folders where your phone may also start new ones."
  A box with tick rows from `folders` (the path in mono, `2h ago` muted), the ten most recent, and
  "+ Choose a folder…" (the macOS folder picker). The rows scroll inside the box, with "▼ scroll
  for more" while there are more below.
- ◀ and "CONTINUE ▶". Errors from `configure` show under the field they belong to, in the
  backend's words.

**3 TURN ON: TURN IT ON**
- Muted: "Pocket does these three things, then the server runs."
- A box with three rows, done in order, each `✓ done`, `… working`, or a badge:
  1. "Settings saved" (`configure`)
  2. "Share with your own devices" (`serve --json`). On `needs_approval`: badge `WAITING FOR YOU`,
     "Tailscale asks for your OK the first time. Approve it in the browser, and Pocket goes on by
     itself.", button "APPROVE IN BROWSER ↗"; the app then polls until it is allowed and goes on.
     On `taken`: badge `IN USE`, the backend's sentence, buttons "USE IT FOR POCKET" (`--replace`)
     and "LEAVE IT".
  3. "Start the server" (`service install --json`, then `status --json` until it runs). On
     `port_busy` or another problem: the backend's sentence and "TRY AGAIN". While
     herdr isn't running this row waits for it, and goes on by itself once it runs.
- A tick box: "Start when I log in" (on by default), and under it, muted: "The menu bar icon and
  the server. When this is off, the server runs only while Pocket is open." One switch for both
  halves: the app as a login item, and `service install --at-login on|off` (backend 0.2.5). Changed
  after the install, it does the same as the menu's (below). When setup is done again it shows
  what this Mac has.
- Muted: "Only devices on your own Tailscale network can reach it. Pocket never puts it on the
  public internet."
- ◀ and "CONTINUE ▶" (off until the server runs).

**4 PHONE: ADD THIS MAC IN POCKET** (`pair --json`)
- The pairing code, large, drawn by macOS from the link; beside it "On your phone:" "1. Open
  Pocket." "2. Tap SCAN QR CODE." "3. Point it at this code."
- A box: "✓ The server is running" and the host in mono. Any `warnings` from `pair` show here
  instead, in the backend's words.
- Muted: "No Pocket on your phone yet? Get it from the App Store, then come back to this code."
  and "You can close this window. The code is always under “Pairing code…” in the menu bar."
- ◀ and "DONE" (closes the window).

## Menu bar

The icon is the sheep from the phone app (`Sheep` in `ios/PocketFold/Theme/Pixel.swift`), about
16 pt high, in three states read from `status --json` every few seconds:

| State | Icon | First line | Second line (muted) |
|---|---|---|---|
| ok | sheep, awake | Pocket is on | `<name> · 3 Claude Code sessions` |
| stopped | sheep, asleep with a small z | Pocket is off | Your phone can't reach this Mac until you turn it on. |
| stopped, while it starts | sheep, asleep with a small z | Pocket is starting | Your phone can connect in a moment. |
| needs_you | sheep with a `!` | by `problem`, e.g. "herdr isn't running" | "Start herdr and Pocket picks it up by itself." or the backend's message |

Menu items under those two lines:

- "Turn off" when on, "Turn on" when off (`stop` / `start --json`); with a problem, "Try again"
  (`restart`) and "Turn off".
- "Pairing code…": a small window with the code and the host, as step 4 without the steps.
- "Start when I log in" with a tick: step 3's tick box. A click sets the service
  (`service at-login on|off`) and then the login item. It never starts or stops the server. See
  below for when the two differ.
- "Settings…": the setup window.
- "Open log": the file `status`/`check` names.
- "Quit Pocket": stops the server and removes the icon. "Turn off" stops it and keeps the icon.
  ⌘Q and the Dock's Quit do the same; logging out, restarting or shutting down doesn't stop it.

Opening Pocket brings the server back: when setup is done and the server is stopped, it does what
"Turn on" does, once. Not when the user last turned it off with "Turn off": then it stays off,
also after Quit and opening again, until "Turn on", "Try again" or step 3 of setup. A start that
fails shows the same as a failed "Turn on": the menu's lines say what is in the way, or an alert
"Pocket didn't turn on" with the backend's sentence when the server is just still stopped. It isn't
tried again by itself. With "Start when I log in" on, the service starts at every login, also after
"Turn off".

"Start when I log in" shows what this Mac has, looked up with every `status`: macOS's login item, and
`starts_at_login`.

| Login item | `starts_at_login` | The switch | A click |
|---|---|---|---|
| on | true | ✓ | turns both off |
| off | false | no tick | turns both on |
| on | false | ✓, since Pocket opens and starts the server | turns the login item off |
| off | true | a dash, "Start when I log in (server only)" | turns the login item on |
| on or off | null: no service | follows the login item | sets the login item only |

- It's greyed out until the first answer, and while the server is being turned on or off.
- Setup done again with the dash showing leaves both halves as they are, unless the box is clicked.
- The service's half fails: an alert "“Start when I log in” didn't change" with the backend's
  sentence, and the login item stays as it was.
- The login item's half fails: an alert "“Start when I log in” didn't change completely", what is
  true now, and macOS's reason. The service's half isn't put back: the switch shows the table's row
  for it, and the same click tries again. When Pocket is switched off in System Settings, only the
  user can switch it on there, and the alert says where.
- A backend before 0.2.5 doesn't say `starts_at_login`. An installed service counts as true then,
  which it is. Switching off gives "Pocket's server is too old for this app." and changes nothing.

Before setup is done the menu has only "Set up this Mac…" and "Quit Pocket".

An older backend inside or beside the app (the commands answer with a usage error) is a bug in the
build, not a user state: say "Pocket's server is too old for this app." and nothing else.

## Not in the first version

Signing, notarization, self-update, a download page, an uninstall command in the menu, Linux.
