//! Parsing of single JSONL lines into slim, already-redacted records.
//!
//! The format is internal to Claude Code, so everything is read leniently from
//! `serde_json::Value`: unknown types and fields are ignored and a bad line is skipped.

use serde_json::Value;

use crate::redact::redact;

/// Tool result previews are cut at whichever limit is hit first.
pub(crate) const PREVIEW_CHARS: usize = 600;
pub(crate) const PREVIEW_LINES: usize = 12;
const SUMMARY_CHARS: usize = 160;
/// Redaction runs on this much text past the preview cut so secrets straddling it are seen.
const REDACT_MARGIN: usize = 4096;

/// Record types that never matter for the chat view. Their lines (some are very large,
/// e.g. `api-request*`) are skipped before JSON parsing.
const SKIPPED_TYPES: &[&str] = &[
    "api-request",
    "api-request-blob",
    "api-request-shape",
    "file-history-snapshot",
    "file-history-delta",
    "last-prompt",
    "mode",
    "permission-mode",
    "atis-latch",
    "cost-state",
    "queue-operation",
    "fork-context-ref",
    "frame-link",
];

/// User text starting with one of these is plumbing (slash commands, task notifications…).
const HIDDEN_PREFIXES: &[&str] = &[
    "<local-command-caveat>",
    "<command-message>",
    "<command-args>",
    "<local-command-stdout>",
    "<local-command-stderr>",
    "<task-notification>",
    "<bash-stdout>",
    "<bash-stderr>",
    "<user-prompt-submit-hook>",
    "Caveat: The messages below were generated",
];

pub(crate) enum Line {
    /// A conversation record (has a uuid and takes part in the parent tree).
    Record(Record),
    Title(String),
    AgentName(String),
    ContinuedIn {
        session_id: String,
        timestamp: Option<String>,
    },
    Ignored,
    Invalid,
}

pub(crate) struct Record {
    pub uuid: String,
    pub parent: Option<String>,
    /// Compaction boundaries bridge to the pre-compaction tail through this.
    pub logical_parent: Option<String>,
    pub source_tool: Option<String>,
    pub timestamp: Option<String>,
    pub sidechain: bool,
    pub item: Item,
}

pub(crate) enum Item {
    /// In the tree but not rendered (attachments, system records, meta and plumbing).
    Hidden,
    Compaction,
    UserText(String),
    Assistant {
        message_id: Option<String>,
        block_index: u64,
        block: Block,
    },
    ToolResults(Vec<ToolResult>),
}

pub(crate) enum Block {
    Text(String),
    ToolUse {
        id: String,
        name: String,
        summary: String,
    },
    /// Thinking and unknown blocks.
    Dropped,
}

pub(crate) struct ToolResult {
    pub tool_use_id: String,
    pub preview: String,
    pub truncated: bool,
    pub is_error: bool,
    /// Unredacted full output; redacted on demand by `full_tool_output`.
    pub raw: String,
}

pub(crate) fn parse_line(line: &[u8]) -> Line {
    let line = line.trim_ascii();
    if line.is_empty() {
        return Line::Ignored;
    }
    if let Some(kind) = sniff_type(line)
        && SKIPPED_TYPES.contains(&kind)
    {
        return Line::Ignored;
    }
    let Ok(value) = serde_json::from_slice::<Value>(line) else {
        return Line::Invalid;
    };
    let kind = str_field(&value, "type").unwrap_or_default();
    match kind {
        "ai-title" => text_line(&value, "aiTitle", Line::Title),
        "summary" => text_line(&value, "summary", Line::Title),
        "agent-name" => text_line(&value, "agentName", Line::AgentName),
        "continued-in" => match str_field(&value, "continuedInSessionId") {
            Some(id) => Line::ContinuedIn {
                session_id: id.to_owned(),
                timestamp: string_field(&value, "timestamp"),
            },
            None => Line::Invalid,
        },
        _ => match string_field(&value, "uuid") {
            Some(uuid) => Line::Record(Record {
                uuid,
                parent: string_field(&value, "parentUuid"),
                logical_parent: string_field(&value, "logicalParentUuid"),
                source_tool: string_field(&value, "sourceToolAssistantUUID"),
                timestamp: string_field(&value, "timestamp"),
                sidechain: bool_field(&value, "isSidechain"),
                item: classify(kind, &value),
            }),
            None => Line::Ignored,
        },
    }
}

/// Cheap `{"type":"<name>"` prefix check, so large skipped lines are never parsed.
pub(crate) fn sniff_type(line: &[u8]) -> Option<&str> {
    let rest = line.strip_prefix(br#"{"type":""#)?;
    let end = rest.iter().position(|&b| b == b'"')?;
    std::str::from_utf8(&rest[..end]).ok()
}

fn text_line(value: &Value, field: &str, make: fn(String) -> Line) -> Line {
    match str_field(value, field) {
        Some(text) if !text.trim().is_empty() => make(redact(text.trim())),
        _ => Line::Ignored,
    }
}

fn str_field<'a>(value: &'a Value, field: &str) -> Option<&'a str> {
    value.get(field)?.as_str()
}

