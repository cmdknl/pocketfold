//! The live view of herdr's Claude agents and their transcripts.
//!
//! herdr is the source of truth for which agents exist and their status. Its events are
//! treated as hints that trigger a full `agent.list` reconcile, because 0.9.1 can drop
//! events in bursts. Transcripts are polled for growth, which is cheap: `refresh` only
//! reads appended bytes.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use async_trait::async_trait;
use herdr_client::{AgentInfo, HerdrClient, ReadSource, Subscription, WorkspaceInfo};
use pocket_api::{
    Agent, AgentId, AgentList, AgentStatus, FullToolOutput, MessageBody, MessagePage, Pending,
    PermissionMode, Project, ProjectList, Quest, QuestList, RespondAction, RespondRequest,
    StartQuestRequest, StartedAgent, StartedQuest, Stats as StatsView, StreamEvent, UploadedImage,
};
use pocket_transcript::Conversation;
use tokio::sync::{Mutex as AsyncMutex, Notify, RwLock, broadcast};
use tokio_stream::StreamExt;
use tracing::{debug, info, warn};

use crate::mode::parse_permission_mode;
use crate::pending::parse_pending;
use crate::project::project_of;
use crate::quests::Quests;
use crate::stats::{LiveAgent, Stats};
use crate::uploads::Uploads;
use crate::{PocketService, QuestTool, Result, ServiceError};

mod quest;

const RECONCILE_EVERY: Duration = Duration::from_secs(5);
const TRANSCRIPT_POLL: Duration = Duration::from_millis(750);
const RESUBSCRIBE_DELAY: Duration = Duration::from_secs(1);
/// How long a new tab's shell may take to accept `agent.start`.
const SHELL_WAIT: Duration = Duration::from_secs(5);
/// How long a new session may take to become ready. Together with [`SHELL_WAIT`] this stays under
/// the HTTP request timeout.
const AGENT_READY_WAIT: Duration = Duration::from_secs(20);
const AGENT_START_POLL: Duration = Duration::from_millis(250);
const UPLOAD_SWEEP_EVERY: Duration = Duration::from_secs(30);
/// How long the backend waits for herdr at start. A login script may start both at once, and
/// herdr's socket appears a moment later.
const HERDR_START_WAIT: Duration = Duration::from_secs(60);
const HERDR_START_POLL: Duration = Duration::from_secs(1);
#[derive(Debug, Clone)]
pub struct RegistryConfig {
    pub herdr_socket: PathBuf,
    /// `~/.claude/projects`
    pub projects_dir: PathBuf,
    /// `~/.claude/sessions`, holding `<pid>.json` for running Claude processes.
    pub sessions_dir: PathBuf,
    /// Folders new sessions can be started in, by key.
    pub projects: BTreeMap<String, PathBuf>,
    /// Where images from the phone are kept. `None` turns image uploads off.
    pub uploads_dir: Option<PathBuf>,
    /// The counters kept across restarts for `GET /v0/stats`. `None` keeps them in memory only.
    pub stats_file: Option<PathBuf>,
    /// Quests kept across restarts. `None` keeps them in memory only.
    pub quests_file: Option<PathBuf>,
    /// Where role prompts are written for Claude to read. `None` turns quests off.
    pub quest_prompts_dir: Option<PathBuf>,
    /// The quest tools' MCP endpoint, e.g. `http://127.0.0.1:8744/mcp`. `None` turns quests off.
    pub quest_tools_url: Option<String>,
}

impl RegistryConfig {
    pub fn from_env() -> Option<Self> {
        let projects_dir = pocket_transcript::projects_dir();
        let sessions_dir = projects_dir.parent()?.join("sessions");
        let runtime = runtime_dir().map(|d| d.join("pocketfold"));
        let state = std::env::var_os("XDG_STATE_HOME")
            .map(PathBuf::from)
            .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".local/state")))
            .map(|dir| dir.join("pocketfold"));
        Some(Self {
            herdr_socket: HerdrClient::default_path()?,
            projects_dir,
            sessions_dir,
            projects: BTreeMap::new(),
            // Private to the user. On Linux a RAM disk, so images never reach the disk.
            uploads_dir: runtime.as_ref().map(|dir| dir.join("uploads")),
            stats_file: state.as_ref().map(|dir| dir.join("stats.json")),
            quests_file: state.as_ref().map(|dir| dir.join("quests.json")),
            quest_prompts_dir: runtime.as_ref().map(|dir| dir.join("quests")),
            quest_tools_url: None,
        })
    }
}

/// A folder only the user can open, for uploads and quest prompts.
///
/// Linux: `$XDG_RUNTIME_DIR`, a RAM disk. macOS has no RAM folder per user, so it uses the
/// per-user temp folder (`$TMPDIR`, under `/var/folders`), which is on disk: encrypted with
/// FileVault, and emptied by the backend at start (uploads) or when a quest closes (prompts).
fn runtime_dir() -> Option<PathBuf> {
    use std::os::unix::fs::PermissionsExt;
    let dir = if cfg!(target_os = "macos") {
        std::env::var_os("TMPDIR").map(PathBuf::from).or_else(|| {
            let out = std::process::Command::new("getconf")
                .arg("DARWIN_USER_TEMP_DIR")
                .output()
                .ok()?;
            let dir = String::from_utf8(out.stdout).ok()?;
            Some(PathBuf::from(dir.trim()))
        })
    } else {
        std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from)
    }?;
    // A shared folder such as /tmp would let other users see or plant files.
    let mode = std::fs::metadata(&dir).ok()?.permissions().mode();
    if mode & 0o077 != 0 {
        warn!(dir = %dir.display(), "the runtime folder is open to other users; uploads and quests are off");
        return None;
    }
    Some(dir)
}

