use std::collections::HashSet;
use std::fs::File;
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};

use crate::Result;

/// Maximum number of `continued-in` hops followed (guards against cycles and junk).
pub(crate) const MAX_HOPS: usize = 16;

/// `~/.claude/projects`, honouring `CLAUDE_CONFIG_DIR` like Claude Code does.
pub fn projects_dir() -> PathBuf {
    let base = std::env::var_os("CLAUDE_CONFIG_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            let home = std::env::var_os("HOME").map_or_else(|| PathBuf::from("/"), PathBuf::from);
            home.join(".claude")
        });
    base.join("projects")
}

/// Claude Code's project directory name for a cwd: every character that is not an ASCII
/// letter or digit becomes `-` (`/home/u/a_b/.x` -> `-home-u-a-b--x`).
pub fn encode_cwd(cwd: &Path) -> String {
    cwd.to_string_lossy()
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() { c } else { '-' })
        .collect()
}

/// Path of the main transcript for `session_id` started in `cwd`.
pub fn session_path(projects_dir: &Path, cwd: &Path, session_id: &str) -> PathBuf {
    projects_dir
        .join(encode_cwd(cwd))
        .join(format!("{session_id}.jsonl"))
}

/// Session ids come from file content, so only accept plain ids before joining them to a path.
pub(crate) fn is_valid_session_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 128
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

/// The sibling transcript a `continued-in` record points to, if it is a valid id.
pub(crate) fn sibling(path: &Path, session_id: &str) -> Option<PathBuf> {
    is_valid_session_id(session_id).then(|| path.with_file_name(format!("{session_id}.jsonl")))
}

/// Follows `continued-in` records to the newest transcript. Files are never merged:
/// the newest one already contains a copy of the older history.
/// Links to files that do not exist (yet) are ignored.
pub fn resolve_latest(path: &Path) -> Result<PathBuf> {
    let mut current = path.to_path_buf();
    let mut seen = HashSet::from([current.clone()]);
    for _ in 0..MAX_HOPS {
        let Some(next) = scan_continued_in(&current)?.and_then(|id| sibling(&current, &id)) else {
            break;
        };
        if !next.is_file() || !seen.insert(next.clone()) {
            break;
        }
        current = next;
    }
    Ok(current)
}

/// Last `continuedInSessionId` in the file, if any.
fn scan_continued_in(path: &Path) -> Result<Option<String>> {
    let mut reader = BufReader::new(File::open(path)?);
    let mut line = Vec::new();
    let mut found = None;
    loop {
        line.clear();
        if reader.read_until(b'\n', &mut line)? == 0 {
            break;
        }
        if !contains(&line, b"\"continued-in\"") {
            continue;
        }
        if let Ok(value) = serde_json::from_slice::<serde_json::Value>(&line)
            && value.get("type").and_then(|t| t.as_str()) == Some("continued-in")
            && let Some(id) = value.get("continuedInSessionId").and_then(|v| v.as_str())
        {
            found = Some(id.to_owned());
        }
    }
    Ok(found)
}

fn contains(haystack: &[u8], needle: &[u8]) -> bool {
    haystack.windows(needle.len()).any(|w| w == needle)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encodes_like_claude_code() {
        assert_eq!(
            encode_cwd(Path::new("/home/u/Projects/Setup")),
            "-home-u-Projects-Setup"
        );
        assert_eq!(
            encode_cwd(Path::new("/home/u/ats/.claude/worktrees/x")),
            "-home-u-ats--claude-worktrees-x"
        );
        assert_eq!(encode_cwd(Path::new("/a/cicero_mcp")), "-a-cicero-mcp");
        assert_eq!(
            session_path(Path::new("/p"), Path::new("/a/b"), "abc"),
            Path::new("/p/-a-b/abc.jsonl")
        );
    }

    #[test]
    fn rejects_path_like_ids() {
        assert!(is_valid_session_id("7e7a7091-6be8-46de-a693-50b05bfd72bc"));
        assert!(!is_valid_session_id("../x"));
        assert!(!is_valid_session_id("a/b"));
        assert!(!is_valid_session_id(""));
    }
}
