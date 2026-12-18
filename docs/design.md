# Pocket Fold iOS: design

Decisions from the design session on 2026-10-30 and 2026-10-31.

Status: **v1 is an experiment.** Sections 1–3 are agreed. Sections 4–7 are provisional: the
recommended answer, to be revisited after living with the app for a while.

Goals, in order of tie-breaking: security, usability, simplicity. Tap-first, one-handed on an iPhone
Pro Max, no keyboard chords, no terminal-style input.

## 0. Core jobs

In order of frequency:

1. **Triage:** does anything need me? Waiting (`blocked`) sessions are the only urgent thing.
2. **Unblock:** answer a waiting session's permission prompt or question, fast and safely.
3. **Catch up:** read what a session did, as a chat.
4. **Steer:** send a prompt to an idle session.
5. **Stay live** while the app is open, and never show stale data as current.

Plus a one-time job: connect to the backend host on first launch.

Out of scope for v1: push notifications, agents other than Claude Code, starting or stopping
sessions, arbitrary key or terminal input, offline cache.

`idle` and `done` are treated alike and shown as **Ready**.

## 1. Direction: Handheld

A late-90s Japanese handheld look, kept minimal: a dot-matrix display face, double-bordered text
boxes, a `▶` menu cursor, inverted rows for emphasis. Original artwork only; no characters, logos or
assets from existing games.

- **Display font:** DotGothic16 (OFL) for the interface and message text.
- **Code font:** JetBrains Mono (OFL) for commands, paths, project names and tool output.
- Both are bundled with the app. Nothing loads from the network.
- Fixed type scale; message text follows Dynamic Type.
- No emoji. Icons are simple glyphs (`!` `?` `…` `z` `-` `▶` `◀`) or stroke SVG.

## 2. Colour

Every screen is built from eight tokens plus an accent trio:

| Token | Role |
|---|---|
| `bg` | screen background |
| `panel` | box and row fill |
| `border` | double borders |
| `fg` | main text, inverted fills |
| `muted` | secondary text |
| `rule` | dividers |
| `hi` | code highlight |
| `sel` | selected row |
| `acc` / `onAcc` / `accMuted` | **"needs you" only** |

**Red (the accent) means one thing: a session needs you.** Errors, failed tests and failed tools use
the inverted `fg` style, never the accent.

**Default theme: Grey brick + red LED.** It follows the system appearance (dark and light).

| | bg | panel | border | fg | muted | rule | hi | sel | acc | onAcc | accMuted |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Grey brick dark | `#141517` | `#1F2023` | `#6E7076` | `#E4E2D8` | `#A5A49C` | `#33353A` | `#FFFFFF` | `#2B2D31` | `#F2584A` | `#160806` | `#4A1712` |
| Grey brick light | `#E9E7E0` | `#F5F4EF` | `#7C7E83` | `#1C1D20` | `#55565B` | `#CFCDC6` | `#000000` | `#E0DED6` | `#C8352A` | `#FFFFFF` | `#FFE1DC` |

**Theme options** (Settings), dark only. Picking one overrides the system appearance:

| | bg | panel | border | fg | muted | rule | hi | sel | acc | onAcc | accMuted |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Olive LCD + amber | `#0D1A0F` | `#142817` | `#5E8A34` | `#CFE3A0` | `#8FB06A` | `#2F4F24` | `#E6F2C4` | `#1E3A1F` | `#F0B44C` | `#1A1205` | `#4A3510` |
| Amber backlight + coral | `#110C06` | `#1C150B` | `#8C6A2B` | `#FFD58A` | `#C9A25E` | `#3A2C15` | `#FFE9BF` | `#2A1F0F` | `#FF6F4D` | `#1A0703` | `#5A1D0E` |
| Catppuccin Mocha | `#181825` | `#1E1E2E` | `#6C7086` | `#CDD6F4` | `#A6ADC8` | `#313244` | `#89DCEB` | `#313244` | `#F38BA8` | `#11111B` | `#5A2638` |

Considered and dropped: Grape + yellow, Clear blue + orange, Tokyo Night.

## 3. Home screen (agreed)

A chat-app list, not a grouped board.

- **Order:** waiting, then working, then ready, then unknown/no-history (dimmed). Within waiting, the
  longest-waiting first. Elsewhere, most recent activity first. Re-sorting never happens under a
  finger: changes apply on the next refresh, not mid-tap.
- **Group labels:** small labels with counts (`WAITING 2`, `WORKING 2`, `READY 3`). No cards.
- **Rows:** status glyph, title, project (mono), time since last activity. Waiting rows are drawn in
  the accent and say what is asked ("wants Bash", "asks you"), from one `/pending` call each. No
  message previews in rows.
- **Answer next** button in the thumb zone, shown only while something waits. It opens the
  longest-waiting session on its answer screen; after an answer it moves to the next waiting
  session, then back home.
- **Tap a row:** a waiting session opens on its answer screen ("View chat" one tap away); others
  open the chat at the latest message.
- **Header:** app name, connection state, settings. No search or filters in v1.

## 4. Chat and tool calls (agreed)

- User prompts: inverted `fg` boxes, right-aligned. Claude's text: double-bordered dialog boxes.
- **One row per tool call**, call and result merged: tool name, one-line summary, outcome on the
  right, and the first line of the result preview dimmed underneath.
- Failed tools get an inverted badge (`ERR`), not the accent.
- Consecutive tool calls form one log block between Claude's messages. More than 5 collapse to the
  first 2, a `▸ N more steps` row, and the last one; tapping expands in place.
- A running tool (call, no result yet) shows a blinking `▮` as its outcome.
- **Full output on tap only**, in a bottom sheet. Fetched on open, never cached, dropped from memory
  when the sheet closes or the app backgrounds. A Copy button uses a local-only pasteboard item that
  expires after 60 s.
- Compaction: a full-width dashed divider, "earlier history summarized".
- Older history loads on scroll-up (`next_before`).
- Composer at the bottom: a single text field and a SEND button. When the session is waiting, the
  composer is replaced by "Answer the prompt first" and a button to the answer screen.

Tool calls and results are paired by order until the backend adds `call_id`; see
`docs/api-requests.md`.

## 5. Answering a prompt (provisional)

- **Pick, then confirm.** Tapping an option moves the `▶` cursor; a separate large **A / SEND**
  button in the bottom-right thumb zone sends it. Nothing is preselected, so a stray tap or double
  tap can't send anything. **B / CANCEL** leaves without sending.
- The app sends only explicit `{choice: "option", number: N}`. It never sends `approve`
  ("press the highlighted default"), because the phone can't see which option is highlighted.
- When the screen has no parsed options, the screen text is shown with a single
  **Dismiss prompt (Esc)** action (`reject`), still behind the confirm button.
- The request is shown first and large: what Claude wants to run or asks, then "Show full screen
  text" for the raw screen.
- Every send carries the `fingerprint`. On `409 prompt_changed` the app reloads the prompt, clears
  the selection and says "The prompt changed. Check it again."
- A haptic tick on selection, a firmer one on send.

## 6. Screens and input (provisional)

- iPhone: portrait only. Designed for the Pro Max, works on smaller phones. iPad: see section 13.
- Everything you act on sits in the bottom half: Answer next, SEND/A, CANCEL/B, composer.
  The top holds information only (header, status).
