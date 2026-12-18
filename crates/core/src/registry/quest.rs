//! Quests on the registry: starting, the BRIEF OK gate, closing, and the leader's quest tools.

use std::fmt::Write as _;

use herdr_client::SplitDirection;
use pocket_api::{
    MessageBody, Quest, QuestList, QuestRole, QuestStage, RoleState, StartQuestRequest,
    StartedQuest,
};

use super::*;
use crate::quests::{
    self, BRIEF_OK, MAX_LINE, MCP_SERVER, QuestRecord, RoleRecord, TOKEN_ENV, has_control, now_ms,
};

/// Closed quests stay listed this long.
const LIST_CLOSED_MS: i64 = 24 * 3600 * 1000;
const WAIT_DEFAULT_S: u64 = 300;
const WAIT_MAX_S: u64 = 600;
const WAIT_POLL: Duration = Duration::from_secs(1);
/// How long a prompted member may take to show it started.
const PROMPT_SETTLE: Duration = Duration::from_secs(5);
/// A member the leader just looked at isn't announced again for this long: the reconcile that
/// sees it finish can come a few seconds after the leader's own check.
const SEEN_GRACE: Duration = Duration::from_secs(15);
const MAX_TEXT: usize = 16 * 1024;
const READ_DEFAULT: usize = 20;
const READ_MAX: usize = 100;
/// Per message, and for the whole of a `read_member` result.
const READ_MESSAGE_CHARS: usize = 4000;
const READ_TOTAL_CHARS: usize = 40_000;

/// Members that finished while their leader was busy, and when the leader last looked at each.
#[derive(Default)]
pub(super) struct Notes {
    pending: BTreeSet<usize>,
    seen: HashMap<usize, Instant>,
}

/// A live member: its agent id, pane and status.
struct Live {
    id: AgentId,
    pane: String,
    status: AgentStatus,
}

impl Registry {
    fn quest_settings(&self) -> Result<(&Path, &str)> {
        match (&self.config.quest_prompts_dir, &self.config.quest_tools_url) {
            (Some(dir), Some(url)) => Ok((dir, url)),
            _ => Err(ServiceError::Upstream(
                "quests are off on this backend".into(),
            )),
        }
    }

    fn project_dir(&self, project: &str) -> Result<PathBuf> {
        self.config
            .projects
            .get(project)
            .cloned()
            .ok_or(ServiceError::ProjectNotFound)
    }

    /// The members of `q` open in herdr, by role index.
    async fn live_members(&self, q: &QuestRecord) -> Vec<Option<Live>> {
        let agents = self.agents.read().await;
        q.roles
            .iter()
            .map(|role| {
                agents
                    .iter()
                    .find(|(_, e)| is_member(e, role))
                    .map(|(id, e)| Live {
                        id: id.clone(),
                        pane: e.pane_id.clone(),
                        status: e.status,
                    })
            })
            .collect()
    }

    /// Like [`Self::live_members`], with each status read from herdr now rather than at the last
    /// reconcile, for answers to the leader.
    async fn live_members_now(&self, q: &QuestRecord) -> Vec<Option<Live>> {
        let mut live = self.live_members(q).await;
        for l in live.iter_mut().flatten() {
            if let Ok(info) = self.herdr.agent_get(&l.pane).await {
                l.status = map_status(info.agent_status);
            }
        }
        live
    }

    async fn quest_view(&self, q: &QuestRecord) -> Quest {
        let live = self.live_members(q).await;
        let sessions: HashSet<&str> = q
            .roles
            .iter()
            .filter_map(|r| r.session_id.as_deref())
            .collect();
        Quest {
            id: q.id.clone(),
            project: q.project.clone(),
            goal: q.goal.clone(),
            stage: q.stage,
            line: q.line.clone(),
            created_at: rfc3339(q.created_at),
            brief_agreed_at: q.brief_agreed_at.map(rfc3339),
            closed_at: q.closed_at.map(rfc3339),
            roles: q
                .roles
                .iter()
                .zip(live)
                .map(|(role, live)| QuestRole {
                    name: role.name.clone(),
                    summary: role.summary.clone(),
                    leads: role.leads,
                    state: match (&live, &role.session_id) {
                        (Some(_), _) => RoleState::Live,
                        (None, Some(_)) => RoleState::Gone,
                        (None, None) => RoleState::NotStarted,
                    },
                    agent: live.map(|l| l.id),
                })
                .collect(),
            stats: self.stats.totals(&sessions, q.created_at),
        }
    }