struct Entry {
    pane_id: String,
    /// herdr's agent name, if it has one. Quest members start under a fixed name.
    name: Option<String>,
    terminal_title: String,
    project: String,
    worktree: Option<String>,
    status: AgentStatus,
    permission_mode: PermissionMode,
    session_id: Option<String>,
    conversation: Option<Arc<Mutex<Conversation>>>,
    /// Started from the phone: Claude writes its transcript only once it has a turn to record.
    started_here: bool,
}

impl Entry {
    fn view(&self, id: &str, quests: &Quests) -> Agent {
        let (quest, role) = quests.annotate(self.name.as_deref(), self.session_id.as_deref());
        let conversation = self.conversation.as_ref().and_then(|c| c.lock().ok());
        let title = conversation
            .as_ref()
            .and_then(|c| c.title().map(str::to_owned))
            .unwrap_or_else(|| self.terminal_title.clone());
        Agent {
            id: id.to_owned(),
            title: pocket_transcript::redact(&title),
            project: self.project.clone(),
            worktree: self.worktree.clone(),
            status: self.status,
            permission_mode: self.permission_mode,
            last_activity: conversation
                .as_ref()
                .and_then(|c| c.last_activity().map(str::to_owned)),
            has_transcript: conversation.is_some(),
            quest,
            role,
        }
    }
}

pub struct Registry {
    herdr: HerdrClient,
    config: RegistryConfig,
    agents: RwLock<BTreeMap<AgentId, Entry>>,
    events: broadcast::Sender<StreamEvent>,
    /// Run a reconcile now.
    wake: Notify,
    /// The set of panes changed; re-open the event subscription.
    panes_changed: Notify,
    /// Held while a session starts, so that a double tap can't start two.
    starting: Arc<AsyncMutex<()>>,
    uploads: Option<Uploads>,
    stats: Arc<Stats>,
    quests: Quests,
    /// Members that finished while their leader was busy, by quest: the leader is told once it is
    /// ready.
    ready_notes: Mutex<HashMap<String, quest::Notes>>,
    /// Panes herdr reported working since the last reconcile. A short turn can start and end
    /// between two reconciles; this still counts it as a finished turn.
    saw_working: Mutex<HashSet<String>>,
}

impl Registry {
    /// Connects to herdr, loads the current agents and starts the background tasks.
    pub async fn start(config: RegistryConfig) -> Result<Arc<Self>> {
        let herdr = HerdrClient::new(&config.herdr_socket);
        let since = Instant::now();
        let mut waited = false;
        loop {
            match herdr.ping().await {
                Ok(_) => break,
                Err(e) if since.elapsed() < HERDR_START_WAIT => {
                    if !waited {
                        warn!(error = %e, "herdr isn't answering yet; waiting up to {} s", HERDR_START_WAIT.as_secs());
                        waited = true;
                    }
                    tokio::time::sleep(HERDR_START_POLL).await;
                }
                Err(e) => return Err(upstream(e)),
            }
        }
        if waited {
            info!(after_ms = since.elapsed().as_millis(), "herdr answers now");
        }
        let (events, _) = broadcast::channel(256);
        let uploads = config
            .uploads_dir
            .clone()
            .and_then(|dir| match Uploads::open(dir) {
                Ok(uploads) => Some(uploads),
                Err(e) => {
                    warn!(error = %e, "image uploads are off: their folder can't be used");
                    None
                }
            });
        let stats = Arc::new(Stats::open(
            config.projects_dir.clone(),
            config.stats_file.clone(),
        ));
        let quests = Quests::open(config.quests_file.clone());
        let registry = Arc::new(Self {
            herdr,
            config,
            agents: RwLock::new(BTreeMap::new()),
            events,
            wake: Notify::new(),
            panes_changed: Notify::new(),
            starting: Arc::new(AsyncMutex::new(())),
            uploads,
            stats,
            quests,
            ready_notes: Mutex::new(HashMap::new()),
            saw_working: Mutex::new(HashSet::new()),
        });
        registry.reconcile().await?;
        tokio::spawn(Arc::clone(&registry.stats).run());
        tokio::spawn(Arc::clone(&registry).reconcile_loop());
        tokio::spawn(Arc::clone(&registry).subscription_loop());
        tokio::spawn(Arc::clone(&registry).transcript_loop());
        if registry.uploads.is_some() {
            tokio::spawn(Arc::clone(&registry).upload_loop());
        }
        Ok(registry)
    }

    async fn upload_loop(self: Arc<Self>) {
        loop {
            tokio::time::sleep(UPLOAD_SWEEP_EVERY).await;
            self.sweep_uploads().await;
        }
    }

    /// Deletes images Claude has read, and those whose session is gone.
    async fn sweep_uploads(&self) {
        let Some(uploads) = &self.uploads else {
            return;
        };
        let read: HashMap<AgentId, HashSet<String>> = {
            let agents = self.agents.read().await;
            agents
                .iter()
                .map(|(id, e)| {
                    let read = e
                        .conversation
                        .as_ref()
                        .and_then(|c| c.lock().ok().map(|c| read_files(c.messages())))
                        .unwrap_or_default();
                    (id.clone(), read)
                })
                .collect()
        };
        uploads.sweep(|u| {
            read.get(u.agent)
                .is_some_and(|read| !read.contains(&*u.path.to_string_lossy()))
        });
    }

    /// The arguments new sessions start with. Manual mode whatever the user's default is, so a
    /// session started from the phone never has more autonomy than one that asks first. Reading
    /// images from the phone is allowed without asking, and nothing else in their folder.
    fn start_args(&self) -> Vec<String> {
        let mut args = vec!["--permission-mode".to_owned(), "manual".to_owned()];
        if let Some(uploads) = &self.uploads {
            args.push("--allowedTools".to_owned());
            // `//` marks an absolute path in a permission rule.
            args.push(format!("Read(/{}/**)", uploads.dir().display()));
        }
        args
    }

    fn uploads(&self) -> Result<&Uploads> {
        self.uploads
            .as_ref()
            .ok_or_else(|| ServiceError::Upstream("image uploads are off".into()))
    }