- Touch targets at least 44 pt; primary actions 60–88 pt.
- Back is a swipe from the left edge or the `◀` button.

## 7. Connection, empty and error states (provisional)

- **First launch:** a setup screen with an empty host field (placeholder `mybox.tail1234.ts.net`)
  and a Connect button, disabled until something is typed, that tests `GET /v0/agents`. Under the
  intro: "Needs Tailscale on this device and pocketfold on your computer." with two quiet,
  underlined links that open in Safari: Get Tailscale (App Store) and Set up your computer
  (`docs/install.md` on GitHub). The app itself still talks only to the configured host. No
  personal host names anywhere a user can see. Debug builds keep "Use local demo"; the `-host`
  launch argument skips setup.
- **Pairing link:** `pocketfold://add?host=<host>` (the host percent-encoded; today only
  `[A-Za-z0-9.-]` occur). `pocketfold setup` and `pocketfold pair` show it as a QR code; the
  iPhone's Camera offers to open it in the app. The app treats it as "add this computer": it runs
  the host through the same check as the typed field, asks "Add mybox?" before connecting (a link
  can come from anywhere), and never acts on it silently. It carries no secret: the backend lets in
  only allowed Tailscale logins. Unknown query items are ignored, so later versions can add some
  (a display name, say) without breaking older apps. A "Scan" button on the setup screen may read
  the same code with the camera.
- The header always shows the connection state: `LINK` (live WebSocket), `…` (connecting), or
  `OFFLINE`. When offline, the list stays visible but dimmed, with "Last updated 14:02".
- **Can't reach the host** (DNS failure, timeout, connection refused): "Can't reach mybox. Is
  Tailscale on, on this device? Is Pocket's server running on your computer?" with a Get Tailscale
  link (setup screen, first load, offline banner) and Retry.
- **403:** "mybox doesn't allow this Tailscale login." with the host shown.
- **Pairing in the app (built 2026-12-04):** `onOpenURL` takes only `pocketfold://add` (also
  `pocketfold:add`, `pocketfold:///add`); the first `host` query item counts, percent-decoded, and
  may hold only letters, digits, `.`, `-` and a `:port` before the usual host check
  (`PairingLink`, tested). A sheet asks "Add mybox?" with the full host, CANCEL and ADD ▶; when a
  host is set it says "Pocket knows one computer at a time. This replaces <host>.", and the same
  host gets "mybox is already added.". ADD does what CONNECT does: check `GET /v0/agents`, switch,
  or show the same explanation (with Get Tailscale). A bad link gets "Can't use this link." and the
  reason. Release builds refuse 127.0.0.1/localhost from a link (plain http); Debug takes them.
  **Scan QR code** (dashed, under the host field) opens VisionKit's scanner for QR codes only and
  feeds the same sheet; hidden where `DataScannerViewController.isSupported` is false, and it says
  so if the camera isn't allowed. The camera is asked for only on that tap.
- **No sessions:** "No Claude sessions yet." then "Pocket shows the Claude Code sessions running in herdr on <computer> (or: on your computers). Ordinary terminals don't appear. To start one, open a pane in herdr and run “claude”, or start one here." (the last half-sentence and + NEW SESSION only with project folders; the iPad overviews stop after the second sentence)
- **Session without history** (`has_transcript: false`): the chat says "No history for this session";
  prompting and answering still work.
- Every error says what went wrong and what to do; all have Retry.

## 8. Security in the app

- Talks only to the configured host over HTTPS/WSS. ATS stays on; the only exception is
  `127.0.0.1` in debug builds, for the local demo backend.
- Sends no credentials of its own. Debug builds against the demo backend add
  `Tailscale-User-Login: dev`; release builds never send that header.
- No cache of conversation content on disk. Message pages live in memory and are dropped when the app
  backgrounds for more than a few minutes.
- No logging of message content, prompts or tool output. No analytics or crash SDKs.
- Settings store only the host and theme (UserDefaults).

## 9. Permission mode and new sessions

- **Mode:** session and answer headers show the mode (`pocketfold · auto mode`). Home rows add it
  only when it isn't manual (`ready · auto`), so a looser session stands out. Unknown shows as
  `mode ?` in both places, because sessions started with `--dangerously-skip-permissions` report unknown.
- **New session:** a dashed "+ New session" row below the home list, shown only when the backend
  has project folders configured. The screen: pick a project (preselected when there is one),
  optional first prompt, "▶ Start session". It starts in manual mode and opens the chat when ready
  (up to ~30 s). If the first prompt didn't go through, it says so and offers to open the session.
  Startup-dialog and busy errors explain what to do on the computer.
- Switching the mode from the phone is not built (step 2 of api-requests item 4).
- **Close session:** CLOSE in the chat header, behind a confirmation that says Claude ends even
  mid-turn and the conversation stays on the PC to resume there. Then back to home. Any session
  can be closed. The header shows the status as the badge's corner mark, like home rows.
- **Starting state:** a just-started session's chat says "Claude is starting…" until its first
  message, instead of "No history".

## 10. App icon

- Chosen: **Handheld** (`docs/icons/1-handheld.svg`), the grey brick seen from the front with the
  ▶ cursor on screen and the red LED beside it.
- All five candidates are kept in `docs/icons/` (Handheld, Dialog box, ポ, Herd, Cartridge).
  They are 32×32 pixel art, original, with no existing characters or logos.
- To change the icon: `python3 docs/icons/render.py docs/icons/<name>.svg
  ios/PocketFold/Assets.xcassets/AppIcon.appiconset/AppIcon.png`.

## 11. More character (agreed and built 2026-11-09)

Mockups: `docs/mockups/character.html`. Red stays reserved for "needs you".

- **Menu screen (direction 1):** each home group is one RPG menu box with a ▶ cursor column instead
  of separate boxes. A status panel on top: WAIT / WORK / READY counters and a pixel sheep that
  sleeps when all is quiet, walks while sessions work and shows a red ! when one waits. Chat: named
  CLAUDE / YOU dialog boxes, blinking ▼ on Claude's last message, tool calls in one dashed LOG box,
  a round A button for send.
- **From direction 2:** code, hashes and branch names in chat become chips; tool rows get small
  pixel icons; projects get badges:
  - Made in the app from the project name, no setup. A new project gets its badge the first time
    it shows up, and keeps it.
  - Letters: the first letters of the first two words of the name (`photo-reel` → PR,
    `EventShop-api` → ES, `Chores` → CH). Words split on `-`, `_`, spaces and capitals.
  - Colour: a stable hash of the name picks one of 8 badge colours (never the accent). Each theme
    has its own set of 8 so badges fit Catppuccin as well as Grey brick.
  - Two projects can share a colour or letters; the full name stays next to the badge.
  - Later, if needed: override letters or colour per project in Settings.
- **Mode label:** home rows show the mode as a small tag only on sessions whose mode differs from
  the one most sessions are in, so `· auto` doesn't repeat on every row, and always on `mode ?`.
  Headers keep showing it.
- **Parked: Hardware (direction 3).** The app as the handheld body with a real LED, d-pad and A
  button. Fun, but too much for daily use; kept for later, perhaps as a theme.

## 12. Images from the phone

- **Composer:** a picture button left of the text field opens Photos or Files (both run outside
  the app, so Pocket needs no photo library access). Up to 5 images per prompt.
