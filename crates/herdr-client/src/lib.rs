//! Async client for herdr's Unix socket API (herdr 0.9.1, protocol 22).
//!
//! The wire format is newline-delimited JSON. herdr closes the connection after
//! each response, so every call opens a fresh connection; `events.subscribe` is
//! the one long-lived stream. Only method names are logged, never prompt text or
//! read output.

mod error;
mod model;

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde::Deserialize;
use serde::de::DeserializeOwned;
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::UnixStream;
use tokio::time::timeout;
use tokio_stream::wrappers::LinesStream;
use tokio_stream::{Stream, StreamExt};

pub use error::{Error, Result};
pub use model::{
    AgentInfo, AgentSession, AgentStatus, AgentStatusChanged, CreatedTab, CreatedWorkspace, Event,
    PaneProcess, PaneProcessInfo, PaneRead, PaneRef, Pong, ReadSource, SplitDirection,
    Subscription, TabRef, WorkspaceInfo,
};

/// The protocol version this client was written against.
pub const PROTOCOL: u32 = 22;

const DEFAULT_CONNECT_TIMEOUT: Duration = Duration::from_secs(2);
const DEFAULT_REQUEST_TIMEOUT: Duration = Duration::from_secs(15);

/// Client for one herdr server socket. Cheap to clone; holds no connection.
#[derive(Debug, Clone)]
pub struct HerdrClient {
    path: PathBuf,
    connect_timeout: Duration,
    request_timeout: Duration,
}

impl HerdrClient {
    pub fn new(path: impl Into<PathBuf>) -> Self {
        Self {
            path: path.into(),
            connect_timeout: DEFAULT_CONNECT_TIMEOUT,
            request_timeout: DEFAULT_REQUEST_TIMEOUT,
        }
    }

    /// `~/.config/herdr/herdr.sock`, the default session's socket.
    /// `None` if `$HOME` is unset.
    pub fn default_path() -> Option<PathBuf> {
        let home = std::env::var_os("HOME")?;
        Some(PathBuf::from(home).join(".config/herdr/herdr.sock"))
    }

    /// Socket of a named session (`herdr --session <name>`).
    pub fn session_path(name: &str) -> Option<PathBuf> {
        let home = std::env::var_os("HOME")?;
        Some(
            PathBuf::from(home)
                .join(".config/herdr/sessions")
                .join(name)
                .join("herdr.sock"),
        )
    }