    /// The paths of `images` for a prompt to `agent`, or none.
    fn image_paths(&self, images: &[String], agent: Option<&str>) -> Result<Vec<PathBuf>> {
        if images.is_empty() {
            return Ok(Vec::new());
        }
        self.uploads()?.paths(images, agent)
    }

    async fn reconcile_loop(self: Arc<Self>) {
        loop {
            tokio::select! {
                () = tokio::time::sleep(RECONCILE_EVERY) => {}
                () = self.wake.notified() => {
                    // Let a burst of events settle into one reconcile.
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
            }
            if let Err(e) = self.reconcile().await {
                warn!(error = %e, "reconcile failed");
            }
        }
    }

    async fn subscription_loop(self: Arc<Self>) {
        loop {
            let mut subscriptions = vec![
                Subscription::PaneCreated,
                Subscription::PaneClosed,
                Subscription::PaneExited,
                Subscription::PaneAgentDetected,
            ];
            let panes: Vec<String> = {
                let agents = self.agents.read().await;
                agents.values().map(|e| e.pane_id.clone()).collect()
            };
            subscriptions.extend(panes.into_iter().map(Subscription::agent_status));

            match self.herdr.subscribe(subscriptions).await {
                Ok(mut stream) => loop {
                    tokio::select! {
                        event = stream.next() => match event {
                            Some(Ok(event)) => {
                                debug!(event = event.name(), "herdr event");
                                if let herdr_client::Event::AgentStatusChanged(e) = &event
                                    && e.agent_status == herdr_client::AgentStatus::Working
                                    && let Ok(mut saw) = self.saw_working.lock()
                                {
                                    saw.insert(e.pane_id.clone());
                                }
                                self.wake.notify_one();
                            }
                            Some(Err(e)) => {
                                warn!(error = %e, "herdr event stream error");
                                self.wake.notify_one();
                                break;
                            }
                            None => break,
                        },
                        () = self.panes_changed.notified() => break,
                    }
                },
                // Fails when a pane closed between listing and subscribing; the next
                // reconcile fixes the pane set.
                Err(e) => {
                    warn!(error = %e, "herdr subscribe failed");
                    self.wake.notify_one();
                }
            }
            tokio::time::sleep(RESUBSCRIBE_DELAY).await;
        }
    }

    async fn transcript_loop(self: Arc<Self>) {
        loop {
            tokio::time::sleep(TRANSCRIPT_POLL).await;
            let conversations: Vec<(AgentId, Arc<Mutex<Conversation>>)> = {
                let agents = self.agents.read().await;
                agents
                    .iter()
                    .filter_map(|(id, e)| Some((id.clone(), Arc::clone(e.conversation.as_ref()?))))
                    .collect()
            };
            for (id, conversation) in conversations {
                let refreshed = tokio::task::spawn_blocking(move || {
                    let mut c = conversation.lock().map_err(|_| "poisoned".to_string())?;
                    let after = c.messages().last().map(|m| m.id.clone());
                    let changed = c.refresh().map_err(|e| e.to_string())?;
                    Ok::<_, String>(changed.then_some(after))
                })
                .await;
                match refreshed {
                    Ok(Ok(Some(after))) => {
                        let _ = self
                            .events
                            .send(StreamEvent::MessagesAppended { id, after });
                    }
                    Ok(Ok(None)) => {}
                    Ok(Err(e)) => warn!(agent = %id, error = %e, "transcript refresh failed"),
                    Err(e) => warn!(agent = %id, error = %e, "transcript task failed"),
                }
            }
        }
    }

    /// Re-lists agents from herdr and brings the registry in line.
    async fn reconcile(&self) -> Result<()> {
        let listed = self.herdr.agent_list().await.map_err(upstream)?;
        let mut seen = HashMap::new();
        for info in listed
            .into_iter()
            .filter(|a| a.agent.as_deref() == Some("claude"))
        {
            let session_id = self.session_id(&info).await;
            let mode = self.read_permission_mode(&info).await;
            seen.insert(info.terminal_id.clone(), (info, session_id, mode));
        }

        let mut agents = self.agents.write().await;
        let before: Vec<AgentId> = agents.keys().cloned().collect();
        agents.retain(|id, _| seen.contains_key(id));
        for id in before.iter().filter(|id| !seen.contains_key(*id)) {
            self.stats.agent_gone(id);
        }

        let mut panes_changed = agents.len() != before.len();
        // Sessions that just finished a turn, by herdr name and session id.
        let mut finished = Vec::new();
        let mut mode_changed = false;
        let mut transcript_found = false;
        for (id, (info, session_id, mode)) in seen {
            let status = map_status(info.agent_status);
            let entry = agents.entry(id.clone()).or_insert_with(|| {
                panes_changed = true;
                self.stats.status_changed(&id, None, status);
                Entry {
                    pane_id: info.pane_id.clone(),
                    name: None,
                    terminal_title: String::new(),
                    project: String::new(),
                    worktree: None,
                    status,
                    permission_mode: PermissionMode::Unknown,
                    session_id: None,
                    conversation: None,
                    started_here: false,
                }
            });
            if entry.pane_id != info.pane_id {
                entry.pane_id = info.pane_id.clone();
                panes_changed = true;
            }
            entry.name.clone_from(&info.name);
            entry.terminal_title = info
                .terminal_title_stripped
                .clone()
                .or(info.title.clone())
                .unwrap_or_default();
            (entry.project, entry.worktree) = project_of(info.cwd.as_deref().unwrap_or_default());
            let saw_working = self
                .saw_working
                .lock()
                .is_ok_and(|mut saw| saw.remove(&info.pane_id));
            if (entry.status == AgentStatus::Working || saw_working)
                && matches!(status, AgentStatus::Idle | AgentStatus::Done)
            {
                finished.push((entry.name.clone(), entry.session_id.clone()));
            }
            if entry.status != status {
                self.stats.status_changed(&id, Some(entry.status), status);
                entry.status = status;
                let _ = self.events.send(StreamEvent::StatusChanged {
                    id: id.clone(),
                    status,
                });
            }
            if let Some(mode) = mode
                && entry.permission_mode != mode
            {
                entry.permission_mode = mode;
                mode_changed = true;
            }
            if session_id.is_some()
                && (entry.session_id != session_id || entry.conversation.is_none())
            {
                let had_transcript = entry.conversation.is_some();
                entry.conversation = match &session_id {
                    Some(sid) => self.load_conversation(sid).await,
                    None => None,
                };
                entry.session_id = session_id;
                if !had_transcript && entry.conversation.is_some() {
                    transcript_found = true;
                    let _ = self
                        .events
                        .send(StreamEvent::MessagesAppended { id, after: None });
                }
            }
        }
        drop(agents);

        if panes_changed || mode_changed || transcript_found {
            let _ = self.events.send(StreamEvent::AgentsChanged);
        }
        if panes_changed {
            self.panes_changed.notify_one();
        }
        self.note_ready(&finished);
        self.deliver_ready_notes().await;
        Ok(())
    }

    /// `None` keeps the last known mode: a blocked session's dialog hides the footer.
    async fn read_permission_mode(&self, info: &AgentInfo) -> Option<PermissionMode> {
        if map_status(info.agent_status) == AgentStatus::Blocked {
            return None;
        }
        let read = self
            .herdr
            .agent_read(&info.pane_id, ReadSource::Visible, None)
            .await;
        match read {
            Ok(read) => Some(parse_permission_mode(&read.text)),
            Err(e) => {
                debug!(error = %e, "reading the permission mode failed");
                None
            }
        }
    }

    /// herdr's session id when it has one, else the running Claude process's session file.
    async fn session_id(&self, info: &AgentInfo) -> Option<String> {
        if let Some(session) = &info.agent_session {
            return Some(match session.kind.as_str() {
                "path" => Path::new(&session.value)
                    .file_stem()?
                    .to_string_lossy()
                    .into_owned(),
                _ => session.value.clone(),
            });
        }
        let process = self.herdr.pane_process_info(&info.pane_id).await.ok()?;
        let claude = process
            .foreground_processes
            .iter()
            .find(|p| p.is_claude())?;
        let sessions = self.running_sessions().await;
        if let Some((_, sid)) = sessions.iter().find(|(pid, _)| *pid == claude.pid) {
            return Some(sid.clone());
        }
        // A pane running `claude attach <id>` or `claude --resume <id>` is a client of a
        // session owned by another process; the id may be a prefix.
        let wanted = session_arg(&claude.argv)?;
        let mut matches = sessions
            .into_iter()
            .filter(|(_, sid)| sid.starts_with(wanted));
        match (matches.next(), matches.next()) {
            (Some((_, sid)), None) => Some(sid),
            _ if wanted.len() == 36 => Some(wanted.to_owned()),
            _ => None,
        }
    }

    /// `(pid, sessionId)` from every `~/.claude/sessions/<pid>.json`.
    async fn running_sessions(&self) -> Vec<(u32, String)> {
        let Ok(mut dir) = tokio::fs::read_dir(&self.config.sessions_dir).await else {
            return Vec::new();
        };
        let mut sessions = Vec::new();
        while let Ok(Some(entry)) = dir.next_entry().await {
            let path = entry.path();
            if path.extension().is_none_or(|e| e != "json") {
                continue;
            }
            let Ok(raw) = tokio::fs::read(&path).await else {
                continue;
            };
            let Ok(value) = serde_json::from_slice::<serde_json::Value>(&raw) else {
                continue;
            };
            if let (Some(pid), Some(sid)) = (
                value.get("pid").and_then(|v| v.as_u64()),
                value.get("sessionId").and_then(|v| v.as_str()),
            ) && let Ok(pid) = u32::try_from(pid)
            {
                sessions.push((pid, sid.to_owned()));
            }
        }
        sessions
    }

    /// Finds `<session>.jsonl` in any project dir, follows `continued-in` and loads it.
    async fn load_conversation(&self, session_id: &str) -> Option<Arc<Mutex<Conversation>>> {
        if !is_plain_id(session_id) {
            return None;
        }
        let projects_dir = self.config.projects_dir.clone();
        let file = format!("{session_id}.jsonl");
        let loaded = tokio::task::spawn_blocking(move || {
            let path = std::fs::read_dir(&projects_dir)
                .ok()?
                .filter_map(|d| d.ok())
                .map(|d| d.path().join(&file))
                .find(|p| p.is_file())?;
            let latest = pocket_transcript::resolve_latest(&path).ok()?;
            Conversation::load(latest).ok()
        })
        .await
        .ok()
        .flatten();
        if loaded.is_none() {
            debug!(session = session_id, "no transcript found");
        }
        loaded.map(|c| Arc::new(Mutex::new(c)))
    }

    async fn pane_id(&self, agent: &str) -> Result<String> {
        let agents = self.agents.read().await;
        Ok(agents
            .get(agent)
            .ok_or(ServiceError::AgentNotFound)?
            .pane_id
            .clone())
    }

    async fn conversation(&self, agent: &str) -> Result<Arc<Mutex<Conversation>>> {
        let agents = self.agents.read().await;
        let entry = agents.get(agent).ok_or(ServiceError::AgentNotFound)?;
        entry
            .conversation
            .as_ref()
            .map(Arc::clone)
            .ok_or(ServiceError::NoTranscript)
    }

    async fn started_here(&self, agent: &str) -> bool {
        let agents = self.agents.read().await;
        agents.get(agent).is_some_and(|e| e.started_here)
    }
}

#[async_trait]
impl PocketService for Registry {
    async fn list_agents(&self) -> Result<AgentList> {
        let agents = self.agents.read().await;
        let agents = agents
            .iter()
            .map(|(id, e)| e.view(id, &self.quests))
            .collect();
        Ok(AgentList { agents })
    }

