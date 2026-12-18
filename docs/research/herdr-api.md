# herdr socket API research (herdr 0.9.1, protocol 22)

Researched 2026-10-30 against the live server (`herdr 0.9.1`, stable channel) plus the
bundled schema and upstream v0.9.5 docs. All live calls below were read-only.

Sources:
- `herdr api schema --output docs/research/herdr-api-schema.json` (full JSON Schema, 277 KB)
- `herdr --skill`, `herdr agent`, `herdr pane`, `herdr terminal` help
- upstream `docs/next/website/src/content/docs/socket-api.mdx`, `agent-automation.mdx`, `cli-reference.mdx`, `CHANGELOG.md` at tag v0.9.5
- the Claude integration hook `~/.claude/hooks/herdr-agent-state.sh` (installed by herdr, integration version 10)
- `~/.config/herdr/herdr-server.log`

## 1. Socket and wire protocol

**Path:** `~/.config/herdr/herdr.sock` (default session). Named sessions use
`~/.config/herdr/sessions/<name>/herdr.sock`. The CLI resolves the path in this order:
`--session` > `$HERDR_SOCKET_PATH` > `$HERDR_SESSION` > default. (`herdr-client.sock` next to it
is the TUI client's own socket, so ignore it.)

**Framing:** newline-delimited JSON over a Unix stream socket. Each request is one line:

```json
{"id":"req_1","method":"ping","params":{}}
```

- `id` (string) and `params` (object) are **required**. Leaving out `params` returns
  `invalid_request: missing field params`, even for `ping`.
- Success: `{"id":"req_1","result":{"type":"<result_type>", ...}}`. `result.type` is a tag you can switch on.
- Error: `{"id":"req_1","error":{"code":"<code>","message":"..."}}`.

**Surprise: one request per connection.** The server closes the connection after it sends the
response. Tested: after the response the next `recv` returns EOF, and a second request on the
same connection gets `EPIPE`. Two requests pipelined in one write: the first gets an answer, then
the server sends `ECONNRESET`. The Rust client should open a fresh `UnixStream` for every call. The
one exception is `events.subscribe`, which keeps its connection open as a stream.

**Error `id` quirk (0.9.1):** if the request fails to deserialize (unknown method, missing
field, bad enum), the error comes back with `"id":""`. The client must not rely on matching ids
for error lines. Since the connection is per-request this is harmless. (In 0.9.2+ the original id
is kept, per CHANGELOG #4344.)

Live examples:

```json
→ {"id":"1","method":"ping","params":{}}
← {"id":"1","result":{"type":"pong","version":"0.9.1","protocol":22,
    "capabilities":{"live_handoff":true,"detached_server_daemon":true,
    "endpoint_protocol_generation":1,"surface_interest":true,"health_check":true}}}

→ {"id":"y","method":"bogus.method","params":{}}
← {"id":"","error":{"code":"invalid_request","message":"invalid request: unknown variant `bogus.method`, expected one of `ping`, ..."}}

→ {"id":"x","method":"agent.get","params":{"target":"nope"}}
← {"id":"x","error":{"code":"agent_not_found","message":"agent target nope not found"}}
```

### Operations we need

| Need | Method | Params |
| --- | --- | --- |
| list agents and status | `agent.list` | `{}` |
| one agent | `agent.get` | `{"target": "<name or pane_id>"}` |
| full bootstrap | `session.snapshot` | `{}`, which returns `version, protocol, focused_*_id, workspaces, tabs, panes, layouts, agents` |
| submit prompt | `agent.prompt` | `{"target", "text", "wait"?: {"until"?: [status...], "timeout_ms"?: u64}}` |
| send keys | `agent.send_keys` | `{"target", "keys": ["enter"]}` |
| read output | `agent.read` | `{"target", "source": "visible"\|"recent"\|"recent_unwrapped"\|"detection", "lines"?: u32, "format"?: "text"\|"ansi", "strip_ansi"?: bool}` |
| wait for state | `agent.wait` | `{"target", "until"?: [status...], "timeout_ms"?}` |
| why this status | `agent.explain` | `{"target"}`, returns the detection rules evaluated with evidence |
| raw pane equivalents | `pane.read`, `pane.send_keys`, `pane.send_text`, `pane.send_input` (`text` + `keys`) | `pane_id` instead of `target` |
| push events | `events.subscribe` | see section 2 |

`target` accepts a unique live agent name (e.g. `craft1`) or a pane id (`w1:pE`). It does
**not** accept terminal ids. Ids look like `w1`, `w1:t3`, `w1:pE`. They are opaque, not reused,
and change when a pane moves to another workspace. Most agents here have no `name`, so key on
`pane_id` (plus `terminal_id` to detect that the occupant was replaced).

Note: the read source uses an underscore on the wire (`recent_unwrapped`). The CLI spells it `recent-unwrapped`.

**`agent.list` response (live, trimmed to one entry):**

```json
{"id":"2","result":{"type":"agent_list","agents":[{
  "terminal_id":"term_65eec5a6a709412",
  "name":"craft1",
  "agent":"claude",
  "terminal_title":"✳ Craft1 builder on Craft-lessons track",
  "terminal_title_stripped":"Craft1 builder on Craft-lessons track",
  "agent_status":"idle",
  "agent_session":{"source":"herdr:claude","agent":"claude","kind":"id",
                   "value":"5c2e8a41-7d3b-4f06-9b1e-2a6c4d8f0e93"},
  "workspace_id":"w1","tab_id":"w1:t3","pane_id":"w1:pE","focused":false,
  "state_change_seq":780,
  "cwd":"/home/you/code/photo-reel",
  "foreground_cwd":"/home/you/code/photo-reel",
  "revision":3}]}}
```

`AgentInfo` schema fields (required: `terminal_id, agent_status, workspace_id, tab_id, pane_id,
focused, revision`): `name?`, `agent?` (kind label, e.g. `claude`), `display_agent?`, `title?`,
`terminal_title?`, `terminal_title_stripped?`, `agent_session?`, `cwd?`, `foreground_cwd?`,
`state_change_seq` (default 0), `state_labels`, `tokens`, `interactive_ready`, `launch_pending`,
`screen_detection_skipped`. Missing optional fields are left out of the response, not set to null.

**Claude session id:** `agent_session.value`, where `kind` is `"id"` or `"path"`. herdr's
Claude SessionStart hook (`~/.claude/hooks/herdr-agent-state.sh`, wired in
`~/.claude/settings.json`) sends `pane.report_agent_session` with Claude's `session_id` and
`transcript_path`. The hook runs only on `SessionStart` (startup, resume, clear, compact,
fork), so **`agent_session` can be absent**. One live Claude agent (`w4:p1`, working) had no
`agent_session` field at all. The backend must handle a missing session id. The fallback is
`cwd` plus the newest transcript in `~/.claude/projects/<cwd-slug>/`. The id also changes after
`/clear`, `/compact` and fork, when the hook re-reports it.

**cwd:** `cwd` (pane cwd) and `foreground_cwd` (cwd of the foreground process). Both are optional.

**`agent.read` response (live):**

```json
{"id":"4","result":{"type":"pane_read","read":{"pane_id":"w1:pE","workspace_id":"w1",
  "tab_id":"w1:t3","source":"recent_unwrapped","format":"text",
  "text":"...✻ Worked for 3m 23s · done 3:35 PM ...\n❯ Put the Mail & calls cards ...",
  "revision":0,"truncated":true}}}
```

Read caveats from the docs: Claude renders in the alternate screen. For an **idle** recognized
agent, a `recent`/`recent_unwrapped` read with `lines` greater than the screen height makes herdr
scroll the agent's UI with the mouse wheel to collect history, then restore the viewport.
While the agent is working, blocked or unknown, the same read returns `agent_not_idle`. Use
`visible` in those states. For full transcripts, reading Claude's JSONL
(`agent_session` path or id) is more reliable than scraping.

## 2. Events and subscriptions (push, no polling needed)

```json
→ {"id":"sub1","method":"events.subscribe","params":{"subscriptions":[
     {"type":"pane.agent_status_changed","pane_id":"w1:pE"},
     {"type":"pane.agent_status_changed","pane_id":"w1:pF","agent_status":"blocked"},
     {"type":"pane.agent_detected"},
     {"type":"pane.created"},{"type":"pane.closed"},{"type":"pane.updated"}]}}
← {"id":"sub1","result":{"type":"subscription_started"}}
← {"event":"pane.agent_status_changed","data":{...}}     (one JSON line per event, connection stays open)
```

Event envelope: `{"event": "<kind>", "data": {...}}`, with no `id`. Verified live with
`pane.output_matched`:
`{"event":"pane.output_matched","data":{"matched_line":"  3. yes","pane_id":"w4:p1","read":{...PaneReadResult...}}}`.

**`pane.agent_status_changed` needs a `pane_id`.** There is no global agent-status subscription:
`{"type":"pane.agent_status_changed"}` without `pane_id` fails with
`invalid_request: missing field pane_id`. An optional `agent_status` filter exists. Payload
(`PaneAgentStatusChangedEvent`):

```json
{"event":"pane.agent_status_changed",
 "data":{"pane_id":"w1:pE","workspace_id":"w1","agent_status":"blocked",
         "agent":"claude","display_agent":null,"title":null,"state_labels":{}}}
```

(Field set taken from the schema. See the "Live status event" note at the end for whether one was
observed.)

Recommended pattern for the backend:
1. Open a subscription connection with global `pane.created`, `pane.closed`, `pane.exited`,
   `pane.agent_detected` and `pane.updated`, plus one `pane.agent_status_changed` entry per known agent pane.
2. On a separate connection, call `agent.list` / `session.snapshot` to bootstrap.
3. When `pane.agent_detected`/`pane.created`/`pane.closed` arrives, re-list agents and
   **re-open** the subscription with the new pane set. The subscription can't be changed after
   it starts, and since the connection is one-request it can't take new requests.
4. If any referenced pane doesn't exist, the **whole** subscribe request is rejected and the
   connection closed (per docs). Re-list and retry.
5. Treat events as invalidation signals and re-read authoritative state with `agent.get`. There's no
   replay or sequence across a snapshot. `state_change_seq` on AgentInfo increases with each
   transition and is useful for dedup.

All subscription types (0.9.1): `workspace.{created,updated,metadata_updated,renamed,moved,reordered,closed,focused}`,
`worktree.{created,opened,removed}`, `tab.{created,closed,focused,renamed,moved}`,
`pane.{created,closed,updated,focused,moved,exited,agent_detected}` (global, no params),
`pane.output_matched` (`pane_id, source, match:{type:"substring"|"regex", value}, lines?, strip_ansi?`),
`pane.agent_status_changed` (`pane_id, agent_status?`), `pane.scroll_changed` (`pane_id`), `layout.updated`.

Lifecycle event payloads (`event` schema): `pane_agent_detected {pane_id, workspace_id, agent, final_status, released}`,
`pane_updated {pane: PaneInfo}` (PaneInfo includes `agent_status` and `agent_session`), `pane_closed {pane_id, workspace_id}`, etc.
Note the envelope `event` uses dotted names (`pane.output_matched`). The inner `EventData.type`
in the `event` schema uses snake case (`pane_agent_status_changed`).

Observed: `pane.output_matched` fired **once** per subscription (first match), then went quiet.
Treat it as one-shot.

Per the docs, `pane.updated` fires on terminal-title changes, but not for spinner-only changes
where `terminal_title_stripped` stays the same. So don't use it to detect status.

**`events.wait`** is a one-shot blocking wait: `{"match_event": {...EventMatch}, "timeout_ms"?}`
returns `{"type":"wait_matched","event":EventEnvelope}`. In 0.9.1 only agent-status matches work:
`{"event":"pane_agent_status_changed","pane_id":"w1:p1","agent_status":"idle"}`. Other kinds
return `unsupported_event_wait_match` (tested). It's simpler to use `agent.wait` for this.

**Reliability (0.9.1 vs 0.9.2+):** 0.9.2 added `events_lost`. A subscriber that falls behind
gets `{"id":"<sub id>","error":{"code":"events_lost",...}}` and the connection is closed. In 0.9.1,
events could be **silently dropped** during bursts (CHANGELOG #4178/#4225). Keep a periodic
`agent.list` reconcile (e.g. every 30-60 s and on every reconnect) as a backstop.

**Live terminal stream (CLI only, not in JSON schema):** `herdr terminal session observe <target> [--cols N --rows N]`
prints NDJSON `{"type":"terminal.frame","seq":1,"full":true,"width":80,"height":24,"encoding":"ansi","bytes":"<base64 ANSI>"}`
and finally `terminal.closed`. It's read-only, allows several observers, and was tested live.
`terminal session control` is the writable variant: it reads `terminal.input`/`resize`/`scroll`/`mouse`/`release`
from stdin and takes controller authority. These run over the internal protocol, so a Rust backend
would spawn the CLI as a subprocess rather than speak it directly.

## 3. `agent prompt` / `send-keys` mapping and errors

- `herdr agent prompt <t> "<text>" [--wait] [--until S]... [--timeout MS]` maps to
  `agent.prompt {"target","text","wait":{"until":[...],"timeout_ms":N}}`. The CLI uses request id
  `cli:agent:prompt` (seen in the server log). Leaving out `wait` gives fire-and-forget. Success:
  `{"type":"agent_prompted","agent":AgentInfo}`.
  - Behaviour: honors bracketed paste and writes text plus Enter as one ordered submission. Success
    means it was written, not that a turn started.
  - `agent_blocked`: the agent is at an approval or question UI. **Nothing is sent.**
  - With `wait`: if the agent started non-working and no `working`/`blocked` shows up within 5 s, the call returns
    `agent_prompt_stalled`. If the caller's timeout runs out first, it returns `timeout`. The default `until` is idle/done/blocked.
    Neither error proves the prompt wasn't delivered, so read before retrying.
  - Other codes seen in the binary: `empty_agent_prompt`, `agent_not_found`, `agent_not_ready`,
    `agent_not_running`, `agent_not_idle` (reads), `agent_send_keys_failed`, `invalid_request`, `invalid_params`, `not_found`, `timeout`.
- `herdr agent send-keys <t> k1 k2` maps to `agent.send_keys {"target","keys":["k1","k2"]}`. All
  keys are validated before any bytes are written (`unsupported key ...`). Key grammar: printable
  chars, `enter`, `esc`/`escape`, `tab`, `up`/`down`/..., `ctrl+c`, `control+j`, `alt+x`,
  `shift+tab`, `f1`, named punctuation like `minus`/`plus`. `prefix+` strings are not allowed.
  The target is resolved before the keys are checked: a bad target returns `agent_not_found` first (tested).
  Approving a Claude permission prompt would be e.g. `["enter"]` (default option) or `["1"]`/`["2"]`
  depending on the dialog, or `["esc"]` to reject. Read with `source:"visible"` first.
- For a prompt-like action that bypasses the blocked check, use `pane.send_input {"pane_id","text","keys":["enter"]}`.
  Use this with care.

## 4. Auth and permissions

- `srw------- you you ~/.config/herdr/herdr.sock`. The file mode (0600, owner only) is the
  only protection. There is **no token or handshake**, so any process running as your user has full
  control (prompts, keys, `server.stop`, `pane.close`). The backend must run as the same user, or
  get the socket through a proxy.
- Anything we expose remotely (phone over Tailscale) needs its own auth layer. The herdr socket
  gives full shell-equivalent control.
- The server log records `request_id` and `method` per request, but not prompt text. Don't put
  secrets in request ids.
- Managed panes get `HERDR_ENV=1`, `HERDR_SOCKET_PATH`, `HERDR_WORKSPACE_ID/TAB_ID/PANE_ID`.
  Our backend runs outside herdr, so it should use the default path or a config override.

## 5. Version stability

- `herdr api schema` reports `protocol: 22`, `schema_version: 1`. `ping` returns `version`,
  `protocol` and `capabilities`. **Call `ping` at startup and log or refuse on an unexpected protocol.**
- No method in the schema is marked unstable. Upstream says: "JSON API clients should ignore
  unknown fields and handle unsupported methods as normal errors." Deserialize with
  `#[serde(default)]` and no `deny_unknown_fields`. Treat `result.type` tags we don't know as non-fatal.
- Upstream changes 0.9.1 to 0.9.5 that matter here:
  - 0.9.2: subscription overruns now send `events_lost` and close the connection instead of silently dropping events.
    Error responses keep the original request id.
  - 0.9.2: agents can self-report a resume command. "First task counts as done" changes to done semantics.
  - 0.9.4: `pane.graphics.*` removed (`unknown_method`). We don't use it.
  - 0.9.5: Claude Code question dialogs show as `blocked` in **named** sessions (a bug fix). On 0.9.1 a
    question may not show as blocked when running in a named session.
  - 0.9.5 docs show the same core agent, pane and events method set and the same
    `pane.agent_status_changed` shape (pane_id required, optional agent_status filter).
- Status detection for Claude is **screen-scraping** (manifest rules, see `agent.explain`; manifest
  version `2026.10.11.1` auto-updated remotely). The Claude hook reports only the session id, not
  state. Status can be `unknown` or briefly wrong. `idle` vs `done` depends on the server's "seen"
  flag: `agent.focus`/`pane.focus` mark it seen, reads don't.
- `herdr status` shows client/server compatibility. After `herdr update` the server may still be
  the old version until it restarts.

## Live status event: not observed

I held a 3-minute subscription open with `pane.agent_status_changed` for all 7 agent panes, plus
global `pane.updated`, `pane.agent_detected`, `pane.created` and `pane.closed`. It got
`subscription_started` and then **no events**. No agent changed state in that window: the 6 idle
agents stayed idle and the one working agent kept working. The subscription itself works,
because the same mechanism delivered `pane.output_matched`. The exact payload of
`pane.agent_status_changed` is still only what the schema says. Check it in the first backend
spike by prompting a throwaway agent in a named test session (`herdr --session test`).
