# Keeping the backend running

`pocketfold setup` can now install this service (and a launchd agent on macOS); see
`docs/install.md`. This file is the manual version. On the maintainer's Linux computer nothing here is installed: the backend
runs from a script, as a transient systemd unit that calls `cargo run --release`.

## Proposal

A systemd user service starts the backend at login and restarts it if it stops.
`~/.config/systemd/user/io.github.cmdknl.pocketfold.service`:

```ini
[Unit]
Description=Pocket Fold backend

[Service]
ExecStart=%h/.local/bin/pocketfold run --config %h/.config/pocketfold/config.toml
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
```

To set it up:

```sh
cargo install --path crates/server --root ~/.local
mkdir -p ~/.config/pocketfold
cp config.local.toml ~/.config/pocketfold/config.toml
systemctl --user enable --now io.github.cmdknl.pocketfold
```

Run `cargo install` again to deploy a new build, then `systemctl --user restart io.github.cmdknl.pocketfold`. An
installed binary means switching branches can't change what is running, which `cargo run` can.

## Things to know

- **herdr must be running.** The backend exits if herdr is down, and `Restart=always` retries until
  it is up. No user service starts herdr, so after a reboot the phone gets nothing until herdr runs.
- **Login.** Lingering is off, so the service starts at login. `loginctl enable-linger you` would
  start it at boot, but that only helps if herdr also runs without a login.
- **`tailscale serve`.** It should need no change: `tailscale serve --bg` config is stored by
  `tailscaled`, which is enabled on this machine. Not yet tested across a reboot.