    /// Claude's arguments for a member: manual mode, its session id and role prompt, no herdr.
    /// The leader also gets the quest tools, allowed without asking.
    fn member_args(
        &self,
        q: &QuestRecord,
        role: &RoleRecord,
        session_id: &str,
        prompt_file: &Path,
        tools_url: &str,
    ) -> Vec<String> {
        let mut args: Vec<String> = [
            "--permission-mode",
            "manual",
            "--session-id",
            session_id,
            "--name",
            &format!("{} · {}", role.name, q.goal),
            "--append-system-prompt-file",
            &prompt_file.to_string_lossy(),
            "--disallowedTools",
            "Bash(herdr:*)",
        ]
        .map(str::to_owned)
        .to_vec();
        let mut allowed = Vec::new();
        if let Some(uploads) = &self.uploads {
            allowed.push(format!("Read(/{}/**)", uploads.dir().display()));
        }
        if role.leads {
            args.push("--mcp-config".to_owned());
            args.push(quests::mcp_config(tools_url));
            allowed.push(format!("mcp__{MCP_SERVER}"));
        }
        if !allowed.is_empty() {
            args.push("--allowedTools".to_owned());
            args.extend(allowed);
        }
        args
    }

    fn quests_changed(&self) {
        let _ = self.events.send(StreamEvent::QuestsChanged);
        let _ = self.events.send(StreamEvent::AgentsChanged);
    }

    pub(super) async fn do_list_quests(&self) -> Result<QuestList> {
        let now = now_ms();
        let mut records: Vec<QuestRecord> = self
            .quests
            .all()
            .into_iter()
            .filter(|q| q.closed_at.is_none_or(|c| now - c < LIST_CLOSED_MS))
            .collect();
        records.sort_by_key(|q| (q.closed_at.is_some(), std::cmp::Reverse(q.created_at)));
        let mut quests = Vec::with_capacity(records.len());
        for q in &records {
            quests.push(self.quest_view(q).await);
        }
        Ok(QuestList { quests })
    }

    pub(super) async fn do_start_quest(&self, req: &StartQuestRequest) -> Result<StartedQuest> {
        quests::validate(&req.goal, &req.roles)?;
        let cwd = self.project_dir(&req.project)?;
        let (prompts_dir, tools_url) = self.quest_settings()?;
        let guard = Arc::clone(&self.starting)
            .try_lock_owned()
            .map_err(|_| ServiceError::StartInProgress)?;

        let q = self.quests.create(&req.project, &req.goal, &req.roles)?;
        let lead = q.roles.iter().position(|r| r.leads).unwrap_or(0);
        let prepared = (|| {
            let session_id = quests::new_session_id()?;
            let file = quests::write_prompt_file(
                prompts_dir,
                &q.roles[lead].agent_name,
                &quests::leader_prompt(&q),
            )
            .map_err(|e| ServiceError::Upstream(format!("writing the role prompt: {e}")))?;
            Ok::<_, ServiceError>((session_id, file))
        })();
        let (session_id, file) = match prepared {
            Ok(p) => p,
            Err(e) => {
                self.quests.remove(&q.id);
                return Err(e);
            }
        };
        let q = self.quests.edit(&q.id, |q| {
            q.roles[lead].session_id = Some(session_id.clone());
            Ok(q.clone())
        })?;
        let args = self.member_args(&q, &q.roles[lead], &session_id, &file, tools_url);
        let env = BTreeMap::from([(TOKEN_ENV.to_owned(), q.token.clone())]);
        let name = q.roles[lead].agent_name.clone();
        let first = format!("Quest goal: {}\n\nLet's work out the brief.", q.goal);
        let herdr = self.herdr.clone();
        let project = q.project.clone();
        let label = quests::tab_label(&q.goal);
        // As for a single session: a dropped request mustn't leave half a quest behind.
        let launched = tokio::spawn(async move {
            let _guard = guard;
            let start = Launch {
                name: &name,
                args: &args,
                env: &env,
            };
            launch_in(&herdr, &cwd, &project, &label, &start, Some(&first)).await
        })
        .await
        .map_err(|e| ServiceError::Upstream(e.to_string()))
        .and_then(|r| r);
        let (info, prompt_sent) = match launched {
            Ok(started) => started,
            Err(e) => {
                self.quests.remove(&q.id);
                let _ = std::fs::remove_file(&file);
                return Err(e);
            }
        };
        self.stats.started();
        if prompt_sent {
            self.stats.prompted(0);
        }
        self.reconcile().await?;
        let leader = {
            let mut agents = self.agents.write().await;
            let entry = agents
                .get_mut(&info.terminal_id)
                .ok_or_else(|| ServiceError::Upstream("started agent is not listed".into()))?;
            entry.started_here = true;
            entry.view(&info.terminal_id, &self.quests)
        };
        self.quests_changed();
        Ok(StartedQuest {
            quest: self.quest_view(&q).await,
            leader,
        })
    }

