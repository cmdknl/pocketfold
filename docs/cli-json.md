# Commands a program drives (`--json`)

For the Mac app, and anything else that runs `pocketfold` instead of a person. These
commands never ask a question. The shapes below are stable: fields may be added, but none are
renamed or removed without a new major version. A backend without a command answers it with a
usage error (exit 2), so the app can say "update the backend".

**The rename (0.3.0).** The program is now `pocketfold` (it says `pocketfold 0.3.0` to
`version`), the launchd label `io.github.cmdknl.pocketfold`, the systemd unit
`pocketfold.service`, the pairing link `pocketfold://add?host=…`, and every folder is named
`pocketfold` (config `~/.config/pocketfold/`, state `~/.local/state/pocketfold/`, temp
`$XDG_RUNTIME_DIR/pocketfold/` or `$TMPDIR/pocketfold/`, log `~/Library/Logs/pocketfold.log`,
parked plist `~/Library/Application Support/pocketfold/`). The commands, fields, codes and
messages are unchanged apart from these names inside values. Nothing reads or takes over the
old names.

The code is `crates/server/src/machine.rs`. It uses the same checks and steps as the interactive
`pocketfold setup`.

## Rules

- Pass `--json`. stdout is then exactly one JSON object. The order of its keys isn't fixed.
- Every command takes `--config <path>` (default `~/.config/pocketfold/config.toml`).
- **Exit 0**: the object is the answer. Some answers are states the app acts on (`needs_approval`,
  `taken`, a stopped backend); they are still exit 0.
- **Exit 1**: `{"error": "<code>", "message": "<a sentence for a person>"}`.
- **Exit 2**: a usage error, `{"error": "usage", "message": "..."}`.
- Without `--json`, the same commands print the sentences instead. The interactive `setup`
  stays as it was.
- Checked items have `"state"`: `ok`, `missing` (not there) or `needs_you` (there, but something
  needs doing). Their `"message"` is the sentence setup prints, without ✓ or !. `"notes"` holds
  further sentences: tips, or more problems. It may be empty.
- Paths are absolute. Times are UTC, RFC 3339, whole seconds.
- **The app's environment isn't the terminal's.** An app started from Finder gets no shell
  profile: its PATH is `/usr/bin:/bin:/usr/sbin:/sbin`, and variables set in `.zshrc` and the
  like are missing. So:
  - herdr and `tailscale` are also looked for in `~/.local/bin`, `~/.cargo/bin`,
    `/opt/homebrew/bin` and `/usr/local/bin` (Tailscale first as the Mac app, then
    these). Installed anywhere else, the app doesn't find them.
  - `CLAUDE_CONFIG_DIR`: the app doesn't see it. Save the folder in the config instead
    (`configure --claude-dir`, or say yes when the terminal setup offers it); the service
    reads it from there, so it works the same from the app, the terminal and at login.
  - `XDG_CONFIG_HOME`: it moves the default config path. If the terminal sets it, the app
    looks at `~/.config/pocketfold/config.toml` while the terminal uses another file. The
    service runs with an explicit `--config`, so it isn't affected. `check`'s `service` item
    gives that path as `service_config`; when it differs from `config_path`, pass
    it as `--config`.

## `check --json`

Everything setup looks at. It changes nothing.

