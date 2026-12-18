//! Numbers for the overview: counted from the transcripts, plus what the backend sees from the
//! phone. Counts and times only, never message text.
//!
//! Claude Code deletes transcripts after 30 days, so finished days are rolled up into a small file
//! (`stats.json`) together with the phone counters. Days up to `frozen_through` come from that
//! file, later days from the transcripts. Yesterday stays open, so a turn running past midnight is
//! counted whole.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::io::{self, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use jiff::Timestamp;
use jiff::civil::Date;
use jiff::tz::TimeZone;
use pocket_api::{
    AgentId, AgentStatus, Concurrency, DayCount, Interval, IntervalKind, PhoneCounts, PhoneStats,
    ProjectAllTime, ProjectDay, ProjectStats, QuestStats, SessionStats, StatRecords,
    Stats as StatsView, ToolDay, TurnRecord, WeekStats,
};
use pocket_transcript::{FileStats, Span, Turn};
use serde::{Deserialize, Serialize};
use tracing::{debug, warn};

use crate::project::project_of;
use crate::{Result, ServiceError};

/// How often transcripts are checked for new lines, and the file saved when something changed.
const REFRESH_EVERY: Duration = Duration::from_secs(10);
const FILE_VERSION: u32 = 1;

/// An agent open in herdr, as the stats need it.
pub(crate) struct LiveAgent {
    pub id: AgentId,
    pub session_id: Option<String>,
    pub project: String,
    pub worktree: Option<String>,
    pub status: AgentStatus,
}

pub(crate) struct Stats {
    projects_dir: PathBuf,
    file: Option<PathBuf>,
    tz: TimeZone,
    started: Timestamp,
    /// The first scan is done and the days before yesterday are rolled up.
    ready: AtomicBool,
    /// Lock order: `files`, then `state`.
    files: Mutex<HashMap<PathBuf, FileStats>>,
    state: Mutex<State>,
}

struct State {
    saved: Saved,
    dirty: bool,
    blocked: HashMap<AgentId, Blocked>,
}

/// Since when an agent has been waiting on a prompt.
struct Blocked {
    since: i64,
    /// Seen starting, not already waiting when the backend started: an answer can be timed.
    timed: bool,
}

/// The file kept across restarts.
#[derive(Debug, Default, Serialize, Deserialize)]
#[serde(default)]
struct Saved {
    version: u32,
    /// The oldest activity counted, in Unix milliseconds.
    data_since: Option<i64>,
    /// Days up to and including this one are in `days`; the transcripts aren't read for them.
    frozen_through: Option<String>,
    /// Date, then project.
    days: BTreeMap<String, BTreeMap<String, DayTotals>>,
    /// Tool calls by project, then tool, over the frozen days.
    tools: BTreeMap<String, BTreeMap<String, u64>>,
    /// First and last activity by project, in Unix milliseconds.
    activity: BTreeMap<String, (i64, i64)>,
    /// Records over the frozen days.
    records: StatRecords,
    phone: SavedPhone,
}

#[derive(Debug, Default, Clone, Serialize, Deserialize)]
#[serde(default)]
struct DayTotals {
    tool_calls: u64,
    worked_s: u64,
    waited_s: u64,
    sessions: u64,
    prompts: u64,
}

#[derive(Debug, Default, Serialize, Deserialize)]
#[serde(default)]
struct SavedPhone {
    all_time: PhoneCounts,
    today: PhoneCounts,
    today_date: String,
    first_answer_at: Option<i64>,
    first_image_at: Option<i64>,
}

impl Stats {
    /// Loads the counter file. A file that can't be read is moved aside, not overwritten.
    pub fn open(projects_dir: PathBuf, file: Option<PathBuf>) -> Self {
        let saved = file.as_deref().map(load).unwrap_or_default();
        Self {
            projects_dir,
            file,
            tz: TimeZone::system(),
            started: Timestamp::now(),
            ready: AtomicBool::new(false),
            files: Mutex::new(HashMap::new()),
            state: Mutex::new(State {
                saved,
                dirty: false,
                blocked: HashMap::new(),
            }),
        }
    }

    /// Scans the transcripts, then keeps up with them and saves the file when it changed.
    pub async fn run(self: Arc<Self>) {
        loop {
            let stats = Arc::clone(&self);
            let done = tokio::task::spawn_blocking(move || {
                stats.refresh();
                stats.freeze();
                stats.save();
            })
            .await;
            if let Err(e) = done {
                warn!(error = %e, "counting stats failed");
            }
            self.ready.store(true, Ordering::Release);
            tokio::time::sleep(REFRESH_EVERY).await;
        }
    }

    /// Reads what was added to the transcripts, and drops files that are gone.
    fn refresh(&self) {
        let paths = transcript_paths(&self.projects_dir);
        let Ok(mut files) = self.files.lock() else {
            return;
        };
        files.retain(|path, _| paths.contains(path));
        for path in paths {
            let file = files
                .entry(path.clone())
                .or_insert_with(|| FileStats::new(path));
            if let Err(e) = file.refresh() {
                debug!(error = %e, "reading a transcript for stats failed");
            }
        }
    }