    pub(super) async fn do_brief_ok(&self, id: &str) -> Result<Quest> {
        let q = self.quests.get(id)?;
        if !q.is_open() {
            return Err(ServiceError::WrongStage("the quest is closed".into()));
        }
        if q.stage != QuestStage::Brief {
            return Err(ServiceError::WrongStage(
                "the brief was already agreed".into(),
            ));
        }
        let lead = q.roles.iter().position(|r| r.leads).unwrap_or(0);
        let leader = self
            .live_members(&q)
            .await
            .swap_remove(lead)
            .ok_or(ServiceError::AgentNotFound)?;
        self.herdr
            .agent_prompt(&leader.pane, BRIEF_OK)
            .await
            .map_err(herdr_error)?;
        self.stats.prompted(0);
        let q = self.quests.edit(id, |q| {
            q.stage = QuestStage::Underway;
            q.brief_agreed_at = Some(now_ms());
            Ok(q.clone())
        })?;
        self.wake.notify_one();
        self.quests_changed();
        Ok(self.quest_view(&q).await)
    }

    pub(super) async fn do_close_quest(&self, id: &str) -> Result<()> {
        let q = self.quests.get(id)?;
        if !q.is_open() {
            return Ok(());
        }
        let live = self.live_members(&q).await;
        // The leader last, so the tab goes with it.
        let mut order: Vec<usize> = (0..q.roles.len()).collect();
        order.sort_by_key(|&i| q.roles[i].leads);
        for i in order {
            let Some(member) = &live[i] else {
                continue;
            };
            match self.herdr.pane_close(&member.pane).await {
                Ok(()) => self.stats.closed(),
                Err(e) if e.is_not_found() => {}
                Err(e) => return Err(upstream(e)),
            }
        }
        self.quests.edit(id, |q| {
            q.closed_at = Some(now_ms());
            q.stage = QuestStage::Done;
            Ok(())
        })?;
        if let Some(dir) = &self.config.quest_prompts_dir {
            for role in &q.roles {
                let _ = std::fs::remove_file(dir.join(format!("{}.md", role.agent_name)));
            }
        }
        if let Ok(mut notes) = self.ready_notes.lock() {
            notes.remove(id);
        }
        self.reconcile().await?;
        self.quests_changed();
        Ok(())
    }

    /// A prompt to a quest member that doesn't lead needs `direct`.
    pub(super) async fn check_direct(&self, agent: &str) -> Result<()> {
        let (name, session_id) = {
            let agents = self.agents.read().await;
            let entry = agents.get(agent).ok_or(ServiceError::AgentNotFound)?;
            (entry.name.clone(), entry.session_id.clone())
        };
        match self
            .quests
            .member_of(name.as_deref(), session_id.as_deref())
        {
            Some((q, i)) if !q.roles[i].leads => Err(ServiceError::MemberNeedsDirect),
            _ => Ok(()),
        }
    }

