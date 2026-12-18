//! Typed views of the herdr payloads we use. Unknown fields are ignored and
//! optional fields default, so newer herdr versions keep deserializing.

use std::collections::BTreeMap;
use std::fmt;

use serde::{Deserialize, Serialize};

/// Agent status as detected by herdr. Unrecognized values map to `Unknown`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AgentStatus {
    Idle,
    Working,
    Blocked,
    Done,
    #[default]
    #[serde(other)]
    Unknown,
}

/// Session reference an agent integration reported (Claude's session id or transcript path).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct AgentSession {
    pub value: String,
    /// `"id"` or `"path"`.
    #[serde(default)]
    pub kind: String,
    #[serde(default)]
    pub source: String,
    #[serde(default)]
    pub agent: String,
}

/// One agent pane (`AgentInfo` in the schema).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct AgentInfo {
    pub pane_id: String,
    #[serde(default)]
    pub terminal_id: String,
    #[serde(default)]
    pub workspace_id: String,
    #[serde(default)]
    pub tab_id: String,
    #[serde(default)]
    pub name: Option<String>,
    /// Agent kind label, e.g. `claude`.
    #[serde(default)]
    pub agent: Option<String>,
    #[serde(default)]
    pub agent_status: AgentStatus,
    #[serde(default)]
    pub agent_session: Option<AgentSession>,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub terminal_title_stripped: Option<String>,
    #[serde(default)]
    pub cwd: Option<String>,
    #[serde(default)]
    pub foreground_cwd: Option<String>,
    #[serde(default)]
    pub focused: bool,
    /// The agent finished starting and accepts prompts.
    #[serde(default)]
    pub interactive_ready: bool,
    /// Increases on every status transition; useful for dedup.
    #[serde(default)]
    pub state_change_seq: u64,
    #[serde(default)]
    pub revision: u64,
}

/// `ping` result.
#[derive(Debug, Clone, PartialEq, Deserialize)]
pub struct Pong {
    pub version: String,
    pub protocol: u32,
    #[serde(default)]
    pub capabilities: Option<serde_json::Value>,
}

/// Where `agent.read` takes its text from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum ReadSource {
    /// The current screen. Works in every status.
    Visible,
    /// Scrollback; refused with `agent_not_idle` unless the agent is idle.
    Recent,
    RecentUnwrapped,
}

/// `agent.read` result. `Debug` omits the text, which may contain secrets.
#[derive(Clone, PartialEq, Eq, Deserialize)]
pub struct PaneRead {
    pub pane_id: String,
    pub text: String,
    #[serde(default)]
    pub truncated: bool,
    #[serde(default)]
    pub revision: u64,
}

impl fmt::Debug for PaneRead {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PaneRead")
            .field("pane_id", &self.pane_id)
            .field("text", &format_args!("<{} bytes>", self.text.len()))
            .field("truncated", &self.truncated)
            .field("revision", &self.revision)
            .finish()
    }
}

/// `pane.process_info` result.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct PaneProcessInfo {
    pub pane_id: String,
    #[serde(default)]
    pub shell_pid: Option<u32>,
    #[serde(default)]
    pub foreground_process_group_id: Option<u32>,
    #[serde(default)]
    pub tty: Option<String>,
    #[serde(default)]
    pub foreground_processes: Vec<PaneProcess>,
}

/// A foreground process in a pane (`PaneProcessInfoProcess`). For a Claude pane
/// the `claude` process pid maps to `~/.claude/sessions/<pid>.json`.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct PaneProcess {
    pub pid: u32,
    pub name: String,
    #[serde(default)]
    pub argv0: Option<String>,
    /// Full command line, e.g. `["claude", "attach", "7e7a7091"]`.
    #[serde(default)]
    pub argv: Vec<String>,
    #[serde(default)]
    pub cwd: Option<String>,
}