- **Upload on pick:** a placeholder with stepping dots appears the moment the picker closes
  ("Getting the image ready…", which can include an iCloud download), then the thumbnail with a
  progress bar ("Uploading… 40%"), until the prompt is sent. ERR with the reason if it failed.
  Loading and preparing run off the main thread so the picker closes at once. A is disabled while an
  upload runs. Text may be empty when there are images. The same works for a new session's first
  prompt, with the picture button left of the FIRST PROMPT field and picked images under it.
- **Preparing:** every image is re-encoded before upload: long side at most 2000 px, PNG stays PNG,
  everything else (HEIC included) becomes JPEG. Re-encoding also drops metadata such as location.
- **Chat:** the upload path the backend appends shows as an IMAGE chip in the YOU bubble. The image
  itself isn't shown.
- **Read prompt:** a session started on the PC asks before reading an upload. Home says "wants to
  read your image", the answer screen "Claude wants to read · the image you sent". Option 2 stops
  it asking again in that session.

## 13. iPad (built 2026-11-13)

The same app on iPad screen sizes. The iPhone stays exactly as it was.

- **Layout by size class, not device.** Regular width: two columns. Compact width (iPhone,
  Slide Over, a narrow Split View): today's single stack. Resizing switches between them and
  keeps what is open, because both read the same `AppModel.path`.
- **Two columns:** the home list (status panel, menu boxes, + New session, Answer next) on the
  left, at a fixed 360 pt, about a phone's width. On the right, `path[0]` as the first screen, with
  the rest of the path pushed on top (the chat opened from the answer screen). Two columns in
  portrait and landscape, so there is no hidden sidebar.
- **Opening from the list replaces the right column** instead of stacking screens. Answer next
  stays at the bottom of the list; after an answer the next waiting session takes the right
  column, then it goes empty. Starting and closing work the same as on the phone.
- **Nothing open:** a quiet box, "Nothing open. Pick a session on the left." Nothing opens by
  itself.
- **Selection:** the row open on the right gets the `sel` fill, a `fg` outline and a fixed ▶.
  A waiting row stays red and gets an `onAcc` outline.
- **◀** is hidden on the right column's first screen: the list is right there. It shows when
  something is pushed on top.
- **Readable width:** chat, answer and new-session content, composer and A/B controls included,
  is capped at 720 pt and centred. YOU bubbles go up to 480 pt in regular width (320 on the phone).
- **Hardware keyboard:** ⌘↩ sends from the composer and starts a new session. Esc goes back.
  The answer screen has no shortcut that sends: answers stay tap-only.
- **Sheets:** Settings is a form sheet; tool output is a page sheet, for wide output. The Close
  confirmation is anchored to CLOSE, so on iPad it's a popover pointing at it.
- **One window:** multiple scenes are off (`ios/Info.plist`); two windows would share one
  `AppModel`. Split View and Slide Over with other apps still work.
- **Orientation:** all four on iPad, portrait only on iPhone.

## 14. Overview on iPad (agreed 2026-11-15; Party, Tower and Timeline built 2026-11-15)

Mockups: `docs/mockups/tower.html`. A second view on iPad next to the two columns: a high-level
overview of all projects, with numbers that are a bit of fun.

- **Switch:** a slide switch in the middle of the header, MENU ◀▶ (the chosen overview). A
  two-finger swipe does the same. The app remembers which side was last used. Regular width only;
  the iPhone keeps its single screen.
- **Default overview: Party.** Each project is a party member: badge as portrait, LV (number of
  sessions), ACT bar (today's activity against its best day), SHARE bar (its part of today's tool
  calls), MOVES (its four most used tools), and its current state. On the right, a herder card
  with all-time numbers and medals.
- **Settings ▸ Overview:** Party (default), Tower or Timeline.
  - **Tower:** one tile per project with a pen of sheep (ready asleep, working walking, waiting
    red with !), an hourly activity strip for today, a RADIO log of tool calls across all sessions,
    and a TODAY box with counts.
  - **Timeline:** one lane per session for today, bars where Claude worked, hatched where it waited
    on you, red at the now line for a session waiting now. Four headline numbers, a busy-hours
    heatmap for the week, today's tool mix.
- **Same rules:** red only for a session that needs you now (its card, sheep or lane, and ANSWER
  NEXT in the corner). Past waits are hatched, never red. Project colours come from the badges.
- **Tapping** a project or session switches to MENU with it open in the right column.
- **Numbers are counts and times only.** No message text beyond what the chat already shows. They
  come from the backend (`docs/api-requests.md` item 7); the app stores nothing. Until the backend
  has them, cards show what `/v0/agents` gives (sessions, states, last activity) and `—` elsewhere.
- **Medals:** small round badges for milestones (first answer from Pocket, night owl, 100 Bash in a
  day, five sessions working at once, first photo, an answer within 10 s; locked: a two-hour run,
  closing five sessions). Locked ones show `?`. Computed in the app from the backend's counts.

**As built (Party):**

- **One top bar** across the screen in regular width: POCKET left, the MENU ◀▶ PARTY switch in the
  middle, link and settings right, in both views. The list's own header is hidden there and starts
  at the status panel. The iPhone and compact width are unchanged.
- **Switch:** tap, or a two-finger swipe (left to the overview, right back), slides between the two.
  The side is remembered (UserDefaults, `overviewSide`).
- **Cards:** only projects with a session open in herdr, so every card can be tapped. Order:
  waiting (longest wait first), working, then the rest, by latest activity. State line from
  `/v0/agents`: `1 waiting` (red, and the card's border), `2 working`, `4 ready`, or `resting · 4d`
  when all are ready and the last activity is a day or more old.
- **Numbers:** LV = all-time sessions; ACT = today's tool calls against the best day; SHARE = part
  of today's tool calls across all projects; MOVES = the four most used tools over all time, grouped
  by the chat's tool labels. A project without stats shows `—`, never `0`.
- **Tap a card:** MENU, with the project's longest-waiting session open (on its answer screen), else
  the latest working one, else the latest. ANSWER NEXT in the corner goes to MENU on the next
  waiting session.
- **Herder card:** named after the host (`LINUXBOX`); herding since `data_since`; sessions and tool
  calls summed over all projects; answers, photos and quickest answer from the phone counts (zero
  until the backend build that counts them). Portrait puts it below the cards as a strip.
- **Medals:** FIRST A (1 answer from Pocket), NIGHT OWL (activity 00–04 this week, so it can go
  out again), CENTURION (100 calls of **one tool** in a day: stats only has the top tool per day),
  SHEPHERD (5 working at once, `records`), SNAPSHOT (1 photo), QUICK DRAW (an answer within 10 s),
  MARATHON (a 2 h turn), CLEAN SWEEP (5 closed from Pocket). All locked `?` without stats.
- **Stats:** `GET /v0/stats` while the overview is on screen, at most every 5 s, retried on 503
  `stats_not_ready` ("counting…" meanwhile). In memory only; dropped when the overview goes away or
  the app backgrounds. A 404 or a shape the app can't decode means `—`. Dates in the PC's zone.
- **Worktrees** (whole app): `project/worktree` (`Event-Shop/cart-fix`) in home rows and
  chat and answer headers; rows truncate it in the middle so the state stays visible.
- **Herder card** lines up with the first card: both box tops at the same height.

**As built (Tower and Timeline):**

- **Tower:** the home status panel on top, then one tile per project (same projects and order as
  Party): badge, state line and LV, a dashed pen with one sheep per session (asleep, walking, red
  with !), most urgent first, in a grid of four per row and at most two rows; above eight the last
  cell counts the rest as +N, so every session is a sheep or counted. The pen is two rows high with
  the flock centred, and nothing in it can widen a tile: the columns stay equal. Then today's 24-hour strip in the badge colour (scaled to the busiest
  hour of any project, so tiles compare), calls and worked time. Beside it (below in portrait):
  RECORDS (busiest day, most of one tool, longest turn, most at once, each with its date), in place
  of the mock's RADIO, and TODAY (tool calls, worked, waited, prompts, answers from Pocket).