```json
{
  "version": "0.3.0",
  "config_path": "/Users/you/.config/pocketfold/config.toml",
  "herdr": {
    "state": "ok", "message": "herdr is running.", "notes": [],
    "on_path": true, "cli": "herdr", "running": true,
    "socket": "/Users/you/.config/herdr/herdr.sock", "socket_is_default": true,
    "claude_integration": true
  },
  "claude": {
    "state": "ok", "message": "Claude Code's folder: /Users/you/.claude", "notes": [],
    "dir": "/Users/you/.claude", "from_env": false
  },
  "tailscale": {
    "state": "ok", "message": "Tailscale is connected as macbook.tail1234.ts.net.", "notes": [],
    "problem": null, "problems": [], "installed": true, "cli": "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
    "backend_state": "Running", "running": true, "signed_in": true,
    "login": "you@example.com", "tailnet": "tail1234", "host": "macbook.tail1234.ts.net",
    "tagged": false, "https": true, "serve_allowed": true
  },
  "serve": {
    "state": "missing", "message": "https://macbook.tail1234.ts.net doesn't forward to the backend yet.",
    "notes": [], "target": null, "ours": false
  },
  "service": {
    "state": "ok", "message": "Running, starts when you log in.", "notes": [],
    "installed": true, "running": true, "started_by": "service", "starts_at_login": true,
    "problem": null,
    "file": "/Users/you/Library/LaunchAgents/io.github.cmdknl.pocketfold.plist",
    "log": "/Users/you/Library/Logs/pocketfold.log",
    "service_exe": "/Users/you/.local/bin/pocketfold",
    "service_config": "/Users/you/.config/pocketfold/config.toml",
    "exe": "/Users/you/.local/bin/pocketfold"
  },
  "config": {
    "exists": true, "readable": true, "error": null, "listen": "127.0.0.1:8742",
    "allowed_logins": ["you@example.com"], "name": "macbook",
    "projects": [{"key": "pocket", "path": "/Users/you/code/pocket"}]
  },
  "folders": [
    {"path": "/Users/you/code/app", "display": "~/code/app",
     "last_used": "2026-12-14T09:12:00Z", "ago": "2 hours ago", "in_config": false}
  ],
  "suggested_name": "macbook"
}
```

- **herdr.** `missing` means herdr wasn't found. That covers the PATH and the usual install
  folders (`~/.local/bin`, `~/.cargo/bin`, `/opt/homebrew/bin`, `/usr/local/bin`), since an app
  started from the Dock has a short PATH. `needs_you` means it isn't running.
  `claude_integration` is `null` when herdr doesn't list it. Its note is a tip.
- **claude.** `from_env` means `$CLAUDE_CONFIG_DIR` is set but not saved in the config. A service
  doesn't see it, so pass it to `configure --claude-dir`.
- **tailscale.**
  - `problem` is the code of the first problem, `null` when all is well; `problems` lists every
    code, most important first. The message is the first problem in words; `notes` has the rest.
    The codes:

    | `problem` | Means |
    |---|---|
    | `not_installed` | no `tailscale` command found (state `missing`) |
    | `not_running` | the command is there but gives no answer: tailscaled isn't running. Not seen on a Mac, where a quit app gives `switched_off` |
    | `signed_out` | running, but no one is signed in |
    | `switched_off` | signed in, but switched off. On a Mac also when the Tailscale app is quit: its background part keeps answering, the same way (Tailscale 1.106.4) |
    | `needs_machine_approval` | the tailnet's admin must approve this computer |
    | `starting` | still connecting; ask again in a moment |
    | `not_connected` | another state; the message names it |
    | `no_name` | connected, but MagicDNS is off, so the computer has no name |
    | `tagged` | connected, but the computer is tagged, so `tailscale serve` sends no login |
    | `https_off` | connected, but HTTPS certificates are off for the tailnet |
    | `unknown` | `tailscale status` didn't run, or said something unexpected |

    The first seven come alone; the last three can come together.
  - Every command the backend starts runs with `TAILSCALE_BE_CLI=1`. On a Mac, the
    Tailscale app's program acts as the command-line tool only with that, or with a terminal's
    TERM or SHLVL. Started from Finder or launchd, it would otherwise try to open its window and
    answer nothing useful (`unknown`).
  - The fields Tailscale can't answer are `null` (not installed, not connected).
  - `serve_allowed` reads the capability that `tailscale serve` itself checks before it asks for
    approval. It can take a few seconds to turn true after approving.
- **serve.** `ok` means it forwards to the backend; `needs_you` means it forwards somewhere else
  (`target`); `missing` means it forwards nowhere, or Tailscale isn't ready.
- **service.** Its fields match `status --json` (below). `exe` is the program running on the
  backend's address now. `service_exe` is the program the service file runs. These tell an older
  terminal install from the app's own.
