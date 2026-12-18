# More than one computer (draft)

Status: **draft for discussion**, 2026-12-04, reviewed from the app side the same day (folded in
below). Steps 1 and 2 are built (backend 0.1.3, app build 3); step 3 is built on the
`multi-host-ui` branch, see "Step 3 as built". Before step 3 the app showed one host;
this is how it would know several, for a setup that grows over time (a Linux computer now, a Mac
or a laptop later).

## Goal

One Pocket that shows the Claude sessions on all your computers, so you can triage and answer
without first picking a computer. Adding a computer is the pairing QR code
(`pocketfold://add?host=…`), which already means "add", not "replace".

**Not in scope:** sessions moving between computers, one computer forwarding for another, a relay
or account (see `docs/cloud.md`), sharing a computer between people (each person pairs their own
phone; `allowed_logins` already decides who gets in).

## The main choice: one list, grouped by computer

**Recommended:** the home list shows every computer's sessions together. Triage (core job 1) is
"does anything need me?", and the answer shouldn't depend on which computer is selected.

- **Order stays the same:** waiting, working, ready, unknown, across all computers. A waiting
  session on the Mac sits next to one on the Linux computer.
- **Rows** gain a small computer label next to the project (`pocketfold · linuxbox`), shown
  only when there are two or more computers. With one computer, nothing changes.
- **ANSWER NEXT** goes through every computer's waiting sessions, longest wait first.
- **iPad overviews** (Party, Tower, Timeline): one member, tile or lane per project *per computer*,
  labelled with the computer when there are several. The herder card adds up all computers.

The alternative, a switcher ("linuxbox ▾") with one computer at a time, is simpler to build but
hides a waiting session on the computer you're not looking at. That's the one thing Pocket must not
do, so I'd only use a switcher as a filter on top of the combined list, if at all.

## What changes in the app

The main job is **splitting `AppModel`**. Today it holds one client, one agents list, pendings,
waitingSince, quests, projects, stats, link state, errors and one run loop. It becomes:

- **`HostModel`, one per computer:** its client, stream, reconnect, refresh (debounced per host),
  loading and error state, and its agents, pendings, quests, projects and stats.
- **`AppModel` above it:** the host list, navigation, the overview switch, and the merged views
  (home sections, the waiting queue, quest boxes, Party) built from all `HostModel`s, ordered
  without flicker when one host refreshes.

1. **Hosts, plural.** Settings stores a list of hosts instead of one (UserDefaults, as now: only
   the host and a display name, no secrets). The current single host becomes the first entry, so
   nobody re-pairs after the update.
2. **IDs carry their computer, added at the client boundary.** Quest ids (`q7`) collide between
   computers for certain; session ids (herdr's random hex) only rarely, which isn't good enough for
   answering the right prompt. Each host's client adds the host when it decodes (`term_abc` becomes
   `framework/term_abc`) and strips it when it calls the API. Routes, pendings, the answer queue and
   the pure logic (home sections, quests, overview) keep working on plain strings, so most screens
   don't change; a typed reference lives only inside the client layer.
   - **Every** id must get the prefix: Agent and its `quest` annotation, Quest and its roles'
     agent ids, StartedAgent, StartedQuest's leader, SessionStats' agent, and every stream event
     (Pending holds no ids). One missed field sends an answer to the wrong computer. A test feeds
     every API type through the decoder and fails on any id without its host.
   - **Every call goes to the session's computer.** About 17 places in the views take `app.client`
     today (session, answer, output, attachments, new session, quests); each takes its host's
     client instead. Images too: an image is uploaded to the computer of the session it's sent to.
3. **One connection per computer.** Each host gets its own `APIClient` and WebSocket stream, with
   its own reconnect. They run side by side; one computer offline doesn't hold up the others.
4. **Status per computer.** The header's single `LINK` / `…` / `OFFLINE` becomes a summary
   ("LINK 2/3"), and tapping it lists each computer with its state. An offline computer's sessions
   stay in the list, dimmed, with "Last updated 14:02", as today's offline rule says.
   - **Never the full-screen error because one computer is down.** "Can't reach" becomes a
     per-computer state; the full screen is only for when no computer has ever answered.
   - **Loading per computer:** the list shows each computer's sessions as they arrive and doesn't
     wait for the slowest.
   - **Foreground:** every computer's stream reconnects and refreshes. Fine for a handful; one
     reason for the soft limit below.
5. **Starting things asks where.** New session and New quest get a computer picker when there are
   two or more, listing each computer's project folders; an offline computer shows but can't be
   picked. A quest stays on one computer: its
   leader and roles talk over that computer's loopback quest tools.
