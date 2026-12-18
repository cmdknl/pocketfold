# Claude Code transcript format (as observed, Claude Code 2.1.310)

Research date: 2026-10-30. Source: 52 main transcripts plus subagent transcripts under
`~/.claude/projects/` on this machine (largest about 5 MB). Everything below comes from real
files. Where something could not be verified, it says so. This format is internal and
undocumented, so the parser must be tolerant: ignore unknown `type`s and unknown fields, and
never fail on a bad line.

Examples are trimmed and redacted (`…`). Ids are shortened.

---

## 0. Where the files are

| Path | What |
|---|---|
| `~/.claude/projects/<enc-cwd>/<sessionId>.jsonl` | Main transcript. `enc-cwd` = cwd with `/` and `.` replaced by `-` (`/home/you/code/web-shop` -> `-home-you-code-web-shop`, `…/.claude/worktrees/x` -> `…--claude-worktrees-x`). Mode `0600`. The directory is `0700`. |
| `~/.claude/projects/<enc-cwd>/<sessionId>/subagents/agent-<agentId>.jsonl` | One file per subagent (Agent tool). All its records have `isSidechain:true` and `agentId`. **The parent's `sessionId` is reused.** |
| `…/subagents/agent-<agentId>.meta.json` | `{agentType, description, toolUseId, spawnDepth, …}`. `toolUseId` links back to the parent's `Agent` tool_use. |
| `~/.claude/sessions/<pid>.json` | **Live process registry**: `{pid, sessionId, cwd, kind:"interactive"|"bg", status:"idle"|"busy"|"shell", name, jobId?, messagingSocketPath, updatedAt}`. This is the best way to map a running process to its *current* session id. Do NOT read the `<pid>.*.key` files next to it. |
| `~/.claude/jobs/<short>/state.json`, `timeline.jsonl` | Background (`/bg`, daemon) jobs: `state` ("working"…), `detail` (one-line status text), `sessionId`, `resumeSessionId`, `linkScanPath/Offset`. |
| `~/.claude/daemon/roster.json` | Daemon workers. `dispatch.launch` shows `{"mode":"resume","sessionId":"<old .jsonl path>","fork":true}` for a backgrounded session. |

---

## 1. Record types

Each line is one JSON object with a `type`. Counts across all main files on this machine:

| type | count | Show in chat? | Notes |
|---|---|---|---|
| `assistant` | 9532 | **yes** | One line per **content block** (see §3). |
| `user` | 5811 | **partly** | Human prompts, tool results, meta and command records. See the filter in §1.2. |
| `attachment` | 4455 | no (mostly) | Context injected around a turn: system-reminders, env, date, memory, deferred tools, edited files, etc. Has `attachment.type`, plus `rendered` (the text actually sent) and `renderedRole`. **system-reminders now live here, not inside user message text.** |
| `system` | 751 | some | `subtype`: `turn_duration` (end of a turn, `durationMs`), `away_summary` (recap text), `compact_boundary`, `informational` (`level:"notice"`, for example "Compacted while idle…"), `local_command` (`/context` output and similar). |
| `api-request`, `api-request-blob`, `api-request-shape` | ~9000 | **never** | Raw API request logging. `api-request-blob` = content-addressed copies of request messages (`{hash, message}`). `api-request-shape` holds the **full system prompt**. These are ~30% of the bytes, so skip them early. |
| `file-history-snapshot`, `file-history-delta` | 700 | no | Checkpoints for /rewind. `messageId` = a user prompt uuid. Deltas carry file paths. |
| `last-prompt` | 1994 | no | `{lastPrompt, leafUuid}`. Some have `explicit:true` and an all-zero `leafUuid`, so don't rely on it. |
| `ai-title`, `agent-name` | | metadata | Session title. Rewritten many times; the last one wins. Same text as herdr's `terminal_title_stripped`. |
| `mode`, `permission-mode`, `atis-latch` | | metadata | Current mode (`permissionMode: "auto"` and so on). Repeated after every turn. |
| `cost-state` | | metadata | Cost and token totals. |
| `queue-operation` | 334 | no | `enqueue`/`dequeue` of queued input (task notifications, typed-while-busy). |
| `continued-in` | 1 | **important** | `{sessionId: old, continuedInSessionId: new}`. See §2.4. |
| `fork-context-ref` | 4 | no | In forked-subagent files: `{agentId, parentSessionId, parentLastUuid, contextLength}`. |
| `frame-link`, `artifact-*` | | no | Artifact links. |