- **config.** If there's no config, `exists` is false and the lists are empty. If it can't be
  read, `readable` is false and `error` says why.
- **folders.** The folders setup offers for starting sessions, newest first, all of them. The app
  chooses how many to show. They come from Claude Code's transcripts and from git folders one or
  two levels inside the home folder.
  - On macOS, `check` doesn't look inside the folders macOS guards: Desktop,
    Documents, Downloads, Pictures, Movies and Music. Looking there would make macOS ask the user
    for permission in the app's name. Folders in there that Claude Code ran in are still listed,
    as its transcripts record them, but nothing checks they still exist. The terminal setup still
    looks everywhere.

## `configure --json`

Writes the config by setup's rules:

- mode 600;
- the old one kept as `config.toml.bak`;
- `listen` stays on loopback;
- at least one login.

If the service runs with this config, it restarts so it reads the new one. Writing another
config (`--config` pointing elsewhere) leaves the service alone.

```
pocketfold configure --json [--login <account>]... [--name <name> | --no-name]
                        [--project <folder>[=<key>]]... [--herdr-socket <path>]
                        [--claude-dir <path>] [--stdin]
```

`--stdin` reads the same settings as JSON (flags given as well win):

```json
{"allowed_logins": ["you@example.com"], "name": "macbook",
 "projects": [{"path": "/Users/you/code/pocket", "key": "pocket"}, {"path": "~/code/app"}],
 "herdr_socket": null, "claude_config_dir": "/Users/you/.claude-work"}
```

- A setting given replaces that whole list or value. A setting left out stays as it is.
- `null` removes `name`, `herdr_socket` or `claude_config_dir`.
- A project without a key gets one from the folder's name.

```json
{"written": true, "path": ".../config.toml", "backup": ".../config.toml.bak",
 "restarted": true, "message": "Written to ~/.config/pocketfold/config.toml; the service restarted to read it.",
 "config": {"exists": true, "readable": true, "error": null, "listen": "127.0.0.1:8742",
            "allowed_logins": ["you@example.com"], "name": "macbook", "projects": [...]}}
```

Nothing changed: `"written": false, "backup": null`. Errors:

| `error` | When |
|---|---|
| `no_logins` | no account left |
| `bad_login` | an account with a line break or tab |
| `bad_name` | more than 32 characters, or line breaks |
| `bad_project` | not a folder, not absolute, a bad key or a key used twice |
| `bad_path` | `herdr_socket` or `claude_config_dir` not absolute |
| `not_loopback` | the config would listen beyond loopback |
| `config_unreadable` | the current config can't be read (it is left alone) |
| `write_failed` | the file couldn't be written |
| `bad_input` | stdin isn't the JSON above |

## `serve --json [--replace]`

Makes `https://<host>` forward to the backend with `tailscale serve --bg <port>`. It never uses
funnel. Three answers, all exit 0:

```json
{"state": "on", "host": "macbook.tail1234.ts.net", "target": "http://127.0.0.1:8742",
 "changed": true, "message": "https://macbook.tail1234.ts.net forwards to the backend."}

{"state": "needs_approval", "host": "macbook.tail1234.ts.net",
 "approve_url": "https://login.tailscale.com/f/serve?node=...",
 "message": "Serve isn't turned on for your tailnet yet. Open the link and approve it."}

{"state": "taken", "host": "macbook.tail1234.ts.net", "current": "http://127.0.0.1:3000",
 "message": "https://macbook.tail1234.ts.net forwards to http://127.0.0.1:3000 now. Changing it stops that from working."}
```

- **`needs_approval`.** Tailscale printed an approval link and waited. The link is taken and the
  wait stopped. Show a button, then either poll `check --json` until `tailscale.serve_allowed`
  is true and call `serve --json` again, or just call `serve --json` again until it answers `on`.
- **`taken`.** Nothing was changed. `--replace` replaces it.
- **Already forwarding.** Nothing runs (`"changed": false`).
- **Errors.**

| `error` | Meaning |
|---|---|
| `tailscale_missing` | Tailscale isn't installed |
| `tailscale_not_running` | it isn't connected |
| `no_host` | no MagicDNS name |
| `serve_failed` | Tailscale's own output; on Linux, the operator hint |