    /// Override the connect timeout (default 2 s) and the per-request
    /// response timeout (default 15 s).
    pub fn with_timeouts(mut self, connect: Duration, request: Duration) -> Self {
        self.connect_timeout = connect;
        self.request_timeout = request;
        self
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub async fn ping(&self) -> Result<Pong> {
        self.call("ping", json!({})).await
    }

    pub async fn agent_list(&self) -> Result<Vec<AgentInfo>> {
        #[derive(Deserialize)]
        struct R {
            agents: Vec<AgentInfo>,
        }
        Ok(self.call::<R>("agent.list", json!({})).await?.agents)
    }

    /// `target` is a unique agent name or a pane id.
    pub async fn agent_get(&self, target: &str) -> Result<AgentInfo> {
        let params = json!({ "target": target });
        Ok(self.call::<AgentResult>("agent.get", params).await?.agent)
    }

    /// Submit a prompt without waiting for the turn. Fails with
    /// `agent_blocked` (see [`Error::is_agent_blocked`]) without sending anything
    /// if the agent is at an approval UI.
    pub async fn agent_prompt(&self, target: &str, text: &str) -> Result<AgentInfo> {
        let params = json!({ "target": target, "text": text });
        Ok(self
            .call::<AgentResult>("agent.prompt", params)
            .await?
            .agent)
    }

    /// Send keys such as `"enter"`, `"esc"`, `"1"`. herdr validates all keys
    /// before writing any.
    pub async fn agent_send_keys(&self, target: &str, keys: &[&str]) -> Result<()> {
        let params = json!({ "target": target, "keys": keys });
        self.call::<Value>("agent.send_keys", params).await?;
        Ok(())
    }

    /// Read plain text (ANSI stripped) from an agent's pane.
    pub async fn agent_read(
        &self,
        target: &str,
        source: ReadSource,
        lines: Option<u32>,
    ) -> Result<PaneRead> {
        #[derive(Deserialize)]
        struct R {
            read: PaneRead,
        }
        let params = json!({ "target": target, "source": source, "lines": lines });
        Ok(self.call::<R>("agent.read", params).await?.read)
    }

    /// Shell and foreground process info (incl. pids) for a pane.
    pub async fn pane_process_info(&self, pane_id: &str) -> Result<PaneProcessInfo> {
        #[derive(Deserialize)]
        struct R {
            process_info: PaneProcessInfo,
        }
        let params = json!({ "pane_id": pane_id });
        Ok(self
            .call::<R>("pane.process_info", params)
            .await?
            .process_info)
    }

    /// Create a tab without focusing it. Without `workspace_id` herdr picks the focused workspace.
    /// `env` is set for the tab's shell, and so for what runs in it.
    pub async fn tab_create(
        &self,
        workspace_id: Option<&str>,
        cwd: &Path,
        label: &str,
        env: &BTreeMap<String, String>,
    ) -> Result<CreatedTab> {
        let mut params = json!({
            "workspace_id": workspace_id,
            "cwd": cwd,
            "label": label,
            "focus": false,
        });
        with_env(&mut params, env);
        self.call("tab.create", params).await
    }

    /// Split `pane_id` without focusing the new pane, which starts a shell in `cwd` with `env`.
    pub async fn pane_split(
        &self,
        pane_id: &str,
        direction: SplitDirection,
        cwd: &Path,
        env: &BTreeMap<String, String>,
    ) -> Result<PaneRef> {
        #[derive(Deserialize)]
        struct R {
            pane: PaneRef,
        }
        let mut params = json!({
            "target_pane_id": pane_id,
            "direction": direction,
            "cwd": cwd,
            "focus": false,
        });
        with_env(&mut params, env);
        Ok(self.call::<R>("pane.split", params).await?.pane)
    }

    pub async fn tab_rename(&self, tab_id: &str, label: &str) -> Result<()> {
        let params = json!({ "tab_id": tab_id, "label": label });
        self.call::<Value>("tab.rename", params).await?;
        Ok(())
    }

    pub async fn workspace_list(&self) -> Result<Vec<WorkspaceInfo>> {
        #[derive(Deserialize)]
        struct R {
            workspaces: Vec<WorkspaceInfo>,
        }
        Ok(self
            .call::<R>("workspace.list", json!({}))
            .await?
            .workspaces)
    }

    /// Create a workspace with one tab, without focusing it.
    pub async fn workspace_create(
        &self,
        cwd: &Path,
        label: &str,
        env: &BTreeMap<String, String>,
    ) -> Result<CreatedWorkspace> {
        let mut params = json!({ "cwd": cwd, "label": label, "focus": false });
        with_env(&mut params, env);
        self.call("workspace.create", params).await
    }

    /// Close a pane and whatever runs in it. herdr closes the tab with its last pane, and the
    /// workspace with its last tab.
    pub async fn pane_close(&self, pane_id: &str) -> Result<()> {
        self.call::<Value>("pane.close", json!({ "pane_id": pane_id }))
            .await?;
        Ok(())
    }

    /// Launch an agent in a pane at its shell prompt. Over the socket this returns at once, with
    /// `launch_pending` set: poll [`Self::agent_get`] for `interactive_ready`. A brand-new pane
    /// fails with [`Error::is_pane_busy`] until its shell is up.
    pub async fn agent_start(
        &self,
        name: &str,
        kind: &str,
        pane_id: &str,
        args: &[&str],
    ) -> Result<AgentInfo> {
        let params = json!({ "name": name, "kind": kind, "pane_id": pane_id, "args": args });
        Ok(self.call::<AgentResult>("agent.start", params).await?.agent)
    }

    /// Open an event stream. Resolves once herdr acknowledged the subscription
    /// (the whole request is rejected if any referenced pane is missing). The
    /// stream ends when herdr closes the connection; subscriptions cannot be
    /// changed afterwards, so re-subscribe to change the pane set.
    pub async fn subscribe(
        &self,
        subscriptions: Vec<Subscription>,
    ) -> Result<impl Stream<Item = Result<Event>> + Send + Unpin + 'static> {
        const METHOD: &str = "events.subscribe";
        let params = json!({ "subscriptions": subscriptions });
        let mut reader = self.send(METHOD, params).await?;
        let line = self
            .with_request_timeout(METHOD, read_line(&mut reader))
            .await?;
        parse_response::<Value>(&line)?;
        tracing::debug!(method = METHOD, "herdr subscription started");

        Ok(
            LinesStream::new(reader.lines()).filter_map(|line| match line {
                Ok(line) if line.trim().is_empty() => None,
                Ok(line) => Some(parse_event(&line)),
                Err(err) => Some(Err(Error::Io(err))),
            }),
        )
    }