impl PaneProcess {
    /// Whether this is Claude Code. Its native installer runs a file named after the version
    /// (`~/.local/share/claude/versions/2.1.319`), which macOS reports as the process name, so
    /// the name it was started by counts too.
    pub fn is_claude(&self) -> bool {
        let base = |s: &str| {
            std::path::Path::new(s)
                .file_name()
                .is_some_and(|n| n == "claude")
        };
        self.name == "claude"
            || self.argv0.as_deref().is_some_and(base)
            || self.argv.first().is_some_and(|a| base(a))
    }
}

/// An `events.subscribe` subscription. Status changes need an explicit pane id;
/// herdr has no global status subscription.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "type")]
pub enum Subscription {
    #[serde(rename = "pane.created")]
    PaneCreated,
    #[serde(rename = "pane.closed")]
    PaneClosed,
    #[serde(rename = "pane.updated")]
    PaneUpdated,
    #[serde(rename = "pane.exited")]
    PaneExited,
    #[serde(rename = "pane.moved")]
    PaneMoved,
    #[serde(rename = "pane.agent_detected")]
    PaneAgentDetected,
    #[serde(rename = "pane.agent_status_changed")]
    AgentStatusChanged {
        pane_id: String,
        /// Only deliver transitions into this status.
        #[serde(skip_serializing_if = "Option::is_none")]
        agent_status: Option<AgentStatus>,
    },
}

impl Subscription {
    /// Status changes of one pane, any status.
    pub fn agent_status(pane_id: impl Into<String>) -> Self {
        Subscription::AgentStatusChanged {
            pane_id: pane_id.into(),
            agent_status: None,
        }
    }
}

/// Payload of `pane.agent_status_changed`.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct AgentStatusChanged {
    pub pane_id: String,
    #[serde(default)]
    pub workspace_id: String,
    #[serde(default)]
    pub agent_status: AgentStatus,
    #[serde(default)]
    pub agent: Option<String>,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub state_labels: BTreeMap<String, String>,
}

/// One event from a subscription stream. Treat events as invalidation hints:
/// herdr 0.9.1 can drop them in bursts.
#[derive(Debug, Clone, PartialEq)]
pub enum Event {
    AgentStatusChanged(AgentStatusChanged),
    /// Any other event kind, e.g. `pane.created`, with its raw payload.
    Other {
        event: String,
        data: serde_json::Value,
    },
}

impl Event {
    /// The envelope's event name, e.g. `pane.agent_status_changed`.
    pub fn name(&self) -> &str {
        match self {
            Event::AgentStatusChanged(_) => "pane.agent_status_changed",
            Event::Other { event, .. } => event,
        }
    }

    /// The pane this event is about, when the payload names one directly
    /// (`pane_id`) or via an embedded pane (`pane.pane_id`).
    pub fn pane_id(&self) -> Option<&str> {
        match self {
            Event::AgentStatusChanged(e) => Some(&e.pane_id),
            Event::Other { data, .. } => data
                .get("pane_id")
                .or_else(|| data.get("pane").and_then(|p| p.get("pane_id")))
                .and_then(|v| v.as_str()),
        }
    }
}

/// The result of `tab.create`.
#[derive(Debug, Clone, Deserialize)]
pub struct CreatedTab {
    pub tab: TabRef,
    pub root_pane: PaneRef,
}

#[derive(Debug, Clone, Deserialize)]
pub struct TabRef {
    pub tab_id: String,
}

#[derive(Debug, Clone, Deserialize)]
pub struct PaneRef {
    pub pane_id: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum SplitDirection {
    Right,
    Down,
}

/// The result of `workspace.create`.
#[derive(Debug, Clone, Deserialize)]
pub struct CreatedWorkspace {
    pub workspace: WorkspaceInfo,
    pub tab: TabRef,
    pub root_pane: PaneRef,
}

/// One workspace from `workspace.list`.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct WorkspaceInfo {
    pub workspace_id: String,
    #[serde(default)]
    pub label: String,
}
