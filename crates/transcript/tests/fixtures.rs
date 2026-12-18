use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

use pocket_api::{Message, MessageBody};
use pocket_transcript::{Conversation, resolve_latest};

const OLD: &str = "aaaaaaaa-0000-4000-8000-000000000001";
const NEW: &str = "aaaaaaaa-0000-4000-8000-000000000002";

fn fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(name)
}

/// Copies fixtures into a fresh temp dir (tests that append must not touch the originals).
fn temp_copy(names: &[&str]) -> tempfile::TempDir {
    let dir = tempfile::tempdir().expect("tempdir");
    for name in names {
        fs::copy(fixture(name), dir.path().join(name)).expect("copy fixture");
    }
    dir
}

fn append(path: &Path, text: &str) {
    let mut file = OpenOptions::new().append(true).open(path).expect("open");
    file.write_all(text.as_bytes()).expect("append");
}

fn render(messages: &[Message]) -> Vec<String> {
    messages
        .iter()
        .map(|m| match &m.body {
            MessageBody::UserText { text } => format!("user: {text}"),
            MessageBody::AssistantText { text } => format!("assistant: {text}"),
            MessageBody::ToolCall { tool, summary, .. } => format!("call {tool}: {summary}"),
            MessageBody::ToolResult {
                tool,
                preview,
                truncated,
                is_error,
                ..
            } => format!(
                "result {tool}{}{}: {preview}",
                if *is_error { " error" } else { "" },
                if *truncated { " truncated" } else { "" },
            ),
            MessageBody::CompactionDivider => "--- compacted ---".to_owned(),
        })
        .collect()
}

fn load(name: &str) -> Conversation {
    Conversation::load(fixture(name)).expect("load fixture")
}

#[test]
fn basic_chat_filters_plumbing() {
    let c = load("basic.jsonl");
    assert_eq!(
        render(c.messages()),
        [
            "user: Hello, can you list the files?",
            "assistant: Sure, here they are.",
            "user: /context",
            "user: Now explain the layout.\n[image]",
            "assistant: The layout is simple.",
            "user: !git status",
            "user: [Request interrupted by user]",
        ]
    );
    assert_eq!(c.title(), Some("Project layout overview"));
    assert_eq!(c.last_activity(), Some("2026-10-01T10:03:05.000Z"));
    assert_eq!(c.session_id(), "basic");
    assert_eq!(c.messages()[0].id, "u1");
    assert_eq!(c.diagnostics().invalid_lines, 1);
    assert!(!c.diagnostics().fallback);
}

#[test]
fn parallel_tool_calls_pair_results_with_calls() {
    let c = load("parallel.jsonl");
    assert_eq!(
        render(c.messages()),
        [
            "user: Check the build and read the config.",
            "call Bash: cargo build --release…",
            "result Bash error: error: could not compile `demo`",
            "call Read: /home/user/project/config.toml",
            "result Read: 1\t[package]\n2\tname = \"demo\"\n[image]",
            "call Grep: fn main",
            "result Grep: src/main.rs:1:fn main() {",
            "assistant: The build fails; the config looks fine.",
            "call AskUserQuestion: Fix the build now?",
            "result AskUserQuestion error: The user doesn't want to proceed with this tool use. The tool use was rejected.",
        ]
    );
    let ids: Vec<&str> = c.messages().iter().map(|m| m.id.as_str()).collect();
    assert_eq!(&ids[1..5], ["pa1", "pr1", "pa2", "pr2"]);
    let call_ids: Vec<Option<&str>> = c
        .messages()
        .iter()
        .map(|m| match &m.body {
            MessageBody::ToolCall { call_id, .. } | MessageBody::ToolResult { call_id, .. } => {
                call_id.as_deref()
            }
            _ => None,
        })
        .collect();
    assert_eq!(
        &call_ids[1..7],
        [
            Some("toolu_bash"),
            Some("toolu_bash"),
            Some("toolu_read"),
            Some("toolu_read"),
            Some("toolu_grep"),
            Some("toolu_grep"),
        ]
    );
    assert_eq!(
        c.full_tool_output("pr3").as_deref(),
        Some("src/main.rs:1:fn main() {")
    );
    assert_eq!(c.full_tool_output("pa1"), None);
    assert_eq!(c.full_tool_output("nope"), None);
}

#[test]
fn rewind_shows_only_live_branch() {
    let c = load("rewind.jsonl");
    assert_eq!(
        render(c.messages()),
        [
            "user: First question",
            "assistant: First answer",
            "user: Edited follow-up",
            "assistant: Answer on the live branch",
        ]
    );
}

