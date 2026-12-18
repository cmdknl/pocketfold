# Pocket Fold architecture (backend prototype)

## Context

Goal: an iPhone app to chat with the Claude Code sessions running in herdr on a Linux computer (`linuxbox`),
as a replacement for Herdrup (which needs an unofficial herdr fork). This plan covers the **Rust backend
prototype only**; the SwiftUI app starts on a Mac once the API contract below is stable.

**Where it runs:** on the computer itself, next to herdr — no cloud instance. The backend has to sit on
the same machine as herdr anyway: it talks to herdr's local socket and reads `~/.claude` directly, and
neither should ever leave the machine. The phone reaches it only over the tailnet. (A cloud/relay piece
would only come up later for push delivery when the computer is asleep or for sharing — not planned.)

Design goals: security, usability, simplicity. Modular, so herdr, Claude Code transcripts, Tailscale and
APNs can each be swapped/experimented with. Personal use first, but no choices that block sharing later.

Research is done (in repo, uncommitted): `docs/research/herdr-api.md`, `herdr-api-schema.json`,
`claude-transcripts.md`. Key facts that shape the design:
- herdr socket `~/.config/herdr/herdr.sock` (0600, no auth). Newline JSON, **one request per connection**,
  except `events.subscribe` (long-lived stream). Status events are **per pane** and 0.9.1 can drop events
  in bursts → events are invalidation hints; periodic `agent.list` reconcile is the source of truth.
- `agent.prompt` refuses when the agent is blocked (`agent_blocked`); approvals go via `agent.send_keys`.
- Claude transcripts `~/.claude/projects/<cwd>/<session>.jsonl`: one line per content block, written
  after tools finish; parentUuid is a tree; compaction; sessions can continue under a new id
  (`continued-in` record). Pending permission prompts are **not** in the transcript, only on screen.
- herdr's `agent_session.value` can be missing → fallback: pane pid (herdr pane process info)
  → `~/.claude/sessions/<pid>.json` → `sessionId`.
- Transcripts contain live secrets → server projects to a minimal render model; nothing sensitive in logs/push.
- Tailscale `serve` adds `Tailscale-User-Login`, strips spoofed copies; tailnet HTTPS is enabled.

## Architecture

```
iPhone ──HTTPS/WSS (tailnet only)──▶ tailscale serve ──▶ pocketfold on 127.0.0.1:<port>
                                                          ├─ auth: Tailscale-User-Login allowlist
                                                          ├─ registry: agents + status + session mapping
                                                          ├─ herdr adapter (socket client + subscriber)
                                                          ├─ transcript adapter (parse, tail, render model)
                                                          └─ (later) APNs sender
```

Cargo workspace (`~/code/pocketfold`), each crate behind a small trait so it can be swapped:

| Crate | Responsibility |
|---|---|
| `crates/herdr-client` | Socket client: one-shot `call()`, `subscribe()` stream, typed models for the ~8 methods we use. Ignore unknown fields. |
| `crates/transcript` (`pocket-transcript`) | JSONL parser, conversation rebuild (tree walk + off-path tool results, compaction, `continued-in`), message grouping by `message.id`, incremental tailer (byte offset + partial line, notify), **render model + redaction**. |
| `crates/core` (`pocket-core`) | Agent registry: merges herdr state + session mapping, reconcile loop (events + `agent.list` every ~5 s), broadcast channel of domain events. |
| `crates/api` (`pocket-api`) | Shared request/response/event types (serde), OpenAPI export (`utoipa`) → `docs/api/openapi.json` for the Swift side. |
| `crates/server` (`pocket-server`, bin `pocketfold`) | axum 0.8 + tokio: routes, WebSocket, auth middleware, config, tracing (no content in logs). |

## API v0 (contract for the iOS app)

- `GET  /v0/agents` → list: id, title, cwd, status (idle/working/blocked/done/unknown), last activity.
- `GET  /v0/agents/{id}/messages?before=&limit=` → paged render model: user text, assistant text,
  tool call (name + short summary), tool result (truncated, redacted), compaction divider.