    /// Rolls up the days before yesterday that aren't in the file yet.
    fn freeze(&self) {
        let today = self.today();
        let Ok(cutoff) = today.yesterday().and_then(|d| d.yesterday()) else {
            return;
        };
        let (Ok(files), Ok(mut state)) = (self.files.lock(), self.state.lock()) else {
            return;
        };
        // No transcripts at all means the folder couldn't be read: freezing now would lose days.
        if files.is_empty() {
            return;
        }
        let saved = &mut state.saved;
        let frozen = saved.frozen_through.as_deref().and_then(parse_date);
        if frozen.is_some_and(|f| f >= cutoff) {
            return;
        }
        let from = frozen.map_or(i64::MIN, |f| self.day_after(f));
        let to = self.day_after(cutoff);
        let tally = Tally::count(&files, &self.tz, from, to);

        for (date, projects) in &tally.days {
            let day = saved.days.entry(date.to_string()).or_default();
            for (project, counts) in projects {
                let totals = day.entry(project.clone()).or_default();
                totals.tool_calls += counts.tool_calls();
                totals.worked_s += ms_to_s(counts.worked_ms);
                totals.waited_s += ms_to_s(counts.waited_ms);
                totals.sessions += counts.sessions;
                totals.prompts += counts.prompts;
                let tools = saved.tools.entry(project.clone()).or_default();
                for (tool, n) in &counts.tools {
                    *tools.entry(tool.clone()).or_default() += n;
                }
            }
        }
        saved.records = merge_records(std::mem::take(&mut saved.records), tally.records());
        for (project, (first, last)) in activity_of(&files) {
            let entry = saved.activity.entry(project).or_insert((first, last));
            *entry = (entry.0.min(first), entry.1.max(last));
        }
        saved.data_since = min_opt(saved.data_since, data_since(&files));
        saved.frozen_through = Some(cutoff.to_string());
        state.dirty = true;
    }

    fn save(&self) {
        let Some(path) = &self.file else {
            return;
        };
        let Ok(mut state) = self.state.lock() else {
            return;
        };
        if !state.dirty {
            return;
        }
        state.saved.version = FILE_VERSION;
        match write_atomic(path, &state.saved) {
            Ok(()) => state.dirty = false,
            Err(e) => warn!(error = %e, "saving stats failed"),
        }
    }

    /// herdr reported a new status for `agent`; `old` is `None` for an agent seen for the first time.
    pub fn status_changed(&self, agent: &str, old: Option<AgentStatus>, new: AgentStatus) {
        let Ok(mut state) = self.state.lock() else {
            return;
        };
        if new == AgentStatus::Blocked {
            state.blocked.entry(agent.to_owned()).or_insert(Blocked {
                since: now_ms(),
                timed: old.is_some(),
            });
        } else {
            state.blocked.remove(agent);
        }
    }

    pub fn agent_gone(&self, agent: &str) {
        if let Ok(mut state) = self.state.lock() {
            state.blocked.remove(agent);
        }
    }

    pub fn prompted(&self, images: usize) {
        let images = images as u64;
        self.count(|c| {
            c.prompts += 1;
            c.images += images;
        });
        if images > 0
            && let Ok(mut state) = self.state.lock()
        {
            state.saved.phone.first_image_at.get_or_insert(now_ms());
        }
    }

    pub fn answered(&self, agent: &str) {
        let quickest = self.state.lock().ok().and_then(|mut state| {
            state.saved.phone.first_answer_at.get_or_insert(now_ms());
            let blocked = state.blocked.remove(agent)?;
            blocked
                .timed
                .then(|| u64::try_from(now_ms() - blocked.since).unwrap_or(0))
        });
        self.count(|c| {
            c.answers += 1;
            if let Some(ms) = quickest {
                c.quickest_answer_ms = Some(c.quickest_answer_ms.map_or(ms, |q| q.min(ms)));
            }
        });
    }

    pub fn started(&self) {
        self.count(|c| c.started += 1);
    }

    pub fn closed(&self) {
        self.count(|c| c.closed += 1);
    }

    /// Applies `f` to today's and the all-time phone counts.
    fn count(&self, f: impl Fn(&mut PhoneCounts)) {
        let today = self.today().to_string();
        let Ok(mut state) = self.state.lock() else {
            return;
        };
        let phone = &mut state.saved.phone;
        if phone.today_date != today {
            phone.today = PhoneCounts::default();
            phone.today_date = today;
        }
        f(&mut phone.today);
        f(&mut phone.all_time);
        state.dirty = true;
    }

