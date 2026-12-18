//! HTTP/WebSocket layer of Pocket Fold: routes, auth, config, access logging.
//!
//! The server only talks to [`PocketService`], so it can run against the real registry,
//! the [`demo::DemoService`] or a test mock.

mod auth;
pub mod control;
pub mod demo;
mod error;
pub mod machine;
mod mcp;
mod routes;
pub mod setup;
pub mod uninstall;
pub mod update;
mod ws;

use std::collections::{BTreeMap, HashSet};
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

use axum::Router;
use axum::extract::{DefaultBodyLimit, MatchedPath, Request};
use axum::http::StatusCode;
use axum::middleware::{self, Next};
use axum::response::Response;
use axum::routing::{delete, get, post};
use pocket_core::PocketService;
use serde::Deserialize;
use tower_http::timeout::TimeoutLayer;
use utoipa::OpenApi;

pub use auth::LOGIN_HEADER;

/// Max request body. Prompts are capped at [`routes::MAX_PROMPT_BYTES`]; this leaves room for JSON escaping.
const BODY_LIMIT: usize = 128 * 1024;
const REQUEST_TIMEOUT: Duration = Duration::from_secs(30);
/// An image upload over mobile data can take longer than other requests.
const UPLOAD_TIMEOUT: Duration = Duration::from_secs(120);
/// `wait_members` waits up to 10 minutes.
const QUEST_TOOL_TIMEOUT: Duration = Duration::from_secs(660);

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Config {
    /// Must be a loopback address: the server is only reachable through `tailscale serve`.
    #[serde(default = "default_listen")]
    pub listen: SocketAddr,
    /// Tailscale logins (e.g. `alice@example.com`) allowed to use the API. Exact match.
    pub allowed_logins: Vec<String>,
    /// Folders new sessions can be started in from the phone, as `key = "/absolute/path"`.
    /// This list is the safety boundary for starting sessions. Empty means none can be started.
    #[serde(default)]
    pub projects: BTreeMap<String, PathBuf>,
    /// The quest tools for quest leaders (MCP). Must be a loopback address, and not exposed with
    /// `tailscale serve`: only Claude sessions on this machine use it.
    #[serde(default = "default_quest_tools_listen")]
    pub quest_tools_listen: SocketAddr,
    /// herdr's socket, if not the default session's (`~/.config/herdr/herdr.sock`).
    #[serde(default)]
    pub herdr_socket: Option<PathBuf>,
    /// Claude Code's folder, if not `$CLAUDE_CONFIG_DIR` or `~/.claude`. A service doesn't see
    /// the shell's environment, so `setup` writes it here.
    #[serde(default)]
    pub claude_config_dir: Option<PathBuf>,
    /// This computer's name in the app, e.g. `mybox`. Without it the app uses the host name.
    #[serde(default)]
    pub name: Option<String>,
}

/// The longest computer name, in characters.
pub const MAX_NAME_CHARS: usize = 32;

/// A computer name: trimmed, 1 to [`MAX_NAME_CHARS`] characters, no control characters.
pub fn valid_name(name: &str) -> bool {
    let n = name.chars().count();
    name.trim() == name && (1..=MAX_NAME_CHARS).contains(&n) && !name.chars().any(char::is_control)
}

fn default_listen() -> SocketAddr {
    SocketAddr::from(([127, 0, 0, 1], 8742))
}

fn default_quest_tools_listen() -> SocketAddr {
    SocketAddr::from(([127, 0, 0, 1], 8744))
}

#[derive(Debug, thiserror::Error)]
pub enum ConfigError {
    #[error("reading config: {0}")]
    Io(#[from] std::io::Error),
    #[error("parsing config: {0}")]
    Parse(#[from] toml::de::Error),
    #[error("`listen` must be a loopback address (got {0}); expose it with `tailscale serve`")]
    NotLoopback(SocketAddr),
    #[error("`quest_tools_listen` needs a port of its own")]
    SamePort,
    #[error("`allowed_logins` must contain at least one non-empty login")]
    NoLogins,
    #[error("project `{0}` needs a key of letters, digits, `.`, `_` or `-` and an absolute path")]
    BadProject(String),
    #[error("`name` must be 1 to {MAX_NAME_CHARS} characters, without line breaks or tabs")]
    BadName,
    #[error("`{0}` must be an absolute path")]
    NotAbsolute(&'static str),
}

impl Config {
    /// `$XDG_CONFIG_HOME/pocketfold/config.toml`, else `~/.config/pocketfold/config.toml`.
    pub fn default_path() -> Option<PathBuf> {
        let base = std::env::var_os("XDG_CONFIG_HOME")
            .map(PathBuf::from)
            .filter(|p| p.is_absolute())
            .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".config")))?;
        Some(base.join("pocketfold/config.toml"))
    }