The old `summary` type (`{type:"summary", summary, leafUuid}`) does **not** appear in 2.1.310
files. Titles now come from `ai-title`. Still accept it if it shows up.

### 1.1 Common fields on conversation records (`user`/`assistant`/`system`/`attachment`)

```
uuid, parentUuid (null at a root), isSidechain, timestamp (ISO, UTC), sessionId,
cwd, gitBranch, version, entrypoint ("cli"), userType, sessionKind ("bg" for daemon jobs),
session_id (snake_case! see §2.4), isMeta?
user only:      promptId, origin{kind:"human"|"peer"|"task-notification"}, promptSource
                ("typed"|"suggestion_accepted"|"system"|"queued"), turnOrigin, permissionMode,
                toolUseResult (structured tool output), sourceToolAssistantUUID,
                permissionDecision, isCompactSummary?, isVisibleInTranscriptOnly?
assistant only: message{id:"msg_…", model, content:[ONE block], stop_reason, usage},
                requestId, apiBlockIndex, thinkingDurationMs?, effort
```

### 1.2 Content blocks

`assistant.message.content` always has exactly 1 block (8798 of 8798 lines checked):

| block | count | UI |
|---|---|---|
| `text` | 1381 | bubble (markdown) |
| `tool_use` `{id, name, input}` | 4951 | compact "tool chip" (Bash command, Read path, Edit diff…). Bash dominates (3883). |
| `thinking` `{thinking, signature}` | 3200 | **95% have `thinking:""`** (only the signature is stored). Show "Thinking…" collapsed, or hide. |

`user.message.content` is a **string** (a typed prompt) or an **array**:

| block | UI |
|---|---|
| `tool_result {tool_use_id, content: string \| [text\|image\|tool_reference\|document], is_error?}` | attach to the matching tool chip (match on `tool_use_id`). Show it truncated or collapsed. |
| `text` | prompt text (multi-part prompts) |
| `image {source:{type:"base64", media_type, data}}` | thumbnail. Data is 200–300 KB of base64, so decode on demand. |

`toolUseResult` (top level, structured) is a richer form of the result: Bash
`{stdout, stderr, interrupted, isImage, …}`, Edit `{filePath, structuredPatch, originalFile, …}`,
WebFetch `{url, code, bytes, …}`, AskUserQuestion `{questions, answers}`. Use it for nice
rendering, but **`originalFile` is the full file contents**, so it is large and sensitive.

### 1.3 Show/hide filter for `user` records

Hide when any of these hold:
- `isMeta: true`. Seen as: `[Image: original WxH…]` notes, skill bodies (`Base directory for this skill…`), the `<local-command-caveat>` record, and `Another Claude session sent a message: <cross-session-message …>` (peer messages; maybe show these as a small system chip).
- `isCompactSummary: true` (and `isVisibleInTranscriptOnly: true`). This is the compaction summary text ("This session is being continued from a previous conversation…"). Render a "Conversation compacted" divider instead, with the summary optional and collapsed.
- The string starts with `<local-command-caveat>`, `<command-name>`, `<command-message>`, `<local-command-stdout>`, `<local-command-stderr>`. These are slash commands (`/exit`, `/context`…). Optionally render `/name` as a small chip.
- It starts with `<task-notification>` (`origin.kind:"task-notification"`). This is background task completion; show it as a system chip at most.
- `<bash-input>` / `<bash-stdout>` / `<bash-stderr>` = the user's `!` shell escape. Render it as a code block, or hide it.
- `[Request interrupted by user]` / `[Request interrupted by user for tool use]` → a small "interrupted" marker.
- Tool rejection: a tool_result containing `The user doesn't want to proceed with this tool use…` (also `toolUseResult:"User rejected tool use"`) → mark the chip "rejected".

