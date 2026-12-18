# Handoff: iOS app (Mac side)

Context for the Claude Code session that builds the iPhone app. The backend lives in this repo
and runs on a Linux computer (`linuxbox`). The app lives in `ios/` in this same repo.

## What we're building

An iPhone app to follow and steer the Claude Code sessions running in herdr on that computer,
like the Claude app but for your own sessions. It replaces Herdrup, which needs an unofficial
herdr fork.

- **Goals, for both the technical side and the design:** security, usability, simplicity.
- **Who it's for:** personal use first. Choices shouldn't block sharing it later with a friend
  over TestFlight; each friend would run their own backend.
- **Scope:** Claude Code sessions only. Other agents may come later.
- **No keyboard chords.** The phone experience has to be tap-first. Terminal-style interaction
  is what we're replacing.

## Start with design, not code

There is no UX or visual direction yet. The first session on the Mac is a **design
session**: agree on the core flows, the information hierarchy and the look before any SwiftUI
is written.

The jobs the app has to do, roughly in order of how often they happen:

1. **"Does anything need me?"** Glance at all sessions: which are waiting on me (blocked),
   working, or idle.
2. **Answer a waiting session.** It shows a permission prompt or a question with numbered
   options. Approve, reject or pick an option, fast and safely.
3. **Read what a session did.** Follow the conversation as chat: my prompts, Claude's replies,
   and tool calls with short previews. Full tool output only on tap.
4. **Send a prompt** to an idle session.
5. **Live updates** while the app is open. Push notifications come later and are out of scope
   for v1.

Open questions for the design session:

- **Home screen:** a status board grouped by state, or a chat-app list?
- **Tool calls and results:** how they appear inside a chat without drowning the conversation.
- **Answering prompts:** how to make it hard to approve something by accident.
- **Screen sizes:** one-handed use on a large iPhone (Pro Max); iPad later or never.
- **Look and feel:** native iOS style, or something with more personality. Dark mode is a
  given.
- **Empty and error states:** backend unreachable, Tailscale off, a session without history.

## Backend status (prototype, working)

The Rust workspace is in `crates/`. Read `docs/architecture.md` for the design and security
model.

- `pocket-api`: the wire types. **`docs/api/openapi.json` is the contract**; it's
  regenerated from code and checked by tests.
- `pocket-server`: HTTP + WebSocket (`pocketfold`), `pocket-core`: the live registry,
  `herdr-client` and `pocket-transcript`: the adapters for herdr and Claude Code's
  conversation files.

### API v0 summary

| Method | Path | Notes |
|---|---|---|
| GET | `/v0/agents` | id, title, project, status (`idle`/`working`/`blocked`/`done`/`unknown`), last_activity, has_transcript |
| GET | `/v0/agents/{id}/messages?before=&limit=` | oldest-first page; `next_before` for older history |
| GET | `/v0/agents/{id}/messages/{msg}/full` | full (redacted) tool output, fetch on tap |
| POST | `/v0/agents/{id}/prompt` | `{text}` → 204; 409 `agent_blocked` if it's waiting on you |
| GET | `/v0/agents/{id}/pending` | when blocked: `{fingerprint, screen, options[]}` |
| POST | `/v0/agents/{id}/respond` | `{fingerprint, action: {choice: approve\|reject\|option, number?}}` → 204; 409 `prompt_changed` if the prompt moved on |
| WS | `/v0/stream` | events `agents_changed`, `status_changed`, `messages_appended`. Treat them as hints and refetch. |

Errors are JSON `{code, message}`. Message bodies are tagged by `kind`: `user_text`,
`assistant_text`, `tool_call` (`tool`, `summary`), `tool_result` (`preview`, `truncated`,
`is_error`), `compaction_divider`.

### Reaching the backend

- **Production path:** `https://linuxbox.tail1234.ts.net` through `tailscale serve`. It's
  **not switched on yet**; it gets turned on once the app has something to connect to. The
  phone needs the Tailscale app connected. Access is by Tailscale login, so the app sends no
  credentials of its own.
- **Until then, run the demo locally on the Mac:** install Rust, then
  `cargo run -p pocket-server -- run --config config.local.toml --demo` with
  `listen = "127.0.0.1:8742"` and `allowed_logins = ["dev"]`. Send the header
  `Tailscale-User-Login: dev` from the simulator. In production, `tailscale serve` adds that
  header itself.

## Security expectations for the app

- **Transcripts can contain secrets**, even after server-side redaction. Don't log message
  content. If anything is cached, use iOS Data Protection class *complete*, or don't cache at
  all.
- **Talk only to the configured tailnet host.** No third-party analytics or crash SDKs that
  ship content.
- **Notifications (later)** carry "needs input in <title>" only, never conversation content.

## Working agreements

- **Commits:** no Claude attribution, meaning no co-author trailers or "Generated with" lines.
- **App location:** the iOS project goes in `ios/`. Backend changes happen in the backend
  session. If the app needs an API change, write it down in `docs/` and say so; don't edit
  `crates/` from the Mac.
- **Account:** the user has an Apple Developer account for device builds and TestFlight.