- **Timeline:** CLAUDE WORKED, WAITED ON YOU, QUICKEST ANSWER (today, from Pocket; stats has no
  median) and NEEDS YOU NOW (live, red only when something waits). One lane per session from
  `stats.sessions`: working bars in the badge colour, past waits hatched, red blinking only for an
  open wait on a session waiting right now; closed sessions are muted and can't be tapped, open ones
  open in MENU. The axis runs in the PC's zone from the hour of the first activity to the end of
  this hour, at least three hours wide. Below: busy hours (7 × 24) and today's tool mix (top five
  and OTHER, in badge colours).
- **Settings ▸ Overview** (iPad, two columns only): Party, Tower and Timeline as tick rows in that
  fixed order; each ticked one is a stop on the switch, and the last one can't be unticked. Party
  alone by default, so the switch reads MENU ◀▶ PARTY. Stored as `overviews`.
- **The switch:** with one overview, the two-position slide switch as before (MENU ◀▶ that
  overview). With two or three, the labels sit in a row over one long track and the knob moves
  under the active label; tap a label to go there, VoiceOver adjusts it up or down. A two-finger
  swipe moves one stop, stopping at the ends, and screens slide the way the knob moves. The last
  stop is remembered (`overviewStop`); unticking the overview on screen falls back to MENU.

**Party on iPhone (direction A, built 2026-11-15):** mock `docs/mockups/party-phone.html`
(direction B there was rejected).

- **Switch:** compact width (iPhone, and an iPad in Slide Over or a narrow Split View) gets a small
  MENU ◀▶ PARTY switch in the phone header, between POCKET and the link. The kana is left out there,
  and the link shows the host alone while live (the filled square says LINK; `…` and OFFLINE still
  show). Tower and Timeline stay iPad-only: on the phone the switch is always MENU/PARTY, whatever
  Settings says, and any remembered overview shows as Party.
- **Party:** the stack's first screen instead of Home. A herder strip on top (sheep, host, since,
  SESS / TOOLS / ANSW in short counts like `13.6k`, medals in a row); tapping it opens the full
  herder card as a sheet. Then one card per project, same order as iPad: badge with its state mark
  (`!` in red while waiting) and LV, name and state on one line (a waiting card says what is asked
  and for how long: `wants Bash · 1m`, in red), thin ACT and SHARE bars, the top three moves on one
  line. ANSWER NEXT is a bar at the bottom with the round red A while something waits.
- **Taps push**, as the phone does: a card opens the project's most relevant session on top of
  Party, and back returns to Party (the iPad switches to MENU instead). Same stats rules as iPad.

## 15. Quests (built 2026-11-16)

Idea and decisions: `docs/quests.md`; mock: `docs/mockups/quests.html`; API: `docs/api-requests.md`
item 8 and `docs/research/quests.md`. The wire shape lives only in
`ios/PocketFold/API/Quests.swift`.

- **Hidden until supported.** The app asks for `GET /v0/quests` with every refresh (and on
  `quests_changed`). A 404, or an answer it can't read, means no quests: no quest box, no NEW
  QUEST, members (if any) show loose as before. Quests closed in the last day stay in the
  backend's list; the app shows open quests only.
- **Progress line:** PARTY is the app's form step, so a started quest has done it; the backend's
  stages are BRIEF, UNDERWAY, REVIEW, DONE. A member without a session shows its role state:
  "waits for the brief" or "not started", "starting…" while it comes up, "gone" once closed.
- **Home:** each quest is one box above the groups: project badge with the quest's mark (`!` red
  when a member waits), goal, `project · N members`, the progress line PARTY · BRIEF · UNDERWAY ·
  REVIEW · DONE (current step inverted), the leader's progress text, then one row per member named
  by role, leader first (★, inverted portrait). A member waiting on you is a red row,
  "BUILDER · wants Bash"; members that haven't started are dimmed ("waits for the brief" during
  the brief, else "not started"). Members don't appear again in WAITING/WORKING/READY; the status
  panel and ANSWER NEXT still count them. Header opens the leader, a row opens that member.
- **Quest mark:** a small pixel speech bubble with a `!` (`QuestBubble`, our own drawing), in the
  label's colour: on NEW QUEST and on the QUEST tag of quest boxes and cards, red only when a
  member waits on you.
- **NEW QUEST:** a dashed button beside + New session (and under the quest cards in Party), only
  when quests are supported and the backend has project folders. In iPad Party the quest cards and
  NEW QUEST span the full width above both columns, so the HERDER card's top stays level with the
  first row of project cards. iPad: a sheet; phone: pushed.
  Project, goal, and the party: STRATEGIST (leads), BUILDER, REVIEWER with one-line summaries;
  EDIT renames and rewrites, REMOVE (not the last role; the lead passes to the first), + ROLE (up
  to five), tap a portrait or "Make leader" to move the ★. The form checks the backend's limits
  and says what's missing: a project; a goal of at most 200 characters; 1–5 roles with unique names
  of at most 16 letters, digits, spaces, `-` or `_`; a summary of at most 300 characters each; one
  leader. Starts the leader only.
- **Leader chat:** the normal chat, titled `STRATEGIST · goal`, "quest leader" in the subtitle,
  CLOSE QUEST (one confirmation naming how many sessions it ends). While the brief isn't agreed, a
  "BRIEF OK ▶ start the party" bar above the composer calls `brief-ok` with one tap: the backend
  sends the leader the fixed message and moves the quest to UNDERWAY (a second tap is harmless).
- **Member chat:** read-only: chat and LOG, no composer, "Members are read-only. You steer the
  quest through the leader." with MESSAGE STRATEGIST ▶ (pushes the leader's chat) and "Talk to
  BUILDER directly…" behind a confirmation, which turns the composer on for that visit only; only
  those prompts carry `direct: true` (else the backend refuses with `member_needs_direct`). When
  the member waits, the usual "Answer the prompt first" bar: its prompts are always yours.
- **Name plates:** Claude's side carries the member's role. The leader's prompts to a member arrive
  as `[STRATEGIST] …`: the prefix is stripped and they show as a bordered box with the leader's
  role on it; the user's own prompts stay inverted with YOU. The backend's notes to the leader
  (`[quest] BUILDER is ready.`) show as a small QUEST system line.
- **Answer screen:** titled `BUILDER · goal`, with BUILDER ASKS on the request.
- **Party:** a quest card per quest above the project cards: goal, `project · N members · started`,
  progress line, the leader's progress text, members as portraits (red with ! when waiting, dim
  when not started or gone), and the quest's tool calls, worked and waited minutes. The card opens the leader,
  a portrait opens that member. Project cards still count quest members. Tower and Timeline are
  unchanged.