    pub(super) fn note_ready(&self, finished: &[(Option<String>, Option<String>)]) {
        if finished.is_empty() {
            return;
        }
        let Ok(mut notes) = self.ready_notes.lock() else {
            return;
        };
        for (name, session_id) in finished {
            let Some((q, i)) = self
                .quests
                .member_of(name.as_deref(), session_id.as_deref())
            else {
                continue;
            };
            if q.roles[i].leads {
                continue;
            }
            let notes = notes.entry(q.id).or_default();
            if notes.seen.get(&i).is_some_and(|t| t.elapsed() < SEEN_GRACE) {
                continue;
            }
            notes.pending.insert(i);
        }
    }

    /// Tells idle leaders which of their members finished.
    pub(super) async fn deliver_ready_notes(&self) {
        let waiting: Vec<(String, Vec<usize>)> = match self.ready_notes.lock() {
            Ok(notes) => notes
                .iter()
                .filter(|(_, n)| !n.pending.is_empty())
                .map(|(id, n)| (id.clone(), n.pending.iter().copied().collect()))
                .collect(),
            Err(_) => return,
        };
        for (id, roles) in waiting {
            let Ok(q) = self.quests.get(&id) else {
                self.clear_notes(&id, None);
                continue;
            };
            let lead = q.roles.iter().position(|r| r.leads).unwrap_or(0);
            let Some(leader) = self.live_members(&q).await.swap_remove(lead) else {
                self.clear_notes(&id, None);
                continue;
            };
            if !q.is_open() {
                self.clear_notes(&id, None);
                continue;
            }
            if !matches!(leader.status, AgentStatus::Idle | AgentStatus::Done) {
                continue;
            }
            let names: Vec<&str> = roles.iter().map(|&i| q.roles[i].name.as_str()).collect();
            let text = format!(
                "[quest] {} {} ready.",
                join_names(&names),
                if names.len() == 1 { "is" } else { "are" }
            );
            match self.herdr.agent_prompt(&leader.pane, &text).await {
                Ok(_) => self.clear_notes(&id, Some(&roles)),
                Err(e) => debug!(error = %e, "telling the leader failed"),
            }
        }
    }

    /// Forgets pending notes for `roles` (all when `None`), and marks them as seen.
    fn clear_notes(&self, id: &str, roles: Option<&[usize]>) {
        let Ok(mut notes) = self.ready_notes.lock() else {
            return;
        };
        let Some(n) = notes.get_mut(id) else {
            return;
        };
        let roles: Vec<usize> =
            roles.map_or_else(|| n.pending.iter().copied().collect(), <[usize]>::to_vec);
        for i in roles {
            n.pending.remove(&i);
            n.seen.insert(i, Instant::now());
        }
    }

    pub(super) async fn do_quest_tool(&self, token: &str, tool: QuestTool) -> Result<String> {
        let q = self.quests.by_token(token)?;
        match tool {
            QuestTool::Status => self.tool_status(&q).await,
            QuestTool::ReadMember { role, last } => self.tool_read(&q, &role, last).await,
            QuestTool::PromptMember { role, text } => self.tool_prompt(&q, &role, &text).await,
            QuestTool::WaitMembers { roles, timeout_s } => {
                self.tool_wait(&q, &roles, timeout_s).await
            }
            QuestTool::StartMembers { brief } => self.tool_start(&q, &brief).await,
            QuestTool::SetStage { stage, line } => self.tool_stage(&q, stage, line),
        }
    }

    /// A member other than the leader, by name.
    fn member_index(q: &QuestRecord, role: &str) -> Result<usize> {
        let i = q
            .roles
            .iter()
            .position(|r| r.name.eq_ignore_ascii_case(role.trim()))
            .ok_or_else(|| {
                let names: Vec<&str> = q.roles.iter().map(|r| r.name.as_str()).collect();
                tool_error(format!(
                    "no role called {role}; the roles are {}",
                    names.join(", ")
                ))
            })?;
        if q.roles[i].leads {
            return Err(tool_error("that's you, the leader".into()));
        }
        Ok(i)
    }

