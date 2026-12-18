//! Which project a working directory belongs to.

use std::path::Path;

/// Where Claude Code puts the worktrees it makes, inside the repository's folder.
const WORKTREES: &str = "/.claude/worktrees/";

/// `(project, worktree)` for `cwd`: the last folder's name, except that a Claude Code worktree
/// (`<folder>/.claude/worktrees/<name>[/…]`) belongs to `<folder>`.
pub(crate) fn project_of(cwd: &str) -> (String, Option<String>) {
    if let Some((folder, rest)) = cwd.split_once(WORKTREES)
        && let Some(name) = rest.split('/').next().filter(|n| !n.is_empty())
    {
        return (last_folder(folder), Some(name.to_owned()));
    }
    (last_folder(cwd), None)
}

fn last_folder(path: &str) -> String {
    Path::new(path)
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn worktrees_belong_to_their_folder() {
        let worktree = |cwd| project_of(cwd);
        assert_eq!(
            worktree("/home/u/Projects/garden-notes"),
            ("garden-notes".into(), None)
        );
        assert_eq!(
            worktree("/home/u/Projects/photo-reel/.claude/worktrees/cart-fix"),
            ("photo-reel".into(), Some("cart-fix".into()))
        );
        assert_eq!(
            worktree("/home/u/Shop/.claude/worktrees/fee/web/src"),
            ("Shop".into(), Some("fee".into()))
        );
        assert_eq!(
            worktree("/home/u/Shop/.claude/worktrees/"),
            ("worktrees".into(), None)
        );
        assert_eq!(worktree(""), (String::new(), None));
    }
}
