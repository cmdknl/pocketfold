# API change requests from the iOS app

Changes the app would like from the backend. The backend is changed in the backend session; the
app works around each one until it lands.

## 1. `call_id` on `tool_call` and `tool_result`

**Why:** the chat shows a tool call and its result as one row. `tool_result` has no link to its
`tool_call`, so the app pairs them by order. That breaks when Claude runs tools in parallel (two
Bash calls in one assistant turn: both calls come first, then both results).

**Ask:** add `call_id: string` to both `MessageBody::ToolCall` and `MessageBody::ToolResult`, taken
from Claude Code's `tool_use.id` / `tool_result.tool_use_id`.

**Until then:** the app pairs each result with the oldest unpaired call that has the same `tool`.

**Status:** done on the `backend-next` branch, as an optional `call_id`. The app can drop its workaround
when `call_id` is present.
**App:** pairs on `call_id` when present and keeps the tool-and-order workaround when it is null.

## 2. (Nice to have) a short "what is asked" in `Pending`

**Why:** the home list shows what a waiting session wants ("wants Bash", "asks you") and the answer
screen leads with the request in large type. Today the app has to guess both from `screen`.

**Ask:** optional `kind` (`permission` | `question` | `other`), `tool` (e.g. `Bash`) and `subject`
(e.g. the command) on `Pending`, parsed server-side where possible.

**Until then:** the app shows the first non-empty lines of `screen`.

**Status:** done on the `backend-next` branch: optional `kind`, `tool` and `subject`. `tool` is set for
Bash, Write and Edit prompts only. All three are null when the screen could not be parsed.
**App:** home rows say "wants Bash" / "wants permission" / "asks you", and the answer screen shows
`subject` in large type. Both fall back to `screen` when the fields are null. With no options the
app offers only Dismiss. "Type something." and "Chat about this" stay disabled: both continue with
typing in the terminal.

## 3. (Next round) Start a new session from the phone

**Why:** today the app can only follow and steer sessions that already run in herdr.

**Ask:** first, research whether herdr's socket API can open a pane or tab and start `claude` in
it (not covered in `docs/research/herdr-api.md`). If it can, add an endpoint such as
`POST /v0/agents {project, prompt?}` where `project` is a key from a **fixed list of project
folders in the backend config**, never a free-text path. Starting processes from the phone is a
bigger capability than prompting, so the allowlist is the safety boundary.

**App side:** a "New session" action on home: pick a project, optionally type a first prompt.

**Status:** built on the `backend-sessions` branch. `GET /v0/projects` lists the
project keys and `POST /v0/agents {project, prompt?}` starts a session in manual mode. Projects are a
`[projects]` table in the backend config. See `docs/research/herdr-new-session.md`.

**App:** built: "+ New session" below the home list. See `docs/design.md` section 9.

**Follow-up (2026-11-09, `backend-close` branch):** a new session goes into the workspace already in
that folder, else the workspace named after the project, else a new workspace with that name. Before,
it landed in whichever workspace had focus. Messages for a just-started session are an empty list
instead of `404 no_transcript`.

## 4. (Next round) Permission mode: show it, and allow stricter only

**Why:** the app can do whatever the session's permission mode allows (for example, auto mode
writes files without asking). The phone should show which mode a session is in.

**Ask, step 1:** add the current permission mode to `Agent` (e.g. `permission_mode`:
`default` | `accept_edits` | `plan` | `auto` | `bypass` | `unknown`), read from the session's
screen or status line.

**Ask, step 2:** a `respond`-style action to switch mode (the Shift+Tab key server-side), allowed
**only toward stricter modes** (to `default` or `plan`). Loosening stays a terminal action, so a
lost phone can't widen what a session may do. The app uses the same pick-then-confirm flow.

**Not planned:** editing `settings.json` or allow rules from the phone.

