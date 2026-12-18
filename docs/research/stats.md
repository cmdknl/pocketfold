# Numbers for the iPad overview (request 7)

Researched 2026-11-15 against Claude Code 2.1.319 and herdr 0.9.1. I scanned every transcript
under `~/.claude/projects` with a throwaway script: 106 session files and 50 subagent files, 1.3 GB,
105k records. Only record types, timestamps, tool names and permission fields were read, never
message text. Built on 2026-11-15 on the `backend-stats` branch, as proposed, with the changes noted
under Built.

## What the transcripts give

Each record that matters has a `timestamp` (UTC), a `sessionId`, a `cwd` and a `uuid`.

| Wanted | Source | Reliable? |
|---|---|---|
| Tool calls by name | `tool_use` blocks in `assistant` records | Yes. Count each block once, by `uuid` plus block id: 109 uuids appear in two files (a `continued-in` copy or a resume). |
| Activity per hour | The timestamps of those tool calls | Yes |
| Sessions per project | Session files whose first record's `cwd` ends in the project name | Yes, for what is still on disk (see Retention) |
| Minutes Claude worked | `system` / `turn_duration` records: `durationMs`, written when a turn ends | Yes. It leaves out time spent waiting on a prompt: in turns with a prompt, the gap between the turn's span and `durationMs` matches the wait. |
| Minutes it waited on a prompt | The turn's span (prompt to `turn_duration`) minus `durationMs` | Yes, per turn |
| Where in the turn it waited | From `tool_use` to its `tool_result`, when the result has `permissionDecision.source` `user_temporary` or `user_reject` (you answered a prompt). Also every `AskUserQuestion`. | Approximate. The interval also includes the tool's own run time after you said yes. |
| Working intervals | From the prompt to the `turn_duration` record, with the waits cut out | Yes. For the 6% of turns without a `turn_duration` (interrupted with Esc, or still running), from the prompt to the turn's last record. |
| First and last activity | The earliest and latest timestamp | Yes |

What counts as a turn: a `user` record that isn't a `tool_result`, with `turnOrigin` `human`, `peer` or
`task_notification`, and `isMeta` not set. There were 1,487 of them, and 1,383 have a
`turn_duration` record.

Subagents (Task/Agent) write their own files under `<session>/subagents/`. I propose counting
their tool calls in the session's tool mix. Their time is already inside the parent turn's
`durationMs`, so it isn't added twice.

## What the backend already observes

- **Status changes from herdr** (working, idle, blocked): through events, and a reconcile every
  5 s. This gives "waiting now", and when it started.
- **Its own requests:** prompt, respond, images, start, close. These are the only way to know what
  came from the phone. herdr types the keys, so the transcript looks the same as typing on the PC.

The backend timestamps none of these yet. Phone counts start at zero when the build lands.

## Proposed `GET /v0/stats`

The backend computes everything in the PC's local time zone, from `/etc/localtime`. Here that is
`Europe/Amsterdam`. "Today" is local midnight to now. The 24 hourly values are local clock hours;
on the two DST days, the repeated or missing hour is folded into its neighbour. All times are
RFC 3339 UTC strings, like `last_activity` in `/v0/agents`.

```json
{
  "generated_at": "2026-11-15T09:30:00Z",
  "time_zone": "Europe/Amsterdam",
  "today": "2026-11-15",
  "data_since": "2026-10-25T12:39:03Z",
  "observed_since": "2026-11-15T08:00:00Z",

  "projects": [{
    "project": "pocketfold",
    "today": {
      "tool_calls": {"Bash": 41, "Edit": 12, "Read": 30},
      "hourly": [0, 0, 0, 0, 0, 0, 0, 0, 12, 31, …],
      "worked_minutes": 83,
      "waited_minutes": 6,
      "prompts": 9
    },
    "all_time": {
      "sessions": 14,
      "tool_calls": 2210,
      "first_activity": "2026-11-01T10:02:11Z",
      "last_activity": "2026-11-15T09:20:01Z",
      "best_day": {"date": "2026-11-10", "tool_calls": 412}
    }
  }],

  "sessions": [{
    "session_id": "75e0412b-…",
    "agent": "term_…",
    "project": "pocketfold",
    "intervals": [
      {"kind": "working", "start": "…", "end": "…"},
      {"kind": "waiting", "start": "…", "end": null}
    ]
  }],

  "week": {
    "days": ["2026-11-09", "…", "2026-11-15"],
    "hourly": [[24 values], "… 7 rows"]
  },

  "phone": {
    "today":    {"prompts": 3, "answers": 5, "images": 1, "started": 1, "closed": 0, "quickest_answer_ms": 8400},
    "all_time": {"prompts": 40, "answers": 61, "images": 7, "started": 6, "closed": 4, "quickest_answer_ms": 6100,
                 "first_answer_at": "…", "first_image_at": "…"}
  },

  "records": {
    "busiest_day": {"date": "2026-11-10", "tool_calls": 980},
    "most_of_one_tool": {"date": "2026-11-10", "tool": "Bash", "count": 312},
    "longest_turn_minutes": {"date": "…", "minutes": 74},
    "most_working_at_once": {"at": "…", "count": 4}
  }
}
```

- **`projects`:** every project with activity on disk, named the way `/v0/agents` names it (the last
  folder of `cwd`). The app matches projects by that name and can hide those without a session in
  herdr.
