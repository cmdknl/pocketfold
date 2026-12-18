//! Agent registry and the service interface the HTTP server talks to.
//!
//! The server depends only on [`PocketService`], so it can be tested against a mock
//! and the herdr/transcript adapters can be swapped without touching the API layer.

use async_trait::async_trait;
use pocket_api::{
    AgentList, FullToolOutput, MessagePage, Pending, ProjectList, Quest, QuestList, QuestStage,
    RespondRequest, StartQuestRequest, StartedAgent, StartedQuest, Stats, StreamEvent,
    UploadedImage,
};
use tokio::sync::broadcast;

#[derive(Debug, thiserror::Error)]
pub enum ServiceError {
    #[error("agent not found")]
    AgentNotFound,
    #[error("message not found")]
    MessageNotFound,
    #[error("agent is waiting for a response to a prompt")]
    AgentBlocked,
    #[error("agent is not waiting for a response")]
    NotPending,
    /// The prompt on screen no longer matches the fingerprint the client answered.
    #[error("the prompt has changed")]
    PromptChanged,
    #[error("no transcript for this agent")]
    NoTranscript,
    #[error("project not found")]
    ProjectNotFound,
    /// Claude stopped at a startup dialog, usually the folder trust check. The phone can't answer it.
    #[error("Claude needs a dialog answered in this folder; open it once in a terminal")]
    ProjectNotReady,
    #[error("another session is already starting")]
    StartInProgress,
    /// The backend started recently and is still reading the transcripts.
    #[error("the numbers are still being counted; try again in a moment")]
    StatsNotReady,
    #[error("quest not found")]
    QuestNotFound,
    /// A quest member that doesn't lead is steered through its leader; prompting it directly
    /// needs `direct`.
    #[error("this session is a quest member: message the leader, or talk to it directly")]
    MemberNeedsDirect,
    /// The quest isn't at the stage this needs, e.g. BRIEF OK twice.
    #[error("{0}")]
    WrongStage(String),
    #[error("bad request: {0}")]
    BadRequest(String),
    /// herdr or the filesystem failed. The message must not contain transcript content.
    #[error("upstream error: {0}")]
    Upstream(String),
}

impl ServiceError {
    /// Stable machine-readable code for [`pocket_api::ApiError::code`].
    pub fn code(&self) -> &'static str {
        match self {
            Self::AgentNotFound => "agent_not_found",
            Self::MessageNotFound => "message_not_found",
            Self::AgentBlocked => "agent_blocked",
            Self::NotPending => "not_pending",
            Self::PromptChanged => "prompt_changed",
            Self::NoTranscript => "no_transcript",
            Self::ProjectNotFound => "project_not_found",
            Self::ProjectNotReady => "project_not_ready",
            Self::StartInProgress => "start_in_progress",
            Self::StatsNotReady => "stats_not_ready",
            Self::QuestNotFound => "quest_not_found",
            Self::MemberNeedsDirect => "member_needs_direct",
            Self::WrongStage(_) => "wrong_stage",
            Self::BadRequest(_) => "bad_request",
            Self::Upstream(_) => "upstream",
        }
    }
}

pub type Result<T> = std::result::Result<T, ServiceError>;

#[async_trait]
pub trait PocketService: Send + Sync + 'static {
    async fn list_agents(&self) -> Result<AgentList>;
    /// Oldest-first page of at most `limit` messages ending before `before` (or at the end).
    async fn messages(
        &self,
        agent: &str,
        before: Option<&str>,
        limit: usize,
    ) -> Result<MessagePage>;
    async fn full_tool_output(&self, agent: &str, message: &str) -> Result<FullToolOutput>;
    /// Submits `text`, followed by the paths of `images` (ids from [`Self::upload_image`]).
    /// A quest member that doesn't lead needs `direct`.
    async fn prompt(&self, agent: &str, text: &str, images: &[String], direct: bool) -> Result<()>;
    async fn pending(&self, agent: &str) -> Result<Pending>;
    async fn respond(&self, agent: &str, response: RespondRequest) -> Result<()>;
    fn list_projects(&self) -> ProjectList;
    /// Starts a Claude session in a configured project, in manual mode.
    async fn start_agent(
        &self,
        project: &str,
        prompt: Option<&str>,
        images: &[String],
    ) -> Result<StartedAgent>;
    /// Closes the agent's pane, ending the session. Its transcript stays on disk.
    async fn close_agent(&self, agent: &str) -> Result<()>;
    /// Stores an image from the phone for a later prompt.
    fn upload_image(&self, content_type: &str, bytes: &[u8]) -> Result<UploadedImage>;
    /// Counts and times for the overview.
    async fn stats(&self) -> Result<Stats>;
    fn subscribe(&self) -> broadcast::Receiver<StreamEvent>;
    /// Open quests, then those closed in the last day.
    async fn list_quests(&self) -> Result<QuestList>;
    /// Starts the quest's leader in a new tab, in manual mode. The other roles start later.
    async fn start_quest(&self, request: &StartQuestRequest) -> Result<StartedQuest>;
    /// The user agreed the brief: the quest is underway and the leader is told so.
    async fn brief_ok(&self, quest: &str) -> Result<Quest>;
    /// Closes every member of the quest.
    async fn close_quest(&self, quest: &str) -> Result<()>;
    /// A quest tool call from a leader, which `token` ties to its quest. The text is the tool's
    /// result; an error's message is shown to the leader.
    async fn quest_tool(&self, token: &str, tool: QuestTool) -> Result<String>;
    /// Whether `token` belongs to an open quest.
    fn quest_token_valid(&self, token: &str) -> bool;
}

/// What a quest's leader can do with its members.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum QuestTool {
    Status,
    /// The member's last `last` messages.
    ReadMember {
        role: String,
        last: usize,
    },
    PromptMember {
        role: String,
        text: String,
    },
    /// Until none of `roles` (all members when empty) is working, or `timeout_s` passed.
    WaitMembers {
        roles: Vec<String>,
        timeout_s: u64,
    },
    /// Starts every member that isn't running, with the brief as its first prompt.
    StartMembers {
        brief: String,
    },
    SetStage {
        stage: QuestStage,
        line: Option<String>,
    },
}

mod mode;
mod pending;
mod project;
mod quests;
mod registry;
mod stats;
mod uploads;
pub use registry::{Registry, RegistryConfig};
pub use uploads::{MAX_IMAGE_BYTES, MAX_IMAGES_PER_PROMPT};