fn string_field(value: &Value, field: &str) -> Option<String> {
    str_field(value, field).map(str::to_owned)
}

fn bool_field(value: &Value, field: &str) -> bool {
    value.get(field).and_then(Value::as_bool).unwrap_or(false)
}

fn classify(kind: &str, value: &Value) -> Item {
    match kind {
        "user" => classify_user(value),
        "assistant" => classify_assistant(value),
        "system" if str_field(value, "subtype") == Some("compact_boundary") => Item::Compaction,
        _ => Item::Hidden,
    }
}

fn classify_user(value: &Value) -> Item {
    if bool_field(value, "isMeta")
        || bool_field(value, "isCompactSummary")
        || value
            .pointer("/origin/kind")
            .and_then(Value::as_str)
            .is_some_and(|k| k == "task-notification")
    {
        return Item::Hidden;
    }
    let content = value.pointer("/message/content");
    let blocks = match content {
        Some(Value::String(text)) => return user_text(text),
        Some(Value::Array(blocks)) => blocks,
        _ => return Item::Hidden,
    };
    let results: Vec<ToolResult> = blocks
        .iter()
        .filter(|b| str_field(b, "type") == Some("tool_result"))
        .filter_map(tool_result)
        .collect();
    if !results.is_empty() {
        return Item::ToolResults(results);
    }
    let text = blocks
        .iter()
        .filter_map(|b| match str_field(b, "type") {
            Some("text") => str_field(b, "text").map(str::to_owned),
            Some("image") => Some("[image]".to_owned()),
            Some("document") => Some("[document]".to_owned()),
            _ => None,
        })
        .collect::<Vec<_>>()
        .join("\n");
    user_text(&text)
}

fn user_text(text: &str) -> Item {
    let text = strip_tag_blocks(text, "system-reminder");
    let text = text.trim();
    if text.is_empty() || HIDDEN_PREFIXES.iter().any(|p| text.starts_with(p)) {
        return Item::Hidden;
    }
    // Slash commands: show just the command name, never args or output.
    if text.starts_with("<command-name>") {
        return match tag_inner(text, "command-name") {
            Some(name) if !name.trim().is_empty() => Item::UserText(redact(name.trim())),
            _ => Item::Hidden,
        };
    }
    // `!` shell escapes: show the command, hide its output.
    if text.starts_with("<bash-input>") {
        return match tag_inner(text, "bash-input") {
            Some(cmd) => Item::UserText(format!("!{}", redact(cmd.trim()))),
            None => Item::Hidden,
        };
    }
    Item::UserText(redact(text))
}

fn tag_inner<'a>(text: &'a str, tag: &str) -> Option<&'a str> {
    let open = format!("<{tag}>");
    let close = format!("</{tag}>");
    let start = text.find(&open)? + open.len();
    let end = text[start..].find(&close)? + start;
    Some(&text[start..end])
}

/// Removes every `<tag>…</tag>` block (and an unterminated trailing one).
fn strip_tag_blocks(text: &str, tag: &str) -> String {
    let open = format!("<{tag}>");
    let close = format!("</{tag}>");
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(start) = rest.find(&open) {
        out.push_str(&rest[..start]);
        match rest[start..].find(&close) {
            Some(end) => rest = &rest[start + end + close.len()..],
            None => rest = "",
        }
    }
    out.push_str(rest);
    out
}

fn classify_assistant(value: &Value) -> Item {
    let message_id = value
        .pointer("/message/id")
        .and_then(Value::as_str)
        .map(str::to_owned);
    let block_index = value
        .get("apiBlockIndex")
        .and_then(Value::as_u64)
        .unwrap_or(0);
    // In 2.1.x every assistant line carries exactly one block.
    let block = value
        .pointer("/message/content/0")
        .map_or(Block::Dropped, assistant_block);
    Item::Assistant {
        message_id,
        block_index,
        block,
    }
}

fn assistant_block(block: &Value) -> Block {
    match str_field(block, "type") {
        Some("text") => match str_field(block, "text") {
            Some(text) if !text.trim().is_empty() => Block::Text(redact(text)),
            _ => Block::Dropped,
        },
        Some("tool_use") => {
            let name = str_field(block, "name").unwrap_or("tool");
            Block::ToolUse {
                id: string_field(block, "id").unwrap_or_default(),
                name: name.to_owned(),
                summary: block
                    .get("input")
                    .map(|input| tool_summary(name, input))
                    .unwrap_or_default(),
            }
        }
        _ => Block::Dropped,
    }
}