- `GET  /v0/agents/{id}/messages/{msg}/full` → full (redacted) tool output, on explicit tap only.
- `POST /v0/agents/{id}/prompt {text}` → submit; returns `agent_blocked` error cleanly.
- `GET  /v0/projects`, `POST /v0/agents {project, prompt?}` → start a session, in manual mode, in a folder from the config's fixed list.
- `DELETE /v0/agents/{id}` → close the session's pane (and its tab if that was the last pane).
- `POST /v0/images` (raw PNG/JPEG/GIF/WebP) → `{id}`; prompts take `images: [id]` and Claude reads them from a RAM folder.
- `GET  /v0/stats` → counts and times for the iPad overview, from the transcripts and the backend's own requests; no text. 503 `stats_not_ready` for a second or two after a start.
- `GET/POST /v0/quests`, `POST /v0/quests/{id}/brief-ok`, `DELETE /v0/quests/{id}` → quests: a leader session the user talks to, and members it starts and steers. The leader's quest tools are an MCP server on a second loopback port (`quest_tools_listen`, default 8744), never exposed with `tailscale serve`; see `docs/research/quests.md`.
- `GET  /v0/agents/{id}/pending` → when blocked: visible screen text + parsed options, kind, tool and subject (best effort).
- `POST /v0/agents/{id}/respond {choice}` → **fixed vocabulary** (`option:N`, `approve`, `reject`) mapped
  to keys server-side; no arbitrary key/terminal input from the phone.
- `WS   /v0/stream` → events: `agents_changed`, `status_changed`, `messages_appended{id, after}`.

Agent `id` = stable server-side id (not herdr's pane id directly, which changes and contains `:`).

## Security model

1. Backend binds **127.0.0.1 only**; only reachable via `tailscale serve` (never Funnel).
2. Every request requires `Tailscale-User-Login` ∈ allowlist (config); missing header → 403.
3. Optional second factor later: per-device token issued at pairing (useful for sharing/multi-user).
4. Read-only on `~/.claude`; never reads `sessions/*.key`, `daemon/*`. Phone actions limited to prompt + fixed responses.
5. Redaction: drop api-request/attachment/file-history records, `originalFile`, thinking signatures;
   gitleaks-style regex pass on tool output; truncate by default.
6. Logs: metadata only. Push payloads (later): "Claude needs input in <title>" only.

## Build phases

**Phase 0 (me, sequential):** workspace skeleton, crate stubs + traits, `api` types, README, `.gitignore`,
commit the research docs. First commit + push (no Claude attribution).

**Phase 1 (parallel agents, one per crate, against the Phase-0 traits):**
- A: `herdr-client` + live integration test (read-only calls + verify a real status event using a
  throwaway agent in a separate herdr test session; this closes the research gap).
- B: `transcript` with fixture tests built from redacted real transcripts (incl. the 9a4d7c15→3b8e2f60
  continuation, compaction, parallel tool calls).
- C: `server` routes/auth/WS with mocked core.
Then me: `core` registry wiring + integration.

**Phase 2:** run it, `tailscale serve`, curl/websocat from the Mac; export `openapi.json` → hand to
the Mac session to start SwiftUI.

**Later (not in prototype):** APNs push (needs .p8 key from dev account), systemd user service,
hooks-based pending prompts, pairing tokens, other agents.

## Verification

- `cargo test --workspace` (unit + fixture tests; transcript fixtures redacted).
- `cargo clippy -- -D warnings`, `cargo fmt --check`.
- Live: start `pocketfold`, `curl localhost` → 403 without header; via `tailscale serve` from the
  Mac: `GET /v0/agents` lists real agents; messages for this session render correctly;
  `POST prompt` to a **throwaway test agent** shows up in its pane; WS shows status changes live.
- From the iPhone (Safari) hit `/v0/agents` over the tailnet as a final smoke test.

## Decisions (agreed 2026-10-30)

1. Pending prompts: read from the agent's screen via herdr. Claude Code hooks may come later.
2. Approvals from the phone: yes, limited to the fixed `respond` vocabulary.
3. Auth: Tailscale identity allowlist. Pairing tokens later, when sharing.
4. Push notifications: deferred until the iOS app exists.
5. Running: manual `cargo run` during the prototype. A systemd user service comes later.
6. Live updates: WebSocket.
7. Exposure: `tailscale serve` is only set up after explicit OK, at Phase 2.