    /// Raw one-shot call: sends `{"id","method","params"}` and returns `result`.
    pub async fn call<T: DeserializeOwned>(
        &self,
        method: &'static str,
        params: Value,
    ) -> Result<T> {
        let mut reader = self.send(method, params).await?;
        let line = self
            .with_request_timeout(method, read_line(&mut reader))
            .await?;
        parse_response(&line)
    }

    async fn send(&self, method: &'static str, params: Value) -> Result<BufReader<UnixStream>> {
        tracing::debug!(method, "herdr request");
        let connect = timeout(self.connect_timeout, UnixStream::connect(&self.path));
        let mut stream = connect.await.map_err(|_| Error::Timeout {
            method,
            after: self.connect_timeout,
        })??;
        let mut line = serde_json::to_vec(&json!({
            "id": format!("pocket:{method}"),
            "method": method,
            "params": params,
        }))?;
        line.push(b'\n');
        self.with_request_timeout(method, async {
            stream.write_all(&line).await?;
            Ok(())
        })
        .await?;
        Ok(BufReader::new(stream))
    }

    async fn with_request_timeout<T>(
        &self,
        method: &'static str,
        fut: impl Future<Output = Result<T>>,
    ) -> Result<T> {
        timeout(self.request_timeout, fut)
            .await
            .unwrap_or(Err(Error::Timeout {
                method,
                after: self.request_timeout,
            }))
    }
}

#[derive(Deserialize)]
struct AgentResult {
    agent: AgentInfo,
}

/// Response line. The id is ignored: there is one request per connection, and
/// 0.9.1 returns an empty id for malformed requests.
#[derive(Deserialize)]
struct Response {
    #[serde(default)]
    result: Option<Value>,
    #[serde(default)]
    error: Option<ErrorBody>,
}

#[derive(Deserialize)]
struct ErrorBody {
    #[serde(default)]
    code: String,
    #[serde(default)]
    message: String,
}

impl From<ErrorBody> for Error {
    fn from(e: ErrorBody) -> Self {
        Error::Herdr {
            code: e.code,
            message: e.message,
        }
    }
}

async fn read_line(reader: &mut BufReader<UnixStream>) -> Result<String> {
    let mut line = String::new();
    if reader.read_line(&mut line).await? == 0 {
        return Err(Error::Protocol("connection closed before response".into()));
    }
    Ok(line)
}

fn parse_response<T: DeserializeOwned>(line: &str) -> Result<T> {
    let resp: Response = serde_json::from_str(line)?;
    match (resp.error, resp.result) {
        (Some(e), _) => Err(e.into()),
        (None, Some(result)) => Ok(serde_json::from_value(result)?),
        (None, None) => Err(Error::Protocol(
            "response has neither result nor error".into(),
        )),
    }
}

/// Parse one stream line: an event envelope, or an error line such as
/// `events_lost` (0.9.2+).
fn parse_event(line: &str) -> Result<Event> {
    #[derive(Deserialize)]
    struct Envelope {
        event: Option<String>,
        #[serde(default)]
        data: Value,
        #[serde(default)]
        error: Option<ErrorBody>,
    }
    let env: Envelope = serde_json::from_str(line)?;
    if let Some(e) = env.error {
        return Err(e.into());
    }
    match env.event {
        Some(event) if event == "pane.agent_status_changed" => {
            Ok(Event::AgentStatusChanged(serde_json::from_value(env.data)?))
        }
        Some(event) => Ok(Event::Other {
            event,
            data: env.data,
        }),
        None => Err(Error::Protocol("event line without `event`".into())),
    }
}

#[cfg(test)]
mod tests;

/// Adds `env` to a creation request, when there is any.
fn with_env(params: &mut Value, env: &BTreeMap<String, String>) {
    if !env.is_empty() {
        params["env"] = json!(env);
    }
}