## 16. More than one computer (proposed and built 2026-12-05 on `multi-host-ui`, step 3 of docs/multi-host.md)

Everything below appears only with two or more computers, unless it says otherwise. With one
computer the app looks and behaves as in build 4. Same fonts, double borders and dashed
"add" rows as elsewhere; red stays for "needs you now" only, never for a computer's state.

- **Names:** a computer is shown by its name, never by its full Tailscale host (that stays in
  Settings ▸ Computers, in mono). Which name wins: your rename in the app, then the backend's own
  (`GET /v0/info`, fetched when the app connects and remembered, so an offline computer keeps its
  name), then the pairing link's `name`, then the short host name (`linuxbox`). A rename stays on the phone and never changes the host or any id.
- **Home rows:** the computer's name joins the project in the row's mono line:
  `pocketfold · linuxbox · wants Bash`. The same project on two computers stays two rows (and two
  quest boxes, Party members, Tower tiles): the badge comes from the project, so the label is what
  tells them apart. Quest boxes: `pocketfold · linuxbox · 3 members`. Chat and answer headers add
  it the same way (`pocketfold · linuxbox · auto mode`).
- **Order:** unchanged, across all computers: waiting (longest wait first), working, ready, other.
  **Answer next** goes through every computer's waiting sessions, longest wait first.
- **Header:** the link state sums up the computers. All live: `LINK` (no name, as there's more than
  one). Some live: `LINK 2/3`, with the square filled. None live: `…` while any connects, else
  `OFFLINE`. With one computer: `linuxbox LINK` as today.
- **Tap the link state:** a small popover (a sheet on the phone, medium height) lists each computer:
  the square (filled when live), its name, and `LINK`, `connecting…` or `OFFLINE · last updated
  14:02`. Muted text throughout; nothing in it is red. With one computer it lists that one.
- **One computer offline:** its rows and quest boxes dim (as today's offline list), and above the
  status panel it gets today's offline box, named: "Can't reach mybox." with the Tailscale line
  and "Last updated 14:02". The other computers' rows stay normal and keep updating. The
  full-screen "Can't reach" shows only while no computer has ever answered; with several, it
  names the first computer that failed.
- **Settings ▸ Computers** (replaces HOST and "Switch computer"): a double-bordered list, one row
  per computer: name (display font), the host (mono, muted), and a muted state line
  (`LINK · 0.1.3`, `connecting…`, `OFFLINE · last updated 14:02`; an older backend without
  `/v0/info` shows `older backend` instead of a version). Each row has RENAME and FORGET as small
  text buttons, like EDIT and REMOVE in the quest form. Under the list a dashed **+ Add computer**
  row. With one computer the list has one row; FORGET on it explains it goes back to setup.
- **Rename:** a system alert with a text field ("Rename linuxbox", placeholder the backend's name);
  empty puts the name back to the backend's.
- **Forget:** one confirmation: "Forget mybox?" with "Nothing changes on the computer." and a
  destructive "Forget mybox". It closes that computer's stream, drops its sessions and closes any
  open screen of them. Forgetting the last computer returns to the first-launch setup screen.
- **Add computer:** the setup screen as in build 4, with CANCEL. CONNECT (or a scanned code)
  adds the computer next to the others; nothing is replaced any more.
- **Pairing link:** "Add mybox?" with no computer; "Add mybox next to linuxbox?" with one; "Add mybox
  next to your other computers?" with two or more. The full host under it, the "a link can come
  from anywhere" line, CANCEL and ADD ▶ as now. A host that's already there: "mybox is already
  added." and OK; nothing changes. The link's `name` item is read (and checked: plain text, at
  most 32 characters) and used until the backend's own name is known.
- **New session and New quest:** with two or more computers, a COMPUTER box above PROJECT, in the
  same style as the PROJECT box (▶ cursor rows, the name, the host muted). The projects below come
  from the chosen computer; an offline computer is listed, muted, with `offline`, and can't be
  picked. A computer is preselected only when exactly one is live, as a project is when there is
  only one. Images go to the chosen computer; changing the computer
  drops images already picked.
- **Overviews (step 4, built 2026-12-12 on `multi-host-stats`):** Party members and Tower tiles are
  per project per computer, labelled after the project name (`pocketfold · linuxbox`). Their numbers (LV,
  ACT, SHARE, moves, strips) come from their own computer's stats. The herder card (Party, and
  the phone's strip), Records, Today and the Timeline show every computer's numbers added up by
  the rules in docs/multi-host.md: counts add, records take the highest, the quickest answer the
  lowest, medals count when one computer earned them. Tower's strips still share one scale, the
  busiest hour of any tile. With two or more computers:
  - The herder card is titled HERDER (no computer's name: it herds them all).
  - Records' "most at once" names its computer: `7 · on macbook`. It is the highest single
    computer's peak, never a sum.
  - The Timeline has every computer's lanes on one clock, each named: `Demo worker · macbook`,
    `pocket-site · macbook · closed` (the computer before "closed", so a cut label keeps it).
    Busy hours add up by date and hour.
  - When a computer's numbers are missing, the total is of the others, and a muted mono line
    under the herder's name, under Records and Today, and under the Timeline's headline says so:
    `without macbook (can't be reached)`; other reasons `still counting`, `older backend`,
    `loading`; several joined: `without macbook (can't be reached), mybox (loading)`. A computer
    that can't be reached is left out even if its numbers came in earlier, so its open intervals
    don't keep growing on the Timeline. With none, `—` as before (`Counting…` if all are
    counting).
  With one computer all of this looks as in build 5.
- **A computer that can't be reached, where you'd send something** (added 2026-12-08; also with
  one computer): in a chat, on an Answer screen, and in New session and New quest for the picked
  computer, a bar in the offline box's style (double border, display font, no red) sits just above
  what you'd send with: the message field, the answer controls, Start session, START QUEST.
  First line `macbook can't be reached · last updated 17:31` (the computer's name, the time its
  sessions last updated, as on the offline box), second line, muted: "You can read, but not send or
  answer until it's back." Send, BRIEF OK, the image button (dimmed), SEND on an answer (it reads
  "Send when it's back"), Start session and START QUEST are off; what you typed, the images
  picked and the answer chosen stay. When the computer answers again the bar goes, the chat
  catches up, the error of a failed send clears and everything works, without a reload. A
  computer counts as unreachable after 5 seconds without a working stream (`Outage.grace`), so
  one dropped connection that comes straight back shows nothing; the offline box on home, the
  dimmed rows and the pickers' `offline` use the same 5 seconds. The header's LINK still shows
  the stream as it is. The full-screen "Can't reach" (no computer has ever answered) leaves no
  chat open, so it never meets the bar.
- **Older backend:** "mybox runs an older backend. Update pocketfold there." appears only where
  a feature needs a newer one. Nothing in step 3 does: `/v0/info` missing just means no name and
  no version.

## 17. Guided first start (proposed 2026-12-12, built 2026-12-12 on `first-start`; step 2 COMPUTER for Pocket for Mac built 2026-12-18)

It replaces the first-launch setup screen of section 7. A newcomer usually installs Pocket first, so
the app walks them through the rest, phone first.

**Shape**