## `service install --json` / `service remove --json`

```
pocketfold service install [--at-login on|off] --json
```

`service install` installs the service and ends with it running. That's launchd on macOS
(`~/Library/LaunchAgents/io.github.cmdknl.pocketfold.plist`) and systemd on Linux
(`~/.config/systemd/user/pocketfold.service`). The service runs the program that was called,
or Homebrew's stable link. An installed service for another program (an older terminal install)
is stopped and replaced. If the service is installed already but stopped, it starts it, so the
app doesn't need to call `start` afterwards. `changed`
says whether the service file changed. It waits up to 10 s for the backend to answer; `running`
says whether it did.

`--at-login` says whether the service starts when the user logs in (see
`service at-login` below). Without it, an installed service keeps its setting, also when it's
replaced for another program; a new one starts at login. `changed` is also true when only the
setting changed, and then a running service keeps running.

```json
{"installed": true, "changed": true, "running": true, "starts_at_login": true,
 "file": "/Users/you/Library/LaunchAgents/io.github.cmdknl.pocketfold.plist",
 "log": "/Users/you/Library/Logs/pocketfold.log",
 "exe": "/Applications/Pocket.app/Contents/MacOS/pocketfold", "warnings": [],
 "message": "The service is installed and the backend runs; it starts when you log in."}
```

| `error` | When |
|---|---|
| `no_config` | configure first |
| `config_unreadable` | the config can't be read |
| `port_busy` | something else listens on the backend's ports, probably a backend started by hand; the message names the command that shows it |
| `service_manager_failed` | launchctl or systemctl said no; its error is in the message |
| `write_failed` | the service file couldn't be written |

`service remove` answers `{"installed": false, "removed": true, "running": false, "message": "Stopped and removed."}`.
When there was no service, `removed` is false.

## `service at-login on|off --json`

Sets whether the installed service starts when the user logs in. It doesn't start
or stop the service, so a running backend keeps running and the phone stays connected.

```json
{"starts_at_login": false, "changed": true, "running": true,
 "message": "The service doesn't start when you log in."}
```

`changed` is false when it was set that way already. Error: `no_service` (install it first),
`service_manager_failed`, `write_failed`.

How it works:

- **macOS:** with the setting off, the service's file is kept in
  `~/Library/Application Support/pocketfold/` instead of `~/Library/LaunchAgents/`. launchd
  loads everything in LaunchAgents at login, and the plist's `KeepAlive` starts the backend as
  soon as it's loaded, so taking out `RunAtLoad` wouldn't be enough. `start` loads the file from
  wherever it is (`launchctl bootstrap` takes any path). Moving the file doesn't touch a loaded
  service: launchd has read it already.
- **Linux:** `systemctl --user enable` or `disable`, without `--now`. With lingering on, the
  user's systemd starts at boot, so "at login" is at boot there; off is off either way.

With the setting off:

- `start`, `stop` and `restart` work as before and leave the setting alone;
- `stop`, then a login: nothing starts;
- the service still restarts the backend if it crashes, while it's loaded;
- `configure` restarting the service, and `service install` replacing an older program, keep it.

## `status --json`

```json
{"name": "macbook", "state": "ok", "message": "Running, starts when you log in.", "problem": null,
 "running": true, "started_by": "service", "service_installed": true, "starts_at_login": true,
 "version": "0.3.0", "running_version": "0.3.0",
 "exe": "/Users/you/.local/bin/pocketfold", "service_exe": "/Users/you/.local/bin/pocketfold",
 "listen": "127.0.0.1:8742", "host": "macbook.tail1234.ts.net", "serve": "ours", "sessions": 3}
```

- **`name`**: this computer's name in the app, from the config; `null` when it has none
 . It's the same as `pair --json`'s.