    /// Tool calls, worked and waited time of `sessions` (subagents included) since `since`, in
    /// Unix milliseconds. A turn counts when it ends after `since`.
    pub fn totals(&self, sessions: &HashSet<&str>, since: i64) -> QuestStats {
        let Ok(files) = self.files.lock() else {
            return QuestStats::default();
        };
        let mut calls = HashSet::new();
        let mut turns = HashSet::new();
        let (mut worked, mut waited) = (0, 0);
        for file in files.values().filter(|f| sessions.contains(f.session_id())) {
            for call in file.tool_calls().iter().filter(|c| c.at >= since) {
                calls.insert(call.id.as_str());
            }
            // A subagent's turns are inside its parent's.
            if file.is_subagent() {
                continue;
            }
            for turn in file.turns().iter().filter(|t| t.end >= since) {
                if turns.insert(turn.id.as_str()) {
                    worked += turn.worked();
                    waited += turn.waited_ms();
                }
            }
        }
        QuestStats {
            tool_calls: calls.len() as u64,
            worked_minutes: ms_to_minutes(worked),
            waited_minutes: ms_to_minutes(waited),
        }
    }

    pub fn view(&self, agents: &[LiveAgent]) -> Result<StatsView> {
        if !self.ready.load(Ordering::Acquire) {
            return Err(ServiceError::StatsNotReady);
        }
        let files = self.files.lock().map_err(|_| poisoned())?;
        let state = self.state.lock().map_err(|_| poisoned())?;
        let saved = &state.saved;
        let now = now_ms();
        let today = self.today();
        let today_start = self.start_of(today);
        let week: Vec<Date> = (0..7i64)
            .rev()
            .filter_map(|n| today.checked_sub(jiff::Span::new().days(n)).ok())
            .collect();
        let frozen = saved.frozen_through.as_deref().and_then(parse_date);
        let live_from = frozen.map_or(i64::MIN, |f| self.day_after(f));
        let week_from = week.first().map_or(today_start, |d| self.start_of(*d));
        let tally = Tally::count(&files, &self.tz, live_from.min(week_from), i64::MAX);
        let live_days = || {
            tally
                .days
                .iter()
                .filter(move |(d, _)| frozen.is_none_or(|f| **d > f))
        };

        let mut activity: BTreeMap<String, (i64, i64)> = saved.activity.clone();
        for (project, (first, last)) in activity_of(&files) {
            let entry = activity.entry(project).or_insert((first, last));
            *entry = (entry.0.min(first), entry.1.max(last));
        }
        let mut projects: Vec<ProjectStats> = activity
            .iter()
            .map(|(project, &(first, last))| {
                let mut all_time = ProjectAllTime {
                    tools: saved.tools.get(project).cloned().unwrap_or_default(),
                    first_activity: Some(rfc3339(first)),
                    last_activity: Some(rfc3339(last)),
                    ..ProjectAllTime::default()
                };
                let mut best: Option<DayCount> = None;
                for (date, day) in &saved.days {
                    if let Some(totals) = day.get(project) {
                        all_time.sessions += totals.sessions;
                        best = better_day(best, date.clone(), totals.tool_calls);
                    }
                }
                for (date, day) in live_days() {
                    if let Some(counts) = day.get(project) {
                        all_time.sessions += counts.sessions;
                        for (tool, n) in &counts.tools {
                            *all_time.tools.entry(tool.clone()).or_default() += n;
                        }
                        best = better_day(best, date.to_string(), counts.tool_calls());
                    }
                }
                all_time.tool_calls = all_time.tools.values().sum();
                all_time.best_day = best;
                let today = tally
                    .days
                    .get(&today)
                    .and_then(|d| d.get(project))
                    .map(Counts::view)
                    .unwrap_or_else(|| Counts::default().view());
                ProjectStats {
                    project: project.clone(),
                    today,
                    all_time,
                }
            })
            .collect();
        projects.sort_by(|a, b| b.all_time.last_activity.cmp(&a.all_time.last_activity));

        let hourly = week
            .iter()
            .map(|date| {
                let mut hours = vec![0; 24];
                for counts in tally.days.get(date).into_iter().flat_map(|d| d.values()) {
                    for (h, n) in counts.hourly.iter().enumerate() {
                        hours[h] += n;
                    }
                }
                hours
            })
            .collect();

        // The week's frozen days are in both, which a maximum doesn't mind.
        let records = merge_records(saved.records.clone(), tally.records());

        let phone = &saved.phone;
        let today_phone = if phone.today_date == today.to_string() {
            phone.today.clone()
        } else {
            PhoneCounts::default()
        };

        Ok(StatsView {
            generated_at: rfc3339(now),
            time_zone: self.tz.iana_name().unwrap_or("UTC").to_owned(),
            today: today.to_string(),
            data_since: min_opt(saved.data_since, data_since(&files)).map(rfc3339),
            observed_since: rfc3339(self.started.as_millisecond()),
            projects,
            sessions: sessions(&files, agents, &state.blocked, today_start, now),
            week: WeekStats {
                days: week.iter().map(Date::to_string).collect(),
                hourly,
            },
            phone: PhoneStats {
                today: today_phone,
                all_time: phone.all_time.clone(),
                first_answer_at: phone.first_answer_at.map(rfc3339),
                first_image_at: phone.first_image_at.map(rfc3339),
            },
            records,
        })
    }