#[test]
fn compaction_bridges_to_old_history() {
    let c = load("compaction.jsonl");
    assert_eq!(
        render(c.messages()),
        [
            "user: Old question before compaction",
            "assistant: Old answer",
            "--- compacted ---",
            "user: New question after compaction",
            "assistant: New answer",
        ]
    );
    assert_eq!(c.messages()[2].id, "cb1");
}

#[test]
fn continued_in_resolves_to_newest_file_without_merging() {
    let dir = temp_copy(&[&format!("{OLD}.jsonl"), &format!("{NEW}.jsonl")]);
    let old = dir.path().join(format!("{OLD}.jsonl"));
    let new = dir.path().join(format!("{NEW}.jsonl"));
    assert_eq!(resolve_latest(&old).expect("resolve"), new);
    assert_eq!(resolve_latest(&new).expect("resolve"), new);

    let c = Conversation::load(&old).expect("load");
    assert_eq!(c.session_id(), NEW);
    assert_eq!(c.path(), new);
    assert_eq!(c.title(), Some("New title"));
    assert_eq!(
        render(c.messages()),
        [
            "user: Start of the session",
            "assistant: Reply in the old file",
            "user: Continued in the new file",
            "assistant: Reply in the new file",
        ]
    );
}

#[test]
fn continued_in_switches_files_on_refresh_and_keeps_ids() {
    let dir = temp_copy(&[&format!("{OLD}.jsonl"), &format!("{NEW}.jsonl")]);
    let old = dir.path().join(format!("{OLD}.jsonl"));
    let new = dir.path().join(format!("{NEW}.jsonl"));
    // Target not there yet: stay on the old file.
    let parked = dir.path().join("parked");
    fs::rename(&new, &parked).expect("rename");
    assert_eq!(resolve_latest(&old).expect("resolve"), old);
    let mut c = Conversation::load(&old).expect("load");
    assert_eq!(c.session_id(), OLD);
    let first_ids: Vec<String> = c.messages().iter().map(|m| m.id.clone()).collect();

    fs::rename(&parked, &new).expect("rename back");
    assert!(c.refresh().expect("refresh"));
    assert_eq!(c.session_id(), NEW);
    let ids: Vec<&str> = c.messages().iter().map(|m| m.id.as_str()).collect();
    assert_eq!(ids[..2], first_ids[..2]);
    assert_eq!(ids.len(), 4);
}

#[test]
fn half_written_line_is_buffered_until_complete() {
    let dir = temp_copy(&["half-written.jsonl"]);
    let path = dir.path().join("half-written.jsonl");
    let mut c = Conversation::load(&path).expect("load");
    assert_eq!(
        render(c.messages()),
        ["user: Run the tests", "assistant: Running them now."]
    );
    assert!(c.diagnostics().partial_bytes > 0);
    assert_eq!(c.diagnostics().invalid_lines, 0);
    assert!(!c.refresh().expect("refresh"));

    append(&path, "ss.\"}]},\"apiBlockIndex\":0,\"uuid\":\"ha2\",");
    assert!(!c.refresh().expect("refresh"));
    append(&path, "\"timestamp\":\"2026-10-05T06:00:09.000Z\"}\n");
    assert!(c.refresh().expect("refresh"));
    assert_eq!(c.messages().len(), 3);
    assert_eq!(render(&c.messages()[2..]), ["assistant: All tests pass."]);
    assert_eq!(c.diagnostics().partial_bytes, 0);
    assert_eq!(c.last_activity(), Some("2026-10-05T06:00:09.000Z"));
}

#[test]
fn incremental_refresh_matches_fresh_load() {
    let source = fs::read_to_string(fixture("parallel.jsonl")).expect("read");
    let dir = tempfile::tempdir().expect("tempdir");
    let path = dir.path().join("grow.jsonl");
    fs::write(&path, "").expect("create");
    let mut c = Conversation::load(&path).expect("load");
    assert!(c.messages().is_empty());
    // Feed the file in odd-sized chunks, as a writer would.
    let bytes = source.as_bytes();
    for chunk in bytes.chunks(97) {
        append(&path, std::str::from_utf8(chunk).unwrap_or_default());
        c.refresh().expect("refresh");
    }
    let fresh = Conversation::load(&path).expect("load");
    assert_eq!(render(c.messages()), render(fresh.messages()));
    let ids = |c: &Conversation| {
        c.messages()
            .iter()
            .map(|m| m.id.clone())
            .collect::<Vec<_>>()
    };
    assert_eq!(ids(&c), ids(&fresh));
    assert!(!c.refresh().expect("refresh"));
}