    pub fn load(path: &Path) -> Result<Self, ConfigError> {
        let config: Self = toml::from_str(&std::fs::read_to_string(path)?)?;
        config.validate()?;
        Ok(config)
    }

    /// Refuses configurations that would expose the API beyond `tailscale serve`.
    pub fn validate(&self) -> Result<(), ConfigError> {
        for addr in [self.listen, self.quest_tools_listen] {
            if !addr.ip().is_loopback() {
                return Err(ConfigError::NotLoopback(addr));
            }
        }
        if self.listen.port() != 0 && self.listen.port() == self.quest_tools_listen.port() {
            return Err(ConfigError::SamePort);
        }
        if self.allowed_logins.is_empty() || self.allowed_logins.iter().any(|l| l.trim().is_empty())
        {
            return Err(ConfigError::NoLogins);
        }
        for (name, path) in [
            ("herdr_socket", &self.herdr_socket),
            ("claude_config_dir", &self.claude_config_dir),
        ] {
            if path.as_ref().is_some_and(|p| !p.is_absolute()) {
                return Err(ConfigError::NotAbsolute(name));
            }
        }
        if self.name.as_deref().is_some_and(|n| !valid_name(n)) {
            return Err(ConfigError::BadName);
        }
        for (key, path) in &self.projects {
            let plain = key
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'));
            if key.is_empty() || !plain || !path.is_absolute() {
                return Err(ConfigError::BadProject(key.clone()));
            }
        }
        Ok(())
    }
}

#[derive(Clone)]
pub(crate) struct AppState {
    pub service: Arc<dyn PocketService>,
    pub allowed_logins: Arc<HashSet<String>>,
    pub info: Arc<pocket_api::Info>,
}

/// Builds the router. Serve it with `into_make_service_with_connect_info::<SocketAddr>()`:
/// without peer info every `/v0` request is refused.
pub fn app(service: Arc<dyn PocketService>, config: &Config) -> Router {
    let state = AppState {
        service,
        allowed_logins: Arc::new(config.allowed_logins.iter().cloned().collect()),
        info: Arc::new(pocket_api::Info {
            name: config.name.clone(),
            version: env!("CARGO_PKG_VERSION").to_owned(),
        }),
    };

    let rest = Router::new()
        .route(
            "/agents",
            get(routes::list_agents).post(routes::start_agent),
        )
        .route("/agents/{id}", delete(routes::close_agent))
        .route("/info", get(routes::info))
        .route("/projects", get(routes::list_projects))
        .route("/stats", get(routes::stats))
        .route(
            "/quests",
            get(routes::list_quests).post(routes::start_quest),
        )
        .route("/quests/{id}", delete(routes::close_quest))
        .route("/quests/{id}/brief-ok", post(routes::brief_ok))
        .route("/agents/{id}/messages", get(routes::messages))
        .route(
            "/agents/{id}/messages/{msg}/full",
            get(routes::full_tool_output),
        )
        .route("/agents/{id}/prompt", post(routes::prompt))
        .route("/agents/{id}/pending", get(routes::pending))
        .route("/agents/{id}/respond", post(routes::respond))
        .fallback(error::not_found)
        .layer(TimeoutLayer::with_status_code(
            StatusCode::SERVICE_UNAVAILABLE,
            REQUEST_TIMEOUT,
        ));
    let images = Router::new()
        .route("/images", post(routes::upload_image))
        .layer(DefaultBodyLimit::max(pocket_core::MAX_IMAGE_BYTES))
        .layer(TimeoutLayer::with_status_code(
            StatusCode::SERVICE_UNAVAILABLE,
            UPLOAD_TIMEOUT,
        ));
    // Long-lived, so no request timeout.
    let stream = Router::new().route("/stream", get(ws::stream));

    let v0 = rest
        .merge(images)
        .merge(stream)
        .layer(middleware::from_fn_with_state(
            state.clone(),
            auth::require_login,
        ))
        .with_state(state);

    Router::new()
        .route("/healthz", get(|| async { StatusCode::NO_CONTENT }))
        .nest("/v0", v0)
        .fallback(error::not_found)
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
        .layer(middleware::from_fn(access_log))
}

