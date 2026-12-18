//! Reads what a blocked Claude Code session is asking from its screen.
//!
//! Everything above a prompt is scrollback and can look like a prompt (Claude's own numbered
//! lists do), so parsing starts from the bottom: the option block is the numbered run that ends
//! at the screen's foot, and the request is only what sits between that block and the solid rule
//! Claude Code draws above each dialog.

use std::hash::{DefaultHasher, Hash, Hasher};
use std::sync::LazyLock;

use pocket_api::{Pending, PendingKind, PendingOption};
use regex::Regex;

/// Screen lines sent to the phone for a pending prompt.
const PENDING_LINES: usize = 30;
/// Footer lines allowed below the last option ("Esc to cancel", a hint under the option).
const MAX_LINES_BELOW_OPTIONS: usize = 3;
/// Lines allowed between two options (a description, a wrapped label, a rule).
const MAX_LINES_BETWEEN_OPTIONS: usize = 6;

/// A numbered option line on a Claude Code prompt, e.g. `❯ 1. Yes`.
static OPTION_LINE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^\s*(?:[❯›>]\s*)?([1-9])\.\s+(\S.*?)\s*$").expect("valid regex"));

/// The tail of the screen, redacted, with the prompt's options, its request and a fingerprint.
pub(crate) fn parse_pending(screen: &str) -> Pending {
    let redacted = pocket_transcript::redact(screen);
    let lines: Vec<&str> = redacted.lines().collect();
    let tail = lines[lines.len().saturating_sub(PENDING_LINES)..]
        .join("\n")
        .trim_end()
        .to_owned();
    let mut hasher = DefaultHasher::new();
    tail.hash(&mut hasher);

    let (options, request) = match option_block(&lines) {
        Some((first, options)) => {
            let request = read_request(&lines[..first], &options);
            (options, Some(request))
        }
        None => (Vec::new(), None),
    };
    let (kind, tool, subject) = match request {
        Some(r) => (Some(r.kind), r.tool, r.subject),
        None => (None, None, None),
    };
    Pending {
        fingerprint: format!("{:016x}", hasher.finish()),
        screen: tail,
        options,
        kind,
        tool,
        subject,
    }
}

fn parse_option(line: &str) -> Option<PendingOption> {
    let caps = OPTION_LINE.captures(line)?;
    Some(PendingOption {
        number: caps[1].parse().ok()?,
        label: caps[2].to_owned(),
    })
}

/// The bottom-most run of options numbered 1..=n, with the line index of option 1. A list in
/// scrollback ends where its own number 1 is, so it can't lend options to the prompt below it.
fn option_block(lines: &[&str]) -> Option<(usize, Vec<PendingOption>)> {
    let mut first = lines.iter().rposition(|l| parse_option(l).is_some())?;
    let below = lines[first + 1..]
        .iter()
        .filter(|l| !l.trim().is_empty())
        .count();
    if below > MAX_LINES_BELOW_OPTIONS {
        return None;
    }
    let mut options = vec![parse_option(lines[first])?];
    while let Some(number) = options.last().map(|o| o.number).filter(|&n| n > 1) {
        let search_from = first.saturating_sub(MAX_LINES_BETWEEN_OPTIONS + 1);
        let (at, option) = (search_from..first)
            .rev()
            .find_map(|i| parse_option(lines[i]).map(|o| (i, o)))?;
        if option.number != number - 1 {
            return None;
        }
        first = at;
        options.push(option);
    }
    options.reverse();
    Some((first, options))
}

struct Request {
    kind: PendingKind,
    tool: Option<String>,
    subject: Option<String>,
}

/// Classifies the prompt from `above`, the lines above its first option.
fn read_request(above: &[&str], options: &[PendingOption]) -> Request {
    let dialog: Vec<&str> = dialog_lines(above)
        .iter()
        .map(|l| l.trim())
        .filter(|l| !l.is_empty() && !is_dashed_rule(l))
        .collect();
    let question = question_text(dialog_lines(above));
    let permission = dialog.last().is_some_and(|l| l.starts_with("Do you want"));
    if permission {
        let (tool, subject) = match dialog.first().copied() {
            Some("Bash command") => (Some("Bash"), command_text(dialog_lines(above))),
            Some("Create file") => (Some("Write"), dialog.get(1).map(|p| (*p).to_owned())),
            Some("Edit file") => (Some("Edit"), dialog.get(1).map(|p| (*p).to_owned())),
            Some("Read file") => (Some("Read"), read_path(dialog_lines(above))),
            _ => (None, None),
        };
        return Request {
            kind: PendingKind::Permission,
            tool: tool.map(str::to_owned),
            subject: subject.or(question),
        };
    }
    let asks_user = dialog.iter().any(|l| is_question_tabs(l))
        || options.iter().any(|o| o.label == "Type something.");
    Request {
        kind: if asks_user {
            PendingKind::Question
        } else {
            PendingKind::Other
        },
        tool: None,
        subject: question,
    }
}

