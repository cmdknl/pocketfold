//! Wire types shared by the backend and (via OpenAPI) the iOS app.
//!
//! Everything here is what leaves the machine, so it is deliberately small:
//! no raw transcript records, no file contents beyond redacted, truncated tool output.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

/// Stable server-side agent id. Not herdr's pane id, which changes and contains `:`.
pub type AgentId = String;
/// Stable message id (the transcript record uuid of the first block).
pub type MessageId = String;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum AgentStatus {
    Idle,
    Working,
    /// Waiting on the user: permission prompt or question.
    Blocked,
    Done,
    Unknown,
}

/// A session's permission mode, read from its screen. `manual` is Claude Code's default mode.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum PermissionMode {
    Manual,
    AcceptEdits,
    Plan,
    Auto,
    /// Not on screen or not recognized, which may be a mode that asks less. Never treat as safe.
    Unknown,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct Agent {
    pub id: AgentId,
    /// Human title (Claude's session title or terminal title).
    pub title: String,
    /// Last path component of the working directory, e.g. `photo-reel`. For a Claude Code
    /// worktree (`<folder>/.claude/worktrees/<name>`) it is the folder's, and `worktree` is set.
    pub project: String,
    /// The worktree's name, e.g. `cart-fix`, when the session runs in one.
    pub worktree: Option<String>,
    pub status: AgentStatus,
    /// The mode at the last read, up to a few seconds old. It can't be read while `blocked`, so a
    /// blocked agent shows the last mode seen before the prompt.
    pub permission_mode: PermissionMode,
    /// RFC 3339 timestamp of the last transcript activity, if known.
    pub last_activity: Option<String>,
    /// False when the Claude session could not be mapped; chat history is then unavailable.
    pub has_transcript: bool,
    /// The quest this session belongs to, if any.
    pub quest: Option<AgentQuest>,
    /// Its role in that quest.
    pub role: Option<AgentRole>,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct AgentQuest {
    pub id: QuestId,
    pub goal: String,
    pub stage: QuestStage,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct AgentRole {
    /// As the user named it, e.g. `BUILDER`.
    pub name: String,
    /// The leader: the one session of the quest the user talks to.
    pub leads: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct AgentList {
    pub agents: Vec<Agent>,
}

/// A folder that sessions can be started in, from the backend's config.
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct Project {
    /// Pass as [`StartAgentRequest::project`]. The folder's path stays on the server.
    pub key: String,
}

/// This computer, for the app's list of computers (`GET /v0/info`).
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct Info {
    /// The name chosen in setup (`name` in the config), e.g. `mybox`. `null` when none is
    /// set; the app then uses the host name.
    pub name: Option<String>,
    /// The backend's version, e.g. `0.1.3`, so the app can tell an older backend to update.
    pub version: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct ProjectList {
    pub projects: Vec<Project>,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct StartAgentRequest {
    /// [`Project::key`]. There are no free-text paths.
    pub project: String,
    /// Optional first prompt.
    pub prompt: Option<String>,
    /// Ids from `POST /v0/images` to send with the first prompt. With images, `prompt` may be left out.
    #[serde(default)]
    pub images: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct StartedAgent {
    pub agent: Agent,
    /// False when there was no first prompt, or it could not be submitted. The session runs either way.
    pub prompt_sent: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum MessageBody {
    UserText {
        text: String,
    },
    AssistantText {
        text: String,
    },
    ToolCall {
        tool: String,
        /// One-line summary of the input, e.g. the command or file path.
        summary: String,
        /// Claude Code's `tool_use.id`; equals `call_id` on this call's [`MessageBody::ToolResult`].
        call_id: Option<String>,
    },
    ToolResult {
        tool: String,
        /// Claude Code's `tool_result.tool_use_id`; pairs this result with its call.
        call_id: Option<String>,
        /// Redacted and truncated.
        preview: String,
        truncated: bool,
        is_error: bool,
    },
    /// Context was compacted here; earlier history is summarized.
    CompactionDivider,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct Message {
    pub id: MessageId,
    /// RFC 3339.
    pub timestamp: Option<String>,
    pub body: MessageBody,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct MessagePage {
    /// Oldest first.
    pub messages: Vec<Message>,
    /// Pass as `before` to fetch older messages; `None` at the start of the conversation.
    pub next_before: Option<MessageId>,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct FullToolOutput {
    pub id: MessageId,
    /// Redacted, not truncated.
    pub text: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct PromptRequest {
    /// May be empty when `images` isn't.
    #[serde(default)]
    pub text: String,
    /// Ids from `POST /v0/images`, at most 5. Claude gets their paths after the text and reads them.
    #[serde(default)]
    pub images: Vec<String>,
    /// Required to prompt a quest member that doesn't lead: members are steered through their
    /// leader, and talking to one directly is a deliberate choice. Ignored for other sessions.
    #[serde(default)]
    pub direct: bool,
}

/// An image stored for the next prompt. It is deleted once Claude has read it, when its session
/// closes, or after a day; one never sent is deleted after an hour.
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct UploadedImage {
    pub id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct PendingOption {
    /// 1-based number as shown on screen.
    #[schema(minimum = 1, maximum = 9)]
    pub number: u8,
    pub label: String,
}

/// The kind of prompt an agent is waiting on.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum PendingKind {
    /// Asks to run a tool, e.g. a Bash command or a file edit.
    Permission,
    /// Claude asks the user a question (AskUserQuestion).
    Question,
    /// Any other numbered prompt, e.g. approving a plan.
    Other,
}

/// What the agent is waiting on, read from its screen (best effort).
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct Pending {
    /// Identifies this exact prompt; echo it in [`RespondRequest`] so a stale tap
    /// can't answer a newer prompt.
    pub fingerprint: String,
    /// Visible screen text around the prompt, redacted.
    pub screen: String,
    pub options: Vec<PendingOption>,
    /// `None` when the screen could not be parsed; fall back to `screen`.
    pub kind: Option<PendingKind>,
    /// Tool asking for permission, e.g. `Bash`. Only set for known tools on `permission` prompts.
    pub tool: Option<String>,
    /// What is asked, redacted: the command, the file path or the question text.
    /// Never scrollback. May span several lines (a multi-line command).
    pub subject: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct RespondRequest {
    /// [`Pending::fingerprint`] of the prompt being answered.
    pub fingerprint: String,
    pub action: RespondAction,
}

/// Fixed vocabulary; the server maps these to keys. No free-form key input from the phone.
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(tag = "choice", rename_all = "snake_case")]
pub enum RespondAction {
    /// Select the default (highlighted) option.
    Approve,
    /// Dismiss the prompt (Escape).
    Reject,
    /// Select a numbered option.
    Option {
        #[schema(minimum = 1, maximum = 9)]
        number: u8,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct ApiError {
    /// Machine-readable, e.g. `agent_blocked`, `agent_not_found`, `forbidden`.
    pub code: String,
    pub message: String,
    /// On `forbidden` only: the Tailscale login the request came with, so the app can say who
    /// it's signed in as. Left out when the request had none (see `reason`). Nothing is said
    /// about who is allowed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub login: Option<String>,
    /// On `forbidden` only: `not_allowed` (a login this computer doesn't allow) or `no_login`
    /// (no usable login: the phone's device is tagged, or the request didn't come through
    /// `tailscale serve`).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
}

/// Pushed over `WS /v0/stream`. Events are hints: refetch the affected resource.
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum StreamEvent {
    AgentsChanged,
    StatusChanged {
        id: AgentId,
        status: AgentStatus,
    },
    MessagesAppended {
        id: AgentId,
        after: Option<MessageId>,
    },
    /// A quest started, closed, or changed stage, progress line or members.
    QuestsChanged,
}

/// Counts and times for the overview (`GET /v0/stats`). No message text. Days and hours are in the
/// PC's local time zone; times are RFC 3339 UTC.
#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct Stats {
    pub generated_at: String,
    /// IANA name, e.g. `Europe/Amsterdam`.
    pub time_zone: String,
    /// Local date, `YYYY-MM-DD`.
    pub today: String,
    /// The oldest activity the numbers include. Claude Code deletes transcripts after 30 days; the
    /// backend keeps daily totals from then on.
    pub data_since: Option<String>,
    /// When the backend started. Phone counts and live waiting states are known from here.
    pub observed_since: String,
    /// Every project with activity, most recent first.
    pub projects: Vec<ProjectStats>,
    /// Today's sessions, plus every session open in herdr.
    pub sessions: Vec<SessionStats>,
    pub week: WeekStats,
    pub phone: PhoneStats,
    pub records: StatRecords,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct ProjectStats {
    /// Named like [`Agent::project`]; worktrees count for their folder.
    pub project: String,
    pub today: ProjectDay,
    pub all_time: ProjectAllTime,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, ToSchema)]
pub struct ProjectDay {
    /// Tool calls by tool name, subagents included.
    pub tool_calls: BTreeMap<String, u64>,
    /// Tool calls started in each local hour, 0 to 23.
    pub hourly: Vec<u64>,
    /// Claude Code's own working time, which leaves out waiting on prompts.
    pub worked_minutes: u64,
    /// Time waiting on a permission prompt or a question.
    pub waited_minutes: u64,
    /// Prompts typed by a person (on the PC or from the phone).
    pub prompts: u64,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, ToSchema)]
pub struct ProjectAllTime {
    pub sessions: u64,
    pub tool_calls: u64,
    /// Tool calls by tool name.
    pub tools: BTreeMap<String, u64>,
    pub first_activity: Option<String>,
    pub last_activity: Option<String>,
    /// The day with the most tool calls.
    pub best_day: Option<DayCount>,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct DayCount {
    pub date: String,
    pub tool_calls: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct SessionStats {
    /// Claude Code's session id; `None` for a session open in herdr whose transcript isn't known.
    pub session_id: Option<String>,
    /// Set while the session is open in herdr.
    pub agent: Option<AgentId>,
    pub project: String,
    pub worktree: Option<String>,
    /// Today's working and waiting intervals, oldest first.
    pub intervals: Vec<Interval>,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct Interval {
    pub kind: IntervalKind,
    pub start: String,
    /// `None`: still going on.
    pub end: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum IntervalKind {
    Working,
    /// Waiting on a person: a permission prompt or a question. Where a past wait sits is
    /// approximate (it includes the tool's run time after the answer).
    Waiting,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct WeekStats {
    /// The last seven local dates, oldest first, ending today.
    pub days: Vec<String>,
    /// Tool calls per hour: one row of 24 per day in `days`.
    pub hourly: Vec<Vec<u64>>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, ToSchema)]
pub struct PhoneStats {
    pub today: PhoneCounts,
    pub all_time: PhoneCounts,
    pub first_answer_at: Option<String>,
    pub first_image_at: Option<String>,
}

/// What was done from the phone, counted by the backend since its stats were first kept.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub struct PhoneCounts {
    pub prompts: u64,
    /// Answers to prompts (`/respond`).
    pub answers: u64,
    pub images: u64,
    pub started: u64,
    pub closed: u64,
    /// The fastest answer: from the backend seeing the session wait to the answer. Accurate to
    /// about a second.
    pub quickest_answer_ms: Option<u64>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, ToSchema)]
pub struct StatRecords {
    /// Most tool calls in one day, all projects together.
    pub busiest_day: Option<DayCount>,
    /// Most calls of one tool in one day.
    pub most_of_one_tool: Option<ToolDay>,
    /// The turn Claude worked on longest.
    pub longest_turn: Option<TurnRecord>,
    /// Most sessions working at the same time.
    pub most_working_at_once: Option<Concurrency>,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct ToolDay {
    pub date: String,
    pub tool: String,
    pub count: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct TurnRecord {
    pub date: String,
    pub minutes: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct Concurrency {
    pub at: String,
    pub count: u64,
}

pub type QuestId = String;

/// Where a quest is. Forming the party happens in the app; the backend starts at `brief`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum QuestStage {
    /// The leader works out the brief with the user. Only the leader runs.
    Brief,
    /// The user agreed the brief (`brief-ok`); the leader starts and steers the members.
    Underway,
    /// Set by the leader.
    Review,
    /// Set by the leader, or by closing the quest.
    Done,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct RoleSpec {
    /// Shown in capitals, e.g. `BUILDER`. 1–16 characters, unique within the quest.
    pub name: String,
    /// What the role does, in one line; it becomes the role prompt. At most 300 characters.
    pub summary: String,
    /// Exactly one role leads.
    #[serde(default)]
    pub leads: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct StartQuestRequest {
    /// [`Project::key`].
    pub project: String,
    /// At most 200 characters.
    pub goal: String,
    /// 1–5 roles.
    pub roles: Vec<RoleSpec>,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct StartedQuest {
    pub quest: Quest,
    /// The leader, which is the only member running at first.
    pub leader: Agent,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct Quest {
    /// E.g. `q7`.
    pub id: QuestId,
    pub project: String,
    pub goal: String,
    pub stage: QuestStage,
    /// The leader's progress line, e.g. `switch done, card list next`.
    pub line: Option<String>,
    /// RFC 3339.
    pub created_at: String,
    /// When the user agreed the brief.
    pub brief_agreed_at: Option<String>,
    /// When the quest was closed; its members are gone.
    pub closed_at: Option<String>,
    /// In the order the user gave them.
    pub roles: Vec<QuestRole>,
    /// Since the quest started, over all its members (subagents included). Updated every 10 s or so.
    pub stats: QuestStats,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct QuestRole {
    pub name: String,
    pub summary: String,
    pub leads: bool,
    pub state: RoleState,
    /// Set while the member is open in herdr.
    pub agent: Option<AgentId>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum RoleState {
    /// The leader hasn't started it yet.
    NotStarted,
    /// Open in herdr; see the agent for its status.
    Live,
    /// Its pane closed or Claude exited. The leader can start it again.
    Gone,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, ToSchema)]
pub struct QuestStats {
    pub tool_calls: u64,
    pub worked_minutes: u64,
    pub waited_minutes: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize, ToSchema)]
pub struct QuestList {
    /// Open quests, then those closed in the last 24 hours; newest first.
    pub quests: Vec<Quest>,
}