Keep: typed prompts (`origin.kind:"human"`), including inline `<pasted_content id=…>` (collapse it).
All `attachment` and `api-*`/metadata types are hidden. Exceptions worth surfacing as tiny chips:
`attachment.type` `queued_command` (input queued while busy, including peer messages) and
`hook_system_message`. `system/away_summary` is a decent "recap" chip.

Redacted examples:

```json
{"type":"user","uuid":"60820d9b…","parentUuid":null,"isSidechain":false,"promptId":"e8ef…",
 "message":{"role":"user","content":"can you find any previous conversation … ?"},
 "origin":{"kind":"human"},"promptSource":"typed","permissionMode":"auto",
 "timestamp":"2026-10-26T21:37:45.589Z","sessionId":"3b8e2f60…","sessionKind":"bg","cwd":"/home/you/code/web-shop"}

{"type":"assistant","uuid":"98b77ba7…","parentUuid":"1330bb32…","requestId":"req_011CgRa4…","apiBlockIndex":0,
 "message":{"id":"msg_011CgRa4qX…","model":"claude-opus-5-5","role":"assistant",
            "content":[{"type":"thinking","thinking":"","signature":"CAQS…"}],
            "stop_reason":"tool_use","usage":{"output_tokens":250,…}}, "timestamp":"…:47.088Z"}
{"type":"assistant","uuid":"5dfb572b…","parentUuid":"98b77ba7…","apiBlockIndex":1,
 "message":{"id":"msg_011CgRa4qX…", "content":[{"type":"tool_use","id":"toolu_…","name":"Bash","input":{"command":"…"}}], …}}

{"type":"user","uuid":"…","parentUuid":"5dfb572b…","sourceToolAssistantUUID":"5dfb572b…",
 "message":{"role":"user","content":[{"tool_use_id":"toolu_…","type":"tool_result","content":"…"}]},
 "toolUseResult":{"stdout":"…","stderr":"","interrupted":false,"isImage":false},
 "permissionDecision":{"decision":"accept","source":"config","reasonType":"classifier"}}

{"type":"attachment","uuid":"…","parentUuid":"…","attachment":{"type":"date","date":"2026-10-26"},
 "rendered":[{"content":"<system-reminder>\nToday's date is 2026-10-26.\n</system-reminder>"}],"renderedRole":"system"}

{"type":"system","subtype":"turn_duration","durationMs":27770,"messageCount":37,"uuid":"…","parentUuid":"…","isMeta":false}
```

---

## 2. Reconstructing the visible conversation

### 2.1 The parentUuid graph is NOT a simple list

Every conversation record (user, assistant block, attachment, system) has its own `uuid`, and
`parentUuid` points at the previous record. Two kinds of branching show up in normal use:

1. **Parallel or sequential tool calls (very common: 338 cases).** Take an assistant message
   with blocks A (tool_use a) and B (tool_use b). B's parent is A. The tool_result for a has
   parent **A** (= `sourceToolAssistantUUID`), not B. The next turn hangs off the *last*
   tool_result. So if you walk back from the leaf, **the tool_results of all but the last tool
   call are not on the path.**
2. **Real branches: sibling user prompts with the same parent (8 cases).** Causes: /rewind or
   edit-and-resend, prompts submitted and abandoned (one session has 6 identical prompts
   submitted within 30 s with no reply, then `/exit`), and `!` bash-input duplicates. Only one
   sibling leads to the live leaf.

Recommended algorithm (per main file, ignoring `isSidechain:true`):

```
index all records with a uuid (first occurrence wins; uuids are unique within a file)
leaf  = last record in FILE ORDER that has a uuid and isSidechain=false
path  = walk leaf -> parentUuid … ; when parentUuid is null and the record is a
        system/compact_boundary, continue from its logicalParentUuid (see 2.2)
visible = records in path
        + every user tool_result record whose parentUuid / sourceToolAssistantUUID is in path
          (this picks up the off-path parallel tool results)
order   = file order (or path order), then group assistant blocks by message.id (§3)
apply the show/hide filter (§1.3)
```