- **`state`**: `ok`, `stopped`, or `needs_you` (it should run but doesn't).
- **`started_by`**: `service`, `hand`, or `null` when it isn't running.
- **`starts_at_login`**: whether the installed service starts at login; `null` without a
  service. `message` follows it: "Running, starts when you log in." or "Running;
  doesn't start when you log in.", and for a stopped service "Stopped. It starts again when you
  log in; …" or "Stopped. It doesn't start when you log in; …".
- **`problem`**: why it isn't answering, `null` while it answers:
  - `stopped`: nothing wrong; it was stopped, or never started;
  - `no_config`;
  - `config_unreadable`;
  - `port_busy`: another program has the address;
  - `herdr_not_running`;
  - `unknown`: the service runs but the backend doesn't answer; see the log.
  The message says the same for a person.
- **`version`** is this program. **`running_version`** is what the running backend reports. If
  they differ, it needs a restart.
- **`sessions`** is how many Claude Code sessions the running backend sees. Status asks the
  backend as the first allowed account, as `tailscale serve` would. It and `running_version` are
  `null` while the backend doesn't answer.
- **`serve`**: `ours`, `other`, `off`, or `unknown` (Tailscale isn't ready).
- Exit 0 also when it's stopped: the state is the answer.

## `start --json`, `stop --json`, `restart --json`

These do what the plain commands do (Turn on / Turn off), then answer with the `status --json`
object plus two fields:

- `"ok"`: whether it ended up as asked;
- `"result"`: what happened, in words. For example, `stop` on a backend started by hand can't
  stop it and says where to.

Exit 0.

## `pair --json`

```json
{"link": "pocketfold://add?host=macbook.tail1234.ts.net&name=macbook",
 "host": "macbook.tail1234.ts.net", "name": "macbook",
 "warnings": [{"code": "serve_not_ours", "message": "..."},
              {"code": "backend_not_running", "message": "..."}]}
```

Error: `tailscale_not_ready`. The `pocketfold://` scheme stays even if the project is renamed.

## Tested where

The 0.2.x runs were before the rename, with the same code under the old names.

- **Linux (linuxbox):** all of it.
  - Real runs: check, status, pair, serve (already on), configure.
  - Stand-in `systemctl` and `herdr`: service install/remove, start/stop and the problem codes.
  - Stand-in `tailscale`: `needs_approval`, `taken` and the failures, and each Tailscale
    problem code (unit tests).
  - 0.2.1: `configure` on a scratch config leaves the service alone; on its own config it
    restarts it; `service install` starts an installed but stopped service (stand-in
    `systemctl`). Leaving the guarded folders unopened is a unit test with a locked folder.
  - 0.2.5, with a stand-in `systemctl` that keeps enabled and running apart: install (on by
    default), `at-login off` while running (disable only, still running), stop and start with
    it off, install again without the flag (keeps off), `--at-login on` while running (enable
    only), `configure` restarting (keeps off), replacing an older program (keeps off), install
    while stopped (disable + start), remove (`null`), `at-login` without a service
    (`no_service`). Moving the macOS file in and out is a unit test (no launchd involved).
- **macOS (macbook, the Mac app):**
  - From an empty Mac (the 0.1.8 terminal install removed first), with 0.2.2: configure,
    serve, service install (launchd), status and pair worked; the phone paired and shows the
    sessions; the menu's turn off and on (stop, start) work.
  - 0.2.1: opening check from the app raises no permission question for the guarded folders
    (none in macOS's privacy log).
  - 0.2.2: check started with `env -i` (as from Finder) finds the Tailscale app's CLI.
  - Tailscale 1.106.4, switched off and quit: both exit 0 with JSON, `BackendState`
    `Stopped`, so both give `switched_off`.
  - 0.2.5, `service at-login` and `--at-login`: not tried on a Mac at all. To check there: off
    while running (it keeps running; the plist moves to Application Support), a logout and
    login (nothing starts), `start` and `stop` (work, file stays put), on again (plist back in
    LaunchAgents, nothing restarts), and whether macOS's Login Items list ("Allow in the
    Background") shows or complains about any of it.
  - Not yet tried: installing over an older install (stop and replace), `service remove`, a
    real approval link, and whether `exe` (through `lsof` and `ps`) names the right program.