    async fn tool_status(&self, q: &QuestRecord) -> Result<String> {
        let live = self.live_members_now(q).await;
        let mut out = format!(
            "Quest {} · stage {} · goal: {}\n",
            q.id,
            stage_name(q.stage),
            q.goal
        );
        if q.brief_agreed_at.is_none() {
            out.push_str("The user hasn't agreed the brief yet (BRIEF OK).\n");
        }
        for (i, (role, live)) in q.roles.iter().zip(&live).enumerate() {
            let state = match live {
                Some(_) if role.leads => "you".to_owned(),
                Some(l) => self.describe(l).await,
                None if role.session_id.is_some() => "gone (start_members starts it again)".into(),
                None => "not started".into(),
            };
            let _ = writeln!(out, "{}: {state}", role.name);
            if !role.leads && live.is_some() {
                self.clear_notes(&q.id, Some(&[i]));
            }
        }
        Ok(out)
    }

    async fn describe(&self, live: &Live) -> String {
        match live.status {
            AgentStatus::Working => "working".into(),
            AgentStatus::Idle | AgentStatus::Done => "ready (its turn is over)".into(),
            AgentStatus::Unknown => "running, state unknown".into(),
            AgentStatus::Blocked => {
                let asks = match self.pending(&live.id).await {
                    Ok(p) => match (p.kind, p.tool) {
                        (Some(pocket_api::PendingKind::Question), _) => " (a question)".to_owned(),
                        (_, Some(tool)) => format!(" (wants {tool})"),
                        _ => String::new(),
                    },
                    Err(_) => String::new(),
                };
                format!(
                    "waiting on the user{asks}. Only the user can answer; it takes no \
                     instructions until then"
                )
            }
        }
    }

    async fn tool_read(&self, q: &QuestRecord, role: &str, last: usize) -> Result<String> {
        let i = Self::member_index(q, role)?;
        let live = self
            .live_members_now(q)
            .await
            .swap_remove(i)
            .ok_or_else(|| tool_error(format!("{} isn't running", q.roles[i].name)))?;
        let last = if last == 0 {
            READ_DEFAULT
        } else {
            last.min(READ_MAX)
        };
        let page = self.messages(&live.id, None, last).await?;
        let name = &q.roles[i].name;
        let mut out = String::new();
        for m in &page.messages {
            let line = match &m.body {
                MessageBody::UserText { text } => format!("PROMPT: {}", clip(text)),
                MessageBody::AssistantText { text } => format!("{name}: {}", clip(text)),
                MessageBody::ToolCall { tool, summary, .. } => {
                    format!("  · {tool}: {}", clip(summary))
                }
                MessageBody::ToolResult {
                    tool,
                    is_error: true,
                    ..
                } => format!("  · {tool} failed"),
                MessageBody::ToolResult { .. } => continue,
                MessageBody::CompactionDivider => "--- (earlier messages compacted) ---".into(),
            };
            out.push_str(&line);
            out.push('\n');
        }
        if out.chars().count() > READ_TOTAL_CHARS {
            let skip = out.chars().count() - READ_TOTAL_CHARS;
            out = format!("…{}", out.chars().skip(skip).collect::<String>());
        }
        if out.is_empty() {
            out = format!("{name} has no messages yet.\n");
        }
        let _ = write!(out, "\n{name} is {}.", self.describe(&live).await);
        self.clear_notes(&q.id, Some(&[i]));
        Ok(out)
    }

    async fn tool_prompt(&self, q: &QuestRecord, role: &str, text: &str) -> Result<String> {
        let i = Self::member_index(q, role)?;
        check_text(text, "text")?;
        let name = &q.roles[i].name;
        let live =
            self.live_members(q).await.swap_remove(i).ok_or_else(|| {
                tool_error(format!("{name} isn't running; start_members starts it"))
            })?;
        let text = format!("[{}] {}", q.leader().name, text.trim());
        match self.herdr.agent_prompt(&live.pane, &text).await {
            Ok(_) => {}
            Err(e) if e.is_agent_blocked() => {
                return Err(tool_error(format!(
                    "{name} is waiting on the user's answer to a prompt. It can't take \
                     instructions until the user answers, and you can't answer for them."
                )));
            }
            Err(e) => return Err(herdr_error(e)),
        }
        // Wait until it shows it started, so a `wait_members` right after doesn't return at once.
        let deadline = Instant::now() + PROMPT_SETTLE;
        while Instant::now() < deadline {
            match self
                .herdr
                .agent_get(&live.pane)
                .await
                .map(|a| map_status(a.agent_status))
            {
                Ok(AgentStatus::Working | AgentStatus::Blocked) | Err(_) => break,
                Ok(_) => tokio::time::sleep(Duration::from_millis(250)).await,
            }
        }
        self.clear_notes(&q.id, Some(&[i]));
        self.wake.notify_one();
        Ok(format!("Sent to {name}."))
    }

