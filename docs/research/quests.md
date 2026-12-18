# Quests on the backend (request 8)

Researched 2026-11-16 against herdr 0.9.1 and Claude Code 2.1.319, and built the same day on the
`backend-quests` branch, with the changes noted under Built. See `docs/quests.md` for the idea and
`docs/mockups/quests.html` for the app.

## What herdr and Claude Code give

- **Layout:**
  - `tab.create` (workspace, cwd, label, env) gives a tab and its root pane.
  - `pane.split` (pane, direction, cwd, env, no-focus) adds panes to that tab.
  - Closing the last pane closes the tab.
  - So one tab per quest works: the leader in the root pane, members split off it.
- **Starting:** `agent.start` takes a name and Claude's arguments, as sessions from the phone
  already do. Arguments that matter here:
  - `--session-id <uuid>`: the backend picks the session id, so it knows each member's
    transcript from the start, and stats per quest come free.
  - `--append-system-prompt-file`: the role prompt, from a file, so no long multi-line text
    goes through the shell.
  - `--mcp-config <json>`: the leader's quest tools (below).
  - `--name`: the display name, for example `STRATEGIST · Party on iPhone`.
  - `--disallowedTools`.
- **Names:** herdr agent names (`[a-z][a-z0-9_-]{0,31}`) stay with the pane's occupant. The backend
  names quest members `q<quest>-<n>` (`q7-1`), so after a restart it can find them again.
- **Prompting and reading:** `agent.prompt` refuses an agent that is blocked (`agent_blocked`).
  So a leader prompting through the backend can never type into a member's permission prompt.
  Reading goes through the transcript render model the app already uses: it is redacted, which
  the screen is not.

## Keeping the leader to its own quest

The leader runs in a herdr pane, so `HERDR_ENV=1` is set and the herdr socket is open to it. Any
process of the user can drive every pane through `herdr` in Bash. That can't be closed off
technically for a process running as the same user, so the proposal does two things:

1. **Quest tools instead of herdr:** the backend serves the leader a small MCP server. It speaks to
   members only by quest token, so it can only reach the members of its own quest.
2. **No herdr from Bash:** leader and members start with `--disallowedTools "Bash(herdr:*)"`, and
   their role prompt says to use the quest tools. A way around it (another shell command) would
   still be a Bash call, so in manual mode the user sees it as a prompt and can refuse.

**The MCP server:** HTTP, on its own loopback port (say 127.0.0.1:8744), separate from the phone
API, so `tailscale serve` is unchanged and none of it is reachable over the tailnet.
- Each quest gets a random token. The token is passed in the pane's environment (`pane.split` /
  `tab.create` `--env`) and read by the MCP config as `${POCKET_QUEST_TOKEN}`, so it isn't in `ps`.
- It is a few JSON-RPC methods (`initialize`, `tools/list`, `tools/call`), with no new crate.
- Claude Code expands `${VAR}` in `--mcp-config` headers (checked before building), so no stdio
  variant was needed.

**Leader tools:**

| Tool | Does | Asks the user? |
|---|---|---|
| `quest_status` | Members: role, status (working, waiting on the user, ready, gone), what a waiting one asks | no |
| `read_member(role, last)` | The member's last messages, from the redacted render model | no |
| `prompt_member(role, text)` | Submits a prompt. Refused while the member waits on the user. | no |
| `wait_members(roles, timeout_s ≤ 600)` | Returns once one of them is ready or waiting on the user | no |
| `start_members(brief)` | Starts every role that isn't running, with its role prompt plus the brief. Refused until the user pressed BRIEF OK. | no |
| `set_stage(stage, line)` | `review` or `done`, plus the progress line ("switch done, card list next") | no |

- These are pre-allowed for the leader (`--allowedTools mcp__quest__*`), so they don't each become
  a prompt. Each of them only does what the user could do from the phone, within the quest.
- There is no tool to answer a prompt or send keys. A member's permission prompt stays with the user.
- **BRIEF OK is a gate in the backend.** The app sends it as its own request, which sets the
  quest's stage to `underway` and submits the fixed prompt. Until then, `start_members` is refused,
  so the leader can't start the party on its own.

## Proposed API

