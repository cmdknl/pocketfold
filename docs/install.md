# Installing Pocket Fold

Pocket Fold has two halves: a backend, `pocketfold`, that runs on the computer where you run
herdr and Claude Code, and the iPhone/iPad app, **Pocket**. They talk over your own Tailscale
network, so there is no account to make and nothing goes through anyone else's server.

```
phone ──tailnet──▶ tailscale serve (https://<computer>.<tailnet>.ts.net) ──▶ pocketfold on 127.0.0.1:8742
```

## Quickstart

Five steps. Each ends with how you can tell it worked; don't go on until it did.

**1. Install herdr, Claude Code and Tailscale** on the computer (see [What you need](#what-you-need)
for versions), and Tailscale on the phone too, logged in to the same account. In the Tailscale
[admin console](https://login.tailscale.com/admin/dns), turn on **MagicDNS** and **HTTPS
certificates**.

> **It worked when:** `herdr status` says `status: running`, `claude` starts and is logged in, and
> `tailscale status` lists this computer.

**2. Get pocketfold.** Paste this line in a terminal; it downloads the program, checks it, and
puts it in `~/.local/bin` (more under [Getting pocketfold](#getting-pocketfold)):

```sh
curl -fsSL https://raw.githubusercontent.com/cmdknl/pocketfold/main/install.sh | sh
```

On a Mac you can use the Mac app instead, which brings its own copy of the backend:
[PocketFold.dmg](https://github.com/cmdknl/pocketfold/releases/latest/download/PocketFold.dmg)
(see [mac-app.md](mac-app.md)).

> **It worked when:** it ends with **✓ Installed: pocketfold 0.3.1** (or newer), and
> `pocketfold version` in a new terminal says the same.

**3. Run setup.** With herdr running:

```sh
pocketfold setup
```

It asks a few questions; pressing Enter takes the suggested answer. Pocket shows every Claude Code
session in herdr on this computer; the folders setup asks for are only where the phone may also
*start* new sessions, so you can leave that empty. On a new tailnet, Tailscale
prints a link at the `tailscale serve` step: open it in a browser, approve, and setup goes on by
itself. [What setup does](#what-setup-does) explains each question.

> **It worked when:** setup ends with **✓ The backend is running** and a QR code, and
> `pocketfold status` says **✓ Running, starts when you log in**. If setup says the backend
> isn't running, it tells you why and how to start it.

**4. Install Pocket** on the phone from TestFlight. You need an invite; the steps are under
[The app](#the-app).

> **It worked when:** **Pocket** is on the home screen.

**5. Add the computer in Pocket.** With Tailscale on, scan the QR code from step 3 with the
**Camera** app, tap **Open in Pocket**, then **Add**. (No code at hand: `pocketfold pair` shows
it again; or type the host setup printed into Pocket.)

> **It worked when:** your Claude Code sessions show up in Pocket. Only **Claude Code sessions
> running in herdr** appear: a plain terminal or shell in herdr doesn't. An empty list with only
> plain terminals open is normal; start `claude` in a herdr pane and it shows up within a second.

## What you need

| | Known to work | Notes |
|---|---|---|
| A computer that stays on while you're away | Linux (Arch), macOS (Apple silicon) | Builds for Linux x86_64/arm64 and macOS arm64/Intel |
| [herdr](https://github.com/herdrdev/herdr) | 0.9.1 | Running, in its default session (`brew install herdr` on a Mac). Its Claude integration is recommended: `herdr integration install claude` |
| [Claude Code](https://claude.com/claude-code) | 2.1.319 | Installed and logged in, as the same user |
| [Tailscale](https://tailscale.com/download) | 1.104 | On the computer and on the phone, logged in to the same tailnet, with MagicDNS and HTTPS certificates on |
| An iPhone or iPad | iOS 18 or later | Not in the App Store yet: a TestFlight invite from the maintainer, or built from Xcode on a Mac |

Run the backend as the user that runs herdr and Claude Code: it reads herdr's socket and
`~/.claude` and needs no other rights. Nothing is installed as root.

## Getting pocketfold

The releases are public; all you need is `curl`, which macOS and most Linux systems have. Paste
this line in a terminal. It runs `install.sh` from the repository, which picks the file for your
computer (Linux or macOS, Intel or ARM), checks it against the release's checksums, and puts the
program in `~/.local/bin`:

```sh
curl -fsSL https://raw.githubusercontent.com/cmdknl/pocketfold/main/install.sh | sh
```

To see what it would do without changing anything, add `-s -- --dry-run` after `sh`. For a given
release instead of the newest: `-s -- --version v0.1.4`. It tells you if `~/.local/bin` isn't on
your `PATH` yet, and how to add it.

**By hand instead**, if the line above doesn't work for you: these lines do the same, step by
step, in `~/pocket-download`.

```sh
os=$(uname -s | sed 's/Darwin/macos/; s/Linux/linux/'); arch=$(uname -m | sed 's/aarch64/arm64/')
file=pocketfold-$os-$arch.tar.gz; mkdir -p ~/pocket-download && cd ~/pocket-download
url=https://github.com/cmdknl/pocketfold/releases/latest/download
curl -fsSLO "$url/$file" -fsSLO "$url/SHA256SUMS"
if command -v sha256sum >/dev/null; then sum=sha256sum; else sum="shasum -a 256"; fi
grep " $file$" SHA256SUMS > check.txt && $sum -c check.txt && mkdir -p ~/.local/bin && tar -xzf "$file" -C ~/.local/bin
~/.local/bin/pocketfold version
```

The checksum line should print `OK`, and the last line the version.

**Put `~/.local/bin` on your `PATH`** so `pocketfold` works on its own, if it isn't already
(`echo $PATH` shows it). On a Mac (zsh), add it to `~/.zshrc` and open a new terminal:

```sh
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc
```

On Linux with bash, the same into `~/.bashrc`.

Notes:
- The Linux binaries are static and run on any distribution.
- On a Mac, a file downloaded with `curl` (not a browser) gets no quarantine flag, so Gatekeeper
  doesn't stop it. If it ever does: `xattr -d com.apple.quarantine ~/.local/bin/pocketfold`.
- `~/pocket-download` (by hand only) can be deleted afterwards.

**Later: Homebrew or Arch packages.** There's no Homebrew tap or AUR package yet; the maintainer
can make both from a release (see "For the maintainer" below). On Arch, the release's PKGBUILD
from `packaging/render.sh`, in a folder of its own: `makepkg -si`.

## What setup does

It reads, on this computer only (nothing is sent anywhere):

- whether herdr is running, and its socket,
- Claude Code's folder (`~/.claude`, or `$CLAUDE_CONFIG_DIR`),
- your Tailscale account and this computer's tailnet name, from `tailscale status --json`,
- the folders you worked in lately, to offer as folders the phone may start sessions in: where
  Claude Code ran (from its transcripts in `~/.claude/projects`) and the git folders one or two
  levels under your home folder (`~/app`, `~/code/app`).

Then it asks, step by step, and changes nothing you don't confirm:

1. **Who may use it:** the Tailscale account this computer is logged in with (setup names it and
   the tailnet, e.g. `you@example.com, tailnet tail1234`), and any others you type. The phone's
   Tailscale app must be logged in with one of these accounts.
2. **Starting sessions from the phone:** Pocket shows every Claude Code session in herdr on this
   computer, whatever you answer here. These are the folders where the phone may also start new
   sessions, always in manual mode. Setup lists the ten folders you worked in most recently, with
   how long ago (`m` shows the rest): type their numbers (`1 4 7`), or a path. `~` works, and on a Mac you can drag a folder from Finder into the
   terminal window. Press Enter when you're done. Leave it empty and you can only follow and answer
   sessions you started on the computer.
3. **A name** for this computer in the app (it suggests the short host name), to tell your
   computers apart once you have more than one.
4. **The config file:** it shows `~/.config/pocketfold/config.toml` before writing it (mode 600).
   An existing file is only replaced if you say so, and kept as `config.toml.bak`.
5. **`tailscale serve --bg 8742`:** makes `https://<computer>.<tailnet>.ts.net` forward to the
   backend, for devices on your tailnet only. Setup never uses `tailscale funnel`, which would put
   it on the public internet. If that address already forwards somewhere else, it warns you first.
   On a new tailnet Serve isn't turned on yet: Tailscale then prints a link. Open it, approve, and
   setup goes on by itself.
6. **Always on (recommended):** a systemd user service on Linux, a launchd agent on macOS. It
   starts the backend when you log in and restarts it if it stops.

Then it checks that the backend answers and says so: **✓ The backend is running**, or what's wrong
and how to start it. When it runs, setup ends with the QR code and the host.

Run setup again any time: it shows the current config and asks about each part, so you can add a
folder or a login without redoing the rest. If the config changed and the service runs, setup
restarts it so it reads the new config.

If you didn't install the service, start the backend yourself and leave it running (a terminal,
tmux or a herdr pane); setup waits while you do (`pocketfold start` only works with the
service):

```sh
pocketfold run
```

`pocketfold pair` shows the QR code again, and warns if the backend isn't running or
`tailscale serve` doesn't forward to it. `pocketfold pair --link` prints only the link.

For programs (the Mac app): `check`, `configure`, `serve`, `service install|remove|at-login`, and
`--json` on `status`, `start`, `stop`, `restart` and `pair` never ask anything and answer in JSON;
see [cli-json.md](cli-json.md).

### Checking by hand

From the phone, with Tailscale on, open `https://<computer>.<tailnet>.ts.net/v0/agents` in Safari.
You should see a JSON list of your sessions. A `403` means your login isn't allowed (run setup
again).

On the computer itself, the first should print `204`, the second `403` (no Tailscale login, as it
should be):

```sh
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8742/healthz
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8742/v0/agents
```

## Starting and stopping

With the service setup installs:

```sh
pocketfold status    # is it running, and can the phone reach it?
pocketfold stop      # stops it until you start it or log in again
pocketfold start
pocketfold restart   # e.g. after editing the config by hand
```

`status` answers in one line, then the version and whether `https://<computer>.<tailnet>.ts.net`
forwards to it:

| It says | Meaning |
|---|---|
| ✓ Running, starts when you log in. | All well. |
| Stopped. It starts again when you log in … | You stopped it: `pocketfold start`. |
| ! The service runs, but the backend isn't answering … | It keeps failing to start; the log it names says why (often herdr not running). |
| ✓ Running …, started by hand (not as the service). | A `pocketfold run` in some terminal. Stop it there with Ctrl-C. |
| Stopped, and there's no service. | Run `pocketfold setup` and say yes to "Always on", or start `pocketfold run` in a terminal and leave it open. |

`status` exits with 1 when the backend isn't running, so a script can check it. These commands
do what `launchctl bootstrap`/`bootout gui/$(id -u)/io.github.cmdknl.pocketfold`
(macOS) or `systemctl --user start`/`stop pocketfold` (Linux) do.

## The app

Pocket is on TestFlight, Apple's app for test versions, by invite only for now:

1. Ask the maintainer for an invite, and give them the email address of your **Apple ID** (the
   one in Settings ▸ your name ▸ Media & Purchases on the phone; it can differ from your other
   email addresses). The invites go to that address, not to any other.
2. You get an email from TestFlight. **Accept it**: until you do, TestFlight shows nothing, even
   once you're added. (If you join the maintainer's App Store Connect team, an email to join the
   team comes first; accept that one too.)
3. On the phone, install **TestFlight** from the App Store and sign in with that same Apple ID.
   Open the invite email on the phone and tap **View in TestFlight**, then **Accept** and
   **Install**. The app is called **Pocket** on the home screen.

TestFlight builds expire after 90 days; TestFlight offers the newer one when there is one.

**Fallback, without an invite:** build it on a Mac with Xcode: open the Xcode project in `ios/`, set
your own team under Signing & Capabilities (and, if Xcode asks, a bundle id of your own), pick your
phone and Run (`ios/README.md` has more). With a free Apple account the app stops opening after 7
days; build it again then.

## What gets installed where

Everything is in your own home folder or Tailscale's settings; nothing in herdr's or Claude Code's
settings.

| What | Where | Made by |
|---|---|---|
| The program | `~/.local/bin/pocketfold` | You, when [getting it](#getting-pocketfold) |
| The download | `~/pocket-download/` (can be deleted) | You, only when installing by hand |
| Settings | `~/.config/pocketfold/config.toml` (only you can read it), the previous one as `config.toml.bak` | Setup |
| Service, macOS | `~/Library/LaunchAgents/io.github.cmdknl.pocketfold.plist` (in `~/Library/Application Support/pocketfold/` while it doesn't start at login), log in `~/Library/Logs/pocketfold.log` | Setup (Always on) |
| Service, Linux | `~/.config/systemd/user/pocketfold.service`, log with `journalctl --user -u pocketfold` | Setup (Always on) |
| The Serve rule | In Tailscale: `https://<computer>.<tailnet>.ts.net` forwards to `http://127.0.0.1:8742` (`tailscale serve status` shows it) | Setup |
| Stats and quests | `~/.local/state/pocketfold/` (`stats.json`: counts and times; `quests.json`: goals and role summaries) | The backend |
| Images and quest prompts | Linux: `$XDG_RUNTIME_DIR/pocketfold/`, in memory. macOS: `$TMPDIR/pocketfold/`, on disk; see [macOS](#macos) | The backend, emptied at start and when a quest closes |

While it runs, the backend listens on `127.0.0.1:8742` (the API, which `tailscale serve` forwards
to) and `127.0.0.1:8744` (the quest tools, for Claude sessions on this computer only). Both are
reachable from this computer only.

## macOS

The backend runs the same on a Mac (tested on Apple silicon, the launchd service included), with
these differences:

- **herdr:** `brew install herdr`. Its socket is `~/.config/herdr/herdr.sock`, as on Linux; setup
  reads the real path from `herdr status` and saves it in the config if it differs.
- **Tailscale:** the Mac app works. pocketfold uses the command-line tool inside the app
  (`/Applications/Tailscale.app/Contents/MacOS/Tailscale`), also when a `tailscale` from Homebrew
  is on your `PATH`: that one can be older than the app and warns
  `client version != tailscaled server version`.
- **Images and quest prompts:** on Linux these go in `$XDG_RUNTIME_DIR`, a RAM folder. macOS has no
  RAM folder per user, so they go in your private temp folder (`$TMPDIR`, under `/var/folders`,
  readable only by you). That folder **is on disk**: encrypted if FileVault is on, emptied of
  uploads each time the backend starts, and of a quest's prompts when the quest closes.
- **The service** is a launchd agent. It starts when you log in (not at the login screen) and
  restarts within 5 seconds if it stops.
- **Sleep:** a sleeping Mac can't answer the phone. For a Mac that should stay reachable, prevent
  sleep while on power (System Settings > Battery or Energy).

### A Mac mini, or any Mac used as a server

The launchd service runs only while you're **logged in on the Mac's own screen** (in person or with
Screen Sharing). Logging in over SSH doesn't count: run setup over SSH and "Always on" fails with
a launchctl error. So:

1. **Log in on the screen** once (a monitor, or Screen Sharing from another Mac), and run setup in
   Terminal there.
2. **Stay logged in.** Locking the screen is fine; logging out stops the backend.
3. **Energy** (System Settings > Energy): turn on **Prevent automatic sleeping when the display is
   off** and **Start up automatically after a power failure**.
4. **After a restart or power cut**, someone has to log in again before the backend runs. With
   FileVault off you can turn on automatic login (System Settings > Users & Groups > Automatically
   log in as); with FileVault on, macOS doesn't allow that, and you log in by hand.
5. **herdr** has to be running too, after every login: open it in Terminal (or over SSH) as you
   normally would. Until then the backend keeps retrying.
6. **Intel Mac mini:** there's a build for it (the download lines pick it), but only Apple silicon
   has been tested.

## Settings

`~/.config/pocketfold/config.toml` (`setup` writes it; you can also edit it by hand):

```toml
listen = "127.0.0.1:8742"
allowed_logins = ["you@example.com"]     # your Tailscale login, exactly

[projects]
my-app = "/home/you/code/my-app"
```

| Setting | Default | Meaning |
|---|---|---|
| `listen` | `127.0.0.1:8742` | The API. Must be a loopback address: it's reachable only through `tailscale serve`. |
| `allowed_logins` | (required) | Tailscale logins allowed to use the API. Exact match. |
| `projects` | none | `key = "/absolute/path"`. Where the app may start new sessions, always in manual mode. The app shows every Claude Code session in herdr either way. |
| `quest_tools_listen` | `127.0.0.1:8744` | The quest leaders' tools, for Claude sessions on this computer only. Loopback only, its own port. **Don't** expose it with `tailscale serve`. |
| `herdr_socket` | `~/.config/herdr/herdr.sock` | herdr's socket, if not the default session's. |
| `name` | none | This computer's name in the app, e.g. `mybox` (up to 32 characters). Setup suggests the short host name. Without it the app shows the host name. |
| `claude_config_dir` | `$CLAUDE_CONFIG_DIR`, else `~/.claude` | Claude Code's folder. A service doesn't see your shell's environment, so set it here if you use `CLAUDE_CONFIG_DIR`. |

The `name` line goes above `[projects]`: everything below that heading counts as a project.

The backend refuses to start with a setting that would expose it beyond `tailscale serve`. Logs
go to stderr (the service's log) and hold metadata only, never conversation text.

## Updating

One command. It downloads the newest release with `curl`, checks it, replaces the program, and
restarts the service so the backend runs the new version:

```sh
pocketfold update
```

It says which version it updated from and to, or that you already have the newest.

> **It worked when:** it ends with **✓ The backend runs** and the new version, and Pocket
> reconnects by itself. Without the service, it says to restart the backend you started yourself.

Pasting the install line from [Getting pocketfold](#getting-pocketfold) again does the same.
(Once there are packages: Homebrew `brew upgrade pocketfold`; Arch, the new release's PKGBUILD.)

**By hand**, after the step-by-step lines, restart the backend so the new version runs:
`pocketfold restart` with the service. Without the service: Ctrl-C in its terminal
and `pocketfold run` again.

## Uninstalling

This removes everything in [What gets installed where](#what-gets-installed-where):

```sh
pocketfold uninstall
```

Like setup, it asks before each step: the service, the Serve rule (only if it forwards to this
backend; other rules stay), your settings, stats and quests, and the program itself. It ends with
**✓ Nothing of Pocket Fold is left on this computer**, or a list of what's still there.

Then **forget the computer in Pocket**, or delete the app from the phone. Removing the computer
only changes the app; nothing on the computer depends on it.

herdr, Claude Code and Tailscale are untouched; remove them as you installed them, if you want to.

### By hand

The same, one command per step, if the command fails. Skip a step if you
never did it.

**1. Stop and remove the service.** On a Mac:

```sh
launchctl bootout gui/$(id -u)/io.github.cmdknl.pocketfold
rm -f ~/Library/LaunchAgents/io.github.cmdknl.pocketfold.plist ~/Library/Logs/pocketfold.log
rm -rf ~/Library/Application\ Support/pocketfold
```

On Linux:

```sh
systemctl --user disable --now pocketfold
rm ~/.config/systemd/user/pocketfold.service && systemctl --user daemon-reload
```

Without the service, Ctrl-C in the backend's terminal.

**2. Remove the Serve rule.** First look at what Tailscale serves:

```sh
tailscale serve status
```

If it lists only `https://<computer>.<tailnet>.ts.net` → `http://127.0.0.1:8742`, remove all of it:

```sh
tailscale serve reset
```

If it lists other things you use too, remove only ours (the one on port 443):

```sh
tailscale serve --https=443 off
```

**3. Remove the program, settings and state:**

```sh
rm -f ~/.local/bin/pocketfold
rm -rf ~/.config/pocketfold ~/.local/state/pocketfold ~/pocket-download
```

The temporary folder (images, quest prompts) goes by itself: on Linux at logout, on a Mac with the
temp folder's cleanup. To remove it now: `rm -rf "${XDG_RUNTIME_DIR:-$TMPDIR}/pocketfold"`.

If you installed with Homebrew instead: `brew uninstall pocketfold`; with the PKGBUILD:
`sudo pacman -R pocketfold-bin`. Steps 1 and 2 still apply.

**4. Forget the computer in Pocket.**

> **It worked when:** `pocketfold version` says the command isn't found,
> `curl -s http://127.0.0.1:8742/healthz` gives no answer, and `tailscale serve status` no longer
> lists port 8742.

## Without setup or a release (fallback)

Build it yourself (needs [Rust](https://rustup.rs) 1.99 or later):

```sh
git clone https://github.com/cmdknl/pocketfold.git && cd pocketfold
cargo install --locked --path crates/server --root ~/.local
```

Then do by hand what setup does:

1. Write `~/.config/pocketfold/config.toml` as under Settings (`chmod 600` it).
2. Find your login and host: `tailscale status --json`, under `User` (`LoginName`) and `Self`
   (`DNSName`, without the trailing dot).
3. `tailscale serve --bg 8742`, and check with `tailscale serve status`. On Linux this needs root
   unless you made yourself the operator once: `sudo tailscale set --operator=$USER`. Never use
   `tailscale funnel`.
4. `pocketfold run`, or a service as in `docs/always-on.md`.

## Troubleshooting

| What you see | Likely cause |
|---|---|
| Pocket's list is empty, but the computer is connected | Only Claude Code sessions in herdr show up, not plain terminals: start `claude` in a herdr pane. Or the Claude integration is missing: `herdr integration install claude` |
| Setup ends with "The backend isn't running" | `pocketfold status` says what's wrong. Without the service: start `pocketfold run` and leave it open. With it: the log (macOS `~/Library/Logs/pocketfold.log`, Linux `journalctl --user -u pocketfold`) says why, often herdr not running |
| The backend exits at start | herdr isn't running (it waits up to a minute for herdr, then gives up), or herdr runs a named session (set `herdr_socket`; setup finds it) |
| "can't listen on 127.0.0.1:8744" (or 8742) in the log | Another backend runs already, often one started by hand or a test build. See what it is with `lsof -nP -iTCP:8744 -sTCP:LISTEN` (macOS) or `ss -ltnp 'sport = :8744'` (Linux), and stop it. A second backend on one computer needs its own `listen` **and** `quest_tools_listen` |
| The app can't connect | Tailscale is off on the phone, the backend isn't running, or `tailscale serve` isn't set up (`pocketfold pair` checks the last two) |
| `403` | Your Tailscale login isn't in `allowed_logins` (exact match, case included) |
| `403` for everyone | The computer is tagged in Tailscale: `tailscale serve` sends no login for tagged computers |
| A session shows no messages | Claude Code writes its transcript after the first turn; or the backend uses another Claude folder than the session (`claude_config_dir`) |
| "New session" lists no folders | No `[projects]` in the config: run setup again |
| `Warning: client version "1.96…" != tailscaled server version "1.106…"` | A `tailscale` from Homebrew next to the Mac app. Harmless for pocketfold (it uses the app's own tool); `brew uninstall tailscale` removes the old one |
| `tailscale serve` waits and prints a link | Serve isn't turned on for your tailnet yet: open the link, approve, and it goes on |
| `tailscale serve` fails on Linux | You aren't the Tailscale operator: `sudo tailscale set --operator=$USER` |
| The checksum line prints `usage: sha256sum` | An older copy of these instructions; the current lines above work with macOS's own `sha256sum` |
| Image uploads or quests are off (in the log) | No private runtime folder: on Linux, `$XDG_RUNTIME_DIR` is unset (for example over SSH without a login session) |

## For the maintainer: making a release

1. Bump `version` in every `crates/*/Cargo.toml`, run `cargo update --workspace --offline`,
   commit, and push a matching tag: `git tag v0.1.0 && git push origin v0.1.0`. The `release`
   workflow tests, builds the four binaries, and makes a **draft** release with them and
   `SHA256SUMS`. Actions > release > Run workflow builds without releasing, to try the builds.
2. The Mac app isn't built by the workflow: no signing secrets live on GitHub. Build and notarize
   it on a Mac with `macos/scripts/release.sh`, attach it to the draft
   (`gh release upload v0.1.0 PocketFold.dmg`), and publish the draft
   (`gh release edit v0.1.0 --draft=false`). The workflow never makes or replaces that file. Until
   the draft is published, the install line, `pocketfold update` and
   `releases/latest/download/PocketFold.dmg` all stay on the previous release, so the DMG link
   never points at a release without one.
3. `packaging/render.sh v0.1.0` (after publishing: a draft's files can't be downloaded) fills in
   the Homebrew formula and the PKGBUILD in `packaging/out/`, with the release's download URLs and
   checksums.
4. Copy `pocketfold.rb` to `Formula/` in a tap repository (`cmdknl/homebrew-pocketfold` makes it
   `brew install cmdknl/pocketfold/pocketfold`) and push. Commit the PKGBUILD to an AUR
   repository (`pocketfold-bin`), or hand it to Arch users.