- **`hourly`:** tool calls that started in each hour.
- **`sessions`:** today's sessions only, for the timeline. `agent` is set while the session is open
  in herdr, so a tap can open it. An open `waiting` interval (`end: null`) means it is waiting now.
  Its start comes from the pending `tool_use` timestamp, so it is right even when the wait began
  before the backend started.
- **`phone`:** the counts come from the backend's own requests.
  - `answers`: `/respond` calls.
  - `quickest_answer_ms`: from the backend first seeing the session blocked to the `/respond` call.
- **`records`:** gives the app what it needs for the medals: 100 Bash in a day, five working at
  once, a two-hour run, a night owl from `week` and the hourly values, and the first answer, first
  photo, an answer within 10 s and closing five sessions from `phone`.

**Cost:** the backend reads all transcripts once at startup in the background, and keeps per-file
totals with a read offset. After that it only reads appended bytes, the way chats already do. A
request does no file I/O. Lines whose type the stats don't use, such as `api-request-blob`, which is
most of the 1.3 GB, are skipped before JSON parsing.

## Kept across restarts

There is one small file, `~/.local/state/pocketfold/stats.json` (`$XDG_STATE_HOME` if set),
mode 600, written atomically (write to a temporary file, then rename) within 10 s of a change:

- the phone counters and `first_*` times (a few numbers)
- a daily rollup per project: date, tool calls, worked and waited seconds, new sessions. A day
  enters the rollup once it is over. From then on, the file is the source for that day and the
  transcripts are not.

The rollup is there because of retention (below). It is about 40 bytes per project per active day,
so tens of KB a year. It holds no text beyond project names.

## What isn't knowable

- **Retention:**
  - Claude Code deletes transcripts after 30 days (`cleanupPeriodDays`, not set here). The oldest
    record now is from 2026-10-25.
  - Without the rollup, "all-time" means the last 30 days.
  - With it, "all-time" means since the first stats build, plus the 30 days on disk at that moment.
  - Nothing older than that can be recovered. `data_since` says where the numbers start.
- **Phone or PC:** the transcript can't tell them apart, so phone counts start when the build
  lands. Earlier answers from the phone are lost.
- **Waits that left no result:**
  - A prompt dismissed with Esc ends the turn without a `tool_result`, so its wait isn't counted.
  - Blocked screens that aren't tool prompts (the folder trust dialog, login, pickers) are only
    seen live, by the backend. Before it started, they're not known at all.
- **Where a wait sits in a turn is approximate:** the interval includes the tool's run time after
  you said yes. The minute total per turn is exact.
- **Quickest answer:** accurate to about 1 s when herdr's status event arrives, and to 5 s at worst
  (the reconcile interval) when events are dropped.
- **Sessions outside herdr:** Claude Code in a plain terminal or an IDE writes to the same folder.
  These sessions are counted too, and older ones can't be told apart from herdr sessions.
- **Worktrees:** a session in `Event-Shop/.claude/worktrees/cart-fix` counts under the
  project `cart-fix`, matching `/v0/agents`. Folding worktrees into their parent would have
  to change both places.
- **Bad durations:** a few `turn_duration` records don't fit their turn. One is 20 h longer than
  the span: likely resumed sessions where the turn started in another file. Durations longer than
  the turn's span are capped to the span.

## Build notes

- A `stats` module in the transcript crate: a per-file scanner for counts and intervals, no text.
- The registry gets a `Stats` that holds the per-file totals, the live blocked-since times and the
  phone counters.
- New dependency: `jiff`, for the system time zone and DST-safe local days.
- Tests use fixture transcripts covering a turn with a permission wait, an `AskUserQuestion`, an
  interrupted turn, a duplicated uuid, a subagent file and a DST day.

## Built (2026-11-15)

Differences from the proposal:

- **Worktrees:** worktrees count for their folder, and `/v0/agents` has a new `worktree` field.
  Starting a session from the phone is unchanged: it looks up workspaces by folder and config
  key, not by an agent's project.
- **`all_time.tools`:** gives the tool mix over all time, for MOVES.
- **Sessions:** `sessions[].session_id` is optional, for a session open in herdr whose
  transcript isn't known.
- **Turns:** a turn counts on the day it ends, so a turn left at a permission prompt overnight
  puts its whole wait on the next day. The first run showed one: 14 hours in EventShop-api,
  waiting on Read prompts.
- **Freezing:** freezing is skipped when no transcripts were found, so a folder that can't be read
  at startup can't freeze empty days.
- **Not ready:** until the first scan is done, the endpoint answers 503 `stats_not_ready`.
- **Gaps:** if the backend is off for more than 30 days, the days in between are lost: they're
  frozen at the next start only if Claude Code still has their transcripts.

Measured against the real transcripts:

- **Cost:**
  - The first scan of 1.3 GB takes about 1.3 s.
  - Each check after that reads only what was added.
  - A request answers in under a millisecond.
  - The file was 17 KB after rolling up 18 days.
- **Live test on a second instance**, with its own state folder:
  - A permission prompt showed as a `waiting` interval with `end: null` from the second of the
    tool call.
  - Answered on the PC, the wait closed at the answer.
  - Answered through `/respond`, it counted as a phone answer, with `quickest_answer_ms` 1938.
  - Prompts, starts and closes counted, and the saved file matched.