    fn today(&self) -> Date {
        self.tz.to_datetime(Timestamp::now()).date()
    }

    /// The first millisecond of `date`, local time.
    fn start_of(&self, date: Date) -> i64 {
        date.to_zoned(self.tz.clone())
            .map_or(i64::MIN, |z| z.timestamp().as_millisecond())
    }

    fn day_after(&self, date: Date) -> i64 {
        date.tomorrow().map_or(i64::MAX, |d| self.start_of(d))
    }
}

/// Transcript counts for local days, each tool call, turn and session counted once even when two
/// files hold copies of the same history.
#[derive(Default)]
struct Tally {
    days: BTreeMap<Date, BTreeMap<String, Counts>>,
    /// Turns as (start, end), for how many worked at once.
    spans: Vec<(i64, i64)>,
    /// The longest worked time of one turn, and the day it ended.
    longest: Option<(i64, Date)>,
}

#[derive(Default, Clone)]
struct Counts {
    tools: BTreeMap<String, u64>,
    hourly: [u64; 24],
    worked_ms: i64,
    waited_ms: i64,
    prompts: u64,
    sessions: u64,
}

impl Counts {
    fn tool_calls(&self) -> u64 {
        self.tools.values().sum()
    }

    fn view(&self) -> ProjectDay {
        ProjectDay {
            tool_calls: self.tools.clone(),
            hourly: self.hourly.to_vec(),
            worked_minutes: ms_to_minutes(self.worked_ms),
            waited_minutes: ms_to_minutes(self.waited_ms),
            prompts: self.prompts,
        }
    }
}

impl Tally {
    /// Counts what happened in `from..to` (Unix milliseconds). Turns go by the time they ended.
    fn count(files: &HashMap<PathBuf, FileStats>, tz: &TimeZone, from: i64, to: i64) -> Self {
        let mut tally = Self::default();
        let mut calls = HashSet::new();
        let mut turns = HashSet::new();
        let mut sessions = HashSet::new();
        let in_range = |at: i64| (from..to).contains(&at);
        for file in files.values() {
            let Some(cwd) = file.cwd() else {
                continue;
            };
            let (project, _) = project_of(cwd);
            for call in file.tool_calls() {
                if !in_range(call.at) || !calls.insert(call.id.as_str()) {
                    continue;
                }
                let time = local(tz, call.at);
                let counts = tally.counts(time.date(), &project);
                *counts.tools.entry(call.tool.clone()).or_default() += 1;
                counts.hourly[hour(time)] += 1;
            }
            if file.is_subagent() {
                continue;
            }
            if let Some(first) = file.first_activity()
                && in_range(first)
                && sessions.insert(file.session_id())
            {
                tally.counts(local(tz, first).date(), &project).sessions += 1;
            }
            for turn in file.turns() {
                if !in_range(turn.end) || !turns.insert(turn.id.as_str()) {
                    continue;
                }
                let date = local(tz, turn.end).date();
                let counts = tally.counts(date, &project);
                counts.worked_ms += turn.worked();
                counts.waited_ms += turn.waited_ms();
                counts.prompts += u64::from(turn.human);
                tally.spans.push((turn.start, turn.end));
                if tally.longest.is_none_or(|(ms, _)| turn.worked() > ms) {
                    tally.longest = Some((turn.worked(), date));
                }
            }
        }
        tally
    }

    fn counts(&mut self, date: Date, project: &str) -> &mut Counts {
        self.days
            .entry(date)
            .or_default()
            .entry(project.to_owned())
            .or_default()
    }

    fn records(&self) -> StatRecords {
        let mut records = StatRecords::default();
        for (date, projects) in &self.days {
            let total = projects.values().map(Counts::tool_calls).sum();
            records.busiest_day = better_day(records.busiest_day, date.to_string(), total);
            let mut tools: BTreeMap<&str, u64> = BTreeMap::new();
            for counts in projects.values() {
                for (tool, n) in &counts.tools {
                    *tools.entry(tool).or_default() += n;
                }
            }
            for (tool, count) in tools {
                if records
                    .most_of_one_tool
                    .as_ref()
                    .is_none_or(|r| count > r.count)
                {
                    records.most_of_one_tool = Some(ToolDay {
                        date: date.to_string(),
                        tool: tool.to_owned(),
                        count,
                    });
                }
            }
        }
        records.longest_turn = self.longest.map(|(ms, date)| TurnRecord {
            date: date.to_string(),
            minutes: ms_to_minutes(ms),
        });
        records.most_working_at_once = most_at_once(&self.spans).map(|(at, count)| Concurrency {
            at: rfc3339(at),
            count,
        });
        records
    }
}