```
POST   /v0/quests            {project, goal, roles: [{name, summary, leads}]}
                             → 201 {quest, leader: Agent}
GET    /v0/quests            → {quests: [Quest]}        (open ones, plus done ones from today)
POST   /v0/quests/{id}/brief-ok  → 200 {quest}           (stage → underway, fixed prompt to the leader)
DELETE /v0/quests/{id}       → 204                      (closes every member; quest stays listed as done)
POST   /v0/agents/{id}/prompt {text, images, direct: true}  (required for a quest member that doesn't lead)
```

```json
{
  "id": "q7",
  "project": "pocketfold",
  "goal": "Party on iPhone",
  "stage": "underway",
  "line": "switch done, card list next",
  "created_at": "2026-11-16T08:40:00Z",
  "closed_at": null,
  "roles": [
    {"name": "STRATEGIST", "summary": "Leads. Works out the brief…", "leads": true,  "agent": "term_…", "state": "live"},
    {"name": "BUILDER",    "summary": "Builds what the brief…",     "leads": false, "agent": "term_…", "state": "live"},
    {"name": "REVIEWER",   "summary": "Reviews…",                   "leads": false, "agent": null,     "state": "not_started"}
  ],
  "stats": {"tool_calls": 84, "worked_minutes": 27, "waited_minutes": 2}
}
```

- **On `/v0/agents`:** `quest: {id, goal, stage}` and `role: {name, leads}`, both optional. The app
  can group by these alone, or use `GET /v0/quests` for roles that aren't running (dimmed members).
- **Stages:**
  - `party` isn't used by the backend: the form is all app-side.
  - It starts at `brief`, moves to `underway` at BRIEF OK, and to `review` and `done` by the leader.
  - Closing the quest sets `done` too.
- **`role.state`:** `not_started`, `live` or `gone` (its pane closed or Claude exited).
- **Start:**
  - Checks the project allowlist, then opens one tab labelled `⚑ <goal>` (shortened) in the
    project's workspace, as a normal start does.
  - Starts only the leader, in manual mode, with a role prompt built from the goal, its summary,
    the other roles with their summaries, the quest tools, and the rules: brief first, no worktree
    or branch unless the user agrees, never answer for the user.
  - Uses the same start lock as `POST /v0/agents`.
- **Members:**
  - Split into the quest's tab: right of the leader, then stacked down.
  - Manual mode, the same cwd as the leader, `Bash(herdr:*)` disallowed.
  - Their first prompt is the brief.
  - **No worktree or branch is made by the backend.** If the brief needs a branch, the builder runs
    `git switch -c` itself. That is a Bash call, so the user sees it as a prompt.
- **Validation:**
  - 1 to 5 roles, exactly one with `leads`.
  - Names: unique, at most 16 characters.
  - Summaries: at most 300 characters.
  - Goal: at most 200 characters.
- **Errors:**
  - `project_not_found`.
  - `start_in_progress`.
  - `quest_not_found`.
  - `brief_not_agreed`: only for the leader's tool.
  - `member_needs_direct`: 409, a prompt to a member without `direct`.
- **Stats:** per quest, summed from the members' session ids (fixed at start) over the stats module's
  per-file totals: tool calls, worked and waited minutes since the quest started. That costs no
  extra file I/O.
- **Stream:** `agents_changed` already fires on starts and closes. A new `quests_changed` fires when
  a stage, line or role state changes.

## Kept across restarts

`~/.local/state/pocketfold/quests.json`, mode 600, written atomically.
- It holds, per quest: id, project, goal, roles (name, summary, leads), stage, line, token,
  created and closed times, and each member's herdr agent name and session id.
- Unlike `stats.json` it holds text the user wrote (goal and role summaries), and a token. That is
  needed so the app can show a quest after a restart.
- Quests that are done are pruned after 7 days.
- After a restart, members are found again by agent name, and the MCP port serves the tokens again.

## What isn't possible or isn't proposed

- **Hard isolation:** the leader is the same Unix user as everything else. Bash, or any other
  local path to herdr, prompts in manual mode, but the user has to read the prompt.