A simpler alternative is "everything in file order, deduped by uuid". It also works for most
sessions, but it shows abandoned or rewound branches. Use it as a fallback if the walk hits a
missing parent (for example while the file is half-written).

Do not sort by `timestamp`. File order differs from timestamp order: assistant lines are
flushed after the tool result (see §3), and `api-request` lines interleave out of order.

### 2.2 Compaction

```json
{"type":"system","subtype":"compact_boundary","uuid":"6b807acf…","parentUuid":null,
 "logicalParentUuid":"ba196dcc…","content":"Conversation compacted",
 "compactMetadata":{"trigger":"auto","preTokens":227413,"postTokens":15962,
   "preservedSegment":{"headUuid":"d37d…","anchorUuid":"f081…","tailUuid":"ba19…"}, …}}
{"type":"user","uuid":"f081c503…","parentUuid":"6b807acf…","isCompactSummary":true,
 "isVisibleInTranscriptOnly":true,"message":{"content":"This session is being continued from a previous conversation … <summary>"}}
```

- The boundary has `parentUuid:null`, so it starts a **new root**. `logicalParentUuid` links
  to the pre-compaction tail. Old records stay in the file; nothing is deleted. 24 boundaries
  were seen (auto and idle compaction).
- For a chat UI you usually want the **full human history**. Bridge the boundary via
  `logicalParentUuid` and render a divider. Hide the summary message, or make it expandable.
- `preservedSegment` lists messages kept verbatim. They stay **in place before** the boundary
  and are not duplicated, so bridging does not double-render them.

### 2.3 Sidechains / subagents

In 2.1.310 subagent turns live in **separate files**
(`<session>/subagents/agent-<id>.jsonl`, `isSidechain:true`, same `sessionId` as the parent,
`agentId`). The parent only has the `Agent` tool_use and its result. Show subagents as a
collapsible chip and lazy-load the subagent file on tap (`meta.json.toolUseId` ↔ tool_use id).
`isSidechain:true` records were also counted inside main files (734 assistant). These are
older or forked-agent data. Skip them in the main view.

### 2.4 Session id changes (the "continued as a new id" gotcha)

What happened to `9a4d7c15…` → `3b8e2f60…` (in `-home-you-code-web-shop`):

- 2026-10-28 08:30Z: the session was **backgrounded** (`/bg` → daemon job). In
  `~/.claude/daemon/roster.json` the daemon's dispatch was
  `launch:{mode:"resume", sessionId:"…/9a4d7c15….jsonl", fork:true, restoresTranscript:true}`.
- The **old file gets a final marker**:
  `{"type":"continued-in","sessionId":"9a4d7c15…","continuedInSessionId":"3b8e2f60…","timestamp":"…"}`
- The **new file starts with a full copy of the old history**: the same `uuid`s (109 of 112
  shared) and the same timestamps from 10-26, but `sessionId` is rewritten to the new id.
  Copied records keep **`session_id` (snake_case) = the old id**, and new records have
  `session_id` = the new id. So `session_id ≠ sessionId` on a record means "inherited from
  session X".
- Later (10-30) the user ran a plain resume of the *old* id in a herdr pane. That **appended to
  the old file** (`/exit` lines after `continued-in`) and showed "not the full conversation",
  because the old file stops at the fork point.

Detection rules for the backend:
1. When you open `<id>.jsonl`, scan for a `continued-in` record. If found, follow
   `continuedInSessionId` (recursively, same project dir) and treat the newest file as the
   live one. Show "continued in another session" if the user opens the old one.
2. A newly appearing file whose first conversation records have `session_id` ≠ its filename is
   a continuation. Its back-link is that `session_id` value.
3. Because history is copied, **never merge old and new files**. Display the newest file
   alone; it already contains the old messages.