/// The most spans covering one moment, and the first moment it happened.
fn most_at_once(spans: &[(i64, i64)]) -> Option<(i64, u64)> {
    let mut edges: Vec<(i64, i64)> = spans
        .iter()
        .filter(|(s, e)| e > s)
        .flat_map(|&(s, e)| [(s, 1), (e, -1)])
        .collect();
    // Ends before starts at the same moment: back-to-back turns don't overlap.
    edges.sort_unstable();
    let mut now = 0i64;
    let mut best: Option<(i64, u64)> = None;
    for (at, delta) in edges {
        now += delta;
        let count = u64::try_from(now).unwrap_or(0);
        if best.is_none_or(|(_, b)| count > b) {
            best = Some((at, count));
        }
    }
    best.filter(|(_, count)| *count > 0)
}

fn merge_records(a: StatRecords, b: StatRecords) -> StatRecords {
    StatRecords {
        busiest_day: max_by(a.busiest_day, b.busiest_day, |r| r.tool_calls),
        most_of_one_tool: max_by(a.most_of_one_tool, b.most_of_one_tool, |r| r.count),
        longest_turn: max_by(a.longest_turn, b.longest_turn, |r| r.minutes),
        most_working_at_once: max_by(a.most_working_at_once, b.most_working_at_once, |r| r.count),
    }
}

/// The larger of two, by `key`; `a` on a tie, so the earlier record stays.
fn max_by<T>(a: Option<T>, b: Option<T>, key: impl Fn(&T) -> u64) -> Option<T> {
    match (a, b) {
        (Some(a), Some(b)) => Some(if key(&b) > key(&a) { b } else { a }),
        (a, b) => a.or(b),
    }
}

fn better_day(best: Option<DayCount>, date: String, tool_calls: u64) -> Option<DayCount> {
    if tool_calls == 0 {
        return best;
    }
    max_by(best, Some(DayCount { date, tool_calls }), |d| d.tool_calls)
}

/// First and last activity by project, over the transcripts on disk.
fn activity_of(files: &HashMap<PathBuf, FileStats>) -> BTreeMap<String, (i64, i64)> {
    let mut activity = BTreeMap::new();
    for file in files.values() {
        let (Some(cwd), Some(first), Some(last)) =
            (file.cwd(), file.first_activity(), file.last_activity())
        else {
            continue;
        };
        let entry = activity.entry(project_of(cwd).0).or_insert((first, last));
        *entry = (entry.0.min(first), entry.1.max(last));
    }
    activity
}

fn data_since(files: &HashMap<PathBuf, FileStats>) -> Option<i64> {
    files.values().filter_map(FileStats::first_activity).min()
}

/// Today's working and waiting intervals per session, and every session open in herdr.
fn sessions(
    files: &HashMap<PathBuf, FileStats>,
    agents: &[LiveAgent],
    blocked: &HashMap<AgentId, Blocked>,
    today_start: i64,
    now: i64,
) -> Vec<SessionStats> {
    let by_session: HashMap<&str, &LiveAgent> = agents
        .iter()
        .filter_map(|a| Some((a.session_id.as_deref()?, a)))
        .collect();
    let mut main: Vec<&FileStats> = files
        .values()
        .filter(|f| !f.is_subagent())
        .filter(|f| {
            f.last_activity().is_some_and(|l| l >= today_start)
                || by_session.contains_key(f.session_id())
        })
        .collect();
    // Newest first, so a file that copies older history claims its turns.
    main.sort_by_key(|f| std::cmp::Reverse(f.last_activity()));

    let mut shown_turns = HashSet::new();
    let mut shown_agents = HashSet::new();
    let mut out = Vec::new();
    for file in main {
        let agent = by_session.get(file.session_id()).copied();
        let (project, worktree) = match agent {
            Some(a) => (a.project.clone(), a.worktree.clone()),
            None => project_of(file.cwd().unwrap_or_default()),
        };
        let status = agent.map(|a| a.status);
        let blocked_since = agent.and_then(|a| blocked.get(&a.id)).map(|b| b.since);
        let turns = file.turns();
        let mut intervals = Vec::new();
        for (i, turn) in turns.iter().enumerate() {
            if !shown_turns.insert(turn.id.as_str()) {
                continue;
            }
            let last = i + 1 == turns.len();
            let running = last
                && turn.worked_ms.is_none()
                && matches!(status, Some(AgentStatus::Working | AgentStatus::Blocked));
            let waiting_now = (last && status == Some(AgentStatus::Blocked)).then(|| {
                file.pending_since()
                    .filter(|&p| p >= turn.start)
                    .or(blocked_since)
                    .unwrap_or(now)
            });
            if turn.end < today_start && !running {
                continue;
            }
            intervals.extend(turn_intervals(turn, running, waiting_now, now));
        }
        if status == Some(AgentStatus::Blocked)
            && intervals.last().is_none_or(|i: &Piece| i.end.is_some())
        {
            intervals.push(Piece {
                kind: IntervalKind::Waiting,
                start: blocked_since.unwrap_or(now),
                end: None,
            });
        }
        if let Some(a) = agent {
            shown_agents.insert(a.id.as_str());
        }
        out.push(SessionStats {
            session_id: Some(file.session_id().to_owned()),
            agent: agent.map(|a| a.id.clone()),
            project,
            worktree,
            intervals: clip(intervals, today_start),
        });
    }
    for agent in agents
        .iter()
        .filter(|a| !shown_agents.contains(a.id.as_str()))
    {
        let intervals = match blocked.get(&agent.id) {
            Some(b) if agent.status == AgentStatus::Blocked => vec![Piece {
                kind: IntervalKind::Waiting,
                start: b.since,
                end: None,
            }],
            _ => Vec::new(),
        };
        out.push(SessionStats {
            session_id: agent.session_id.clone(),
            agent: Some(agent.id.clone()),
            project: agent.project.clone(),
            worktree: agent.worktree.clone(),
            intervals: clip(intervals, today_start),
        });
    }
    out
}