- **Members don't talk to each other** or to the leader on their own. The leader reads and prompts
  them, as the iOS session did by hand. If members should report back without being asked, a later
  step could tell the leader "BUILDER is ready" when a member goes from working to ready while the
  leader is idle. It isn't proposed now, because it puts turns in the leader's chat the user didn't
  ask for.
- **Moving the panes in herdr by hand** keeps them in the quest (the agent name moves with them).
  A member closed in herdr shows as `gone`, and `start_members` can start it again.
- **A quest started on the PC** (outside Pocket) isn't a quest. Only `POST /v0/quests` makes one.

## Decided (2026-11-16)

The user's answers to the open questions below: 1 yes, 2 yes (enforced in the backend), 3 yes,
4 yes, built now.


1. The leader's quest tools run without a prompt each time. Is that OK, or should `prompt_member`
   ask, at the cost of a prompt for every instruction?
2. `direct: true` for prompts to members: the backend enforces "read-only by default", not just the
   app. OK?
3. Is `quests.json` holding goals and role summaries OK (needed to show a quest after a restart)?
4. Should the backend tell the leader when a member is ready (see above), now or later?

## Built (2026-11-16)

Differences from the proposal:

- **Closed quests** stay in `GET /v0/quests` for 24 hours, not until midnight.
- **`set_stage`** also takes `underway`, so the leader can update the progress line along the way.
- **Labels:** the leader's prompts to members start with `[LEADER NAME] `, and the backend's notes
  to the leader start with `[quest] `, so both the sessions and the app can tell who wrote what.
- **Ready notes** (decision 4): when a member finishes a turn while its leader is idle, the leader
  gets `[quest] BUILDER is ready.` (several are joined into one note). A member the leader has just
  checked (`status`, `read_member`, `wait_members`, `prompt_member`) isn't announced again for 15 s.
  A member waiting on the user is never announced.
- **Short turns:** a turn of a second or two can begin and end between two reconciles, so herdr's
  `working` status events also count.
- **`wait_members`** reads statuses from herdr at each poll and needs two quiet polls in a row,
  because herdr can show a member as not working for a moment between two steps of a turn.
- **Quest stats** include the members' subagents.
- **Settings:** `quest_tools_listen` in the config (default `127.0.0.1:8744`, loopback only, its own
  port). Role prompts go in `$XDG_RUNTIME_DIR/pocketfold/quests/<agent>.md` (mode 600) and are
  deleted when the quest closes. Quests live in `$XDG_STATE_HOME/pocketfold/quests.json`.

Live test on a second instance (API on 8743, tools on 8745, its own state folder), with a quest in
pocketfold whose goal was to count Rust files and change nothing (LEAD and COUNTER):

- **Start:**
  - The leader started in manual mode in a new tab `⚑ Count the Rust source…`, with the session id
    the backend chose. herdr reported the same id.
  - It connected to the quest tools at startup (`initialize`, `tools/list`). Its command line shows
    `Bearer ${POCKET_QUEST_TOKEN}`, not the token.
- **Brief:** the leader drafted a brief and asked for BRIEF OK. Before that, `start_members` was
  refused. A second BRIEF OK answered 409 `wrong_stage`.
- **Underway:**
  - After BRIEF OK the leader called `start_members`, `set_stage`, `wait_members` and
    `read_member`.
  - COUNTER started in a pane split off the leader's, with the brief as its first prompt.
  - COUNTER had no Glob tool in this Claude Code build, so the leader brought the choice back to the
    user instead of deciding. After the user answered, the leader instructed COUNTER, read its
    report and posted the table.
- **Read-only:** a prompt to COUNTER without `direct` answered 409 `member_needs_direct`; with
  `direct: true` it went through.
- **Ready note:** after COUNTER answered a direct prompt in about a second, the idle leader got
  `[quest] COUNTER is ready.`
- **Restart:** after the backend restarted, `/v0/agents` showed both sessions with their quest and
  role again.
- **Close:** `DELETE` closed both panes and the tab. The roles showed `gone`, the stage `done`, the
  role prompt files were deleted, and the old token answered 401.
- **Not seen in the test:** a member's permission prompt reaching the user. COUNTER's `find` is a
  read-only command that Claude Code allows without asking, even in manual mode. Prompts reach the
  user through the existing pending and respond flow, which is unchanged.
