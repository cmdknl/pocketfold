# Starting a Claude session through herdr (request 3)

Researched 2026-11-02 against herdr 0.9.1 and Claude Code 2.1.310. Built as `POST /v0/agents` in
`crates/core/src/registry.rs`, which follows the corrections at the end of this note.

## Answer

Yes. It takes two calls: `tab.create` makes a pane in the right folder, then `agent.start` runs
Claude in it. `agent.start` never creates a pane or changes layout, and it needs a pane at its
shell prompt, so the first call is required.

```json
→ {"method":"tab.create","params":{"workspace_id":"w4","cwd":"/home/you/code/pocketfold","label":"pocket-probe","focus":false}}
← {"type":"tab_created","tab":{"tab_id":"w4:t4",...},"root_pane":{"pane_id":"w4:p6","terminal_id":"term_65f47b8f59073c","cwd":"/home/you/code/pocketfold",...}}

→ {"method":"agent.start","params":{"name":"pocketprobe","kind":"claude","pane_id":"w4:p6","args":["--permission-mode","default"],"timeout_ms":60000}}
← {"type":"agent_started","argv":["claude","--permission-mode","default"],"agent":{"agent_status":"idle","interactive_ready":true,"terminal_id":"term_65f47b8f59073c","agent_session":{"kind":"id","value":"6e58baa9-..."},...}}
```

The live run used the CLI equivalents (`herdr tab create`, `herdr agent start`); the JSON above is
built from the schema and the responses it printed.

## Params

| Method | Param | Notes |
|---|---|---|
| `tab.create` | `cwd` | **This picks the working directory.** The live pane reported it back as both `cwd` and `foreground_cwd`. |
| | `workspace_id` | Optional. Behaviour when left out was not tested. |
| | `label`, `focus`, `env` | `focus: false` keeps the desktop where it is. |
| `agent.start` | `name` | Required. `[a-z][a-z0-9_-]{0,31}`, unique among live agents. |
| | `kind` | Required, `claude`. herdr maps this to the executable, so the phone never supplies a command. |
| | `pane_id` | Required, `root_pane.pane_id` from `tab.create`. |
| | `args` | Passed to Claude after the kind's executable. |
| | `timeout_ms` | More than 3000, at most 300000. The default is 30000. |

Alternatives: `pane.split` and `workspace.create` also take `cwd`. A tab is the least disruptive to
an existing layout. `worktree.create` exists but was not looked at.

## How `agent.start` behaves over the socket

The CLI waits for readiness, and the socket does not. Traced on the raw socket:

| Time | Call | Result |
|---|---|---|
| 0.01 s | `agent.start`, straight after `tab.create` | `agent_pane_busy`: the shell isn't up yet |
| 0.26 s | `agent.start` again | Returns at once with `launch_pending: true`, even with `timeout_ms` set |
| 0.77 s | `agent.get` | `agent: "claude"`, status `unknown`, still pending |
| 4.03 s | `agent.get` | **Ready:** `interactive_ready: true`, status `idle` |
| 4.03 s | `agent.get`, in a folder Claude doesn't trust | **Dialog:** status `blocked`, still pending |

So a client has to retry `agent.start` on `agent_pane_busy`, then poll `agent.get` until
`interactive_ready` or `blocked`. Prompting earlier fails with `agent_not_ready`, and the agent isn't
in `agent.list` as `claude` at first.

## Dialogs at startup

- **Folder trust:** a new folder asks "Is this a project you created or one you trust?". Its choices
  have no numbers, so the phone can't accept it (`crates/core/fixtures/pending/trust-folder.txt`,
  with the path changed). The backend closes the tab and answers `409 project_not_ready`. Open the
  folder once in a terminal to accept it.
- **`--permission-mode bypassPermissions`** stops at a warning dialog too.

## Other findings

- `--permission-mode manual` works, and is what new sessions use. `default` works too.
- Without `workspace_id`, the one try landed in the focused workspace, so the first session from
  the phone (in Setup) opened among the pocketfold tabs. The backend now picks the workspace
  already working in that folder, else the workspace named after the project key (any case), else
  creates one with that name (`workspace.create`, then `tab.rename`, since its first tab is "1").
- `pane.close` closes the tab with its last pane, and the workspace with its last tab (tried on
  2026-11-09). Closing a session and cleaning up a failed start both use it.
- Claude writes its transcript only once it has a turn to record, so right after a start there is
  none. Messages for a session started from the phone are an empty list until it appears. Then
  the backend sends `messages_appended` with `after: null` and `agents_changed`.
- A dropped request must not interrupt the sequence, so it runs in its own task. Only one start runs
  at a time, and a second gets `409 start_in_progress`.

## Not tested

A first prompt passed in `args`, or `worktree.create`.
