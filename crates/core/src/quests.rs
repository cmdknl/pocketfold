//! Quests: a small team of Claude sessions for one goal, steered as one unit.
//!
//! The user talks to the leader; the leader starts, prompts and reads the other members through
//! the quest tools (an MCP server the backend serves on a loopback port), with a token that only
//! reaches its own quest. Every member runs in manual mode, so permission prompts stay with the
//! user. The quests are kept in `quests.json` so they survive a restart; members are found again
//! by their herdr agent name or their session id, both fixed when they start.

use std::fs;
use std::io::{self, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use pocket_api::{AgentQuest, AgentRole, QuestStage, RoleSpec};
use serde::{Deserialize, Serialize};
use tracing::warn;

use crate::{Result, ServiceError};

const FILE_VERSION: u32 = 1;
pub(crate) const MAX_ROLES: usize = 5;
pub(crate) const MAX_ROLE_NAME: usize = 16;
pub(crate) const MAX_SUMMARY: usize = 300;
pub(crate) const MAX_GOAL: usize = 200;
pub(crate) const MAX_LINE: usize = 120;
/// Closed quests are forgotten after a week.
const KEEP_CLOSED_MS: i64 = 7 * 24 * 3600 * 1000;
/// What the app's BRIEF OK sends to the leader.
pub(crate) const BRIEF_OK: &str = "The brief is agreed. Start the party.";
/// The quest tools' MCP server name, so its tools are `mcp__pocket__<tool>`.
pub(crate) const MCP_SERVER: &str = "pocket";
/// The environment variable that carries the leader's token into its `--mcp-config`.
pub(crate) const TOKEN_ENV: &str = "POCKET_QUEST_TOKEN";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub(crate) struct QuestRecord {
    pub id: String,
    pub project: String,
    pub goal: String,
    pub stage: QuestStage,
    pub line: Option<String>,
    /// Unix milliseconds.
    pub created_at: i64,
    pub brief_agreed_at: Option<i64>,
    pub closed_at: Option<i64>,
    /// Lets the leader's quest tools reach this quest, and only this one.
    pub token: String,
    pub roles: Vec<RoleRecord>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub(crate) struct RoleRecord {
    pub name: String,
    pub summary: String,
    pub leads: bool,
    /// The herdr agent name it starts under, e.g. `q7-2`.
    pub agent_name: String,
    /// Fixed with `--session-id` when it starts.
    pub session_id: Option<String>,
}

impl QuestRecord {
    pub fn is_open(&self) -> bool {
        self.closed_at.is_none()
    }

    pub fn leader(&self) -> &RoleRecord {
        self.roles
            .iter()
            .find(|r| r.leads)
            .unwrap_or(&self.roles[0])
    }
}

#[derive(Debug, Default, Serialize, Deserialize)]
#[serde(default)]
struct Saved {
    version: u32,
    /// The number of the next quest.
    next: u64,
    quests: Vec<QuestRecord>,
}

pub(crate) struct Quests {
    file: Option<PathBuf>,
    saved: Mutex<Saved>,
}

impl Quests {
    /// Loads the file. One that can't be read is moved aside, not overwritten.
    pub fn open(file: Option<PathBuf>) -> Self {
        let saved = file.as_deref().map(load).unwrap_or_default();
        let quests = Self {
            file,
            saved: Mutex::new(saved),
        };
        quests.update(|s| {
            let now = now_ms();
            s.quests
                .retain(|q| q.closed_at.is_none_or(|c| now - c < KEEP_CLOSED_MS));
        });
        quests
    }

    /// Adds a quest at the `brief` stage, with nothing started yet.
    pub fn create(&self, project: &str, goal: &str, roles: &[RoleSpec]) -> Result<QuestRecord> {
        let token = random_hex(32)?;
        let mut saved = self.saved.lock().map_err(|_| poisoned())?;
        saved.next = saved.next.max(1);
        let id = format!("q{}", saved.next);
        saved.next += 1;
        let record = QuestRecord {
            id: id.clone(),
            project: project.to_owned(),
            goal: goal.trim().to_owned(),
            stage: QuestStage::Brief,
            line: None,
            created_at: now_ms(),
            brief_agreed_at: None,
            closed_at: None,
            token,
            roles: roles
                .iter()
                .enumerate()
                .map(|(i, r)| RoleRecord {
                    name: r.name.trim().to_owned(),
                    summary: r.summary.trim().to_owned(),
                    leads: r.leads,
                    agent_name: format!("{id}-{}", i + 1),
                    session_id: None,
                })
                .collect(),
        };
        saved.quests.push(record.clone());
        drop(saved);
        self.save();
        Ok(record)
    }

    /// Forgets a quest whose leader didn't start.
    pub fn remove(&self, id: &str) {
        self.update(|s| s.quests.retain(|q| q.id != id));
    }

    pub fn get(&self, id: &str) -> Result<QuestRecord> {
        let saved = self.saved.lock().map_err(|_| poisoned())?;
        saved
            .quests
            .iter()
            .find(|q| q.id == id)
            .cloned()
            .ok_or(ServiceError::QuestNotFound)
    }

    /// The open quest `token` belongs to.
    pub fn by_token(&self, token: &str) -> Result<QuestRecord> {
        let saved = self.saved.lock().map_err(|_| poisoned())?;
        saved
            .quests
            .iter()
            .find(|q| q.is_open() && !token.is_empty() && constant_time_eq(&q.token, token))
            .cloned()
            .ok_or(ServiceError::QuestNotFound)
    }

    pub fn all(&self) -> Vec<QuestRecord> {
        self.saved
            .lock()
            .map(|s| s.quests.clone())
            .unwrap_or_default()
    }

    /// Changes quest `id` with `f` and saves.
    pub fn edit<T>(&self, id: &str, f: impl FnOnce(&mut QuestRecord) -> Result<T>) -> Result<T> {
        let out = {
            let mut saved = self.saved.lock().map_err(|_| poisoned())?;
            let quest = saved
                .quests
                .iter_mut()
                .find(|q| q.id == id)
                .ok_or(ServiceError::QuestNotFound)?;
            f(quest)?
        };
        self.save();
        Ok(out)
    }

    /// The open quest and role of a session, by its herdr agent name or its session id.
    pub fn member_of(
        &self,
        name: Option<&str>,
        session_id: Option<&str>,
    ) -> Option<(QuestRecord, usize)> {
        let saved = self.saved.lock().ok()?;
        saved.quests.iter().filter(|q| q.is_open()).find_map(|q| {
            let i = q.roles.iter().position(|r| {
                name.is_some_and(|n| n == r.agent_name)
                    || (session_id.is_some() && r.session_id.as_deref() == session_id)
            })?;
            Some((q.clone(), i))
        })
    }

    /// What `/v0/agents` shows for a member.
    pub fn annotate(
        &self,
        name: Option<&str>,
        session_id: Option<&str>,
    ) -> (Option<AgentQuest>, Option<AgentRole>) {
        match self.member_of(name, session_id) {
            Some((q, i)) => (
                Some(AgentQuest {
                    id: q.id.clone(),
                    goal: q.goal.clone(),
                    stage: q.stage,
                }),
                Some(AgentRole {
                    name: q.roles[i].name.clone(),
                    leads: q.roles[i].leads,
                }),
            ),
            None => (None, None),
        }
    }

    fn update(&self, f: impl FnOnce(&mut Saved)) {
        if let Ok(mut saved) = self.saved.lock() {
            f(&mut saved);
        }
        self.save();
    }

    fn save(&self) {
        let Some(path) = &self.file else {
            return;
        };
        let Ok(mut saved) = self.saved.lock() else {
            return;
        };
        saved.version = FILE_VERSION;
        if let Err(e) = write_atomic(path, &saved) {
            warn!(error = %e, "saving quests failed");
        }
    }
}

/// Checks what the user filled in on the NEW QUEST form.
pub(crate) fn validate(goal: &str, roles: &[RoleSpec]) -> Result<()> {
    let bad = |m: String| Err(ServiceError::BadRequest(m));
    let goal = goal.trim();
    if goal.is_empty() || goal.chars().count() > MAX_GOAL || has_control(goal, false) {
        return bad(format!(
            "goal must be 1 to {MAX_GOAL} characters on one line"
        ));
    }
    if roles.is_empty() || roles.len() > MAX_ROLES {
        return bad(format!("a quest needs 1 to {MAX_ROLES} roles"));
    }
    if roles.iter().filter(|r| r.leads).count() != 1 {
        return bad("exactly one role must lead".into());
    }
    for (i, role) in roles.iter().enumerate() {
        let name = role.name.trim();
        let plain = name
            .chars()
            .all(|c| c.is_alphanumeric() || matches!(c, ' ' | '-' | '_'));
        if name.is_empty() || name.chars().count() > MAX_ROLE_NAME || !plain {
            return bad(format!(
                "role names must be 1 to {MAX_ROLE_NAME} letters, digits, spaces, `-` or `_`"
            ));
        }
        if roles[..i]
            .iter()
            .any(|r| r.name.trim().eq_ignore_ascii_case(name))
        {
            return bad(format!("two roles are called {name}"));
        }
        let summary = role.summary.trim();
        if summary.is_empty()
            || summary.chars().count() > MAX_SUMMARY
            || has_control(summary, false)
        {
            return bad(format!(
                "role summaries must be 1 to {MAX_SUMMARY} characters on one line"
            ));
        }
    }
    Ok(())
}

/// Control characters other than newline and tab (or none at all, for one line). Text the quest
/// tools pass on is typed into a terminal, so these would amount to key presses.
pub(crate) fn has_control(text: &str, multiline: bool) -> bool {
    text.chars()
        .any(|c| c.is_control() && !(multiline && (c == '\n' || c == '\t')))
}

/// The leader's role prompt, appended to Claude Code's system prompt.
pub(crate) fn leader_prompt(q: &QuestRecord) -> String {
    let leader = q.leader();
    let others: Vec<&RoleRecord> = q.roles.iter().filter(|r| !r.leads).collect();
    let mut s = format!(
        "# You lead a quest\n\n\
         You are {name}, the leader of a quest: a small team of Claude Code sessions working on \
         one goal, steered by the user from their phone (Pocket Fold). The user talks to you \
         only; you start, instruct and read the other members.\n\n\
         Goal: {goal}\n\
         Project: {project} (the current folder)\n\
         Your role: {summary}\n\n",
        name = leader.name,
        goal = q.goal,
        project = q.project,
        summary = leader.summary,
    );
    if others.is_empty() {
        s.push_str("There are no other members: you do the work yourself.\n\n");
    } else {
        s.push_str("The other members, not started yet:\n");
        for r in &others {
            s.push_str(&format!("- {}: {}\n", r.name, r.summary));
        }
        s.push('\n');
    }
    s.push_str(&format!(
        "## How the quest goes\n\n\
         1. **Brief.** Work out a brief with the user in this chat: the plan, what each member \
         does, open questions, and when it is done. Ask what you need to know. Show the brief \
         under a heading `BRIEF`.\n\
         2. **The user agrees.** They press BRIEF OK in the app, which sends you: \"{BRIEF_OK}\" \
         Don't start members before that; the backend refuses until then.\n\
         3. **Underway.** Call `start_members` with the agreed brief. Then steer: \
         `prompt_member` gives a member instructions, `read_member` shows what it said and did, \
         `wait_members` waits until members finish, `status` shows where everyone is. When a \
         member finishes while you're idle, you get a message like \"[quest] BUILDER is ready.\"\n\
         4. **Review and done.** Call `set_stage` with `review` or `done`, and a short progress \
         line, whenever the quest moves on. Use `set_stage` with stage `underway` and a new line \
         to report progress along the way (\"switch done, card list next\").\n\n\
         ## Rules\n\n\
         - Members run in manual mode. Their permission prompts and questions go to the user, \
         never to you, and nothing you do can answer them. A member waiting on the user can't \
         take instructions; tell the user in this chat if it holds things up.\n\
         - No git worktree and no new branch unless the brief says so and the user agreed.\n\
         - Use only the quest tools (`mcp__{MCP_SERVER}__*`) to reach members, never the `herdr` \
         command.\n\
         - Keep the user informed in this chat: they follow the quest from here.\n"
    ));
    s
}

/// A member's role prompt.
pub(crate) fn member_prompt(q: &QuestRecord, i: usize) -> String {
    let role = &q.roles[i];
    let leader = q.leader();
    let mut s = format!(
        "# You are a quest member\n\n\
         You are {name} in a quest: a small team of Claude Code sessions working on one goal, \
         led by {leader}. Messages from the leader start with `[{leader}]`; the user can also \
         talk to you directly.\n\n\
         Goal: {goal}\n\
         Project: {project} (the current folder)\n\
         Your role: {summary}\n\n\
         The team:\n",
        name = role.name,
        leader = leader.name,
        goal = q.goal,
        project = q.project,
        summary = role.summary,
    );
    for r in &q.roles {
        s.push_str(&format!("- {}: {}\n", r.name, r.summary));
    }
    s.push_str(
        "\n## Rules\n\n\
         - Do what the leader asks, within your role and the brief.\n\
         - End every turn with a short report for the leader: what you did, what's left, and \
         any questions. The leader reads it.\n\
         - No git worktree and no new branch unless the brief says so.\n\
         - Don't use the `herdr` command.\n",
    );
    s
}

/// A tab label for the quest: `⚑ <goal>`, shortened.
pub(crate) fn tab_label(goal: &str) -> String {
    const MAX: usize = 24;
    let mut label: String = goal.chars().take(MAX).collect();
    if goal.chars().count() > MAX {
        label.push('…');
    }
    format!("⚑ {label}")
}

/// `--mcp-config` for the leader. The token comes from the pane's environment, so it isn't on
/// the command line.
pub(crate) fn mcp_config(url: &str) -> String {
    serde_json::json!({
        "mcpServers": {
            MCP_SERVER: {
                "type": "http",
                "url": url,
                "headers": {"Authorization": format!("Bearer ${{{TOKEN_ENV}}}")},
            }
        }
    })
    .to_string()
}

/// A random version 4 UUID, for `--session-id`.
pub(crate) fn new_session_id() -> Result<String> {
    let mut b = [0u8; 16];
    getrandom::fill(&mut b).map_err(|e| ServiceError::Upstream(e.to_string()))?;
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    let h: String = b.iter().map(|x| format!("{x:02x}")).collect();
    Ok(format!(
        "{}-{}-{}-{}-{}",
        &h[0..8],
        &h[8..12],
        &h[12..16],
        &h[16..20],
        &h[20..32]
    ))
}

fn random_hex(bytes: usize) -> Result<String> {
    let mut b = vec![0u8; bytes];
    getrandom::fill(&mut b).map_err(|e| ServiceError::Upstream(e.to_string()))?;
    Ok(b.iter().map(|x| format!("{x:02x}")).collect())
}

fn constant_time_eq(a: &str, b: &str) -> bool {
    a.len() == b.len()
        && a.bytes()
            .zip(b.bytes())
            .fold(0u8, |acc, (x, y)| acc | (x ^ y))
            == 0
}

/// Writes a role prompt where Claude can read it (`--append-system-prompt-file`), mode 600.
pub(crate) fn write_prompt_file(dir: &Path, name: &str, text: &str) -> io::Result<PathBuf> {
    fs::create_dir_all(dir)?;
    fs::set_permissions(dir, std::os::unix::fs::PermissionsExt::from_mode(0o700))?;
    let path = dir.join(format!("{name}.md"));
    let mut f = fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&path)?;
    f.write_all(text.as_bytes())?;
    Ok(path)
}

pub(crate) fn now_ms() -> i64 {
    jiff::Timestamp::now().as_millisecond()
}

fn poisoned() -> ServiceError {
    ServiceError::Upstream("quest lock poisoned".into())
}

fn load(path: &Path) -> Saved {
    let raw = match fs::read(path) {
        Ok(raw) => raw,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Saved::default(),
        Err(e) => {
            warn!(error = %e, "reading quests failed");
            return Saved::default();
        }
    };
    match serde_json::from_slice(&raw) {
        Ok(saved) => saved,
        Err(e) => {
            warn!(error = %e, "quests file is unreadable; moving it aside");
            let _ = fs::rename(path, path.with_extension("json.bad"));
            Saved::default()
        }
    }
}

fn write_atomic(path: &Path, saved: &Saved) -> io::Result<()> {
    let dir = path.parent().unwrap_or(Path::new("."));
    fs::create_dir_all(dir)?;
    let tmp = path.with_extension("json.tmp");
    let mut f = fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&tmp)?;
    f.write_all(&serde_json::to_vec(saved).map_err(io::Error::other)?)?;
    f.sync_all()?;
    fs::rename(&tmp, path)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn role(name: &str, leads: bool) -> RoleSpec {
        RoleSpec {
            name: name.into(),
            summary: format!("{name} things."),
            leads,
        }
    }

    #[test]
    fn forms_are_checked() {
        let ok = [role("STRATEGIST", true), role("BUILDER", false)];
        assert!(validate("Party on iPhone", &ok).is_ok());
        assert!(validate("", &ok).is_err());
        assert!(validate("two\nlines", &ok).is_err());
        assert!(validate("g", &[role("A", false)]).is_err());
        assert!(validate("g", &[role("A", true), role("B", true)]).is_err());
        assert!(validate("g", &[role("A", true), role("a", false)]).is_err());
        assert!(validate("g", &[role("A/B", true)]).is_err());
        assert!(validate("g", &[role("TWELVE LETTERS AND MORE", true)]).is_err());
        assert!(validate("g", &[role("A", true)]).is_ok());
        let six: Vec<_> = (0..6).map(|i| role(&format!("R{i}"), i == 0)).collect();
        assert!(validate("g", &six).is_err());
    }

    #[test]
    fn quests_are_kept_and_found_by_member() {
        let dir = tempfile::tempdir().expect("tempdir");
        let file = dir.path().join("quests.json");
        let quests = Quests::open(Some(file.clone()));
        let q = quests
            .create(
                "garden-notes",
                " Party on iPhone ",
                &[role("STRATEGIST", true), role("BUILDER", false)],
            )
            .expect("create");
        assert_eq!(q.id, "q1");
        assert_eq!(q.goal, "Party on iPhone");
        assert_eq!(q.roles[1].agent_name, "q1-2");
        quests
            .edit("q1", |q| {
                q.roles[1].session_id = Some("abc".into());
                Ok(())
            })
            .expect("edit");

        let again = Quests::open(Some(file));
        let (found, i) = again.member_of(None, Some("abc")).expect("by session");
        assert_eq!((found.id.as_str(), i), ("q1", 1));
        assert_eq!(again.member_of(Some("q1-1"), None).map(|m| m.1), Some(0));
        assert!(again.member_of(Some("q2-1"), None).is_none());
        assert!(again.by_token(&q.token).is_ok());
        assert!(again.by_token("wrong").is_err());
        let next = again.create("p", "g", &[role("A", true)]).expect("create");
        assert_eq!(next.id, "q2");

        again
            .edit("q1", |q| {
                q.closed_at = Some(now_ms());
                Ok(())
            })
            .expect("close");
        assert!(again.by_token(&q.token).is_err());
        assert!(again.member_of(None, Some("abc")).is_none());
    }

    #[test]
    fn prompts_name_the_team_and_the_rules() {
        let quests = Quests::open(None);
        let q = quests
            .create(
                "garden-notes",
                "Party on iPhone",
                &[role("STRATEGIST", true), role("BUILDER", false)],
            )
            .expect("create");
        let lead = leader_prompt(&q);
        assert!(lead.contains("You are STRATEGIST"));
        assert!(lead.contains("- BUILDER: BUILDER things."));
        assert!(lead.contains(BRIEF_OK));
        assert!(lead.contains("mcp__pocket__"));
        let member = member_prompt(&q, 1);
        assert!(member.contains("You are BUILDER"));
        assert!(member.contains("[STRATEGIST]"));
    }

    #[test]
    fn small_helpers() {
        let id = new_session_id().expect("uuid");
        assert_eq!(id.len(), 36);
        assert_eq!(&id[14..15], "4");
        assert_eq!(tab_label("short"), "⚑ short");
        assert_eq!(
            tab_label("a goal that is longer than the tab"),
            "⚑ a goal that is longer th…"
        );
        assert!(mcp_config("http://127.0.0.1:8744/mcp").contains("Bearer ${POCKET_QUEST_TOKEN}"));
        assert!(constant_time_eq("abc", "abc"));
        assert!(!constant_time_eq("abc", "abd"));
        assert!(has_control("a\nb", false));
        assert!(!has_control("a\nb", true));
    }
}