/// One-line description of a tool call's input.
fn tool_summary(name: &str, input: &Value) -> String {
    const KEYS: &[&str] = &[
        "command",
        "file_path",
        "notebook_path",
        "pattern",
        "description",
        "url",
        "query",
        "path",
        "skill",
        "to",
        "task_id",
        "prompt",
    ];
    let found = KEYS
        .iter()
        .filter_map(|k| str_field(input, k))
        .find(|s| !s.trim().is_empty())
        .or_else(|| match name {
            "AskUserQuestion" => input.pointer("/questions/0/question")?.as_str(),
            _ => None,
        });
    found
        .map(|s| redact(&one_line(s, SUMMARY_CHARS)))
        .unwrap_or_default()
}

/// First non-empty line, cut to `max` chars; `…` marks anything dropped.
fn one_line(text: &str, max: usize) -> String {
    let trimmed = text.trim();
    let first = trimmed.lines().next().unwrap_or_default().trim();
    let mut out: String = first.chars().take(max).collect();
    if out.len() < first.len() || first.len() < trimmed.len() {
        out.push('…');
    }
    out
}

fn tool_result(block: &Value) -> Option<ToolResult> {
    let tool_use_id = string_field(block, "tool_use_id")?;
    let raw = match block.get("content") {
        Some(Value::String(text)) => text.clone(),
        Some(Value::Array(parts)) => parts
            .iter()
            .filter_map(|p| match str_field(p, "type") {
                Some("text") => string_field(p, "text"),
                Some("image") => Some("[image]".to_owned()),
                Some("document") => Some("[document]".to_owned()),
                Some("tool_reference") => str_field(p, "tool_name").map(|n| format!("[{n}]")),
                _ => None,
            })
            .collect::<Vec<_>>()
            .join("\n"),
        _ => String::new(),
    };
    let (preview, truncated) = preview(&raw);
    Some(ToolResult {
        tool_use_id,
        preview,
        truncated,
        is_error: bool_field(block, "is_error"),
        raw,
    })
}

/// Redacted preview of at most `PREVIEW_CHARS` chars / `PREVIEW_LINES` lines.
pub(crate) fn preview(text: &str) -> (String, bool) {
    let text = text.trim_end();
    let cut = cut_point(text);
    if cut == text.len() {
        return (redact(text), false);
    }
    let window_end = floor_char_boundary(text, cut + REDACT_MARGIN);
    let redacted = redact(&text[..window_end]);
    let end = cut_point(&redacted);
    (redacted[..end].trim_end().to_owned(), true)
}

/// Byte offset where the preview limits are reached (or the full length).
fn cut_point(text: &str) -> usize {
    let mut lines = 1;
    for (chars, (offset, ch)) in text.char_indices().enumerate() {
        if chars == PREVIEW_CHARS {
            return offset;
        }
        if ch == '\n' {
            if lines == PREVIEW_LINES {
                return offset;
            }
            lines += 1;
        }
    }
    text.len()
}

fn floor_char_boundary(text: &str, index: usize) -> usize {
    if index >= text.len() {
        return text.len();
    }
    (0..=index)
        .rev()
        .find(|&i| text.is_char_boundary(i))
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preview_limits() {
        let short = "a\nb";
        assert_eq!(preview(short), ("a\nb".to_owned(), false));
        let many_lines = (0..30)
            .map(|i| i.to_string())
            .collect::<Vec<_>>()
            .join("\n");
        let (p, t) = preview(&many_lines);
        assert!(t);
        assert_eq!(p.lines().count(), PREVIEW_LINES);
        let long = "é".repeat(2000);
        let (p, t) = preview(&long);
        assert!(t);
        assert_eq!(p.chars().count(), PREVIEW_CHARS);
    }

    #[test]
    fn preview_redacts_secret_across_cut() {
        let text = format!("{}DB_PASSWORD=hunter2hunter2 tail", "x".repeat(590));
        let (p, t) = preview(&text);
        assert!(t);
        assert!(!p.contains("hunter2"));
    }

    #[test]
    fn one_line_summaries() {
        assert_eq!(one_line("ls -la", 10), "ls -la");
        assert_eq!(one_line("cd x\nmake", 10), "cd x…");
        assert_eq!(one_line("abcdefghijkl", 5), "abcde…");
    }

    #[test]
    fn strips_system_reminders() {
        assert_eq!(
            strip_tag_blocks(
                "hi <system-reminder>x</system-reminder> there",
                "system-reminder"
            ),
            "hi  there"
        );
        assert!(matches!(
            user_text("<system-reminder>only</system-reminder>"),
            Item::Hidden
        ));
    }
}