struct Piece {
    kind: IntervalKind,
    start: i64,
    end: Option<i64>,
}

/// A turn as working and waiting pieces. `running`: still going on. `waiting_now`: when the wait
/// it is in right now started.
fn turn_intervals(turn: &Turn, running: bool, waiting_now: Option<i64>, now: i64) -> Vec<Piece> {
    let end = if running { now } else { turn.end };
    let mut waits: Vec<Span> = turn
        .waits
        .iter()
        .map(|w| Span {
            start: w.start.max(turn.start),
            end: w.end.min(end),
        })
        .filter(|w| w.end > w.start)
        .collect();
    waits.sort_by_key(|w| w.start);
    let mut pieces = Vec::new();
    let mut cursor = turn.start;
    for w in waits {
        let start = w.start.max(cursor);
        if w.end <= start {
            continue;
        }
        if start > cursor {
            pieces.push(piece(IntervalKind::Working, cursor, Some(start)));
        }
        pieces.push(piece(IntervalKind::Waiting, start, Some(w.end)));
        cursor = w.end;
    }
    match waiting_now.filter(|_| running) {
        Some(since) => {
            let since = since.max(cursor);
            if since > cursor {
                pieces.push(piece(IntervalKind::Working, cursor, Some(since)));
            }
            pieces.push(piece(IntervalKind::Waiting, since, None));
        }
        None if running => pieces.push(piece(IntervalKind::Working, cursor, None)),
        None if end > cursor => pieces.push(piece(IntervalKind::Working, cursor, Some(end))),
        None => {}
    }
    pieces
}

fn piece(kind: IntervalKind, start: i64, end: Option<i64>) -> Piece {
    Piece { kind, start, end }
}

/// Drops what ended before `from` and starts the rest no earlier than it.
fn clip(pieces: Vec<Piece>, from: i64) -> Vec<Interval> {
    pieces
        .into_iter()
        .filter(|p| p.end.is_none_or(|e| e > from))
        .map(|p| Interval {
            kind: p.kind,
            start: rfc3339(p.start.max(from)),
            end: p.end.map(rfc3339),
        })
        .collect()
}

/// Every `*.jsonl` under `<projects>/<project>/`, and subagents' under
/// `<projects>/<project>/<session>/subagents/`.
fn transcript_paths(projects_dir: &Path) -> HashSet<PathBuf> {
    let mut paths = HashSet::new();
    let jsonl = |dir: &Path, paths: &mut HashSet<PathBuf>| {
        for entry in fs::read_dir(dir).into_iter().flatten().flatten() {
            let path = entry.path();
            if path.extension().is_some_and(|e| e == "jsonl") && path.is_file() {
                paths.insert(path);
            }
        }
    };
    for project in fs::read_dir(projects_dir).into_iter().flatten().flatten() {
        let dir = project.path();
        if !dir.is_dir() {
            continue;
        }
        jsonl(&dir, &mut paths);
        for session in fs::read_dir(&dir).into_iter().flatten().flatten() {
            let subagents = session.path().join("subagents");
            if subagents.is_dir() {
                jsonl(&subagents, &mut paths);
            }
        }
    }
    paths
}

fn load(path: &Path) -> Saved {
    match fs::read(path) {
        Ok(raw) => match serde_json::from_slice(&raw) {
            Ok(saved) => saved,
            Err(e) => {
                let aside = path.with_extension("json.bad");
                warn!(error = %e, aside = %aside.display(), "the stats file can't be read; starting over");
                let _ = fs::rename(path, aside);
                Saved::default()
            }
        },
        Err(e) if e.kind() == io::ErrorKind::NotFound => Saved::default(),
        Err(e) => {
            warn!(error = %e, "the stats file can't be read; starting over");
            Saved::default()
        }
    }
}