4. A plain `claude --resume <id>` (interactive) kept the **same id and file** here. Forks
   (`--fork-session`, /bg, the SessionStart `fork` source) create new ids. Not every fork
   writes `continued-in`; only the bg path was observed. For other forks, rule 2 plus
   `~/.claude/sessions/<pid>.json` is the reliable source.

### 2.5 How herdr's session id relates

- herdr gets the id from its Claude hook `~/.claude/hooks/herdr-agent-state.sh`, which
  only fires on **SessionStart** (`startup|resume|clear|compact|fork`). The hook sends
  `pane.report_agent_session {agent_session_id, agent_session_path (= transcript_path)}`.
  `herdr agent list` exposes `agent_session.value` (= `<sessionId>`, which equals the
  `.jsonl` basename for all 6 panes checked). The path is not in the CLI output.
- **Gotcha seen right now:** pane `w4:p1` (cwd Setup, `agent_status:"working"`) has **no
  `agent_session` at all**. It is attached to the daemon-run bg job `3b8e2f60`, and that
  process (PID 1304003, `kind:"bg"`) does not run inside the pane's env, so herdr's hook never
  reported it. Also, after `/clear` or a fork herdr gets the new id only if SessionStart fires
  in the pane process.
- Robust mapping: prefer herdr's `agent_session.value`, then **check it**:
  (a) the file exists, (b) it has no `continued-in` (follow the link if it does), (c) there is
  a matching `~/.claude/sessions/*.json` with `status` ≠ dead. Fallback when herdr has no
  session: match the pane's `cwd` against `~/.claude/sessions/*.json` (`cwd`, `updatedAt`,
  `kind`, `name` ≈ herdr `terminal_title_stripped`). Or use the most recently modified
  `.jsonl` in `projects/<enc(cwd)>/`, which is weak when several sessions share a cwd (common
  here: 5 panes in photo-reel).

---

## 3. Streaming and write behavior

- **No token-level streaming in the file.** Each assistant *content block* is one line with
  its own `uuid`, chained by `parentUuid`, and sharing `message.id`, `requestId`, and the final
  `usage`/`stop_reason`. `apiBlockIndex` = the block index (0, 1, 2…). No line ever repeats or
  extends an earlier block: 3377 message ids span more than one line, but every line has
  exactly 1 block.
- **Merge rule:** group consecutive assistant lines by `message.id`, order by `apiBlockIndex`,
  and dedupe by `uuid`. Render one bubble per `message.id`, or per text block with tool chips
  in between. Several API calls in one turn give several message ids; group them into one
  "assistant turn" until the next human prompt or `system/turn_duration`.
- **Assistant lines are flushed late:** the batch of lines for a model response is written
  **after its tools finish**, together with the tool_result. This was verified live: while a
  Bash tool was running, its own tool_use was not yet in this agent's transcript. And for an
  AskUserQuestion, the thinking and tool_use lines (ts 15:31:20) land right before the answer
  tool_result (ts 15:32:26), after an `api-request` stamped 15:32:26. User prompts, by
  contrast, are written immediately on submit. Consequences:
  - The transcript lags the screen by one "model step". During a long tool run (or a pending
    prompt) the phone sees nothing new. Use herdr `agent_status` /
    `~/.claude/sessions/<pid>.json.status` / `~/.claude/jobs/<id>/state.json.detail` for a
    "working…" indicator.
  - Writes come in bursts of several lines, and the last line may be partial while being written.
- **Tailing strategy (Rust):**
  1. Keep per-file `{offset, inode, size, partial_line_buf}`. On open, do the initial parse
     *once*, streaming. Skip `api-request*` lines cheaply: check the `"type":"api-request`
     prefix before full JSON parsing, because these lines are large.
  2. Watch the **project directory** with inotify (`notify` crate), not just the file:
     `IN_MODIFY` for appends, `IN_CREATE` for new session files (continuations, `/clear`),
     plus `<session>/subagents/` for subagents. Debounce about 50–100 ms.
  3. On modify: `seek(offset)`, read to EOF, split on `\n`, keep the trailing fragment in
     `partial_line_buf`, parse whole lines, advance `offset` by the bytes consumed.
  4. If `size < offset` or the inode changed, the file was truncated or replaced, so reparse
     from 0. The files were append-only in every observed case, but be defensive.
  5. Apply new records incrementally to the in-memory graph (uuid map + children). Usually the
     leaf just extends. When a new user record's parent is not the current leaf, a branch
     happened (rewind or edit), so recompute the visible path and send a "reset" to the client.
  6. Push diffs to the app keyed by `uuid` (or `message.id` for bubbles) so the client can
     upsert idempotently.
  7. Also re-read metadata records as they arrive (`ai-title` for the title,
     `permission-mode`, `continued-in` for switching files).