    async fn messages(
        &self,
        agent: &str,
        before: Option<&str>,
        limit: usize,
    ) -> Result<MessagePage> {
        let conversation = match self.conversation(agent).await {
            Err(ServiceError::NoTranscript) if self.started_here(agent).await => {
                return Ok(MessagePage {
                    messages: Vec::new(),
                    next_before: None,
                });
            }
            result => result?,
        };
        let c = conversation.lock().map_err(|_| poisoned())?;
        let all = c.messages();
        let end = match before {
            Some(id) => all
                .iter()
                .position(|m| m.id == id)
                .ok_or(ServiceError::MessageNotFound)?,
            None => all.len(),
        };
        let start = end.saturating_sub(limit);
        Ok(MessagePage {
            messages: all[start..end].to_vec(),
            next_before: (start > 0).then(|| all[start].id.clone()),
        })
    }

    async fn full_tool_output(&self, agent: &str, message: &str) -> Result<FullToolOutput> {
        let conversation = self.conversation(agent).await?;
        let c = conversation.lock().map_err(|_| poisoned())?;
        let text = c
            .full_tool_output(message)
            .ok_or(ServiceError::MessageNotFound)?;
        Ok(FullToolOutput {
            id: message.to_owned(),
            text,
        })
    }

    async fn prompt(&self, agent: &str, text: &str, images: &[String], direct: bool) -> Result<()> {
        if !direct {
            self.check_direct(agent).await?;
        }
        let pane = self.pane_id(agent).await?;
        let paths = self.image_paths(images, Some(agent))?;
        self.herdr
            .agent_prompt(&pane, &with_images(text, &paths))
            .await
            .map_err(herdr_error)?;
        if let Some(uploads) = &self.uploads {
            uploads.sent(images, agent);
        }
        self.stats.prompted(images.len());
        self.wake.notify_one();
        Ok(())
    }

