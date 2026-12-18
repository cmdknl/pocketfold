//! Incremental transcript tailer and conversation rebuild.

use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::hash::{DefaultHasher, Hash, Hasher};
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

use pocket_api::{Message, MessageBody, MessageId};

use crate::Result;
use crate::paths::{MAX_HOPS, sibling};
use crate::record::{Block, Item, Line, Record, parse_line};
use crate::redact::redact;

/// Counters for health checks and metadata-only logging.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Diagnostics {
    /// Conversation records indexed (unique uuids).
    pub records: usize,
    /// Lines that were not valid JSON (excluding a partial last line).
    pub invalid_lines: usize,
    /// Lines whose uuid was already seen.
    pub duplicate_records: usize,
    /// The last rebuild hit a missing parent and fell back to file order.
    pub fallback: bool,
    /// Bytes buffered for a trailing, not yet complete line.
    pub partial_bytes: usize,
}

/// One Claude Code session transcript, projected to the chat render model.
pub struct Conversation {
    path: PathBuf,
    session_id: String,
    offset: u64,
    file_id: Option<u64>,
    partial: Vec<u8>,
    records: Vec<Record>,
    index: HashMap<String, usize>,
    title: Option<String>,
    agent_name: Option<String>,
    last_activity: Option<String>,
    continued_in: Option<String>,
    messages: Vec<Message>,
    /// Tool result message id -> (record index, result index).
    results: HashMap<MessageId, (usize, usize)>,
    fingerprint: u64,
    diagnostics: Diagnostics,
}

impl Conversation {
    /// Loads `path`, following `continued-in` links to the newest file.
    pub fn load(path: impl AsRef<Path>) -> Result<Self> {
        let mut conversation = Self::empty(path.as_ref().to_path_buf());
        conversation.refresh()?;
        Ok(conversation)
    }

    fn empty(path: PathBuf) -> Self {
        let session_id = path
            .file_stem()
            .map(|s| s.to_string_lossy().into_owned())
            .unwrap_or_default();
        Self {
            path,
            session_id,
            offset: 0,
            file_id: None,
            partial: Vec::new(),
            records: Vec::new(),
            index: HashMap::new(),
            title: None,
            agent_name: None,
            last_activity: None,
            continued_in: None,
            messages: Vec::new(),
            results: HashMap::new(),
            fingerprint: 0,
            diagnostics: Diagnostics::default(),
        }
    }

    /// Reads whatever was appended since the last call and switches to a continuation file
    /// when one appears. Returns whether the visible messages changed.
    pub fn refresh(&mut self) -> Result<bool> {
        let before = self.fingerprint;
        let mut seen = HashSet::from([self.path.clone()]);
        let mut grew = self.ingest()?;
        for _ in 0..MAX_HOPS {
            let Some(next) = self
                .continued_in
                .as_deref()
                .and_then(|id| sibling(&self.path, id))
            else {
                break;
            };
            if !next.is_file() || !seen.insert(next.clone()) {
                break;
            }
            *self = Self::empty(next);
            self.ingest()?;
            grew = true;
        }
        if grew {
            self.rebuild();
        }
        Ok(self.fingerprint != before)
    }

    /// Visible messages, oldest first. Ids are record uuids and stable across refreshes.
    pub fn messages(&self) -> &[Message] {
        &self.messages
    }

    /// Full, redacted (not truncated) output for a `ToolResult` message.
    pub fn full_tool_output(&self, message_id: &str) -> Option<String> {
        let &(record, result) = self.results.get(message_id)?;
        match &self.records.get(record)?.item {
            Item::ToolResults(results) => results.get(result).map(|r| redact(&r.raw)),
            _ => None,
        }
    }

    /// Latest Claude-generated session title (redacted), falling back to the agent name.
    pub fn title(&self) -> Option<&str> {
        self.title.as_deref().or(self.agent_name.as_deref())
    }

    /// RFC 3339 timestamp of the newest record.
    pub fn last_activity(&self) -> Option<&str> {
        self.last_activity.as_deref()
    }

    /// Session id of the file currently shown (after following `continued-in`).
    pub fn session_id(&self) -> &str {
        &self.session_id
    }

    /// Transcript file currently shown.
    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn diagnostics(&self) -> Diagnostics {
        Diagnostics {
            partial_bytes: self.partial.len(),
            ..self.diagnostics.clone()
        }
    }