/// Writes next to `path` and renames, so a crash never leaves half a file.
fn write_atomic(path: &Path, saved: &Saved) -> io::Result<()> {
    if let Some(dir) = path.parent() {
        fs::create_dir_all(dir)?;
    }
    let json = serde_json::to_vec_pretty(saved).map_err(io::Error::other)?;
    let tmp = path.with_extension("json.tmp");
    let mut file = fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&tmp)?;
    file.write_all(&json)?;
    file.sync_all()?;
    fs::rename(tmp, path)
}

fn local(tz: &TimeZone, ms: i64) -> jiff::civil::DateTime {
    tz.to_datetime(Timestamp::from_millisecond(ms).unwrap_or(Timestamp::UNIX_EPOCH))
}

fn hour(time: jiff::civil::DateTime) -> usize {
    usize::try_from(time.hour()).unwrap_or(0).min(23)
}

fn parse_date(s: &str) -> Option<Date> {
    s.parse().ok()
}

fn rfc3339(ms: i64) -> String {
    Timestamp::from_millisecond(ms)
        .unwrap_or(Timestamp::UNIX_EPOCH)
        .to_string()
}

fn now_ms() -> i64 {
    Timestamp::now().as_millisecond()
}

fn ms_to_s(ms: i64) -> u64 {
    u64::try_from(ms / 1000).unwrap_or(0)
}

fn ms_to_minutes(ms: i64) -> u64 {
    u64::try_from((ms + 30_000) / 60_000).unwrap_or(0)
}

fn min_opt(a: Option<i64>, b: Option<i64>) -> Option<i64> {
    match (a, b) {
        (Some(a), Some(b)) => Some(a.min(b)),
        (a, b) => a.or(b),
    }
}

fn poisoned() -> ServiceError {
    ServiceError::Upstream("stats lock poisoned".into())
}

#[cfg(test)]
mod tests {
    use std::io::Write;

    use serde_json::{Value, json};

    use super::*;

    fn at(ms_ago: i64) -> String {
        rfc3339(now_ms() - ms_ago)
    }

    fn lines(cwd: &str, turn: &str, ago: i64, calls: &[(&str, &str)], wait_ms: i64) -> Vec<Value> {
        let mut out = vec![
            json!({"type": "user", "uuid": turn, "timestamp": at(ago), "cwd": cwd,
            "turnOrigin": "human", "message": {"content": "go"}}),
        ];
        for (i, (id, tool)) in calls.iter().enumerate() {
            let called = ago - 1000 * (i as i64 + 1);
            out.push(
                json!({"type": "assistant", "uuid": format!("a{id}"), "timestamp": at(called),
                "message": {"content": [{"type": "tool_use", "id": id, "name": tool}]}}),
            );
            let source = if i == 0 && wait_ms > 0 {
                "user_temporary"
            } else {
                "config"
            };
            out.push(
                json!({"type": "user", "uuid": format!("r{id}"), "timestamp": at(called - wait_ms),
                "message": {"content": [{"type": "tool_result", "tool_use_id": id}]},
                "permissionDecision": {"source": source}}),
            );
        }
        let end = ago - 1000 * (calls.len() as i64 + 1) - wait_ms;
        let span = ago - end;
        out.push(
            json!({"type": "system", "subtype": "turn_duration", "uuid": format!("d{turn}"),
            "timestamp": at(end), "durationMs": span - wait_ms}),
        );
        out
    }

    fn write(path: &Path, lines: &[Value]) {
        fs::create_dir_all(path.parent().expect("parent")).expect("mkdir");
        let mut file = fs::File::create(path).expect("create");
        for line in lines {
            writeln!(file, "{line}").expect("write");
        }
    }

    fn counted(projects: &Path, file: &Path) -> Arc<Stats> {
        let stats = Arc::new(Stats::open(projects.to_owned(), Some(file.to_owned())));
        stats.refresh();
        stats.freeze();
        stats.save();
        stats.ready.store(true, Ordering::Release);
        stats
    }

    const DAY: i64 = 24 * 60 * 60 * 1000;

