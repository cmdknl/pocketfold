//! Smoke test over every real transcript on this machine. Prints counts only, never content.
//! Run with `cargo test -p pocket-transcript --test real_transcripts -- --ignored --nocapture`.

use std::collections::HashSet;
use std::time::Instant;

use pocket_api::MessageBody;
use pocket_transcript::{Conversation, projects_dir};

#[test]
#[ignore = "reads ~/.claude/projects on this machine"]
fn loads_every_real_transcript() {
    let mut files: Vec<_> = std::fs::read_dir(projects_dir())
        .expect("projects dir")
        .flatten()
        .filter_map(|project| std::fs::read_dir(project.path()).ok())
        .flatten()
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| path.extension().is_some_and(|e| e == "jsonl"))
        .collect();
    files.sort();

    let (mut total_messages, mut total_results, mut fallbacks, mut switched) = (0, 0, 0, 0);
    let (mut invalid, mut duplicates) = (0, 0);
    let started = Instant::now();
    for (n, path) in files.iter().enumerate() {
        let mut c = Conversation::load(path).expect("load");
        let d = c.diagnostics();
        let mut kinds = [0usize; 5];
        let mut ids = HashSet::new();
        for m in c.messages() {
            assert!(
                ids.insert(m.id.clone()),
                "duplicate message id in file #{n}"
            );
            let kind = match &m.body {
                MessageBody::UserText { .. } => 0,
                MessageBody::AssistantText { .. } => 1,
                MessageBody::ToolCall { summary, .. } => {
                    assert!(!summary.contains('\n'));
                    2
                }
                MessageBody::ToolResult { preview, .. } => {
                    assert!(preview.chars().count() <= 600);
                    assert!(preview.lines().count() <= 12);
                    assert!(c.full_tool_output(&m.id).is_some());
                    3
                }
                MessageBody::CompactionDivider => 4,
            };
            kinds[kind] += 1;
            if let MessageBody::UserText { text }
            | MessageBody::AssistantText { text }
            | MessageBody::ToolResult { preview: text, .. } = &m.body
            {
                assert!(!text.contains("PRIVATE KEY-----"), "unredacted key in #{n}");
            }
        }
        assert!(
            !c.refresh().expect("refresh"),
            "refresh without changes in #{n}"
        );
        if c.path() != path {
            switched += 1;
        }
        fallbacks += usize::from(d.fallback);
        invalid += d.invalid_lines;
        duplicates += d.duplicate_records;
        total_messages += c.messages().len();
        total_results += kinds[3];
        println!(
            "#{n:<3} records={:<5} msgs={:<5} user={:<4} asst={:<4} calls={:<4} results={:<4} \
             compactions={} fallback={} invalid={} dup={} title={}",
            d.records,
            c.messages().len(),
            kinds[0],
            kinds[1],
            kinds[2],
            kinds[3],
            kinds[4],
            d.fallback,
            d.invalid_lines,
            d.duplicate_records,
            c.title().is_some(),
        );
    }
    println!(
        "files={} messages={total_messages} tool_results={total_results} fallbacks={fallbacks} \
         continued={switched} invalid_lines={invalid} duplicate_records={duplicates} elapsed={:?}",
        files.len(),
        started.elapsed()
    );
    assert!(!files.is_empty());
    assert!(total_messages > 0);
}