    /// Reads new bytes; returns whether any line was consumed.
    fn ingest(&mut self) -> Result<bool> {
        let mut file = File::open(&self.path)?;
        let meta = file.metadata()?;
        let file_id = file_identity(&meta);
        if meta.len() < self.offset || (self.file_id.is_some() && file_id != self.file_id) {
            // Truncated or replaced: start over.
            *self = Self::empty(std::mem::take(&mut self.path));
        }
        self.file_id = file_id;
        file.seek(SeekFrom::Start(self.offset))?;
        let read = file.read_to_end(&mut self.partial)?;
        self.offset += read as u64;
        let Some(last_newline) = self.partial.iter().rposition(|&b| b == b'\n') else {
            return Ok(false);
        };
        let rest = self.partial.split_off(last_newline + 1);
        let complete = std::mem::replace(&mut self.partial, rest);
        for line in complete.split(|&b| b == b'\n') {
            self.apply(parse_line(line));
        }
        Ok(true)
    }

    fn apply(&mut self, line: Line) {
        match line {
            Line::Record(record) => {
                self.touch(record.timestamp.as_deref());
                if self.index.contains_key(&record.uuid) {
                    self.diagnostics.duplicate_records += 1;
                    return;
                }
                self.index.insert(record.uuid.clone(), self.records.len());
                self.records.push(record);
                self.diagnostics.records = self.records.len();
            }
            Line::Title(title) => self.title = Some(title),
            Line::AgentName(name) => self.agent_name = Some(name),
            Line::ContinuedIn {
                session_id,
                timestamp,
            } => {
                self.touch(timestamp.as_deref());
                self.continued_in = Some(session_id);
            }
            Line::Invalid => self.diagnostics.invalid_lines += 1,
            Line::Ignored => {}
        }
    }

    fn touch(&mut self, timestamp: Option<&str>) {
        // ISO-8601 UTC strings order lexicographically.
        if let Some(ts) = timestamp
            && self.last_activity.as_deref().is_none_or(|last| ts > last)
        {
            self.last_activity = Some(ts.to_owned());
        }
    }

    /// Indices of visible records in file order.
    fn visible(&mut self) -> Vec<usize> {
        let Some(leaf) = self.records.iter().rposition(|r| !r.sidechain) else {
            return Vec::new();
        };
        let mut path = HashSet::new();
        let mut current = Some(leaf);
        let mut missing_parent = false;
        while let Some(i) = current {
            if !path.insert(i) {
                break; // cycle
            }
            let record = &self.records[i];
            let next = match (&record.parent, &record.item) {
                (Some(parent), _) => {
                    let found = self.index.get(parent).copied();
                    missing_parent |= found.is_none();
                    found
                }
                // A compaction boundary is a new root; bridge to the pre-compaction tail.
                (None, Item::Compaction) => record
                    .logical_parent
                    .as_ref()
                    .and_then(|p| self.index.get(p).copied()),
                (None, _) => None,
            };
            current = next;
        }
        self.diagnostics.fallback = missing_parent;
        let on_path = |id: &Option<String>| {
            id.as_ref()
                .and_then(|id| self.index.get(id))
                .is_some_and(|i| path.contains(i))
        };
        self.records
            .iter()
            .enumerate()
            .filter(|(i, r)| {
                !r.sidechain
                    && (missing_parent
                        || path.contains(i)
                        || (matches!(r.item, Item::ToolResults(_))
                            && (on_path(&r.parent) || on_path(&r.source_tool))))
            })
            .map(|(i, _)| i)
            .collect()
    }