/// The quest tools' router, for `config.quest_tools_listen`.
pub fn quest_tools_app(service: Arc<dyn PocketService>) -> Router {
    mcp::app(service)
        .layer(TimeoutLayer::with_status_code(
            StatusCode::SERVICE_UNAVAILABLE,
            QUEST_TOOL_TIMEOUT,
        ))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
        .layer(middleware::from_fn(access_log))
}

/// Binds `addr`, naming it and its config key in the error.
async fn bind(addr: SocketAddr, key: &str) -> std::io::Result<tokio::net::TcpListener> {
    tokio::net::TcpListener::bind(addr).await.map_err(|e| {
        std::io::Error::new(
            e.kind(),
            format!("can't listen on {addr} (`{key}` in the config): {e}"),
        )
    })
}

/// Binds `config.listen` and `config.quest_tools_listen` and serves until Ctrl-C.
pub async fn run(service: Arc<dyn PocketService>, config: &Config) -> std::io::Result<()> {
    config.validate().map_err(std::io::Error::other)?;
    let listener = bind(config.listen, "listen").await?;
    tracing::info!(addr = %listener.local_addr()?, "listening");
    let tools = bind(config.quest_tools_listen, "quest_tools_listen").await?;
    tracing::info!(addr = %tools.local_addr()?, "quest tools listening");
    let shutdown = tokio::sync::watch::channel(false);
    let mut stop = shutdown.1.clone();
    let tools = axum::serve(tools, quest_tools_app(Arc::clone(&service))).with_graceful_shutdown(
        async move {
            let _ = stop.changed().await;
        },
    );
    let api = axum::serve(
        listener,
        app(service, config).into_make_service_with_connect_info::<SocketAddr>(),
    )
    .with_graceful_shutdown(async move {
        let _ = tokio::signal::ctrl_c().await;
        let _ = shutdown.0.send(true);
    });
    let (api, tools) = tokio::join!(api, tools);
    api.and(tools)
}

#[derive(OpenApi)]
#[openapi(
    info(
        title = "Pocket Fold",
        version = "0",
        description = "Chat with Claude Code agents running in herdr. Reached only via `tailscale serve`, \
                       which sets the `Tailscale-User-Login` header; every /v0 request requires an allowlisted login."
    ),
    paths(
        routes::list_agents,
        routes::start_agent,
        routes::close_agent,
        routes::upload_image,
        routes::info,
        routes::list_projects,
        routes::stats,
        routes::list_quests,
        routes::start_quest,
        routes::brief_ok,
        routes::close_quest,
        routes::messages,
        routes::full_tool_output,
        routes::prompt,
        routes::pending,
        routes::respond,
        ws::stream,
    ),
    components(schemas(pocket_api::StreamEvent))
)]
struct ApiDoc;

pub fn openapi() -> utoipa::openapi::OpenApi {
    ApiDoc::openapi()
}

/// Metadata-only access log: never request/response bodies, query strings or path values.
async fn access_log(req: Request, next: Next) -> Response {
    let method = req.method().clone();
    let path = req
        .extensions()
        .get::<MatchedPath>()
        .map_or_else(|| "<unmatched>".to_owned(), |p| p.as_str().to_owned());
    let start = Instant::now();
    let resp = next.run(req).await;
    let login = resp.extensions().get::<auth::Login>().map(|l| l.0.as_str());
    tracing::info!(
        %method,
        path,
        status = resp.status().as_u16(),
        latency_ms = start.elapsed().as_millis() as u64,
        login,
        "request"
    );
    resp
}