    async fn pending(&self, agent: &str) -> Result<Pending> {
        let pane = self.pane_id(agent).await?;
        let info = self.herdr.agent_get(&pane).await.map_err(herdr_error)?;
        if map_status(info.agent_status) != AgentStatus::Blocked {
            return Err(ServiceError::NotPending);
        }
        let read = self
            .herdr
            .agent_read(&pane, ReadSource::Visible, None)
            .await
            .map_err(herdr_error)?;
        Ok(parse_pending(&read.text))
    }

    async fn respond(&self, agent: &str, response: RespondRequest) -> Result<()> {
        let pending = self.pending(agent).await?;
        if pending.fingerprint != response.fingerprint {
            return Err(ServiceError::PromptChanged);
        }
        let key = match response.action {
            RespondAction::Approve => "enter".to_owned(),
            RespondAction::Reject => "esc".to_owned(),
            RespondAction::Option { number } => {
                if !pending.options.iter().any(|o| o.number == number) {
                    return Err(ServiceError::BadRequest(format!(
                        "option {number} is not on screen"
                    )));
                }
                number.to_string()
            }
        };
        let pane = self.pane_id(agent).await?;
        self.herdr
            .agent_send_keys(&pane, &[key.as_str()])
            .await
            .map_err(herdr_error)?;
        self.stats.answered(agent);
        self.wake.notify_one();
        Ok(())
    }

    fn list_projects(&self) -> ProjectList {
        ProjectList {
            projects: self
                .config
                .projects
                .keys()
                .map(|key| Project { key: key.clone() })
                .collect(),
        }
    }

    async fn start_agent(
        &self,
        project: &str,
        prompt: Option<&str>,
        images: &[String],
    ) -> Result<StartedAgent> {
        let cwd = self
            .config
            .projects
            .get(project)
            .ok_or(ServiceError::ProjectNotFound)?
            .clone();
        let paths = self.image_paths(images, None)?;
        let prompt = match (prompt, paths.is_empty()) {
            (None, true) => None,
            (text, _) => Some(with_images(text.unwrap_or_default(), &paths)),
        };
        let args = self.start_args();
        let name = agent_name();
        let guard = Arc::clone(&self.starting)
            .try_lock_owned()
            .map_err(|_| ServiceError::StartInProgress)?;
        let herdr = self.herdr.clone();
        let label = project.to_owned();
        // A task of its own: the request can be dropped when the phone loses its connection,
        // and that must not leave a half-started session or a stray tab behind.
        let (info, prompt_sent) = tokio::spawn(async move {
            let _guard = guard;
            let env = BTreeMap::new();
            let start = Launch {
                name: &name,
                args: &args,
                env: &env,
            };
            launch(&herdr, &cwd, &label, &start, prompt.as_deref()).await
        })
        .await
        .map_err(|e| ServiceError::Upstream(e.to_string()))??;
        if prompt_sent && let Some(uploads) = &self.uploads {
            uploads.sent(images, &info.terminal_id);
        }
        self.stats.started();
        if prompt_sent {
            self.stats.prompted(images.len());
        }

        self.reconcile().await?;
        let mut agents = self.agents.write().await;
        let entry = agents
            .get_mut(&info.terminal_id)
            .ok_or_else(|| ServiceError::Upstream("started agent is not listed".into()))?;
        entry.started_here = true;
        Ok(StartedAgent {
            agent: entry.view(&info.terminal_id, &self.quests),
            prompt_sent,
        })
    }

    async fn close_agent(&self, agent: &str) -> Result<()> {
        let pane = self.pane_id(agent).await?;
        self.herdr.pane_close(&pane).await.map_err(herdr_error)?;
        self.stats.closed();
        self.reconcile().await
    }

    fn upload_image(&self, content_type: &str, bytes: &[u8]) -> Result<UploadedImage> {
        let id = self.uploads()?.save(content_type, bytes)?;
        Ok(UploadedImage { id })
    }

