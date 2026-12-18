//! Reads a Claude Code session's permission mode from the footer below its input box.
//!
//! The footer is the only live source: transcripts record the mode only as of the last prompt.
//! Only lines below the last solid rule count, because the same words can appear in the chat
//! above it. Anything else is `Unknown`, which includes modes this was never tested against.

use pocket_api::PermissionMode;

const FOOTERS: [(&str, PermissionMode); 4] = [
    ("⏸ manual mode on", PermissionMode::Manual),
    ("⏵⏵ accept edits on", PermissionMode::AcceptEdits),
    ("⏸ plan mode on", PermissionMode::Plan),
    ("⏵⏵ auto mode on", PermissionMode::Auto),
];

pub(crate) fn parse_permission_mode(screen: &str) -> PermissionMode {
    let lines: Vec<&str> = screen.lines().collect();
    let Some(rule) = lines.iter().rposition(|l| is_solid_rule(l)) else {
        return PermissionMode::Unknown;
    };
    lines[rule + 1..]
        .iter()
        .find_map(|line| {
            let line = line.trim_start();
            FOOTERS
                .iter()
                .find(|(footer, _)| line.starts_with(footer))
                .map(|&(_, mode)| mode)
        })
        .unwrap_or(PermissionMode::Unknown)
}

fn is_solid_rule(line: &str) -> bool {
    let line = line.trim();
    !line.is_empty() && line.chars().all(|c| c == '─')
}

#[cfg(test)]
mod tests {
    use super::*;

    const RULE: &str = "──────────";

    #[test]
    fn reads_each_mode_from_real_screens() {
        for (screen, mode) in [
            (
                include_str!("../fixtures/mode/manual.txt"),
                PermissionMode::Manual,
            ),
            (
                include_str!("../fixtures/mode/accept-edits.txt"),
                PermissionMode::AcceptEdits,
            ),
            (
                include_str!("../fixtures/mode/plan.txt"),
                PermissionMode::Plan,
            ),
            (
                include_str!("../fixtures/mode/auto.txt"),
                PermissionMode::Auto,
            ),
        ] {
            assert_eq!(parse_permission_mode(screen), mode);
        }
    }

    #[test]
    fn reads_the_footer_while_working() {
        let screen = format!("{RULE}\n  ⏸ plan mode on (shift+tab to cycle) · esc to interrupt\n");
        assert_eq!(parse_permission_mode(&screen), PermissionMode::Plan);
    }

    #[test]
    fn finds_the_footer_above_a_row_of_other_text() {
        let screen = format!("{RULE}\n  ⏵⏵ auto mode on\n            Update available!\n");
        assert_eq!(parse_permission_mode(&screen), PermissionMode::Auto);
    }

    #[test]
    fn the_same_words_in_the_chat_do_not_count() {
        let screen = format!("  ⏵⏵ auto mode on\n{RULE}\n❯\n{RULE}\n  something else\n");
        assert_eq!(parse_permission_mode(&screen), PermissionMode::Unknown);
    }

    #[test]
    fn dialogs_hide_the_mode() {
        for screen in [
            include_str!("../fixtures/pending/bash.txt"),
            include_str!("../fixtures/pending/ask-user-question.txt"),
            include_str!("../fixtures/pending/plan.txt"),
            include_str!("../fixtures/pending/trust-folder.txt"),
        ] {
            assert_eq!(parse_permission_mode(screen), PermissionMode::Unknown);
        }
    }

    #[test]
    fn an_unrecognized_footer_is_unknown() {
        let screen = format!("{RULE}\n  ⏵⏵ some new mode on (shift+tab to cycle)\n");
        assert_eq!(parse_permission_mode(&screen), PermissionMode::Unknown);
        assert_eq!(parse_permission_mode(""), PermissionMode::Unknown);
    }
}
