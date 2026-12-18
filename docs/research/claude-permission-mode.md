# Reading and changing Claude Code's permission mode (request 4)

Researched 2026-11-02 against Claude Code 2.1.310 and herdr 0.9.1, on one idle throwaway session,
by sending keys and reading the screen through herdr. Reading the mode is built
(`crates/core/src/mode.rs`, `permission_mode` on `Agent`); changing it from the phone is not. All of
it is screen text from one Claude Code version, so expect it to change.

## Reading the mode

**The footer below the input box is the only live source, and it disappears during a prompt.**

| Footer text (start of line) | Mode |
|---|---|
| `⏸ manual mode on · ? for shortcuts` | manual (`default` in the transcript and CLI) |
| `⏵⏵ accept edits on (shift+tab to cycle)` | accept edits |
| `⏸ plan mode on (shift+tab to cycle)` | plan |
| `⏵⏵ auto mode on (shift+tab to cycle)` | auto |

To read it reliably:

- Use `agent.read` with `source: visible`.
- Only look **below the last solid `─` rule**, the input box's lower edge. The same words can appear
  in chat history above it.
- Match the start of the trimmed line. Don't anchor the end: the line grows while working
  (`⏸ plan mode on (shift+tab to cycle) · esc to interrupt`) and carries right-aligned text
  (`Update available! Run: ...`).
- Don't assume it is the last line. A row with only right-aligned text was seen below it.
- Anything else is `unknown`. That includes a **blocked** session, where the dialog replaces the
  footer. All the captured blocked screens lack it (`crates/core/fixtures/pending/`). The backend
  should keep the last mode it read and say when that is stale, or report `unknown`.

### The transcript is not enough

`permissionMode` on `user` records holds the mode **as of that prompt**, and `permission-mode`
records also exist. Neither moves on a mode change: after two Shift+Tab presses with no prompt,
the transcript had no new record. Worse, a prompt sent in plan mode got `permissionMode: "plan"` on
its user line while the newest `permission-mode` record still said `default`. So only the user lines
are usable, and only as a fallback for "the mode at the last prompt". `~/.claude/sessions/<pid>.json`
has no mode field.

## Changing the mode

### Shift+Tab: one direction only

`agent.send_keys` with `shift+tab` works. Each press moves one step **forward** around a fixed loop.
Seven presses went round it almost twice, in this order every time:

```
manual → accept edits → plan → auto → manual
```

No reverse key was found (none was tried beyond Shift+Tab). So every switch goes forward, which
sets the cost of going stricter:

| From → to | Presses | Passes through |
|---|---|---|
| auto → manual | 1 | nothing |
| accept edits → plan | 1 | nothing |
| auto → plan | 3 | manual, accept edits |
| plan → manual | 2 | **auto** |
| manual → plan | 2 | accept edits (or use `/plan`, below) |
| accept edits → manual | 3 | plan, **auto** |

Three of these pass through a looser mode for a moment, and two pass through auto. On a working
session a tool call could land in that window. Any "stricter only" action should therefore only run
while the session is idle or done, read the footer after each press, and stop on a surprise.

**Never send Shift+Tab to a blocked session.** It does not change the mode there, it edits the
prompt. On the Bash prompt, option 1 changed from `Yes` to `Yes, and tell Claude what to do next`,
and `Tab to amend` left the footer. Status stayed `blocked`. It also changes the screen, and so the
fingerprint.

### It is not the only way

- **`/plan`** typed as a prompt (`agent.prompt`) went straight from manual to plan with no
  in-between mode (`Enabled plan mode`). Sent again, it stayed put (`Already in plan mode`). This is
  the better route to plan. It was only tried while idle.
- **`--permission-mode <mode>`** at launch sets the starting mode (see
  `docs/research/herdr-new-session.md`).
- **The prompts themselves can loosen the mode.** See below.

## Prompt options already loosen the mode from the phone

Request 4 says loosening stays a terminal action, so a lost phone can't widen what a session may
do. **Today it can**, because these are ordinary numbered options and the app can send them:

| Prompt | Option | Effect |
|---|---|---|
| Bash | `Yes, and switch to auto mode · ...` | to auto |
| Bash | `Yes, and allow access to <dir> and <command> commands` | adds allow rules |
| Create / Edit file | `Yes, and switch to accept edits (...)` | to accept edits |
| Plan approval | `Yes, and use auto mode` (**option 1**) | to auto |

Their numbers vary between prompts, so a fixed number can't be blocked. Closing this would need a
label match on the server (refuse the option in `respond`) or on the app (disable it), and a label
match fails open if Claude Code rewords it.

**Decision (2026-11-02): leave it as is.** The phone can pick these options, as the terminal can.

## Not tested

- **Bypass and `dontAsk` footers.** Both are real CLI values, but their footer text and place in the
  loop are unknown. `--permission-mode bypassPermissions` stops at a warning dialog at launch, which
  was not accepted. Further probing was refused by Claude Code's own safety check, since it means
  launching agents with permission checks off. So `bypass` is not in the enum, and those sessions
  report `unknown`, never a safe mode.
- Narrow panes, where the footer may be cut off.
- `claude attach` clients.
- `/plan` on a working session.
- Leaving plan or auto with a slash command.
