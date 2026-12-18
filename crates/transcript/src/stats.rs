//! Counts and times from one transcript file, for the overview: tool calls, turns and the waits
//! inside them. Never message text. Read incrementally like [`crate::Conversation`].

use std::collections::HashMap;
use std::fs::File;
use std::io::{BufRead, BufReader, Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

use serde_json::Value;

use crate::Result;
use crate::conversation::file_identity;
use crate::record::sniff_type;

/// A tool call. `id` is Claude Code's `tool_use.id`, unique across files, so copies of the same
/// history in two files (`continued-in`, resume) can be counted once.
#[derive(Debug, Clone)]
pub struct ToolCall {
    pub id: String,
    /// Unix milliseconds.
    pub at: i64,
    pub tool: String,
}

/// From one prompt to the end of Claude's answer.
#[derive(Debug, Clone)]
pub struct Turn {
    /// The prompt record's uuid.
    pub id: String,
    /// Typed by a person (not a task notification or a message from another session).
    pub human: bool,
    pub start: i64,
    /// The `turn_duration` record, or the turn's last record so far.
    pub end: i64,
    /// Claude Code's own working time for the turn, which leaves out waiting on prompts. `None`
    /// when the turn didn't end normally (interrupted, or still running).
    pub worked_ms: Option<i64>,
    /// Where the turn waited on a person: from a tool call to its result, when the result was a
    /// person's answer to a permission prompt, or an `AskUserQuestion`. Approximate: it includes
    /// the tool's run time after the answer.
    pub waits: Vec<Span>,
}

impl Turn {
    /// Milliseconds spent waiting on a person. Exact when Claude Code recorded the turn's duration.
    pub fn waited_ms(&self) -> i64 {
        match self.worked_ms {
            Some(worked) => self.end - self.start - worked,
            None => union_ms(&self.waits).min(self.end - self.start),
        }
    }

    pub fn worked(&self) -> i64 {
        self.end - self.start - self.waited_ms()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Span {
    pub start: i64,
    pub end: i64,
}

pub struct FileStats {
    path: PathBuf,
    offset: u64,
    file_id: Option<u64>,
    session_id: String,
    subagent: bool,
    cwd: Option<String>,
    first: Option<i64>,
    last: Option<i64>,
    tool_calls: Vec<ToolCall>,
    turns: Vec<Turn>,
    /// Calls of the current turn without a result yet: id to (time, tool).
    open_calls: HashMap<String, (i64, String)>,
}

impl FileStats {
    /// `path` is `<project>/<session>.jsonl`, or `<project>/<session>/subagents/<agent>.jsonl` for
    /// a subagent, whose tool calls count for its parent session and whose time is already inside
    /// the parent's turns.
    pub fn new(path: PathBuf) -> Self {
        let parent = path.parent();
        let subagent = parent
            .and_then(Path::file_name)
            .is_some_and(|n| n == "subagents");
        let session = if subagent {
            parent.and_then(Path::parent).and_then(Path::file_name)
        } else {
            path.file_stem()
        };
        Self {
            session_id: session
                .map(|s| s.to_string_lossy().into_owned())
                .unwrap_or_default(),
            subagent,
            path,
            offset: 0,
            file_id: None,
            cwd: None,
            first: None,
            last: None,
            tool_calls: Vec::new(),
            turns: Vec::new(),
            open_calls: HashMap::new(),
        }
    }

    /// Reads complete lines added since the last call; returns whether any were read.
    pub fn refresh(&mut self) -> Result<bool> {
        let mut file = File::open(&self.path)?;
        let meta = file.metadata()?;
        let file_id = file_identity(&meta);
        if meta.len() < self.offset || (self.file_id.is_some() && file_id != self.file_id) {
            // Truncated or replaced: start over.
            *self = Self::new(std::mem::take(&mut self.path));
        }
        self.file_id = file_id;
        if meta.len() == self.offset {
            return Ok(false);
        }
        file.seek(SeekFrom::Start(self.offset))?;
        let mut reader = BufReader::new(file.take(meta.len() - self.offset));
        let mut line = Vec::new();
        let mut read = false;
        loop {
            line.clear();
            let n = reader.read_until(b'\n', &mut line)?;
            // A line still being written is read again next time.
            if n == 0 || line.last() != Some(&b'\n') {
                break;
            }
            self.offset += n as u64;
            self.apply(&line);
            read = true;
        }
        Ok(read)
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn session_id(&self) -> &str {
        &self.session_id
    }

    pub fn is_subagent(&self) -> bool {
        self.subagent
    }

    /// The working directory of the first record.
    pub fn cwd(&self) -> Option<&str> {
        self.cwd.as_deref()
    }

    pub fn first_activity(&self) -> Option<i64> {
        self.first
    }

    pub fn last_activity(&self) -> Option<i64> {
        self.last
    }

    pub fn tool_calls(&self) -> &[ToolCall] {
        &self.tool_calls
    }

    pub fn turns(&self) -> &[Turn] {
        &self.turns
    }

    /// When the newest call still waiting for its result was made. While the session is blocked,
    /// that is when it started waiting.
    pub fn pending_since(&self) -> Option<i64> {
        self.open_calls.values().map(|(at, _)| *at).max()
    }

    fn apply(&mut self, line: &[u8]) {
        let line = line.trim_ascii();
        // Most records don't start with their type; those that do are mostly large and unused.
        if sniff_type(line).is_some_and(|t| !matches!(t, "user" | "assistant" | "system")) {
            return;
        }
        let Ok(value) = serde_json::from_slice::<Value>(line) else {
            return;
        };
        let Some(at) = value
            .get("timestamp")
            .and_then(Value::as_str)
            .and_then(|t| t.parse::<jiff::Timestamp>().ok())
            .map(|t| t.as_millisecond())
        else {
            return;
        };
        if self.cwd.is_none() {
            self.cwd = value.get("cwd").and_then(Value::as_str).map(str::to_owned);
        }
        self.first = Some(self.first.map_or(at, |f| f.min(at)));
        self.last = Some(self.last.map_or(at, |l| l.max(at)));
        match value.get("type").and_then(Value::as_str) {
            Some("assistant") => self.assistant(&value, at),
            Some("user") => self.user(&value, at),
            Some("system") if !self.subagent => self.system(&value, at),
            _ => {}
        }
    }

    fn assistant(&mut self, value: &Value, at: i64) {
        let Some(blocks) = value.pointer("/message/content").and_then(Value::as_array) else {
            return;
        };
        for block in blocks {
            if block.get("type").and_then(Value::as_str) != Some("tool_use") {
                continue;
            }
            let (Some(id), Some(tool)) = (
                block.get("id").and_then(Value::as_str),
                block.get("name").and_then(Value::as_str),
            ) else {
                continue;
            };
            self.tool_calls.push(ToolCall {
                id: id.to_owned(),
                at,
                tool: tool.to_owned(),
            });
            if !self.subagent {
                self.open_calls.insert(id.to_owned(), (at, tool.to_owned()));
            }
        }
        self.extend_turn(at);
    }

    fn user(&mut self, value: &Value, at: i64) {
        if self.subagent {
            return;
        }
        let content = value.pointer("/message/content");
        let results: Vec<&str> = content
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .filter(|b| b.get("type").and_then(Value::as_str) == Some("tool_result"))
            .filter_map(|b| b.get("tool_use_id").and_then(Value::as_str))
            .collect();
        if results.is_empty() {
            if let Some(human) = prompt_kind(value) {
                self.start_turn(value, at, human);
            }
            return;
        }
        let answered = value
            .pointer("/permissionDecision/source")
            .and_then(Value::as_str)
            .is_some_and(|s| s.starts_with("user"));
        for id in results {
            let Some((called, tool)) = self.open_calls.remove(id) else {
                continue;
            };
            if (answered || tool == "AskUserQuestion")
                && let Some(turn) = self.current_turn()
            {
                turn.waits.push(Span {
                    start: called.max(turn.start),
                    end: at,
                });
            }
        }
        self.extend_turn(at);
    }

    fn system(&mut self, value: &Value, at: i64) {
        if value.get("subtype").and_then(Value::as_str) != Some("turn_duration") {
            return;
        }
        let duration = value.get("durationMs").and_then(Value::as_i64);
        if let Some(turn) = self.current_turn() {
            turn.end = turn.end.max(at);
            // A turn resumed from another file can report more than its span here.
            turn.worked_ms = duration.map(|d| d.clamp(0, turn.end - turn.start));
        }
        self.open_calls.clear();
    }

    fn start_turn(&mut self, value: &Value, at: i64, human: bool) {
        let Some(id) = value.get("uuid").and_then(Value::as_str) else {
            return;
        };
        self.open_calls.clear();
        self.turns.push(Turn {
            id: id.to_owned(),
            human,
            start: at,
            end: at,
            worked_ms: None,
            waits: Vec::new(),
        });
    }

    /// The last turn, unless it already ended.
    fn current_turn(&mut self) -> Option<&mut Turn> {
        self.turns.last_mut().filter(|t| t.worked_ms.is_none())
    }

    fn extend_turn(&mut self, at: i64) {
        if let Some(turn) = self.current_turn() {
            turn.end = turn.end.max(at);
        }
    }
}

/// `Some(human)` for a record that starts a turn: a prompt, not plumbing or a compaction summary.
fn prompt_kind(value: &Value) -> Option<bool> {
    let flag = |f: &str| value.get(f).and_then(Value::as_bool).unwrap_or(false);
    if flag("isMeta") || flag("isCompactSummary") || flag("isVisibleInTranscriptOnly") {
        return None;
    }
    match value.get("turnOrigin").and_then(Value::as_str) {
        Some("human") => Some(true),
        Some("peer" | "task_notification") => Some(false),
        Some(_) => None,
        // Older Claude Code versions don't write `turnOrigin`.
        None => {
            (value.pointer("/origin/kind").and_then(Value::as_str) == Some("human")).then_some(true)
        }
    }
}

/// Total length of `spans`, counting overlaps once.
fn union_ms(spans: &[Span]) -> i64 {
    let mut spans = spans.to_vec();
    spans.sort_by_key(|s| s.start);
    let mut total = 0;
    let mut covered = i64::MIN;
    for s in spans {
        let start = s.start.max(covered);
        if s.end > start {
            total += s.end - start;
            covered = covered.max(s.end);
        }
    }
    total
}

#[cfg(test)]
mod tests {
    use std::io::Write;

    use serde_json::json;

    use super::*;

    const T0: &str = "2026-11-15T09:00:00.000Z";

    fn at(secs: i64) -> String {
        let t: jiff::Timestamp = T0.parse().expect("time");
        (t + jiff::SignedDuration::from_secs(secs)).to_string()
    }

    fn prompt(uuid: &str, secs: i64) -> Value {
        json!({"type": "user", "uuid": uuid, "timestamp": at(secs), "cwd": "/home/u/proj",
               "turnOrigin": "human", "message": {"role": "user", "content": "do it"}})
    }

    fn call(id: &str, tool: &str, secs: i64) -> Value {
        json!({"parentUuid": null, "type": "assistant", "uuid": format!("a-{id}"), "timestamp": at(secs),
               "message": {"content": [{"type": "tool_use", "id": id, "name": tool, "input": {}}]}})
    }

    fn result(id: &str, secs: i64, source: &str) -> Value {
        json!({"parentUuid": null, "type": "user", "uuid": format!("r-{id}"), "timestamp": at(secs),
               "message": {"content": [{"type": "tool_result", "tool_use_id": id, "content": "ok"}]},
               "permissionDecision": {"decision": "accept", "source": source}})
    }

    fn duration(secs: i64, ms: i64) -> Value {
        json!({"parentUuid": null, "type": "system", "subtype": "turn_duration", "uuid": format!("d{secs}"),
               "timestamp": at(secs), "durationMs": ms})
    }

    fn write(path: &Path, lines: &[Value]) {
        let mut file = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(path)
            .expect("open");
        for line in lines {
            writeln!(file, "{line}").expect("write");
        }
    }

    #[test]
    fn turns_waits_and_tool_calls() {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("s1.jsonl");
        write(
            &path,
            &[
                prompt("p1", 0),
                call("t1", "Bash", 10),
                // Waited on a permission prompt for 50 s, then the command ran.
                result("t1", 60, "user_temporary"),
                call("t2", "Read", 70),
                result("t2", 71, "config"),
                duration(100, 50_000),
                prompt("p2", 200),
                call("t3", "AskUserQuestion", 210),
                result("t3", 240, "config"),
                // Interrupted: no turn_duration, and a call left without a result.
                call("t4", "Edit", 250),
                prompt("p3", 300),
                call("t5", "Bash", 310),
            ],
        );
        let mut stats = FileStats::new(path.clone());
        assert!(stats.refresh().expect("refresh"));
        assert_eq!(stats.session_id(), "s1");
        assert_eq!(stats.cwd(), Some("/home/u/proj"));
        let tools: Vec<&str> = stats.tool_calls().iter().map(|c| c.tool.as_str()).collect();
        assert_eq!(tools, ["Bash", "Read", "AskUserQuestion", "Edit", "Bash"]);

        let turns = stats.turns();
        assert_eq!(turns.len(), 3);
        assert_eq!((turns[0].worked(), turns[0].waited_ms()), (50_000, 50_000));
        assert_eq!(turns[0].waits.len(), 1);
        assert_eq!(turns[1].worked_ms, None);
        assert_eq!(turns[1].end - turns[1].start, 50_000);
        assert_eq!(turns[1].waited_ms(), 30_000);
        let t0: jiff::Timestamp = T0.parse().expect("time");
        assert_eq!(stats.pending_since(), Some(t0.as_millisecond() + 310_000));

        // A half-written line waits for the rest.
        std::fs::OpenOptions::new()
            .append(true)
            .open(&path)
            .and_then(|mut f| f.write_all(br#"{"type":"system","subtype":"turn_dur"#))
            .expect("append");
        assert!(!stats.refresh().expect("refresh"));
        std::fs::OpenOptions::new()
            .append(true)
            .open(&path)
            .and_then(|mut f| {
                f.write_all(
                    format!(
                        "ation\",\"timestamp\":\"{}\",\"durationMs\":20000}}\n",
                        at(330)
                    )
                    .as_bytes(),
                )
            })
            .expect("append");
        assert!(stats.refresh().expect("refresh"));
        assert_eq!(stats.turns()[2].worked_ms, Some(20_000));
        assert_eq!(stats.pending_since(), None);
    }

    #[test]
    fn subagents_count_tool_calls_for_their_session() {
        let dir = tempfile::tempdir().expect("tempdir");
        let sub = dir.path().join("s1").join("subagents");
        std::fs::create_dir_all(&sub).expect("mkdir");
        let path = sub.join("agent-a.jsonl");
        write(
            &path,
            &[prompt("sp", 0), call("x1", "Grep", 5), duration(9, 9000)],
        );
        let mut stats = FileStats::new(path);
        stats.refresh().expect("refresh");
        assert!(stats.is_subagent());
        assert_eq!(stats.session_id(), "s1");
        assert_eq!(stats.tool_calls().len(), 1);
        assert!(stats.turns().is_empty());
    }

    #[test]
    fn overlapping_waits_count_once() {
        let spans = [
            Span { start: 0, end: 10 },
            Span { start: 5, end: 20 },
            Span { start: 30, end: 40 },
        ];
        assert_eq!(union_ms(&spans), 30);
    }
}