- First launch: Welcome, then three steps, one per screen: `1 TAILSCALE · 2 COMPUTER · 3 SCAN`.
  (Until 2026-12-18 there were four: 2 INSTALL and 3 SETUP, both in a terminal. Step 2 now offers
  Pocket for Mac, docs/mac-app.md, and keeps the terminal way in its LINUX tab.) The step line sits at the top like the quest progress line, the current step inverted.
  Steps can be tapped to go back or ahead. ◀ (bordered, 60 pt) and the primary button share the
  bottom row.
- "I have a code ▸ scan" on Welcome and step 1 goes straight to step 3, for someone who has
  everything already.
- Settings ▸ Computers ▸ + Add computer opens step 3 without the step line, with CANCEL top right
  and "This computer isn't set up yet ▸", which opens step 2.
- Nothing new is stored. The guide doesn't remember where you were: it opens at Welcome until a
  computer is added. Step 2's tab is kept while the guide is open (back to step 1 and ahead to
  step 3 and back), and starts on MAC every time the guide opens.
- Wherever the guide or an error names a terminal command, it first says what a Mac with Pocket
  for Mac does, in that app's own menu words (docs/mac-app.md): "On a Mac: … In a terminal:
  `pocketfold …`". The Mac's menu is reached as "the sheep in the menu bar".
- The app still can't run anything on the computer, and talks only to hosts the user added. It
  doesn't look at whether a VPN is on (decided: it can't tell that it's Tailscale, and the real
  error after trying the computer says more).
- A guide screen longer than the phone shows "▼ scroll for more" (12 pt, muted), right-aligned in
  its own strip between the scrolling part and the bottom row, like Pocket for Mac's folder list.
  The strip is there only on a screen longer than the phone, so it never covers anything (on top
  of the screen it once half-covered the demo line on a small phone). The hint shows only while
  there is more below and goes at the end; it fades in and out (no fade with Reduce Motion). It
  isn't tappable and VoiceOver skips it, since VoiceOver reads the whole screen. It shows where it
  is needed: the LINUX tab on every phone, the MAC tab and Welcome on a small one (iPhone SE).
- Debug builds keep "Use local demo" above START on Welcome; `-host` and `-setupHost` work as now.
- Red is not used anywhere in the guide.

**Built for the open download.** The install line is one constant
(`curl -fsSL https://raw.githubusercontent.com/cmdknl/pocketfold/main/install.sh | sh`), the Mac
download link is one constant (`PocketInstall.macDownload`,
`https://github.com/cmdknl/pocketfold/releases/latest/download/PocketFold.dmg`), and so is the
command name (`pocketfold`), so a domain in front later or a new name is a one-line change. Both
addresses point at the public repository `cmdknl/pocketfold`, so a build with the guide must not
ship before that repository and its first release exist.

**Screens and their text**

0. **Welcome** (first launch only). POCKET / ポケット with the sheep to its right.
   - "Follow and answer your Claude Code sessions from this phone."
   - Box POCKET NEEDS, three ▶ rows: "Claude Code, running in herdr on your computer" ·
     "Tailscale, on the computer and on this phone" · "A small program on the computer". Each row opens: a tap turns its ▶ into ▼ and shows a short muted
     explanation under it; a second tap closes it; one row is open at a time. The whole row is
     the tap target (at least 44 pt), expanded or collapsed for VoiceOver. On a short screen the
     box scrolls so the opened explanation shows (START stays put).
     - Claude Code: "Claude Code is Anthropic’s coding assistant for the terminal. herdr is a
       terminal that keeps several sessions side by side. Pocket shows the sessions running in
       it." and the quiet link "Don’t have them yet? ▸" (opens 0b).
     - Tailscale: "A free app that links your own devices in a private network. Pocket uses it
       so only you can reach your computer."
     - The program: "Pocket for Mac, or `pocketfold` in a terminal. It passes your sessions
       on to this phone, and listens only on your own Tailscale network."
   - Muted: "It all stays on your own Tailscale network. There is no account." and "About ten
     minutes, with your computer in front of you."
   - Dashed: "I have a code ▸ scan". Primary: "START ▶".
0b. **FIRST, ON YOUR COMPUTER** (only from the link in the Claude Code row).
   - "Pocket shows Claude Code sessions that run in herdr. Get these two first."
   - Box "1. Claude Code": "Install it, start it once and sign in." `claude.com/claude-code`
   - Box "2. herdr": "A terminal that keeps your Claude sessions side by side. Start Claude Code
     inside it." `github.com/herdrdev/herdr` "Then, once:" `herdr integration install claude`
   - "It worked when `herdr status` says running, and `claude` starts in a herdr pane."
   - Button "SHARE THESE LINKS" (share sheet with both addresses), under it "Send them to yourself
     and open them on the computer."
   - ◀ and "I HAVE BOTH ▶" (to step 1).
1. **TAILSCALE ON THIS PHONE.**
   - "Tailscale connects this phone to your computer, privately."
   - Box: "1. Install Tailscale and open it." "2. Sign in with the same account as on your
     computer." "3. Turn it on. It says “Connected”."
   - Link "Get Tailscale ↗" (App Store).
   - Under a rule: "No Tailscale on the computer yet? Install it there too, with the same
     account." `tailscale.com/download`
   - Quiet "I have a code ▸ scan"; ◀ and "IT'S ON ▶".
2. **ON YOUR COMPUTER.** Two tabs under the heading, MAC first: one bordered bar (2 pt, 6 pt
   corners, 44 pt high) split in two, the chosen half inverted (`fg` fill, `bg` text) like the step
   line, the other muted. Not a system segmented control. VoiceOver reads the chosen one as
   selected. One tab shows at a time; the screen scrolls when it is longer than the phone.
   ◀ and "I SEE THE CODE ▶" under both.
   - **MAC** (from the approved drawing):
     - "Get Pocket for Mac. It sets up the Mac in a few clicks and shows a code for this phone."
     - Box, mono: the download link (`PocketInstall.macDownload`).
     - Main button "COPY THE LINK" (the general pasteboard; "COPIED" for a moment).
     - "· On a Mac with your Apple ID: tap COPY here, then paste in the Mac’s browser. It
       crosses over by itself."
     - Muted "· Or send it over: SHARE, then AirDrop to your Mac." with dashed "SHARE…".
     - Muted: "Open Pocket on the Mac and follow it. It worked when the Mac shows a square
       code."
   - **LINUX** (the old steps 2 and 3 on one screen; also the way for a Mac without Pocket for
     Mac, which its first line says):
     - Muted: "In a terminal on the computer. On a Mac this works too, without Pocket for Mac."
     - "1. Paste this line. It installs the small program."
     - Box, mono: the install line (`PocketInstall.line`).
     - Main button "COPY THE LINE" ("COPIED" for a moment).
     - Muted "· On a Mac with your Apple ID, COPY crosses over by itself. Elsewhere, send the
       line to yourself." with dashed "SHARE…".
     - "It worked when it ends with `✓ Installed: pocketfold`"
     - A rule, then "2. With herdr running, type:" box `pocketfold setup`
     - "· It asks a few questions. Enter takes the suggested answer." "· If it shows a
       Tailscale link: open it, approve, and setup goes on by itself." "· Say yes to “Always
       on”, so it keeps running." (A small · bullet: in the guide ▶ means something to tap, as
       on buttons and Welcome's rows.)
     - "It worked when it ends with `✓ The backend is running` and a square code." (a small
       drawn code beside the last words)