**Status:** step 1 built on the `backend-sessions` branch as `permission_mode` on `Agent`: `manual`
(Claude Code's new name for default), `accept_edits`, `plan`, `auto` or `unknown`. There is no `bypass`
value: those sessions report `unknown`. Step 2 is not built. The app shows the mode in headers, and on home rows when it isn't
manual. See `docs/research/claude-permission-mode.md`. Some prompt options loosen the mode, such as "Yes, and switch to auto mode". Decided on 2026-11-02 to leave those
available on the phone, so the stricter-only rule covers only the mode-switch action in step 2.

## 5. Close a session from the phone

**Why:** a session started by mistake, or one that is finished, can only be closed on the PC.

**Status:** built on the `backend-close` branch: `DELETE /v0/agents/{id}` → 204 closes the session's
pane, and the tab with it if that was its last pane, so other panes in the tab stay. Any session can
be closed, not just ones started from the phone. Claude's transcript stays on disk and can be resumed
on the PC. `404 agent_not_found` when it is already gone.

**App side:** a "Close session" action in the chat, behind a confirmation: it ends Claude even mid-turn.

**App:** built: CLOSE in the chat header, with a confirmation. See `docs/design.md` section 9.

## 6. Send an image from the phone

**Why:** a screenshot or photo often says more than typing on a phone.

**Status:** built on the `backend-images` branch. `POST /v0/images` takes the raw image (PNG, JPEG,
GIF or WebP, at most 10 MB; no HEIC) and returns `{id}`. `POST /v0/agents/{id}/prompt` and
`POST /v0/agents` take `images: [id]` (at most 5), and the text may then be empty. Images are kept in
RAM on the PC and deleted once Claude has read them, when the session closes, or after a day (an hour
if never sent). Sessions started from the phone read them without asking; others show a Read prompt
(`tool: Read`, `subject`: the path). See `docs/research/images-from-phone.md`.

**App side:** a photo button in the composer; convert HEIC to JPEG and scale large photos down to
about 2000 px before upload, then send the prompt with the ids. In the chat, the user message ends
with `(Image: /run/user/…/uploads/<id>.<ext>)`, which could show as an image chip.

**App:** built. See `docs/design.md` section 12.

## 7. Numbers for the iPad overview

**Why:** the iPad gets an overview screen (`docs/design.md` section 14, mockups in
`docs/mockups/tower.html`). Its numbers have to be counted on the PC: counting on the phone would
mean downloading every transcript.

**Ask:** first research what can be derived reliably from the transcripts and from what the backend
already sees, then add something like `GET /v0/stats` returning counts and times only, never message
text:

- **Per project, today:** tool calls by tool name, activity per hour (24 values), minutes Claude
  worked, minutes it waited on a prompt.
- **Per project, all-time:** number of sessions, tool calls, first and last activity. "Best day"
  (most tool calls in one day), for the ACT bar.
- **Per session, today:** working intervals and waiting intervals (start and end), for the
  timeline. Waiting may only be knowable from what the backend observed live; say if so.
- **This week:** activity per hour per day (7 × 24).
- **From the phone:** answers sent, prompts sent, images sent, and the quickest answer (time from
  a prompt appearing to the phone's answer). The backend sees these requests; this needs a small
  counter file that survives restarts.
- "Today" in the PC's local time zone; say which.

**App side:** the Party overview by default, Tower and Timeline in Settings. Medals are computed in
the app from these counts. Until this lands, the app shows what `/v0/agents` gives and `—` elsewhere.

**Status:** built on the `backend-stats` branch: `GET /v0/stats` (schema `Stats` in
`docs/api/openapi.json`; research and limits in `docs/research/stats.md`).
- **Time zone and days:** `Europe/Amsterdam`, and `today` is the local date.
- **Not ready yet:** for a second or two after the backend starts it answers 503 `stats_not_ready`;
  try again.
- **Worktrees:** a Claude Code worktree now counts for its folder, in `/v0/agents` as well:
  `project` is `Event-Shop`, and the new field `worktree` is `cart-fix`. Show the
  worktree name where the session title alone isn't enough.
- **Sessions:** `sessions` lists today's sessions and every session open in herdr. `agent` is set
  while it is open. A `waiting` interval with `end: null` means it is waiting now.
- **Records:** `records` covers busiest day, most of one tool in a day, longest turn and most
  working at once.
- **Phone counts and their limits:**
  - `phone` counts start at zero with this build.
  - `quickest_answer_ms` is timed from the backend seeing the wait.
  - A session already waiting when the backend started isn't timed.
- **Turns** count on the day they end, so a turn left waiting overnight lands its whole wait on
  the next day.

## 8. Quests: a team of sessions steered as one unit

**Why:** see `docs/quests.md` (idea and decisions) and `docs/mockups/quests.html`. The user forms a
party from the phone, the leader works out the brief with them, then the leader starts and steers
the members.

**Ask:** first research how herdr can host a quest (one tab with a pane per member seems natural)
and how a leader session can prompt and read only its own members. Then propose the API before
building. Roughly:

- **Start:** `POST /v0/quests {project, goal, roles: [{name, summary, leads}]}`. Project from the
  allowlist. Starts only the leader, in manual mode, with a role prompt built from the goal, its
  summary, the other roles and how to start them. Returns the quest and the leader's agent id.
- **Members:** the leader starts the other roles once the user agrees the brief (the app sends a
  fixed "The brief is agreed. Start the party." prompt to the leader). Each member gets its role
  prompt plus the brief. Members start in manual mode.
- **Leader tools:** a way for the leader to prompt and read its members, limited to its own
  quest (for example a small CLI or MCP tool the backend provides). The leader never answers a
  member's permission prompt; those stay with the user.
- **On `/v0/agents`:** optional `quest: {id, goal, stage}` and `role: {name, leads}` per session.
  `stage` is one of `party | brief | underway | review | done`, set by the leader (a tool call or
  a status line it writes).
- **List:** `GET /v0/quests` with members and stage, if that's simpler than grouping agents.
- **Close:** `DELETE /v0/quests/{id}` closes every member.
- **Stats:** per-quest tool calls, worked and waited minutes, if cheap.

**Rules:** only allowlisted projects; sessions start in manual mode; nothing approves on the user's
behalf; no worktree or branch unless the brief says so and the user agreed.

**App side:** NEW QUEST form, quest box on home, leader chat with BRIEF OK, read-only members,
quest card in Party, on iPad and iPhone.

**Status:** built on the `backend-quests` branch (schemas `Quest`, `StartQuestRequest` and friends in
`docs/api/openapi.json`; research, design and the live test in `docs/research/quests.md`).
- **Endpoints:**
  - `POST /v0/quests` starts the leader only and returns `{quest, leader}`.
  - `GET /v0/quests` lists open quests, then those closed in the last 24 hours.
  - `POST /v0/quests/{id}/brief-ok` is BRIEF OK: it sends the fixed prompt and moves the stage to
    `underway`. The leader can't start members before this.
  - `DELETE /v0/quests/{id}` closes every member.
- **On `/v0/agents`:** optional `quest {id, goal, stage}` and `role {name, leads}`.
- **Stages:** `brief`, `underway`, `review`, `done`. There is no `party`: forming the party is
  app-side, and a started quest begins at `brief`. The leader sets `review` and `done` and the
  progress `line`; closing sets `done`.
- **Roles:** each has `state` `not_started`, `live` or `gone`, and `agent` while it is live.
- **Read-only members:** a prompt to a member that doesn't lead is refused with 409
  `member_needs_direct` unless the request has `"direct": true`. Send that only from the
  "Talk to BUILDER directly…" confirmation. Answering a member's permission prompt works as for
  any session.
- **Leader's messages to members** start with `[LEADER NAME] ` (for example `[STRATEGIST] Build
  the switch first`), so the app can label them as in the mock. The backend's own notes to the
  leader start with `[quest] ` (for example `[quest] BUILDER is ready.`).
- **Stats:** `quest.stats` gives tool calls and worked and waited minutes since the quest started,
  over all members and their subagents, updated about every 10 s.
- **Stream:** a new `quests_changed` event. Starts and closes also send `agents_changed`.

**App status (2026-11-16):** built against this API on the `quests` branch (`docs/design.md`
section 15; wire shape in `ios/PocketFold/API/Quests.swift`). Checked against `--demo`.

## 9. Who the 403 saw

**Why:** the guided first start tells the user "You're signed in as …" when the backend refuses
them, so they can see whether the phone's Tailscale is on the wrong account.

**Done (0.2.0):** the `forbidden` error has two optional fields: `login` (the Tailscale login the
request came with) and `reason`:

```json
{"code": "forbidden", "message": "This computer doesn't allow you@example.com.",
 "login": "you@example.com", "reason": "not_allowed"}
{"code": "forbidden", "message": "The request came without a Tailscale login; tagged devices have none.",
 "reason": "no_login"}
```

`login` is left out when there is none (a tagged device, a request not through `tailscale
serve`, or a login Tailscale had to encode). Nothing is said about who is allowed. Older
backends send only `code` and `message`.