/// The part of `above` that belongs to the dialog: below the nearest solid rule or, on a screen
/// without one, the paragraph directly above the options.
fn dialog_lines<'a>(above: &'a [&'a str]) -> &'a [&'a str] {
    if let Some(rule) = above.iter().rposition(|l| is_solid_rule(l)) {
        return &above[rule + 1..];
    }
    let end = above
        .iter()
        .rposition(|l| !l.trim().is_empty())
        .map_or(0, |i| i + 1);
    let start = above[..end]
        .iter()
        .rposition(|l| l.trim().is_empty())
        .map_or(0, |i| i + 1);
    &above[start..end]
}

/// The paragraph directly above the options, wrapped lines joined.
fn question_text(dialog: &[&str]) -> Option<String> {
    let mut parts: Vec<&str> = dialog
        .iter()
        .rev()
        .map(|l| l.trim())
        .skip_while(|l| l.is_empty())
        .take_while(|l| !l.is_empty() && !is_dashed_rule(l) && !is_question_tabs(l))
        .collect();
    parts.reverse();
    (!parts.is_empty()).then(|| parts.join(" "))
}

/// The command between a Bash dialog's dashed rules. Some commands get a `│` margin there.
fn command_text(dialog: &[&str]) -> Option<String> {
    let is_rule = |l: &&str| is_dashed_rule(l.trim());
    let start = dialog.iter().position(is_rule)?;
    let end = dialog.iter().rposition(is_rule)?;
    let lines: Vec<&str> = dialog
        .get(start + 1..end)?
        .iter()
        .map(|l| {
            let l = l.trim_end();
            let text = l.trim_start().strip_prefix('│').unwrap_or(l);
            text.strip_prefix(' ').unwrap_or(text)
        })
        .collect();
    (!lines.is_empty()).then(|| lines.join("\n"))
}

/// The path in a Read prompt's `Read(<path>)` preview.
fn read_path(dialog: &[&str]) -> Option<String> {
    let preview = command_text(dialog)?;
    let path = preview.trim().strip_prefix("Read(")?.strip_suffix(')')?;
    Some(path.to_owned())
}

/// The rule Claude Code draws above a dialog.
fn is_solid_rule(line: &str) -> bool {
    let line = line.trim();
    !line.is_empty() && line.chars().all(|c| c == '─')
}

/// The rule around a preview inside a dialog.
fn is_dashed_rule(line: &str) -> bool {
    !line.is_empty() && line.chars().all(|c| c == '╌')
}

/// AskUserQuestion's header, e.g. `☐ Cache DB`.
fn is_question_tabs(line: &str) -> bool {
    line.contains(['☐', '☒', '✔'])
}

#[cfg(test)]
mod tests {
    use super::*;

    const BASH: &str = include_str!("../fixtures/pending/bash.txt");
    const BASH_SIMPLE: &str = include_str!("../fixtures/pending/bash-simple.txt");
    const BASH_SCROLLBACK_LIST: &str = include_str!("../fixtures/pending/bash-scrollback-list.txt");
    const ASK: &str = include_str!("../fixtures/pending/ask-user-question.txt");
    const WRITE: &str = include_str!("../fixtures/pending/write.txt");
    const READ_IMAGE: &str = include_str!("../fixtures/pending/read-image.txt");
    const EDIT: &str = include_str!("../fixtures/pending/edit.txt");
    const PLAN: &str = include_str!("../fixtures/pending/plan.txt");
    const TRUST: &str = include_str!("../fixtures/pending/trust-folder.txt");

    fn numbers(p: &Pending) -> Vec<u8> {
        p.options.iter().map(|o| o.number).collect()
    }

    fn labels(p: &Pending) -> Vec<&str> {
        p.options.iter().map(|o| o.label.as_str()).collect()
    }

    #[test]
    fn bash_permission_prompt() {
        let p = parse_pending(BASH);
        assert_eq!(p.kind, Some(PendingKind::Permission));
        assert_eq!(p.tool.as_deref(), Some("Bash"));
        assert_eq!(
            p.subject.as_deref(),
            Some(
                "curl -s https://example.com -o /tmp/claude-1000/pocket-probe.html && wc -c /tmp/claude-1000/pocket-probe.html"
            )
        );
        assert_eq!(numbers(&p), [1, 2, 3, 4]);
        assert_eq!(p.options[0].label, "Yes");
        assert_eq!(p.options[3].label, "No");
    }

    #[test]
    fn a_simple_bash_command_has_no_margin() {
        let p = parse_pending(BASH_SIMPLE);
        assert_eq!(p.kind, Some(PendingKind::Permission));
        assert_eq!(p.tool.as_deref(), Some("Bash"));
        assert_eq!(
            p.subject.as_deref(),
            Some("curl -s https://example.com -o /dev/null")
        );
        assert_eq!(numbers(&p), [1, 2, 3, 4]);
    }

    #[test]
    fn a_numbered_list_in_scrollback_does_not_become_options() {
        // Claude's reply above the prompt holds "2. Count bytes" and "3. Report back". Showing
        // those would make a tap on "Count bytes" send key 2, "switch to auto mode", here.
        let p = parse_pending(BASH_SCROLLBACK_LIST);
        assert!(BASH_SCROLLBACK_LIST.contains("2. Count bytes"));
        assert_eq!(
            labels(&p),
            [
                "Yes",
                "Yes, and switch to auto mode · auto mode handles these prompts for you",
                "No",
            ]
        );
        assert_eq!(
            p.subject.as_deref(),
            Some(
                "for u in https://example.com https://example.org; do\n  curl -s \"$u\" -o /tmp/claude-1000/pocket-probe.html\n  wc -c /tmp/claude-1000/pocket-probe.html\ndone"
            )
        );
    }

    #[test]
    fn ask_user_question_prompt() {
        let p = parse_pending(ASK);
        assert_eq!(p.kind, Some(PendingKind::Question));
        assert_eq!(p.tool, None);
        assert_eq!(
            p.subject.as_deref(),
            Some("Which database should we use for the cache layer?")
        );
        assert_eq!(
            labels(&p),
            [
                "Postgres",
                "SQLite",
                "Redis",
                "Type something.",
                "Chat about this",
            ]
        );
    }

    #[test]
    fn file_prompts_name_the_file() {
        let write = parse_pending(WRITE);
        assert_eq!(write.kind, Some(PendingKind::Permission));
        assert_eq!(write.tool.as_deref(), Some("Write"));
        assert_eq!(
            write.subject.as_deref(),
            Some("../../../../tmp/claude-1000/pocket-probe.md")
        );
        assert_eq!(numbers(&write), [1, 2, 3]);

        let edit = parse_pending(EDIT);
        assert_eq!(edit.kind, Some(PendingKind::Permission));
        assert_eq!(edit.tool.as_deref(), Some("Edit"));
        assert_eq!(edit.subject.as_deref(), Some("README.md"));
        assert_eq!(numbers(&edit), [1, 2, 3]);

        let read = parse_pending(READ_IMAGE);
        assert_eq!(read.kind, Some(PendingKind::Permission));
        assert_eq!(read.tool.as_deref(), Some("Read"));
        assert_eq!(
            read.subject.as_deref(),
            Some("/run/user/1000/pocketfold/uploads/9f2c4e1ab0d34c5e8f7a6b5c4d3e2f10.png")
        );
        assert_eq!(numbers(&read), [1, 2, 3]);
    }

    #[test]
    fn plan_approval_is_other() {
        let p = parse_pending(PLAN);
        assert_eq!(p.kind, Some(PendingKind::Other));
        assert_eq!(p.tool, None);
        assert_eq!(
            p.subject.as_deref(),
            Some(
                "Claude has written up a plan and is ready to execute. Would you like to proceed?"
            )
        );
        assert_eq!(
            labels(&p),
            [
                "Yes, and use auto mode",
                "Yes, manually approve edits",
                "Tell Claude what to change",
            ]
        );
    }

    #[test]
    fn the_folder_trust_dialog_has_no_options_to_tap() {
        let p = parse_pending(TRUST);
        assert!(p.screen.contains("Yes, I trust this folder"));
        assert!(p.options.is_empty());
        assert_eq!(p.kind, None);
    }

    #[test]
    fn subject_is_redacted() {
        let token = format!("ghp_{}", "a".repeat(36));
        let p = parse_pending(&BASH.replace("https://example.com", &token));
        let subject = p.subject.expect("subject");
        assert!(!subject.contains(&token));
        assert!(subject.contains("[REDACTED]"));
        assert!(!p.screen.contains(&token));
    }

    #[test]
    fn screen_without_a_dialog_rule_uses_the_paragraph_above() {
        let screen = "output\n\n Do you want to proceed?\n ❯ 1. Yes\n   2. No\n";
        let p = parse_pending(screen);
        assert_eq!(p.kind, Some(PendingKind::Permission));
        assert_eq!(p.tool, None);
        assert_eq!(p.subject.as_deref(), Some("Do you want to proceed?"));
        assert_eq!(numbers(&p), [1, 2]);
    }

    #[test]
    fn numbered_text_far_above_the_foot_is_not_a_prompt() {
        let screen = "1. First\n2. Second\none\ntwo\nthree\nfour\n";
        let p = parse_pending(screen);
        assert!(p.options.is_empty());
        assert_eq!(p.kind, None);
        assert_eq!(p.subject, None);
    }

    #[test]
    fn a_run_that_does_not_reach_option_one_is_not_a_prompt() {
        let p = parse_pending("intro\n  2. Count bytes\n  3. Report back\n");
        assert!(p.options.is_empty());
        assert_eq!(p.kind, None);
    }

    #[test]
    fn fingerprint_follows_the_screen() {
        assert_eq!(
            parse_pending(BASH).fingerprint,
            parse_pending(BASH).fingerprint
        );
        assert_ne!(
            parse_pending("other").fingerprint,
            parse_pending(BASH).fingerprint
        );
    }
}