3. **ADD YOUR COMPUTER.**
   - "Point this phone at the code on your computer." Primary "SCAN QR CODE ▶" (the existing
     scanner and "Add mybox?" sheet, unchanged).
   - "No code on screen? On a Mac: “Pairing code…” under the sheep in the menu bar. In a
     terminal: `pocketfold pair`"
   - Under a rule: "Or enter the host the computer shows:" HOST field (placeholder
     `mybox.tail1234.ts.net`) and "CONNECT ▶" (bordered).
   - "This computer isn't set up yet ▸" (Add computer only); ◀ (first launch only).
4. **It doesn't connect.** Replaces the single "Can't reach" text on step 3 and in the pairing
   sheet. The title is the case's sentence, with the sheep and a `?`. A box WHERE IT STOPS shows
   the chain `PHONE · TAILSCALE · MYBOX · BACKEND` (the computer's name in capitals) with a `×` in
   inverted `fg` before the part that fails; the parts after it are muted. Then CHECK, IN THIS
   ORDER with numbered lines, a link where it helps ("Open Tailscale ↗"), ◀ and "TRY AGAIN ▶".

   | The app sees | × before | Title | Checks |
   |---|---|---|---|
   | Name not found | TAILSCALE | This phone can't find mybox. | Is Tailscale on, on this phone? · Is it signed in with the same account as the computer? · Is the host right? (the host, mono) |
   | No answer in time | MYBOX | mybox doesn't answer. | Is the computer on and awake? · Is Tailscale on there? |
   | Connection refused | MYBOX | mybox is there, but setup isn't finished. | On a Mac, open Pocket and finish its setup. In a terminal: `pocketfold setup` |
   | Secure connection fails | MYBOX | mybox can't make a secure connection yet. | Turn on HTTPS certificates in Tailscale's admin console. Then run setup again on the computer. |
   | 502 from `tailscale serve` | BACKEND | Tailscale works, but the backend isn't running. | On a Mac, click the sheep in the menu bar: it says what's wrong. In a terminal: `pocketfold status` |
   | 403 | BACKEND | mybox doesn't allow this Tailscale login. | This phone is signed in to Tailscale with another account than setup allowed. Add it. On a Mac: “Settings…” under the sheep in the menu bar. In a terminal: `pocketfold setup` |
   | An answer the app can't read | BACKEND | Something else answers at this address. | Is the host right? (the host, mono) · Update the server. On a Mac: get Pocket for Mac again. In a terminal: `pocketfold update` |

   Which error means which case is an assumption until tried on a real phone (the iPhone's -1003
   also shows up with Tailscale on, see the known magicsock issue). Where the app can't tell two
   cases apart it shows the checks of both, as today's text does. Other errors keep today's text.
5. **Connected:** the home list, with the empty-list text of section 7.

**Icons.** Our own pixel drawings, as row grids like `Sheep` and `QuestBubble` in
`Theme/Pixel.swift`, 4 pt per pixel, to the right of each heading. `#` is `fg`, `o` is `muted`.
Welcome and "It doesn't connect" use the sheep (the latter with a muted `?` above its head).

```
0b terminal        1 phone and computer   2 computer       3 code
################   #####.............     ......##......   #####.o..#####
#oo....#.......#   #...#....########.     ......##......   #...#..o.#...#
################   #...#....#......#.     ...########...   #.#.#.o..#.#.#
#......#.......#   #...#.o.o#......#.     ....######....   #...#..oo#...#
#.o....#.o.....#   #...#....#......#.     .....####.....   #####.o..#####
#..o...#..o....#   #.#.#....########.     ......##......   ..o..o..o.o...
#.o....#.o.....#   #####...##########     ..............   .o.oo..o..oo.o
#...##.#...##..#                          ##############   #####.o..o.o..
#......#.......#                          #............#   #...#..oo..o.o
################                          #.oooooooo...#   #.#.#.o..oo...
                                          ##############   #...#..o.o..o.
                                                           #####.o..oo.o.
```

**As built:**

- `PocketError.unreachable` carries the `URLError` code; `ConnectTrouble.diagnose` is the one
  mapping to the table, tested. Name not found: -1003, -1006. No answer: -1001 (after the
  request's 15 s). Refused: -1004. Secure connection: -1200 and the certificate errors (-1201 to
  -1206). 502 only without the backend's JSON body (`http_502`): the backend's own 502
  `upstream` (herdr not answering) keeps today's text. "Can't read": a body the app can't decode,
  or any other error without the backend's code (`http_404` and so on). Everything else, and the
  stream dropping, keeps today's text.
- Tried in the simulator against stand-ins (a name that doesn't exist, a closed port, an
  unroutable address, HTTPS to a plain-HTTP port, local servers answering 502 without a body, 403
  and HTML): each lands in its case. Not yet tried with the real thing on a phone: Tailscale off,
  the computer asleep, `tailscale serve` without HTTPS certificates or without the backend.
- "Open Tailscale ↗" opens Tailscale's App Store page (it offers OPEN when installed); the
  secure-connection check adds "Open the admin console ↗" (login.tailscale.com/admin/dns).
- Adding a computer, after "This computer isn't set up yet": the step line shows, and ◀ on step
  1 or 2 goes back to step 3 alone. "I have a code" isn't offered there.
- SCAN QR CODE is hidden where the device can't scan (the simulator), as before.
- The scanner's line under its viewfinder says "Point it at the pairing code on your computer."
  (it named the command before).
- Tried in the simulator (2026-12-18): both tabs of step 2 on an iPhone 17 Pro and an iPhone SE
  (3rd generation), the LINUX tab to its end, step 3, Welcome's program row and two of the
  checks. Not tried: Universal Clipboard and AirDrop of the link to a Mac, on a real phone.

**Asked of the backend** (its own session; nothing here waits for it except the first):

1. An open install address, short enough to type, for the install line.
2. The 403 answer carries the Tailscale login it saw, so the app can say "You're signed in as …".
3. Setup's last lines use the app's words: "In Pocket: tap SCAN QR CODE".
4. ~~If the name changes, the old pairing link keeps working.~~ Withdrawn 2026-12-18: the name is
   Pocket Fold and nothing of the old name is kept or migrated (its only user reinstalls).

## 18. Feed the sheep: a tip (agreed 2026-12-17, not built; not in the first release)

Pocket is free and its code is open. People who enjoy it can leave a tip. Quiet, findable, never in
the way.

**Where.** One ordinary row at the bottom of Settings, with the `▶` cursor: `FEED THE SHEEP`.
Nowhere else: not in the guided first start, not on home.

**The sheet.** A small sheet in the handheld style: the sheep, one sentence, three amounts.

> Pocket is free and stays free. If you enjoy it, you can feed the sheep.
>
> `▶ A HANDFUL OF HAY   € 1`
> `  A FULL TROUGH      € 3`
> `  A WHOLE MEADOW     € 5`

The prices shown are the store's own for the user's country.

**After a tip.** The sheep eats for a moment, then `THANK YOU.` and the sheet closes itself. A
cancelled or failed payment says nothing more than the system does.

**What it never does.** No pop-up that asks, no reminder, no badge, no count of what was given. No
red: red is only for "a session needs you". It unlocks nothing, so it can be done more than once.

**Rules it follows.**

- On iPhone and iPad a tip goes through Apple's in-app purchase (consumable products). No link or
  button to another way of paying inside the app.
- The word is "tip". "Donation" is for registered charities.
- No account, nothing stored, no analytics: the store handles the payment.
- Pocket for Mac and the repository are outside the store. They may carry one quiet link to a
  sponsor page.

**Needs, before it can be built.** The paid-apps agreement, bank and tax details in App Store
Connect; the Small Business Program; three products set up for review.

## 19. The built-in demo (agreed and built 2026-12-18)

So App Review, and anyone curious, can try Pocket Fold without a computer, a backend or
Tailscale. "Use local demo" stays Debug-only; this demo is in every build.

**What it shows.** Data written for the demo in the backend's API shapes (the tests decode it with
the app's own types), not captured: the backend's `--demo` is too thin to show what Pocket is for.
Invented, in UTC, and obviously a demo. Two made-up computers, `macbook` and `linuxbox`, so rows
show a computer name as with several real ones. Six projects with their own badge letters and
colours: `garden-notes`, `tide-log`, `coin-jar`, `quiet` on macbook; `bus-times`, `sums` and a
second `tide-log` on linuxbox. Thirteen sessions, ages from now to three weeks: one waiting, two
working, ten ready.

- "Add watering reminders" (garden-notes, macbook): waiting on a Bash prompt, `git push origin
  watering-reminders` (options "1. Yes", "2. Yes, and don't ask again for git push commands",
  "3. No, and tell Claude what to do differently (esc)").
- "Plant care page layout" (garden-notes, macbook): ready, with a chat that fills a screen: two
  questions, Claude's answers, and Read, Grep, two Edits and a Bash run (`npm test --
  plant-care`, "Tests: 14 passed, 14 total", with its full output).
- A quest underway, "Seed swap listings" (garden-notes, macbook): STRATEGIST (ready) and BUILDER
  (working, in the worktree `seed-swap`); leader's line "builder on the listing form".
- "Live arrival times from the city feed" (bus-times, linuxbox): working.
- Ready, each with a short chat: "Fix photo upload on Android", "Fix time zone offset in tide
  charts", "Round-up savings rule", "Sync the do-not-disturb schedule" (macbook); "Export monthly
  report as CSV", "Cache stop data for offline use", "Moon phase on the tide chart", "Upgrade to
  Postgres 17" (linuxbox).
- A week of history per computer, made relative to now when the demo starts
  (`API/DemoHistory.swift`): today's working and waiting times per session, the counts that follow
  from them, a week of busy hours, records and the phone's counts, so Party, Tower and Timeline
  show today on both computers.

The sessions, chats, prompt and quest are bundled JSON (`ios/PocketFold/Resources/Demo`,
`demo-<computer>-…` and `demo-messages-<session>`); the history and the "minutes ago" are made in
code, so they never look old.

**What you can do in it,** all in memory:

- Answer the prompt: it goes away, the session works on, and its chat shows the push and
  "Pushed. The branch is ready for a pull request."
- Send a message: it shows, and Claude replies "In the demo Claude doesn't answer. On your own
  computer it would carry on here." A quest member takes one only "directly", as on a computer.
- Start a session in a project (it opens that project's newest session on that computer, as the
  backend's demo answers with a session that is there).
- Pick a photo: under it, "Photos aren't sent in the demo."
- Open the Bash result's full output.

**Where it's entered.** Welcome only, so only with no computer added: a quiet underlined line
under "About ten minutes, with your computer in front of you.":

- "No computer at hand? Try the demo ▸"

**How it stays obviously a demo.**

- The header shows `DEMO`, inverted (`fg` fill, `bg` text), where `LINK` would be, with no link
  square. Never `LINK`, `OFFLINE` or an address. VoiceOver: "Demo, not connected to a computer".
- The top of Home: a box tagged DEMO, "Made-up sessions on two made-up computers. Nothing is sent
  anywhere." and "END DEMO ▸".
- Settings ▸ Computers: a row per demo computer, its name and under it "DEMO · not a real
  computer", with END DEMO only (it ends the whole demo). No rename, no forget, and no "+ Add
  computer" while the demo runs. The header's list says "not a real computer".
- END DEMO goes back to Welcome, both computers together. So does quitting the app: nothing is
  stored.
- A pairing link during the demo: "Add mybox?", the host, then "This ends the demo." above the
  usual "Only add a computer you know: a link can come from anywhere." ADD ends the demo and adds
  the real computer.

**What it must not do,** each one a test (`DemoTests`):

- Store anything: the demo computer never goes into the stored list, and a new launch starts at
  Welcome (`storesNothing`).
- Touch the network: each demo client's only way out is a `URLProtocol` that answers every route
  from memory, a path or demo host that doesn't exist with 404; no live stream is opened; the
  hosts, `macbook.demo.invalid` and `linuxbox.demo.invalid`, would not resolve anyway
  (`touchesNoNetwork`).
- Sit next to real computers: not offered once one is added, and adding one ends the demo, both
  computers (`neverSitsNextToARealComputer`).
- Look connected: `DEMO`, never `LINK`; no filled link square (`neverLooksConnected`).
- Hold anything real: the bundled files are checked for paths, host names, time zones and
  addresses (`theBundledDataIsInvented`); the data decodes with the app's types and the history is
  today's, in UTC (`theDataFitsTheAPI`).

**Built.** `API/Demo.swift`: `DemoBackend` (one per demo computer, in memory, with the backend's
routes, codes and events) and `DemoURLProtocol`, which picks the backend by host; `API/DemoHistory.swift`: the stats. `HostModel` runs a demo computer without a stream, from the demo
backend's events, with the link state `.demo`. `AppModel.startDemo()` and `endDemo()`.
`Views/DemoViews.swift`: the Home box and the badge. Release and Debug are both walked through by
the UI tests (`PocketFoldUITests`, scheme `PocketFoldUI`, which tests Release by default).

**For App Review** (App Store Connect, review notes): "Pocket Fold is a remote for Claude Code
sessions on the user's own computer, reached over their own Tailscale network. To try it without
one: on the first screen tap "No computer at hand? Try the demo ▸". All data in the demo is made up
and stays on the phone."

## Identifiers

Decided 2026-12-18; no compatibility with the earlier names.

- Product name (App Store and home screen): Pocket Fold. Inside the app "Pocket" stays the short
  form in sentences, so screen texts don't change for the name.
- Display name: Pocket Fold. Name in the App Store: Pocket Fold Remote.
- Version: the phone app is 1.0 from its first TestFlight build (2026-12-18) and follows the
  store from there; the backend and Pocket for Mac keep their own 0.3.x numbers.
- Bundle ID: `io.github.cmdknl.pocketfold` (tests `io.github.cmdknl.pocketfold.tests`); Pocket for
  Mac: `io.github.cmdknl.pocketfold.mac`
- Xcode project, targets, scheme and module: `PocketFold`, `PocketFoldTests`
- Pairing link: `pocketfold://add?host=…`; the earlier `pocketfold://` is not taken.
- The command on the computer: `pocketfold`; its service: `io.github.cmdknl.pocketfold`; its
  settings: `~/.config/pocketfold`
- Public repository: `cmdknl/pocketfold`
- `herdr` stays only where it means the tool itself (running in herdr, `herdr status`).
