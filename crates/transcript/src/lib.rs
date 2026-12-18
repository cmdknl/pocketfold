//! Claude Code transcript adapter: parses session JSONL files into the redacted
//! [`pocket_api::Message`] render model, incrementally.
//!
//! Everything here is synchronous and does blocking file I/O; async callers should wrap
//! [`Conversation::load`] / [`Conversation::refresh`] in `spawn_blocking`.
//! Nothing in this crate logs transcript content.

mod conversation;
mod paths;
mod record;
mod redact;
mod stats;

pub use conversation::{Conversation, Diagnostics};
pub use paths::{encode_cwd, projects_dir, resolve_latest, session_path};
pub use redact::redact;
pub use stats::{FileStats, Span, ToolCall, Turn};

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("transcript I/O error: {0}")]
    Io(#[from] std::io::Error),
}

pub type Result<T> = std::result::Result<T, Error>;
