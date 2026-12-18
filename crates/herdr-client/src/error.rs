use std::time::Duration;

/// Result alias for this crate.
pub type Result<T, E = Error> = std::result::Result<T, E>;

/// Errors from talking to the herdr socket.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// Socket I/O failed (connect, read or write).
    #[error("herdr socket I/O: {0}")]
    Io(#[from] std::io::Error),
    /// Connecting or waiting for the response took too long.
    #[error("herdr {method} timed out after {after:?}")]
    Timeout {
        method: &'static str,
        after: Duration,
    },
    /// The server sent something we could not understand, or closed early.
    #[error("herdr protocol error: {0}")]
    Protocol(String),
    /// herdr answered with an error body.
    #[error("herdr error {code}: {message}")]
    Herdr { code: String, message: String },
}

impl Error {
    /// The herdr error code, if this is a server-side error.
    pub fn code(&self) -> Option<&str> {
        match self {
            Error::Herdr { code, .. } => Some(code),
            _ => None,
        }
    }

    fn has_code(&self, wanted: &str) -> bool {
        self.code() == Some(wanted)
    }

    /// The agent is at an approval/question UI; `agent.prompt` sent nothing.
    pub fn is_agent_blocked(&self) -> bool {
        self.has_code("agent_blocked")
    }

    /// The pane is not at a shell prompt, as with a new pane whose shell is still starting.
    pub fn is_pane_busy(&self) -> bool {
        self.has_code("agent_pane_busy")
    }

    /// The target agent or pane does not exist (any more).
    pub fn is_not_found(&self) -> bool {
        self.has_code("agent_not_found")
            || self.has_code("pane_not_found")
            || self.has_code("not_found")
    }

    /// A `recent` read was refused because the agent is not idle; use `visible`.
    pub fn is_agent_not_idle(&self) -> bool {
        self.has_code("agent_not_idle")
    }

    /// The request was malformed or names a method this server does not know.
    pub fn is_invalid_request(&self) -> bool {
        self.has_code("invalid_request") || self.has_code("invalid_params")
    }

    /// A subscriber fell behind and the server dropped events (herdr 0.9.2+).
    pub fn is_events_lost(&self) -> bool {
        self.has_code("events_lost")
    }
}

impl From<serde_json::Error> for Error {
    fn from(err: serde_json::Error) -> Self {
        Error::Protocol(format!("invalid JSON: {err}"))
    }
}