    fn rebuild(&mut self) {
        let visible = self.visible();
        let records = &self.records;

        // Tool names come from any record: assistant lines can land after their results.
        let mut tool_names: HashMap<&str, &str> = HashMap::new();
        let mut groups: HashMap<&str, Vec<usize>> = HashMap::new();
        let mut result_for_tool: HashMap<&str, (usize, usize)> = HashMap::new();
        for record in records {
            if let Item::Assistant {
                block: Block::ToolUse { id, name, .. },
                ..
            } = &record.item
            {
                tool_names.insert(id, name);
            }
        }
        for &i in &visible {
            match &records[i].item {
                Item::Assistant {
                    message_id: Some(id),
                    ..
                } => groups.entry(id).or_default().push(i),
                Item::ToolResults(results) => {
                    for (j, r) in results.iter().enumerate() {
                        result_for_tool.entry(&r.tool_use_id).or_insert((i, j));
                    }
                }
                _ => {}
            }
        }

        let mut messages = Vec::new();
        let mut result_ids = HashMap::new();
        let mut emitted_groups = HashSet::new();
        let mut emitted_results = HashSet::new();
        let mut emit_result = |messages: &mut Vec<Message>, i: usize, j: usize| {
            if !emitted_results.insert((i, j)) {
                return;
            }
            let record = &records[i];
            let Item::ToolResults(results) = &record.item else {
                return;
            };
            let Some(r) = results.get(j) else { return };
            let id = if j == 0 {
                record.uuid.clone()
            } else {
                format!("{}#{j}", record.uuid)
            };
            result_ids.insert(id.clone(), (i, j));
            messages.push(Message {
                id,
                timestamp: record.timestamp.clone(),
                body: MessageBody::ToolResult {
                    tool: tool_names
                        .get(r.tool_use_id.as_str())
                        .map_or_else(|| "tool".to_owned(), |n| (*n).to_owned()),
                    call_id: call_id(&r.tool_use_id),
                    preview: r.preview.clone(),
                    truncated: r.truncated,
                    is_error: r.is_error,
                },
            });
        };

        for &i in &visible {
            let record = &records[i];
            match &record.item {
                Item::Hidden => {}
                Item::Compaction => messages.push(message(record, MessageBody::CompactionDivider)),
                Item::UserText(text) => messages.push(message(
                    record,
                    MessageBody::UserText { text: text.clone() },
                )),
                Item::ToolResults(results) => {
                    for j in 0..results.len() {
                        emit_result(&mut messages, i, j);
                    }
                }
                Item::Assistant { message_id, .. } => {
                    let mut group = match message_id {
                        Some(id) if emitted_groups.insert(id.as_str()) => {
                            groups.get(id.as_str()).cloned().unwrap_or_default()
                        }
                        Some(_) => continue,
                        None => vec![i],
                    };
                    group.sort_by_key(|&k| match records[k].item {
                        Item::Assistant { block_index, .. } => block_index,
                        _ => 0,
                    });
                    for k in group {
                        let record = &records[k];
                        let Item::Assistant { block, .. } = &record.item else {
                            continue;
                        };
                        match block {
                            Block::Text(text) => messages.push(message(
                                record,
                                MessageBody::AssistantText { text: text.clone() },
                            )),
                            Block::ToolUse { id, name, summary } => {
                                messages.push(message(
                                    record,
                                    MessageBody::ToolCall {
                                        tool: name.clone(),
                                        summary: summary.clone(),
                                        call_id: call_id(id),
                                    },
                                ));
                                if let Some(&(ri, rj)) = result_for_tool.get(id.as_str()) {
                                    emit_result(&mut messages, ri, rj);
                                }
                            }
                            Block::Dropped => {}
                        }
                    }
                }
            }
        }

        self.fingerprint = fingerprint(&messages);
        self.messages = messages;
        self.results = result_ids;
    }
}

fn message(record: &Record, body: MessageBody) -> Message {
    Message {
        id: record.uuid.clone(),
        timestamp: record.timestamp.clone(),
        body,
    }
}

/// The wire form of a tool use id; an id missing from the record parses as empty.
fn call_id(id: &str) -> Option<String> {
    (!id.is_empty()).then(|| id.to_owned())
}

fn fingerprint(messages: &[Message]) -> u64 {
    let mut hasher = DefaultHasher::new();
    // Serialization of our own wire types cannot fail; an empty fallback only weakens change detection.
    serde_json::to_vec(messages)
        .unwrap_or_default()
        .hash(&mut hasher);
    messages.len().hash(&mut hasher);
    hasher.finish()
}

#[cfg(unix)]
pub(crate) fn file_identity(meta: &std::fs::Metadata) -> Option<u64> {
    use std::os::unix::fs::MetadataExt;
    Some(meta.ino())
}

#[cfg(not(unix))]
pub(crate) fn file_identity(_: &std::fs::Metadata) -> Option<u64> {
    None
}