    async fn stats(&self) -> Result<StatsView> {
        let live: Vec<LiveAgent> = {
            let agents = self.agents.read().await;
            agents
                .iter()
                .map(|(id, e)| LiveAgent {
                    id: id.clone(),
                    session_id: e.session_id.clone(),
                    project: e.project.clone(),
                    worktree: e.worktree.clone(),
                    status: e.status,
                })
                .collect()
        };
        let stats = Arc::clone(&self.stats);
        tokio::task::spawn_blocking(move || stats.view(&live))
            .await
            .map_err(|e| ServiceError::Upstream(e.to_string()))?
    }

    fn subscribe(&self) -> broadcast::Receiver<StreamEvent> {
        self.events.subscribe()
    }

    async fn list_quests(&self) -> Result<QuestList> {
        self.do_list_quests().await
    }

    async fn start_quest(&self, request: &StartQuestRequest) -> Result<StartedQuest> {
        self.do_start_quest(request).await
    }

    async fn brief_ok(&self, quest: &str) -> Result<Quest> {
        self.do_brief_ok(quest).await
    }

    async fn close_quest(&self, quest: &str) -> Result<()> {
        self.do_close_quest(quest).await
    }

    async fn quest_tool(&self, token: &str, tool: QuestTool) -> Result<String> {
        self.do_quest_tool(token, tool).await
    }

    fn quest_token_valid(&self, token: &str) -> bool {
        self.quests.by_token(token).is_ok()
    }
}

/// The prompt Claude gets: the text, then the image paths. Claude reads them with `Read`.
fn with_images(text: &str, paths: &[PathBuf]) -> String {
    let text = text.trim_end();
    if paths.is_empty() {
        return text.to_owned();
    }
    let list = paths
        .iter()
        .map(|p| p.display().to_string())
        .collect::<Vec<_>>()
        .join(" ");
    let label = if paths.len() == 1 { "Image" } else { "Images" };
    if text.trim().is_empty() {
        format!("{label}: {list}")
    } else {
        format!("{text} ({label}: {list})")
    }
}

/// Files Claude read successfully in this conversation, by path.
fn read_files(messages: &[pocket_api::Message]) -> HashSet<String> {
    let done: HashSet<&str> = messages
        .iter()
        .filter_map(|m| match &m.body {
            MessageBody::ToolResult {
                call_id: Some(id),
                is_error: false,
                ..
            } => Some(id.as_str()),
            _ => None,
        })
        .collect();
    messages
        .iter()
        .filter_map(|m| match &m.body {
            MessageBody::ToolCall {
                tool,
                summary,
                call_id: Some(id),
            } if tool == "Read" && done.contains(id.as_str()) => Some(summary.clone()),
            _ => None,
        })
        .collect()
}

/// How Claude starts in a new pane.
struct Launch<'a> {
    /// The herdr agent name; unique among live agents.
    name: &'a str,
    args: &'a [String],
    /// For the pane's shell, and so for Claude.
    env: &'a BTreeMap<String, String>,
}

/// Opens a tab in `cwd`, starts Claude in it and submits the first prompt. The tab is closed again
/// if Claude doesn't get ready. Returns the agent and whether a prompt was submitted. `label` names
/// the tab, and the workspace (after `project`) when one is created.
async fn launch(
    herdr: &HerdrClient,
    cwd: &Path,
    label: &str,
    start: &Launch<'_>,
    prompt: Option<&str>,
) -> Result<(AgentInfo, bool)> {
    launch_in(herdr, cwd, label, label, start, prompt).await
}

async fn launch_in(
    herdr: &HerdrClient,
    cwd: &Path,
    project: &str,
    label: &str,
    start: &Launch<'_>,
    prompt: Option<&str>,
) -> Result<(AgentInfo, bool)> {
    if !tokio::fs::metadata(cwd).await.is_ok_and(|m| m.is_dir()) {
        return Err(ServiceError::Upstream("project folder is missing".into()));
    }
    let agents = herdr.agent_list().await.map_err(upstream)?;
    let workspaces = herdr.workspace_list().await.map_err(upstream)?;
    let pane = match workspace_for(&agents, &workspaces, cwd, project) {
        Some(workspace) => {
            let tab = herdr
                .tab_create(Some(workspace), cwd, label, start.env)
                .await
                .map_err(upstream)?;
            tab.root_pane.pane_id
        }
        None => {
            let created = herdr
                .workspace_create(cwd, project, start.env)
                .await
                .map_err(upstream)?;
            if let Err(e) = herdr.tab_rename(&created.tab.tab_id, label).await {
                warn!(error = %e, "naming the new tab failed");
            }
            created.root_pane.pane_id
        }
    };
    run_in_pane(herdr, &pane, start, prompt).await
}

/// Starts Claude in the new `pane` and submits `prompt`. The pane is closed again if Claude doesn't
/// get ready.
async fn run_in_pane(
    herdr: &HerdrClient,
    pane: &str,
    start: &Launch<'_>,
    prompt: Option<&str>,
) -> Result<(AgentInfo, bool)> {
    let info = match start_in_pane(herdr, pane, start.name, start.args).await {
        Ok(info) => info,
        Err(e) => {
            // Also closes the tab, and a workspace created for it.
            if let Err(close) = herdr.pane_close(pane).await {
                warn!(error = %close, "closing the new pane failed");
            }
            return Err(e);
        }
    };
    let Some(text) = prompt else {
        return Ok((info, false));
    };
    let sent = herdr.agent_prompt(&info.pane_id, text).await;
    if let Err(e) = &sent {
        warn!(error = %e, "submitting the first prompt failed");
    }
    Ok((info, sent.is_ok()))
}

/// Launches Claude once the pane's shell is up and waits until it accepts prompts.
async fn start_in_pane(
    herdr: &HerdrClient,
    pane: &str,
    name: &str,
    args: &[String],
) -> Result<AgentInfo> {
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    let deadline = Instant::now() + SHELL_WAIT;
    loop {
        match herdr.agent_start(name, "claude", pane, &args).await {
            Ok(_) => break,
            Err(e) if e.is_pane_busy() && Instant::now() < deadline => {
                tokio::time::sleep(AGENT_START_POLL).await;
            }
            Err(e) => return Err(upstream(e)),
        }
    }
    let deadline = Instant::now() + AGENT_READY_WAIT;
    loop {
        let info = herdr.agent_get(pane).await.map_err(upstream)?;
        if info.interactive_ready {
            return Ok(info);
        }
        if map_status(info.agent_status) == AgentStatus::Blocked {
            return Err(ServiceError::ProjectNotReady);
        }
        if Instant::now() >= deadline {
            return Err(ServiceError::Upstream("Claude did not become ready".into()));
        }
        tokio::time::sleep(AGENT_START_POLL).await;
    }
}