---

## 4. Pending permission prompts / AskUserQuestion

- **Not in the transcript while pending.** The assistant's `tool_use` line is only written
  once the tool resolves (see §3), so a pending permission dialog or an open AskUserQuestion
  leaves **no trace** in the JSONL. They exist only on screen (and in herdr's
  `agent_status`; the status values for "waiting for permission" were not verified).
  `~/.claude/sessions/<pid>.json` `status` values seen: `idle`, `busy`, `shell`. Other values
  may exist.
- After resolution:
  - Permission: the tool_result user record carries `permissionDecision`, for example
    `{"decision":"accept","source":"user_temporary","grantScope":"once"}` (a human approved
    it), `{"decision":"accept","source":"config","reasonType":"classifier"|"mode"|"rule"}`
    (auto), `{"decision":"reject","source":"user_reject"}`, or
    `{"decision":"reject","source":"config","reasonType":"classifier"|"safetyCheck"}`. A
    rejected call's tool_result text is `The user doesn't want to proceed with this tool use. The tool use was rejected…`.
  - AskUserQuestion: `tool_use.input = {questions:[{question, header, multiSelect, options:[{label, description}]}]}`.
    The result has `content: "The user answered: \"<question>\"=\"<answer>\". …"` and
    `toolUseResult = {questions, answers:{<question>: <answer>}}`, with `permissionDecision.source:"user_temporary"`.
- So to show or answer prompts on the phone you need the **screen** (herdr pane output /
  `pane read`) or a Claude Code hook (`PermissionRequest`/`Notification`/`PreToolUse` hooks
  receive the tool name and input before execution). The transcript alone cannot do it.

---

## 5. Sensitive data (security design input)

- Transcripts contain **everything**: full tool outputs (Bash stdout/stderr, file contents via
  Read, `toolUseResult.originalFile` with full pre-edit files), pasted content, base64
  screenshots, environment details (paths, hostnames, kernel cmdline with partition UUIDs),
  memory/CLAUDE.md contents (in `attachment.rendered`), `credential_org` attachments
  (`organizationUuid`), and the full system prompt (`api-request-shape`).
- A quick regex count over this machine's transcripts (values not printed) found hits for
  `BEGIN … PRIVATE KEY` (1 file), `password|secret|token = …`-style strings (7 files),
  `postgres://user:pass@` connection strings (3 files), and `AKIA…` patterns (11 files, many
  likely false positives inside base64 images). **Assume transcripts contain live secrets.**
- Recommendations:
  - Never ship raw lines to the phone. Project to a minimal render model (text, tool name plus
    a short input summary, truncated result) on the server.
  - Drop `api-request*`, `attachment`, `file-history-*`, `cost-state`, `toolUseResult.originalFile`,
    and `thinking.signature`. Send images and full tool output only on explicit tap, over the
    authenticated channel.
  - Optionally run a server-side secret redactor (gitleaks-style patterns) on tool results
    before sending. Do not cache full transcripts on the device, or keep them in the iOS
    Data Protection "complete" class.
  - Files are `0600` and the dir is `0700`. The backend must run as the same user, read-only.
    Never write to `~/.claude`.
  - Don't log transcript content in backend logs. Don't put it in push notification payloads
    (APNs passes through Apple); send "Claude needs input in <pane>" only.
  - Don't read `~/.claude/sessions/*.key`, `~/.claude/daemon/control.key`, or `daemon/auth`.
