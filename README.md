# Pocket Fold

Follow and steer the Claude Code sessions running in [herdr](https://github.com/herdrdev/herdr) on
your own computer, from an iPhone or iPad, over Tailscale.

- **Glance:** which sessions are working, done, or waiting on you.
- **Answer:** permission prompts and questions, from a fixed set of answers (approve, reject, pick
  an option). The phone never types raw keys into a terminal.
- **Read and prompt:** each session as a chat, tool calls with short previews, full output on tap.
  Send prompts and images to an idle session; paste a screenshot straight into the message field.
- **Start and close sessions** in folders you allowlisted, always in manual mode.
- **Quests:** a team of sessions steered as one. You talk to the leader; it starts, instructs and
  reads its own members. See `docs/quests.md`.
- **Overview** (iPad): counts and times per session, no content.

Status: in daily use by its author, not yet on TestFlight or the App Store.

## How it fits together

```
iPhone / iPad ──HTTPS + WebSocket, tailnet only──▶ tailscale serve
                                                     │
                     your computer                   ▼
                     herdr ◀──socket── pocketfold (127.0.0.1:8742) ──reads──▶ ~/.claude transcripts
```

- **`pocketfold`** (Rust, `crates/`) runs on the same computer as herdr. It talks to herdr's
  local socket and reads Claude Code's transcripts, and turns them into a redacted chat model.
  Neither the socket nor the transcripts leave the computer.
- **The app** (SwiftUI, `ios/`) talks only to your backend, through `tailscale serve`, which
  supplies your Tailscale identity. There is no account and no server of ours in between.

## Get started

**`docs/install.md`**: install `pocketfold` with one line (Linux or macOS), run `pocketfold setup`,
and scan the QR code or type the host it prints into the app.

For development:

```sh
cargo test --workspace
cargo clippy --workspace -- -D warnings
cargo run -p pocket-server -- run --config config.local.toml --demo   # canned data, no herdr needed
cargo run -p pocket-server -- openapi > docs/api/openapi.json        # the API contract
```

The app: see `ios/README.md`.

## Security, in short

- The backend listens on `127.0.0.1` only and refuses any request without an allowlisted
  `Tailscale-User-Login` header, which `tailscale serve` sets and which can't be spoofed from the
  tailnet. Never expose it with Tailscale Funnel.
- Sessions can only be started in the folders listed in the config, and only in manual mode. The
  app answers prompts from a fixed vocabulary, never with free keystrokes.
- Transcripts are redacted before they're sent (a pass for secret patterns; file snapshots and
  API request records are dropped), and logs hold metadata only.
- Details: `docs/architecture.md`.

## Docs

| File | What |
|---|---|
| `docs/install.md` | Installing and running it yourself |
| `docs/architecture.md` | Design, API and security model |
| `docs/design.md` | The app's design |
| `docs/quests.md`, `docs/research/quests.md` | Quests: the idea and how the backend runs them |
| `docs/api/openapi.json` | The API contract, generated from code |
| `docs/api-requests.md` | Requests from the app to the backend, and their status |
| `docs/always-on.md` | The always-on service, by hand |
| `packaging/` | Homebrew formula and PKGBUILD templates, filled in per release |
| `docs/cloud.md` | Proposal: what it would take to use it without your own server |
| `docs/research/` | Notes on herdr's socket API and Claude Code's transcripts |

## Licence

MIT; see `LICENSE`. The fonts in the app keep their own licences (the `*-OFL.txt` files next to
them).