/// The workspace already working in `cwd`, else the one named after the project. `None` means a new
/// workspace, so a session never lands in whichever workspace happens to have focus.
fn workspace_for<'a>(
    agents: &'a [AgentInfo],
    workspaces: &'a [WorkspaceInfo],
    cwd: &Path,
    project: &str,
) -> Option<&'a str> {
    agents
        .iter()
        .find(|a| a.cwd.as_deref().map(Path::new) == Some(cwd))
        .map(|a| a.workspace_id.as_str())
        .or_else(|| {
            workspaces
                .iter()
                .find(|w| w.label.eq_ignore_ascii_case(project))
                .map(|w| w.workspace_id.as_str())
        })
}

/// herdr requires a name that is unique among live agents.
fn agent_name() -> String {
    let millis = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_millis());
    format!("pocket-{millis}")
}

fn map_status(status: herdr_client::AgentStatus) -> AgentStatus {
    use herdr_client::AgentStatus as H;
    match status {
        H::Idle => AgentStatus::Idle,
        H::Working => AgentStatus::Working,
        H::Blocked => AgentStatus::Blocked,
        H::Done => AgentStatus::Done,
        H::Unknown => AgentStatus::Unknown,
    }
}

/// The session id (or prefix) from `claude attach <id>` / `claude --resume <id>`.
fn session_arg(argv: &[String]) -> Option<&str> {
    let i = argv
        .iter()
        .position(|a| matches!(a.as_str(), "attach" | "--resume" | "-r"))?;
    let id = argv.get(i + 1)?.as_str();
    (id.len() >= 6 && is_plain_id(id)).then_some(id)
}

fn is_plain_id(id: &str) -> bool {
    !id.is_empty() && id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')
}

fn herdr_error(e: herdr_client::Error) -> ServiceError {
    if e.is_agent_blocked() {
        ServiceError::AgentBlocked
    } else if e.is_not_found() {
        ServiceError::AgentNotFound
    } else {
        upstream(e)
    }
}

fn upstream(e: herdr_client::Error) -> ServiceError {
    ServiceError::Upstream(e.to_string())
}

fn poisoned() -> ServiceError {
    ServiceError::Upstream("transcript lock poisoned".into())
}