    async fn tool_wait(&self, q: &QuestRecord, roles: &[String], timeout_s: u64) -> Result<String> {
        let wanted: Vec<usize> = if roles.is_empty() {
            (0..q.roles.len()).filter(|&i| !q.roles[i].leads).collect()
        } else {
            roles
                .iter()
                .map(|r| Self::member_index(q, r))
                .collect::<Result<_>>()?
        };
        let timeout = Duration::from_secs(match timeout_s {
            0 => WAIT_DEFAULT_S,
            s => s.min(WAIT_MAX_S),
        });
        let deadline = Instant::now() + timeout;
        // herdr can show a member as not working for a moment between two steps of a turn, so it
        // takes two quiet polls in a row.
        let mut quiet = 0;
        let timed_out = loop {
            let live = self.live_members_now(q).await;
            let working = wanted.iter().any(|&i| {
                live[i]
                    .as_ref()
                    .is_some_and(|l| l.status == AgentStatus::Working)
            });
            quiet = if working { 0 } else { quiet + 1 };
            if quiet >= 2 {
                break false;
            }
            if Instant::now() >= deadline {
                break true;
            }
            tokio::time::sleep(WAIT_POLL).await;
        };
        self.wake.notify_one();
        let mut out = String::new();
        if timed_out {
            let _ = writeln!(out, "Still working after {} s.", timeout.as_secs());
        }
        out.push_str(&self.tool_status(q).await?);
        Ok(out)
    }

    async fn tool_start(&self, q: &QuestRecord, brief: &str) -> Result<String> {
        if q.brief_agreed_at.is_none() {
            return Err(tool_error(
                "the user hasn't agreed the brief yet. Show it to them in this chat; they press \
                 BRIEF OK in the app when it's right."
                    .into(),
            ));
        }
        check_text(brief, "brief")?;
        let (prompts_dir, tools_url) = self.quest_settings()?;
        let cwd = self.project_dir(&q.project)?;
        let _guard = Arc::clone(&self.starting).try_lock_owned().map_err(|_| {
            tool_error("another session is starting; try again in a few seconds".into())
        })?;
        let live = self.live_members(q).await;
        let lead = q.roles.iter().position(|r| r.leads).unwrap_or(0);
        let leader_pane = live[lead]
            .as_ref()
            .map(|l| l.pane.clone())
            .ok_or(ServiceError::AgentNotFound)?;
        // Members go to the right of the leader, stacked.
        let mut below = live
            .iter()
            .enumerate()
            .filter(|(i, _)| *i != lead)
            .filter_map(|(_, l)| l.as_ref().map(|l| l.pane.clone()))
            .next_back();
        let first = format!(
            "[{}] The brief, agreed with the user:\n\n{}\n\nStart on your part, and end with a \
             short report for me.",
            q.leader().name,
            brief.trim()
        );
        let mut report = String::new();
        let mut started = 0;
        for (i, role) in q.roles.iter().enumerate() {
            if role.leads || live[i].is_some() {
                continue;
            }
            let result = async {
                let session_id = quests::new_session_id()?;
                let file = quests::write_prompt_file(
                    prompts_dir,
                    &role.agent_name,
                    &quests::member_prompt(q, i),
                )
                .map_err(|e| ServiceError::Upstream(format!("writing the role prompt: {e}")))?;
                self.quests.edit(&q.id, |q| {
                    q.roles[i].session_id = Some(session_id.clone());
                    Ok(())
                })?;
                let args = self.member_args(q, role, &session_id, &file, tools_url);
                let (target, direction) = match &below {
                    Some(pane) => (pane.clone(), SplitDirection::Down),
                    None => (leader_pane.clone(), SplitDirection::Right),
                };
                let pane = self
                    .herdr
                    .pane_split(&target, direction, &cwd, &BTreeMap::new())
                    .await
                    .map_err(upstream)?;
                let env = BTreeMap::new();
                let start = Launch {
                    name: &role.agent_name,
                    args: &args,
                    env: &env,
                };
                run_in_pane(&self.herdr, &pane.pane_id, &start, Some(&first)).await
            }
            .await;
            match result {
                Ok((info, sent)) => {
                    started += 1;
                    below = Some(info.pane_id);
                    let _ = writeln!(
                        report,
                        "{}: started{}",
                        role.name,
                        if sent {
                            ", with the brief"
                        } else {
                            ", but the brief didn't go through; send it with prompt_member"
                        }
                    );
                }
                Err(e) => {
                    let _ = writeln!(report, "{}: didn't start ({e})", role.name);
                }
            }
        }
        for _ in 0..started {
            self.stats.started();
        }
        if started == 0 && report.is_empty() {
            report.push_str("Every member is already running.\n");
        }
        self.reconcile().await?;
        self.quests_changed();
        Ok(report)
    }