6. **Settings ▸ Computers.** The list of hosts, each with its name, state and backend version.
   Add (scan a QR code or type a host), rename, remove (with a confirmation). Removing a host only
   forgets it in the app; nothing changes on the computer. It closes that computer's stream, drops
   its sessions and closes any open screen of them. The update moves today's single-host setting
   into the list and deletes the old key.
7. **Pairing a second computer.** The link opens "Add mybox?" as now. With one host already set
   up it says "Add mybox next to linuxbox?" instead of the replace text it shows today. Adding a
   host that's already there says so and changes nothing.

## What changes in the backend (small)

Each backend stays on its own and knows nothing about the others. One addition:

- **`GET /v0/info`** → `{ "name": "framework", "version": "0.1.3" }`, behind the same login check
  as everything else. **Built in 0.1.3.** (No separate API number: the path's `/v0` is that.)
  - `name` comes from a new optional `name` in the config, which setup asks for (default: the
    computer's short host name). The app shows it instead of `linuxbox.tail1234.ts.net`.
  - `version` lets the app say "framework runs an older backend; update it" when a feature needs
    a newer one, instead of failing with an unclear error.
- The pairing link carries the name when one is set (`pocketfold://add?host=…&name=linuxbox`,
  percent-encoded UTF-8). Today's apps ignore unknown query items, so this is safe. **Built in
  0.1.3.**
- **Which name wins** in the app: your rename in the app, then `/v0/info`, then the pairing link,
  then the short host name. A rename in the app stays on the phone; setup's name stays the
  computer's own.

## Order of work

1. **Backend (done, 0.1.3):** `/v0/info`, the `name` setting and question in setup, the name in
   the pairing link.
2. **App, groundwork, no visible change:** split `AppModel` into `HostModel` + `AppModel`, ids
   prefixed at the client boundary (with the every-id test), one client and stream per host, the
   host list with one entry. Ship it to TestFlight with one computer and live with it for a
   while: this is where bugs hide.
3. **App, visible:** Settings ▸ Computers, add-next-to pairing, the combined list with computer
   labels, the status summary, pickers for New session and New quest.
4. **iPad overviews** per computer: the stats added up (done on `multi-host-stats`, see "Step 4 as
   built").

Steps 2 and 3 are the bulk, in the app. Step 1 can go first, independently.

## Step 2 as built

On the `multi-host` branch, 2026-12-04. Nothing visible changes with one computer.

- **Ids:** `<host>/<id>`, e.g. `linuxbox.tail1234.ts.net/term_abc` (API/HostIDs.swift). The
  separator is `/`: `ServerConfig` refuses a host containing one, so splitting at the first `/`
  always gives the host back, whatever the backend's id holds. Every response type is decoded
  through `APIClient.decode`, which requires `HostScoped`, so a new type has to say which of its
  ids get the host. Kept plain, because they only ever go back to the same session on the same
  computer: message ids and `next_before`, tool call ids, image ids, Claude's session ids in
  stats. `APIClient.local` strips the host and refuses an id of another computer (or none) with
  `PocketError.wrongHost` before anything is sent. A test also walks `openapi.json` and fails on
  an id-like field that isn't sorted into "given a host" or "kept plain".
- **Models:** `HostModel` per computer, `AppModel` above it as described. Merged with one rule
  each until step 3 shows them per computer: `link` is live when any computer is and offline when
  all are; `hasLoaded` when any has answered (so the full screen only shows before that);
  `lastUpdated` is the oldest. `stats` is still the one computer's (adding them up is step 4).
- **Calls:** `app.client(for: id)` for anything about a session or quest; `app.startHost` for new
  sessions, new quests and their images. What still means "the one computer" (setup, Settings,
  pairing's "replaces", the header and herder name, stats) reads `app.onlyHost`: step 3 replaces
  each use.
- **Hosts:** UserDefaults `hosts`, a list of `{"host": …}` (room for a name). The old `host` key
  moves into it on the first launch and is deleted. `-host` still wins for one launch.

## Step 3 as built

On the `multi-host-ui` branch, 2026-12-05. The screens are in docs/design.md section 16.

- **Names:** `HostModel.name`: rename, then `/v0/info`, then the link's `name`, then the short
  host name. The stored entry is `{"host", "name"?, "infoName"?, "linkName"?}`: `infoName` keeps the
  last name `/v0/info` gave, so a computer that is offline at launch isn't shown by its host name.
  Names are plain text, at most 32 characters. Renaming never changes the host or the ids.
- **Adding** never replaces: `checkAndAdd` (CONNECT, a confirmed link or a scanned code) checks
  `GET /v0/agents` and appends; a host that is there already changes nothing. `forget` closes the
  stream, drops the sessions and cuts the navigation path at the first screen of that computer.
- **Link state:** `LinkSummary` over every computer replaces step 2's merged `link`. Each offline
  computer gets the offline box and its rows dim; with all offline the whole list dims as before.
  The full screen shows until some computer has answered and names the first one that failed.
- **What's per computer and what isn't yet:** Party members and Tower tiles are per project per
  computer with their own stats; `stats` (herder, records, today, timeline) is the one computer's,
  or nil (`—`) with two or more, until step 4 adds them up by the rules below (since done, see
  "Step 4 as built").
- **Can't be reached** (2026-12-08, after a test with two computers): `HostModel.unreachable`
  turns true once a computer has been without a working stream for `Outage.grace` (5 s): the clock
  starts at the first failure, runs on through reconnect attempts, stops when the stream opens, and
  restarts after the app was in the background. `isDimmed`, `offlineHosts`, `allOffline` and
  `canStart` use it; `LinkSummary` keeps the raw link. `UnreachableBar` shows it in the chat,
  Answer, New session and New quest, with sending off and the draft, images and chosen answer
  kept; coming back reloads the chat or the prompt by itself.
- **`onlyHost` and `startHost`** are gone. `singleHost` (exactly one computer) is used only for the
  header name, the herder name and those stats.

## Step 4 as built

On the `multi-host-stats` branch, 2026-12-12. The screens are in docs/design.md section 16.

- **`StatsCombine.combine`** (State/StatsCombine.swift, pure) takes each computer as a
  `StatsSource` (name, stats or the reason there are none) and returns `CombinedStats`. That holds
  one `Stats` shaped like a backend's answer, so `Herder`, `TodayTotals`, `Records`, `Tower.peak`
  and `Timeline` read it unchanged. It also holds each computer's own stats with its name (for
  medals and labelled lanes), `peakOn` (the computer of "most at once") and `without` (who is
  missing and why).
- **Rules as built:**
  - Counts add up (sessions, tool calls, answers, photos, prompts, closes, today's minutes and
    calls).
  - Busiest day, longest turn and most of one tool are the highest.
  - The quickest answer is the lowest.
  - "Most at once" is the highest single computer's, named.
  - Projects and sessions are kept per computer: pocketfold on two computers stays two entries.
  - Medals count when one computer earned them on its own: 3 + 3 closes don't make CLEAN SWEEP,
    although "closed" itself adds up to 6.
  - Data since and observed since are the earliest.
  - Busy hours add up by date and hour, keeping the last seven dates any computer has.
  - The Timeline's clock is the first computer's zone; "today" is the latest date.
- **Missing numbers:** `AppModel.combinedStats` gives an unreachable computer no stats (gap
  `unreachable`), and otherwise its stats, or `counting` (503), `olderBackend` (404, now kept as
  `HostModel.statsMissing`) or `loading`. With one computer it passes that computer's stats as
  before and nothing is marked.
- **Names:** with two or more the herder is HERDER; `singleHost` is now used only for the header's
  name (and the herder's with one computer). `app.stats` is the combined total; Party members and
  Tower tiles keep `stats(forHost:)`.
- **Tested** with a scratchpad proxy in front of a second demo backend that serves other numbers
  on `/v0/stats` (the demo's are canned and the same on both); crates/ is unchanged.

## Decisions so far

Proposed by the backend session, agreed by the app review; the maintainer has the last word.

- **Names:** default to the short host name (`linuxbox`, `macbook`), renamable in setup and in the
  app (see "Which name wins").
- **Same project on two computers:** kept separate, and the computer label is **always** shown next
  to them: the badge comes from the project name, so both look alike otherwise.
- **Stats** come per backend, so each number needs a rule:
  - Counts (sessions, tool calls, answers, photos): **add up**.
  - Best day, longest run: the **highest** of the computers. Quickest answer: the **lowest**.
  - Peak sessions at once: the **highest single computer's** peak, labelled as such. The true
    combined peak isn't knowable from the counts, and adding peaks overstates it.
  - Per-project numbers: per computer.
  - Medals: earned if earned on any computer.
  - "Today" and days in general: each computer's own day, added up. Re-cutting days to the phone's
    time zone would need hourly numbers from every backend; all computers being in one time zone
    is the expected case, so that isn't worth it now.
- **How many:** designed for up to five, tested with three.