    #[test]
    fn days_are_rolled_up_and_outlive_their_transcripts() {
        let dir = tempfile::tempdir().expect("tempdir");
        let projects = dir.path().join("projects");
        let file = dir.path().join("state/stats.json");
        let proj = projects.join("-home-u-proj");
        let old = lines(
            "/home/u/proj",
            "p-old",
            5 * DAY,
            &[("o1", "Bash"), ("o2", "Bash")],
            0,
        );
        write(&proj.join("old.jsonl"), &old);
        // A later file holding a copy of the same history counts its calls once.
        write(&proj.join("copy.jsonl"), &old);
        let new = lines("/home/u/proj", "p-new", 120_000, &[("n1", "Read")], 60_000);
        write(&proj.join("new.jsonl"), &new);
        let wt = lines(
            "/home/u/proj/.claude/worktrees/wt",
            "p-wt",
            30_000,
            &[("w1", "Edit")],
            0,
        );
        write(
            &projects.join("-home-u-proj--claude-worktrees-wt/wt.jsonl"),
            &wt,
        );

        let stats = counted(&projects, &file);
        let view = stats.view(&[]).expect("view");
        assert_eq!(view.projects.len(), 1, "the worktree counts for its folder");
        let p = &view.projects[0];
        assert_eq!(p.project, "proj");
        assert_eq!(p.all_time.tool_calls, 4);
        assert_eq!(p.all_time.tools.get("Bash"), Some(&2));
        assert_eq!(p.today.tool_calls.get("Read"), Some(&1));
        assert_eq!(p.today.tool_calls.get("Edit"), Some(&1));
        assert_eq!(p.today.prompts, 2);
        assert_eq!(p.today.waited_minutes, 1);
        assert_eq!(p.today.hourly.iter().sum::<u64>(), 2);
        assert_eq!(view.week.hourly.len(), 7);
        let busiest = view.records.busiest_day.expect("busiest");
        assert_eq!(busiest.tool_calls, 2);
        assert!(
            view.sessions
                .iter()
                .any(|s| s.worktree.as_deref() == Some("wt"))
        );

        stats.status_changed("ag", Some(AgentStatus::Working), AgentStatus::Blocked);
        stats.answered("ag");
        stats.prompted(2);
        stats.save();
        drop(stats);

        // Claude Code cleaned up the old transcripts; the rollup still has them.
        fs::remove_file(proj.join("old.jsonl")).expect("rm");
        fs::remove_file(proj.join("copy.jsonl")).expect("rm");
        let stats = counted(&projects, &file);
        let view = stats.view(&[]).expect("view");
        let p = &view.projects[0];
        assert_eq!(p.all_time.tool_calls, 4);
        assert_eq!(view.records.busiest_day.expect("busiest").tool_calls, 2);
        let phone = view.phone.all_time;
        assert_eq!((phone.prompts, phone.images, phone.answers), (1, 2, 1));
        assert!(phone.quickest_answer_ms.is_some());
        assert_eq!(view.phone.today, phone);
        assert!(view.phone.first_image_at.is_some());
    }

    #[test]
    fn nothing_is_frozen_without_transcripts() {
        let dir = tempfile::tempdir().expect("tempdir");
        let file = dir.path().join("stats.json");
        let stats = counted(&dir.path().join("missing"), &file);
        assert!(
            stats
                .state
                .lock()
                .expect("lock")
                .saved
                .frozen_through
                .is_none()
        );
    }

    #[test]
    fn an_answer_is_timed_only_from_a_wait_seen_starting() {
        let dir = tempfile::tempdir().expect("tempdir");
        let stats = counted(dir.path(), &dir.path().join("stats.json"));
        stats.status_changed("a", None, AgentStatus::Blocked);
        stats.answered("a");
        let view = stats.view(&[]).expect("view");
        assert_eq!(view.phone.all_time.answers, 1);
        assert_eq!(view.phone.all_time.quickest_answer_ms, None);
    }

    #[test]
    fn an_unreadable_file_is_kept_aside() {
        let dir = tempfile::tempdir().expect("tempdir");
        let file = dir.path().join("stats.json");
        fs::write(&file, "{not json").expect("write");
        let saved = load(&file);
        assert!(saved.frozen_through.is_none());
        assert!(dir.path().join("stats.json.bad").exists());
    }

    #[test]
    fn most_at_once_counts_overlaps_not_touching_ends() {
        assert_eq!(most_at_once(&[(0, 10), (5, 15), (8, 9)]), Some((8, 3)));
        assert_eq!(most_at_once(&[(0, 10), (10, 20)]), Some((0, 1)));
        assert_eq!(most_at_once(&[]), None);
    }

    #[test]
    fn a_running_turn_ends_now_and_shows_its_wait() {
        let turn = Turn {
            id: "t".into(),
            human: true,
            start: 0,
            end: 50,
            worked_ms: None,
            waits: vec![Span { start: 10, end: 20 }],
        };
        let kinds = |pieces: Vec<Piece>| -> Vec<(IntervalKind, i64, Option<i64>)> {
            pieces
                .into_iter()
                .map(|p| (p.kind, p.start, p.end))
                .collect()
        };
        use IntervalKind::{Waiting, Working};
        assert_eq!(
            kinds(turn_intervals(&turn, true, Some(40), 100)),
            [
                (Working, 0, Some(10)),
                (Waiting, 10, Some(20)),
                (Working, 20, Some(40)),
                (Waiting, 40, None)
            ]
        );
        assert_eq!(
            kinds(turn_intervals(&turn, false, None, 100)),
            [
                (Working, 0, Some(10)),
                (Waiting, 10, Some(20)),
                (Working, 20, Some(50))
            ]
        );
    }
}