#[test]
fn rewind_appended_later_resets_view() {
    let dir = temp_copy(&["rewind.jsonl"]);
    let path = dir.path().join("rewind.jsonl");
    let mut c = Conversation::load(&path).expect("load");
    append(
        &path,
        r#"{"parentUuid":"ra1","isSidechain":false,"type":"user","message":{"role":"user","content":"Third try"},"uuid":"r2c","timestamp":"2026-10-03T08:03:00.000Z"}
"#,
    );
    assert!(c.refresh().expect("refresh"));
    assert_eq!(
        render(c.messages()),
        [
            "user: First question",
            "assistant: First answer",
            "user: Third try"
        ]
    );
}

#[test]
fn truncated_file_is_reparsed() {
    let dir = temp_copy(&["rewind.jsonl"]);
    let path = dir.path().join("rewind.jsonl");
    let mut c = Conversation::load(&path).expect("load");
    let source = fs::read_to_string(fixture("compaction.jsonl")).expect("read");
    let first_line = source.lines().next().unwrap_or_default();
    fs::write(&path, format!("{first_line}\n")).expect("rewrite");
    assert!(c.refresh().expect("refresh"));
    assert_eq!(
        render(c.messages()),
        ["user: Old question before compaction"]
    );
}

#[test]
fn secrets_are_redacted_everywhere() {
    let c = load("secrets.jsonl");
    let rendered = render(c.messages()).join("\n");
    let full = c.full_tool_output("xr1").expect("full output");
    for leaked in [
        "FAKEFAKEFAKEFAKEFAKEFAKEFAKE0000",
        "FAKEtokenFAKEtokenFAKE1234",
        "AKIAFAKEFAKEFAKEFAKE",
        "FakePassw0rd",
        "ghp_FAKE",
        "xoxb-0000-FAKE",
        "NotARealPassword",
        "RkFLRUtFWUZBS0VLRVlG",
        "eyJhbGciOiJIUzI1NiJ9",
    ] {
        assert!(!rendered.contains(leaked), "leaked in preview: {leaked}");
        assert!(!full.contains(leaked), "leaked in full output: {leaked}");
    }
    assert!(full.contains("postgres://app:[REDACTED]@db.internal:5432/app"));
    assert!(full.contains("normal line stays"));
    assert!(rendered.contains("Use the key [REDACTED] for the test"));
}

#[test]
fn long_tool_output_is_truncated_but_full_output_is_not() {
    let dir = tempfile::tempdir().expect("tempdir");
    let path = dir.path().join("long.jsonl");
    let output = (0..40)
        .map(|i| format!("line {i}"))
        .collect::<Vec<_>>()
        .join("\n");
    let lines = [
        serde_json::json!({"parentUuid":null,"isSidechain":false,"type":"assistant","uuid":"l1",
            "message":{"id":"m","content":[{"type":"tool_use","id":"t","name":"Bash","input":{"command":"seq 40"}}]}}),
        serde_json::json!({"parentUuid":"l1","isSidechain":false,"type":"user","uuid":"l2",
            "message":{"content":[{"type":"tool_result","tool_use_id":"t","content":output}]}}),
    ];
    let text: String = lines.iter().map(|l| format!("{l}\n")).collect();
    fs::write(&path, text).expect("write");
    let c = Conversation::load(&path).expect("load");
    let MessageBody::ToolResult {
        preview, truncated, ..
    } = &c.messages()[1].body
    else {
        panic!("expected tool result");
    };
    assert!(*truncated);
    assert_eq!(preview.lines().count(), 12);
    assert_eq!(c.full_tool_output("l2").as_deref(), Some(output.as_str()));
}

#[test]
fn missing_parent_falls_back_to_file_order() {
    let dir = tempfile::tempdir().expect("tempdir");
    let path = dir.path().join("orphan.jsonl");
    fs::write(
        &path,
        concat!(
            r#"{"parentUuid":null,"isSidechain":false,"type":"user","message":{"content":"one"},"uuid":"o1"}"#,
            "\n",
            r#"{"parentUuid":"not-written-yet","isSidechain":false,"type":"assistant","message":{"id":"m2","content":[{"type":"text","text":"two"}]},"uuid":"o2"}"#,
            "\n",
        ),
    )
    .expect("write");
    let c = Conversation::load(&path).expect("load");
    assert!(c.diagnostics().fallback);
    assert_eq!(render(c.messages()), ["user: one", "assistant: two"]);
}

#[test]
fn missing_file_is_an_error() {
    assert!(Conversation::load(fixture("does-not-exist.jsonl")).is_err());
}