    fn tool_stage(
        &self,
        q: &QuestRecord,
        stage: QuestStage,
        line: Option<String>,
    ) -> Result<String> {
        if q.brief_agreed_at.is_none() {
            return Err(tool_error(
                "the stage moves on once the user agreed the brief".into(),
            ));
        }
        if stage == QuestStage::Brief {
            return Err(tool_error(
                "the stage can be underway, review or done".into(),
            ));
        }
        let line = line.map(|l| l.trim().to_owned()).filter(|l| !l.is_empty());
        if let Some(l) = &line
            && (l.chars().count() > MAX_LINE || has_control(l, false))
        {
            return Err(tool_error(format!(
                "the line must be at most {MAX_LINE} characters on one line"
            )));
        }
        self.quests.edit(&q.id, |q| {
            q.stage = stage;
            if line.is_some() {
                q.line = line.clone();
            }
            Ok(())
        })?;
        self.quests_changed();
        Ok(format!("Stage: {}.", stage_name(stage)))
    }
}

fn is_member(e: &Entry, role: &RoleRecord) -> bool {
    e.name.as_deref() == Some(role.agent_name.as_str())
        || (role.session_id.is_some() && e.session_id == role.session_id)
}

fn check_text(text: &str, what: &str) -> Result<()> {
    if text.trim().is_empty() || text.len() > MAX_TEXT || has_control(text, true) {
        return Err(tool_error(format!(
            "{what} must be 1 to {MAX_TEXT} bytes of plain text"
        )));
    }
    Ok(())
}

fn tool_error(message: String) -> ServiceError {
    ServiceError::BadRequest(message)
}

fn clip(text: &str) -> String {
    if text.chars().count() <= READ_MESSAGE_CHARS {
        return text.to_owned();
    }
    let mut s: String = text.chars().take(READ_MESSAGE_CHARS).collect();
    s.push('…');
    s
}

fn join_names(names: &[&str]) -> String {
    match names {
        [] => String::new(),
        [one] => (*one).to_owned(),
        [rest @ .., last] => format!("{} and {last}", rest.join(", ")),
    }
}

fn stage_name(stage: QuestStage) -> &'static str {
    match stage {
        QuestStage::Brief => "brief",
        QuestStage::Underway => "underway",
        QuestStage::Review => "review",
        QuestStage::Done => "done",
    }
}

fn rfc3339(ms: i64) -> String {
    jiff::Timestamp::from_millisecond(ms)
        .map(|t| t.to_string())
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_join_like_a_sentence() {
        assert_eq!(join_names(&["BUILDER"]), "BUILDER");
        assert_eq!(join_names(&["A", "B"]), "A and B");
        assert_eq!(join_names(&["A", "B", "C"]), "A, B and C");
    }

    #[test]
    fn texts_for_members_are_plain() {
        assert!(check_text("do this\n\tthen that", "text").is_ok());
        assert!(check_text("  ", "text").is_err());
        assert!(check_text("\x1b[A", "text").is_err());
        assert!(check_text(&"x".repeat(MAX_TEXT + 1), "text").is_err());
    }
}