#[cfg(test)]
mod tests {
    use serde_json::json;
    use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};

    use super::*;

    #[test]
    fn new_sessions_join_the_folder_then_the_project_workspace() {
        let agent = |workspace: &str, cwd: &str| AgentInfo {
            workspace_id: workspace.to_owned(),
            cwd: Some(cwd.to_owned()),
            pane_id: String::new(),
            terminal_id: String::new(),
            tab_id: String::new(),
            name: None,
            agent: None,
            agent_status: herdr_client::AgentStatus::Idle,
            agent_session: None,
            title: None,
            terminal_title_stripped: None,
            foreground_cwd: None,
            focused: false,
            interactive_ready: false,
            state_change_seq: 0,
            revision: 0,
        };
        let workspace = |id: &str, label: &str| WorkspaceInfo {
            workspace_id: id.to_owned(),
            label: label.to_owned(),
        };
        let agents = [agent("w1", "/a"), agent("w2", "/b")];
        let workspaces = [
            workspace("w1", "a"),
            workspace("w2", "b"),
            workspace("w3", "Setup"),
        ];
        let pick =
            |cwd: &str, project: &str| workspace_for(&agents, &workspaces, Path::new(cwd), project);
        assert_eq!(pick("/b", "a"), Some("w2"));
        assert_eq!(pick("/x/setup", "setup"), Some("w3"));
        assert_eq!(pick("/x/rea", "rea"), None);
    }

    #[test]
    fn session_from_argv() {
        let argv = |a: &[&str]| a.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        assert_eq!(
            session_arg(&argv(&["claude", "attach", "7e7a7091"])),
            Some("7e7a7091")
        );
        assert_eq!(session_arg(&argv(&["claude", "--resume", "abc"])), None);
        assert_eq!(session_arg(&argv(&["claude"])), None);
    }

    /// Answers one request per connection from `reply` and records the methods, like herdr.
    fn fake_herdr(
        dir: &Path,
        reply: impl Fn(&str, usize) -> serde_json::Value + Send + 'static,
    ) -> (HerdrClient, Arc<Mutex<Vec<String>>>) {
        let path = dir.join("herdr.sock");
        let listener = tokio::net::UnixListener::bind(&path).expect("bind");
        let methods = Arc::new(Mutex::new(Vec::new()));
        let seen = Arc::clone(&methods);
        tokio::spawn(async move {
            while let Ok((stream, _)) = listener.accept().await {
                let mut stream = BufReader::new(stream);
                let mut line = String::new();
                stream.read_line(&mut line).await.expect("read");
                let req: serde_json::Value = serde_json::from_str(&line).expect("json");
                let method = req["method"].as_str().expect("method").to_owned();
                let calls = {
                    let mut seen = seen.lock().expect("lock");
                    seen.push(method.clone());
                    seen.iter().filter(|m| **m == method).count()
                };
                let out = format!("{}\n", reply(&method, calls));
                stream
                    .get_mut()
                    .write_all(out.as_bytes())
                    .await
                    .expect("write");
            }
        });
        (HerdrClient::new(path), methods)
    }

    fn plain() -> Launch<'static> {
        static NO_ENV: BTreeMap<String, String> = BTreeMap::new();
        Launch {
            name: "pocket-1",
            args: &[],
            env: &NO_ENV,
        }
    }

    fn agent_json(status: &str, ready: bool) -> serde_json::Value {
        json!({"result": {"agent": {"pane_id": "w1:p9", "terminal_id": "term_9",
            "agent_status": status, "interactive_ready": ready, "launch_pending": !ready}}})
    }

    fn reply_common(method: &str) -> serde_json::Value {
        match method {
            "agent.list" => json!({"result": {"agents": []}}),
            "workspace.list" => json!({"result": {"workspaces": [
                {"workspace_id": "w1", "label": "p"}]}}),
            "workspace.create" => json!({"result": {"workspace": {"workspace_id": "w2"},
                "tab": {"tab_id": "w2:t1"}, "root_pane": {"pane_id": "w2:p1"}}}),
            "tab.create" => json!({"result": {"tab": {"tab_id": "w1:t9"},
                "root_pane": {"pane_id": "w1:p9"}}}),
            _ => json!({"result": {"type": "ok"}}),
        }
    }

    #[tokio::test]
    async fn launch_waits_for_the_shell_and_for_claude_before_prompting() {
        let dir = tempfile::tempdir().expect("tempdir");
        let (herdr, methods) = fake_herdr(dir.path(), |method, calls| match (method, calls) {
            ("agent.start", 1) => {
                json!({"error": {"code": "agent_pane_busy", "message": "no shell"}})
            }
            ("agent.start", _) => agent_json("unknown", false),
            ("agent.get", 1) => agent_json("unknown", false),
            ("agent.get", _) => agent_json("idle", true),
            ("agent.prompt", _) => agent_json("working", true),
            _ => reply_common(method),
        });
        let (info, sent) = launch(&herdr, dir.path(), "p", &plain(), Some("hi"))
            .await
            .expect("launch");
        assert_eq!(info.terminal_id, "term_9");
        assert!(sent);
        assert_eq!(
            *methods.lock().expect("lock"),
            [
                "agent.list",
                "workspace.list",
                "tab.create",
                "agent.start",
                "agent.start",
                "agent.get",
                "agent.get",
                "agent.prompt",
            ]
        );
    }

    #[tokio::test]
    async fn launch_closes_the_pane_when_a_dialog_blocks_startup() {
        let dir = tempfile::tempdir().expect("tempdir");
        let (herdr, methods) = fake_herdr(dir.path(), |method, _| match method {
            "agent.start" => agent_json("unknown", false),
            "agent.get" => agent_json("blocked", false),
            _ => reply_common(method),
        });
        let result = launch(&herdr, dir.path(), "p", &plain(), Some("hi")).await;
        assert!(matches!(result, Err(ServiceError::ProjectNotReady)));
        let methods = methods.lock().expect("lock");
        assert_eq!(methods.last().map(String::as_str), Some("pane.close"));
        assert!(!methods.iter().any(|m| m == "agent.prompt"));
    }

    #[tokio::test]
    async fn launch_creates_a_named_workspace_for_a_new_project() {
        let dir = tempfile::tempdir().expect("tempdir");
        let (herdr, methods) = fake_herdr(dir.path(), |method, _| match method {
            "agent.start" | "agent.get" => agent_json("idle", true),
            _ => reply_common(method),
        });
        let (_, sent) = launch(&herdr, dir.path(), "rea", &plain(), None)
            .await
            .expect("launch");
        assert!(!sent);
        assert_eq!(
            *methods.lock().expect("lock"),
            [
                "agent.list",
                "workspace.list",
                "workspace.create",
                "tab.rename",
                "agent.start",
                "agent.get",
            ]
        );
    }

    #[tokio::test]
    async fn launch_refuses_a_missing_folder_without_touching_herdr() {
        let dir = tempfile::tempdir().expect("tempdir");
        let (herdr, methods) = fake_herdr(dir.path(), |method, _| reply_common(method));
        let result = launch(&herdr, &dir.path().join("gone"), "p", &plain(), None).await;
        assert!(matches!(result, Err(ServiceError::Upstream(_))));
        assert!(methods.lock().expect("lock").is_empty());
    }

    #[test]
    fn image_paths_follow_the_text() {
        let one = [PathBuf::from("/u/a.png")];
        let two = [PathBuf::from("/u/a.png"), PathBuf::from("/u/b.jpg")];
        assert_eq!(with_images("hi", &[]), "hi");
        assert_eq!(
            with_images("what is this? ", &one),
            "what is this? (Image: /u/a.png)"
        );
        assert_eq!(with_images("", &two), "Images: /u/a.png /u/b.jpg");
    }

    #[test]
    fn only_successful_reads_count() {
        let msg = |id: &str, body| pocket_api::Message {
            id: id.into(),
            timestamp: None,
            body,
        };
        let call = |id: &str, tool: &str, path: &str| MessageBody::ToolCall {
            tool: tool.into(),
            summary: path.into(),
            call_id: Some(id.into()),
        };
        let result = |id: &str, is_error| MessageBody::ToolResult {
            tool: "Read".into(),
            call_id: Some(id.into()),
            preview: "[image]".into(),
            truncated: false,
            is_error,
        };
        let messages = [
            msg("1", call("c1", "Read", "/u/read.png")),
            msg("2", result("c1", false)),
            msg("3", call("c2", "Read", "/u/refused.png")),
            msg("4", result("c2", true)),
            msg("5", call("c3", "Read", "/u/pending.png")),
            msg("6", call("c4", "Bash", "/u/bash.png")),
            msg("7", result("c4", false)),
        ];
        let read = read_files(&messages);
        assert_eq!(read, HashSet::from(["/u/read.png".to_owned()]));
    }

    #[test]
    fn plain_ids_only() {
        assert!(is_plain_id("7e7a7091-6be8-46de-a693-50b05bfd72bc"));
        assert!(!is_plain_id("../etc/passwd"));
        assert!(!is_plain_id(""));
    }
}
