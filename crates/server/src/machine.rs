//! The commands a program drives (the Mac app): `check`, `configure`, `serve`, `service
//! install|remove`, and `--json` on `status`, `start`, `stop`, `restart` and `pair`. Each prints
//! one JSON object and never asks anything. The shapes are documented in docs/cli-json.md; keep
//! them stable, since the app is written against them.
//!
//! They use the same checks and steps as the interactive `setup`, from `setup` and `control`.

use std::io::{self, Read};
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::mpsc;
use std::time::{Duration, Instant, SystemTime};

use serde_json::{Value, json};

use crate::Config;
use crate::control::{self, Action, Fail};
use crate::setup::{self, ItemState, tilde};

/// One command's answer: the object on success, or the error.
pub type Answer = Result<Value, Fail>;

fn item(state: ItemState, message: &str, notes: Vec<String>) -> Value {
    json!({"state": state.code(), "message": message, "notes": notes})
}

/// Merges `extra`'s fields into the object `base`.
fn with(mut base: Value, extra: Value) -> Value {
    if let (Some(b), Value::Object(e)) = (base.as_object_mut(), extra) {
        b.extend(e);
    }
    base
}

fn path_json(p: Option<&Path>) -> Value {
    p.map_or(Value::Null, |p| p.to_string_lossy().into())
}

fn timestamp(t: SystemTime) -> Value {
    jiff::Timestamp::try_from(t)
        .ok()
        .and_then(|t| jiff::Timestamp::from_second(t.as_second()).ok())
        .map_or(Value::Null, |t| t.to_string().into())
}

fn config_json(path: &Path, config: &Result<Option<Config>, String>) -> Value {
    let c = config.as_ref().ok().and_then(Option::as_ref);
    json!({
        "exists": path.exists(),
        "readable": config.is_ok() && path.exists(),
        "error": config.as_ref().err(),
        "listen": c.map(|c| c.listen.to_string()),
        "allowed_logins": c.map(|c| c.allowed_logins.clone()).unwrap_or_default(),
        "name": c.and_then(|c| c.name.clone()),
        "projects": c.map(|c| c.projects.iter()
            .map(|(k, p)| json!({"key": k, "path": p}))
            .collect::<Vec<_>>()).unwrap_or_default(),
    })
}

fn listen_of(config: &Result<Option<Config>, String>) -> SocketAddr {
    match config {
        Ok(Some(c)) => c.listen,
        _ => crate::default_listen(),
    }
}

// ---- check ----

/// `check --json`: everything setup looks at, changing nothing.
pub fn check(config_path: &Path) -> Answer {
    let config = setup::read_config(config_path);
    let base = config
        .as_ref()
        .ok()
        .and_then(Clone::clone)
        .unwrap_or_else(setup::new_config);
    let herdr = setup::probe_herdr();
    let claude = setup::probe_claude(&base);
    let tailscale = setup::probe_tailscale();
    let serve = setup::probe_serve(&tailscale, listen_of(&config));
    let report = control::report(config_path);
    let t = tailscale.tailnet.as_ref();
    let connected = tailscale.connected();
    let now = SystemTime::now();
    let folders: Vec<Value> = setup::offered_folders(&base, cfg!(target_os = "macos"))
        .into_iter()
        .map(|(path, when)| {
            json!({
                "path": path,
                "display": tilde(&path),
                "last_used": timestamp(when),
                "ago": setup::ago(now, when),
                "in_config": base.projects.values().any(|p| *p == path),
            })
        })
        .collect();
    Ok(json!({
        "version": env!("CARGO_PKG_VERSION"),
        "config_path": config_path,
        "herdr": with(item(herdr.state, &herdr.message, herdr.tip.iter().cloned().collect()), json!({
            "on_path": herdr.cli.is_some(),
            "cli": herdr.cli,
            "running": herdr.running,
            "socket": path_json(herdr.socket.as_deref()),
            "socket_is_default": herdr.socket_is_default,
            "claude_integration": herdr.claude_integration,
        })),
        "claude": with(item(claude.state, &claude.message, claude.unsaved_env_dir.iter()
                .map(|_| "CLAUDE_CONFIG_DIR is set in this shell; a service won't see it, so save it in the config.".to_owned())
                .collect()), json!({
            "dir": path_json(claude.dir.as_deref()),
            "from_env": claude.unsaved_env_dir.is_some(),
        })),
        "tailscale": with(item(tailscale.state, &tailscale.message(), tailscale.problems.iter().skip(1).map(|(_, m)| m.clone()).collect()), json!({
            "problem": tailscale.problems.first().map(|(code, _)| *code),
            "problems": tailscale.problems.iter().map(|(code, _)| *code).collect::<Vec<_>>(),
            "installed": tailscale.cli.is_some(),
            "cli": tailscale.cli,
            "backend_state": t.map(|t| t.state.clone()),
            "running": connected.is_some(),
            "signed_in": t.is_some_and(|t| t.login.is_some() || t.tagged) && connected.is_some(),
            "login": connected.and_then(|t| t.login.clone()),
            "tailnet": connected.and_then(|t| t.name().map(str::to_owned)),
            "host": connected.and_then(|t| t.host.clone()),
            "tagged": connected.map(|t| t.tagged),
            "https": connected.map(|t| t.https),
            "serve_allowed": connected.map(|t| t.serve_allowed),
        })),
        "serve": with(item(serve.state, &serve.message, Vec::new()), json!({
            "target": serve.target,
            "ours": serve.ours,
        })),
        "service": service_item(&report),
        "config": config_json(config_path, &config),
        "folders": folders,
        "suggested_name": setup::suggested_name(Some(&base), connected),
    }))
}

fn service_item(r: &control::Report) -> Value {
    let state = match (r.state.installed, r.ok) {
        (_, true) if r.state.installed || r.state.service_runs => ItemState::Ok,
        (false, _) => ItemState::Missing,
        _ => ItemState::NeedsYou,
    };
    with(
        item(state, &r.message, Vec::new()),
        json!({
            "installed": r.state.installed,
            "running": r.state.answers,
            "started_by": r.started_by(),
            "starts_at_login": r.starts_at_login,
            "problem": r.problem,
            "file": path_json(r.service_file.as_deref()),
            "log": log_path(),
            "service_exe": path_json(r.service_exe.as_deref()),
            "service_config": path_json(
                r.service_file
                    .as_deref()
                    .and_then(|f| std::fs::read_to_string(f).ok())
                    .and_then(|t| control::service_config(&t))
                    .as_deref()
            ),
            "exe": path_json(r.exe.as_deref()),
        }),
    )
}

/// The service's log: a file on macOS, the journal on Linux (as a command).
fn log_path() -> Value {
    if cfg!(target_os = "macos") {
        path_json(
            setup::home()
                .map(|h| h.join("Library/Logs/pocketfold.log"))
                .as_deref(),
        )
    } else {
        setup::log_hint().into()
    }
}

// ---- status, start, stop, restart ----

/// `status --json`.
pub fn status(config_path: &Path) -> Answer {
    Ok(status_json(config_path, &control::report(config_path)))
}

fn status_json(config_path: &Path, r: &control::Report) -> Value {
    let name = setup::read_config(config_path)
        .ok()
        .flatten()
        .and_then(|c| c.name);
    let tailscale = setup::probe_tailscale();
    let serve = setup::probe_serve(&tailscale, r.listen);
    let serve_word = match (&serve.target, serve.ours) {
        _ if tailscale.connected().is_none() => "unknown",
        (_, true) => "ours",
        (Some(_), false) => "other",
        (None, _) => "off",
    };
    json!({
        "name": name,
        "state": if r.ok { "ok" } else if r.problem == Some("stopped") { "stopped" } else { "needs_you" },
        "message": r.message,
        "problem": r.problem,
        "running": r.state.answers,
        "started_by": r.started_by(),
        "service_installed": r.state.installed,
        "starts_at_login": r.starts_at_login,
        "version": env!("CARGO_PKG_VERSION"),
        "running_version": r.running_version,
        "exe": path_json(r.exe.as_deref()),
        "service_exe": path_json(r.service_exe.as_deref()),
        "listen": r.listen.to_string(),
        "host": tailscale.connected().and_then(|t| t.host.clone()),
        "serve": serve_word,
        "sessions": r.sessions,
    })
}

/// `start|stop|restart --json`: does it, then answers with the status, plus `ok` (it ended up
/// as asked) and `result` (what happened, in words).
pub fn control(action: Action, config_path: &Path) -> Answer {
    let mut out = Vec::new();
    let ok = control::run_with(action, config_path, &mut out)
        .map_err(|e| Fail::new("failed", e.to_string()))?;
    let text = String::from_utf8_lossy(&out);
    let result = text
        .lines()
        .rev()
        .map(|l| l.trim_start_matches(['✓', '!', ' ']))
        .find(|l| !l.is_empty())
        .unwrap_or_default()
        .to_owned();
    Ok(with(
        status_json(config_path, &control::report(config_path)),
        json!({"ok": ok, "result": result}),
    ))
}

// ---- configure ----

/// What `configure` changes. `None` leaves a setting as it is.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct Settings {
    pub allowed_logins: Option<Vec<String>>,
    /// `Some(None)` removes the name.
    pub name: Option<Option<String>>,
    /// Folders as given (absolute, or starting with `~`), each with a key or `None` for one from
    /// the folder's name.
    pub projects: Option<Vec<(String, Option<String>)>>,
    pub herdr_socket: Option<Option<PathBuf>>,
    pub claude_config_dir: Option<Option<PathBuf>>,
}

impl Settings {
    /// The settings as JSON (from stdin): `allowed_logins`, `name`, `projects` (`[{"path",
    /// "key"?}]`), `herdr_socket` and `claude_config_dir`. `null` clears the last three.
    pub fn from_json(text: &str) -> Result<Self, Fail> {
        let bad = |m: String| Fail::new("bad_input", m);
        let v: Value = serde_json::from_str(text).map_err(|e| bad(format!("Not JSON: {e}")))?;
        let obj = v
            .as_object()
            .ok_or_else(|| bad("Expected a JSON object.".into()))?;
        let mut s = Self::default();
        for (key, value) in obj {
            let text_or_null = |what: &str| -> Result<Option<String>, Fail> {
                match value {
                    Value::Null => Ok(None),
                    Value::String(t) => Ok(Some(t.clone())),
                    _ => Err(bad(format!("`{what}` must be a string or null."))),
                }
            };
            match key.as_str() {
                "allowed_logins" => {
                    let list = value
                        .as_array()
                        .and_then(|a| {
                            a.iter()
                                .map(|l| l.as_str().map(str::to_owned))
                                .collect::<Option<Vec<_>>>()
                        })
                        .ok_or_else(|| bad("`allowed_logins` must be a list of strings.".into()))?;
                    s.allowed_logins = Some(list);
                }
                "name" => s.name = Some(text_or_null("name")?),
                "projects" => {
                    let list = value
                        .as_array()
                        .and_then(|a| {
                            a.iter()
                                .map(|p| {
                                    let path = p["path"].as_str()?.to_owned();
                                    let key = match &p["key"] {
                                        Value::Null => None,
                                        k => Some(k.as_str()?.to_owned()),
                                    };
                                    Some((path, key))
                                })
                                .collect::<Option<Vec<_>>>()
                        })
                        .ok_or_else(|| {
                            bad("`projects` must be a list of {\"path\", \"key\"} objects.".into())
                        })?;
                    s.projects = Some(list);
                }
                "herdr_socket" => s.herdr_socket = Some(text_or_null(key)?.map(PathBuf::from)),
                "claude_config_dir" => {
                    s.claude_config_dir = Some(text_or_null(key)?.map(PathBuf::from));
                }
                other => return Err(bad(format!("Unknown setting `{other}`."))),
            }
        }
        Ok(s)
    }

    /// `other`'s settings over these.
    pub fn and(self, other: Self) -> Self {
        Self {
            allowed_logins: other.allowed_logins.or(self.allowed_logins),
            name: other.name.or(self.name),
            projects: other.projects.or(self.projects),
            herdr_socket: other.herdr_socket.or(self.herdr_socket),
            claude_config_dir: other.claude_config_dir.or(self.claude_config_dir),
        }
    }

    /// `config` with these settings, by setup's rules.
    pub fn apply(&self, mut config: Config) -> Result<Config, Fail> {
        if let Some(logins) = &self.allowed_logins {
            let mut list: Vec<String> = Vec::new();
            for l in logins.iter().map(|l| l.trim()) {
                if l.chars().any(char::is_control) {
                    return Err(Fail::new(
                        "bad_login",
                        format!("{l:?} isn't a Tailscale account."),
                    ));
                }
                if !l.is_empty() && !list.iter().any(|x| x == l) {
                    list.push(l.to_owned());
                }
            }
            config.allowed_logins = list;
        }
        if config.allowed_logins.is_empty() {
            return Err(Fail::new(
                "no_logins",
                "At least one Tailscale account is needed.",
            ));
        }
        if let Some(name) = &self.name {
            if let Some(n) = name
                && !crate::valid_name(n)
            {
                return Err(Fail::new(
                    "bad_name",
                    format!(
                        "The name must be 1 to {} characters, without line breaks or tabs.",
                        crate::MAX_NAME_CHARS
                    ),
                ));
            }
            config.name.clone_from(name);
        }
        if let Some(projects) = &self.projects {
            config.projects.clear();
            for (typed, key) in projects {
                let bad = |m: String| Fail::new("bad_project", m);
                let path = setup::expand_tilde(&setup::clean_path_input(typed));
                if !path.is_absolute() {
                    return Err(bad(format!("{typed} isn't an absolute path.")));
                }
                let path = path
                    .canonicalize()
                    .ok()
                    .filter(|p| p.is_dir())
                    .ok_or_else(|| bad(format!("{typed} isn't a folder.")))?;
                if config.projects.values().any(|p| *p == path) {
                    continue;
                }
                let key = match key {
                    Some(k) if !setup::valid_key(k) => {
                        return Err(bad(format!(
                            "The key {k:?} isn't letters, digits, `.`, `_` or `-`."
                        )));
                    }
                    Some(k) if config.projects.contains_key(k) => {
                        return Err(bad(format!("The key {k} is used twice.")));
                    }
                    Some(k) => k.clone(),
                    None => setup::free_key(&config.projects, &path),
                };
                config.projects.insert(key, path);
            }
        }
        if let Some(p) = &self.herdr_socket {
            config.herdr_socket.clone_from(p);
        }
        if let Some(p) = &self.claude_config_dir {
            config.claude_config_dir.clone_from(p);
        }
        config.validate().map_err(|e| {
            use crate::ConfigError as E;
            let code = match e {
                E::NotLoopback(_) | E::SamePort => "not_loopback",
                E::NoLogins => "no_logins",
                E::BadName => "bad_name",
                E::BadProject(_) => "bad_project",
                E::NotAbsolute(_) => "bad_path",
                _ => "bad_config",
            };
            Fail::new(code, e.to_string())
        })?;
        Ok(config)
    }
}

/// `configure --json`: writes the config with `settings`, by setup's rules (mode 600, the old one
/// kept as `config.toml.bak`), and restarts the service so it reads it.
pub fn configure(config_path: &Path, settings: &Settings) -> Answer {
    let existing_text = std::fs::read_to_string(config_path).ok();
    let existing = setup::read_config(config_path).map_err(|e| {
        Fail::new(
            "config_unreadable",
            format!(
                "{} can't be read: {e}. Fix it by hand, or move it away and configure again.",
                config_path.display()
            ),
        )
    })?;
    let config = settings.apply(existing.unwrap_or_else(setup::new_config))?;
    let text = setup::render_config(&config);
    let written = existing_text.as_deref() != Some(text.as_str());
    let backup = config_path.with_extension("toml.bak");
    let mut restarted = false;
    if written {
        setup::write_private(config_path, &text)
            .map_err(|e| Fail::new("write_failed", format!("{}: {e}", config_path.display())))?;
        // Only the service that reads this config; writing a scratch config leaves it be.
        if setup::service_running() && control::service_reads(config_path) {
            let mut sink = io::sink();
            let mut input = io::empty();
            let mut io = setup::Io {
                input: &mut input,
                out: &mut sink,
                color: false,
            };
            restarted = setup::restart_service(&mut io).unwrap_or(false);
        }
    }
    let config = Ok(Some(config));
    Ok(json!({
        "written": written,
        "path": config_path,
        "backup": (written && existing_text.is_some()).then_some(backup),
        "restarted": restarted,
        "config": config_json(config_path, &config),
        "message": if !written {
            "The config is unchanged.".to_owned()
        } else if restarted {
            format!("Written to {}; the service restarted to read it.", tilde(config_path))
        } else {
            format!("Written to {}.", tilde(config_path))
        },
    }))
}

// ---- serve ----

/// How `tailscale serve --bg` ended.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ServeRun {
    Done,
    /// Serve isn't on for the tailnet; Tailscale printed this link to approve it.
    NeedsApproval(String),
    Failed(String),
}

/// Runs `tailscale serve --bg <port>`. When it prints a link to approve Serve and waits, the link
/// is taken and the wait stopped, so the app can show a button instead.
pub fn run_serve(cli: &str, port: u16, host: &str, wait: Duration) -> ServeRun {
    let child = setup::command(cli)
        .args(["serve", "--bg", &port.to_string()])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn();
    let mut child = match child {
        Ok(c) => c,
        Err(e) => return ServeRun::Failed(format!("tailscale didn't run: {e}")),
    };
    let (tx, rx) = mpsc::channel::<Option<String>>();
    let streams: Vec<Box<dyn Read + Send>> = [
        child
            .stdout
            .take()
            .map(|s| Box::new(s) as Box<dyn Read + Send>),
        child
            .stderr
            .take()
            .map(|s| Box::new(s) as Box<dyn Read + Send>),
    ]
    .into_iter()
    .flatten()
    .collect();
    let open = streams.len();
    for stream in streams {
        let tx = tx.clone();
        std::thread::spawn(move || {
            use std::io::BufRead;
            for line in io::BufReader::new(stream).lines().map_while(Result::ok) {
                let _ = tx.send(Some(line));
            }
            let _ = tx.send(None);
        });
    }
    let deadline = Instant::now() + wait;
    let (mut output, mut closed) = (String::new(), 0);
    while closed < open {
        let left = deadline.saturating_duration_since(Instant::now());
        match rx.recv_timeout(left) {
            Ok(Some(line)) => {
                if let Some(link) = approval_link(&line, host) {
                    let _ = child.kill();
                    let _ = child.wait();
                    return ServeRun::NeedsApproval(link);
                }
                output.push_str(&line);
                output.push('\n');
            }
            Ok(None) => closed += 1,
            Err(_) => {
                let _ = child.kill();
                let _ = child.wait();
                return ServeRun::Failed(format!(
                    "`tailscale serve` didn't finish within {} s.",
                    wait.as_secs()
                ));
            }
        }
    }
    match child.wait() {
        Ok(s) if s.success() => ServeRun::Done,
        _ => ServeRun::Failed(output.trim().to_owned()),
    }
}

/// A link in Tailscale's output that isn't this computer's own address (which it prints once
/// Serve works): the page to approve Serve on.
fn approval_link(line: &str, host: &str) -> Option<String> {
    let word = line
        .split_whitespace()
        .find(|w| w.starts_with("https://"))?;
    let own = format!("https://{host}");
    (!word.starts_with(&own)).then(|| word.to_owned())
}

/// `serve --json`: makes `https://<host>` forward to the backend with `tailscale serve`, never
/// funnel. Leaves a rule that forwards elsewhere alone, unless `replace`.
pub fn serve(config_path: &Path, replace: bool) -> Answer {
    serve_with(
        config_path,
        replace,
        setup::tailscale_cli(),
        Duration::from_secs(60),
    )
}

pub(crate) fn serve_with(
    config_path: &Path,
    replace: bool,
    cli: Option<String>,
    wait: Duration,
) -> Answer {
    let listen = listen_of(&setup::read_config(config_path));
    let tailscale = setup::probe_tailscale_with(cli);
    let Some(cli) = tailscale.cli.clone() else {
        return Err(Fail::new("tailscale_missing", tailscale.message()));
    };
    let Some(tailnet) = tailscale.connected() else {
        return Err(Fail::new("tailscale_not_running", tailscale.message()));
    };
    let Some(host) = tailnet.host.clone() else {
        return Err(Fail::new(
            "no_host",
            "Tailscale gives this computer no name; turn on MagicDNS in the admin console.",
        ));
    };
    let want = setup::serve_target_for(listen);
    let on = |changed: bool| {
        Ok(json!({
            "state": "on", "host": host, "target": want, "changed": changed,
            "message": format!("https://{host} forwards to the backend."),
        }))
    };
    match setup::current_serve_target(&cli, &host) {
        Some(t) if t == want => return on(false),
        Some(other) if !replace => {
            return Ok(json!({
                "state": "taken", "host": host, "current": other,
                "message": format!("https://{host} forwards to {other} now. Changing it stops that from working."),
            }));
        }
        _ => {}
    }
    match run_serve(&cli, listen.port(), &host, wait) {
        ServeRun::Done if setup::current_serve_target(&cli, &host).as_deref() == Some(&want) => {
            on(true)
        }
        ServeRun::Done => Err(Fail::new(
            "serve_failed",
            format!("Tailscale said yes, but https://{host} doesn't forward to the backend."),
        )),
        ServeRun::NeedsApproval(link) => Ok(json!({
            "state": "needs_approval", "host": host, "approve_url": link,
            "message": "Serve isn't turned on for your tailnet yet. Open the link and approve it.",
        })),
        ServeRun::Failed(out) => {
            let mut message = format!("`tailscale serve --bg {}` failed: {out}", listen.port());
            if cfg!(target_os = "linux") {
                message.push_str(" On Linux, serve needs root unless you are the operator: sudo tailscale set --operator=$USER");
            }
            Err(Fail::new("serve_failed", message))
        }
    }
}

// ---- service install / remove ----

/// `service install --json [--at-login on|off]`: installs and starts the service for the config
/// at `config_path`. Without `--at-login`, an installed service's setting stays; a new one
/// starts at login.
pub fn service_install(config_path: &Path, at_login: Option<bool>) -> Answer {
    let config = match setup::read_config(config_path) {
        Ok(Some(c)) => c,
        Ok(None) => {
            return Err(Fail::new(
                "no_config",
                format!(
                    "There's no config yet ({}). Configure first.",
                    tilde(config_path)
                ),
            ));
        }
        Err(e) => {
            return Err(Fail::new(
                "config_unreadable",
                format!("{} can't be read: {e}", config_path.display()),
            ));
        }
    };
    let installed = control::install_service(config_path, &config, at_login)?;
    let running = setup::backend_answers(config.listen)
        || (0..20).any(|_| {
            std::thread::sleep(Duration::from_millis(500));
            setup::backend_answers(config.listen)
        });
    Ok(json!({
        "installed": true,
        "changed": installed.changed,
        "running": running,
        "file": installed.file,
        "log": log_path(),
        "exe": installed.exe,
        "starts_at_login": installed.starts_at_login,
        "warnings": installed.warnings,
        "message": match (running, installed.starts_at_login) {
            (true, true) => "The service is installed and the backend runs; it starts when you log in.",
            (true, false) => "The service is installed and the backend runs; it doesn't start when you log in.",
            (false, _) => "The service is installed, but the backend isn't answering yet.",
        },
    }))
}

/// `service at-login on|off --json`: whether the installed service starts at login. Doesn't
/// start or stop it.
pub fn service_at_login(config_path: &Path, on: bool) -> Answer {
    let changed = control::set_starts_at_login(on)?;
    let listen = listen_of(&setup::read_config(config_path));
    Ok(json!({
        "starts_at_login": on,
        "changed": changed,
        "running": setup::backend_answers(listen),
        "message": if on {
            "The service starts when you log in."
        } else {
            "The service doesn't start when you log in."
        },
    }))
}

/// `service remove --json`.
pub fn service_remove(config_path: &Path) -> Answer {
    let listen = listen_of(&setup::read_config(config_path));
    let removed = control::remove_service()?;
    Ok(json!({
        "installed": false,
        "removed": removed.is_some(),
        "running": setup::backend_answers(listen),
        "message": match removed {
            None => "There was no service.",
            Some(true) => "Stopped and removed.",
            Some(false) => "Removed the file, but the service may still run until you log out.",
        },
    }))
}

// ---- pair ----

/// `pair --json`: the link in the pairing QR code, with what stands in its way.
pub fn pair(config_path: &Path) -> Answer {
    let p = setup::pairing(config_path)?;
    Ok(json!({
        "link": p.link,
        "host": p.host,
        "name": p.name,
        "warnings": p.warnings.iter()
            .map(|(code, message)| json!({"code": code, "message": message}))
            .collect::<Vec<_>>(),
    }))
}

// ---- Output ----

/// Prints an answer: the JSON object (or `{"error", "message"}`), or without `json` the
/// sentences. Returns the exit code: 0, or 1 for an error.
pub fn print(answer: &Answer, json: bool) -> io::Result<u8> {
    use std::io::Write;
    let mut out = io::stdout();
    match (answer, json) {
        (Ok(v), true) => writeln!(out, "{}", serde_json::to_string_pretty(v)?)?,
        (Err(f), true) => writeln!(
            out,
            "{}",
            serde_json::to_string_pretty(&json!({"error": f.code, "message": f.message}))?
        )?,
        (Ok(v), false) => {
            for line in text_lines(v) {
                writeln!(out, "{line}")?;
            }
        }
        (Err(f), false) => eprintln!("! {}", f.message),
    }
    Ok(u8::from(answer.is_err()))
}

/// An answer in words: the message of each checked item, or the answer's own.
fn text_lines(v: &Value) -> Vec<String> {
    let items = ["herdr", "claude", "tailscale", "serve", "service"];
    if v.get("herdr").is_some() {
        return items
            .iter()
            .flat_map(|k| {
                let i = &v[*k];
                let mark = if i["state"] == "ok" { "✓" } else { "!" };
                let notes = i["notes"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(Value::as_str)
                    .map(|n| format!("  {n}"));
                std::iter::once(format!("{mark} {}", i["message"].as_str().unwrap_or("")))
                    .chain(notes)
            })
            .collect();
    }
    let mut lines: Vec<String> = v["message"]
        .as_str()
        .map(str::to_owned)
        .into_iter()
        .collect();
    if let Some(link) = v["approve_url"].as_str() {
        lines.push(format!("  {link}"));
    }
    lines
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    #[test]
    fn settings_from_json_and_flags() {
        let s = Settings::from_json(
            r#"{"allowed_logins": ["a@b.c"], "name": null,
                "projects": [{"path": "~/x"}, {"path": "/y", "key": "why"}],
                "herdr_socket": "/s"}"#,
        )
        .expect("valid");
        assert_eq!(s.allowed_logins, Some(vec!["a@b.c".to_owned()]));
        assert_eq!(s.name, Some(None));
        assert_eq!(
            s.projects,
            Some(vec![
                ("~/x".into(), None),
                ("/y".into(), Some("why".into()))
            ])
        );
        assert_eq!(s.herdr_socket, Some(Some("/s".into())));
        assert_eq!(s.claude_config_dir, None);
        // Flags over stdin.
        let flags = Settings {
            name: Some(Some("box".into())),
            ..Settings::default()
        };
        let both = s.and(flags);
        assert_eq!(both.name, Some(Some("box".into())));
        assert_eq!(both.allowed_logins, Some(vec!["a@b.c".to_owned()]));
        for bad in [
            r#"[]"#,
            r#"{"listen": "0.0.0.0:1"}"#,
            r#"{"allowed_logins": "a"}"#,
        ] {
            assert_eq!(
                Settings::from_json(bad).map_err(|f| f.code),
                Err("bad_input"),
                "{bad}"
            );
        }
    }

    #[test]
    fn settings_follow_setups_rules() {
        let dir = tempfile::tempdir().expect("tempdir");
        let app = dir.path().join("my app");
        std::fs::create_dir(&app).expect("mkdir");
        let app = app.canonicalize().expect("canonical");
        let mut base = setup::new_config();
        base.allowed_logins = vec!["old@b.c".into()];
        base.name = Some("keep".into());

        // Left out: kept. Given: replaced.
        let s = Settings {
            allowed_logins: Some(vec![" a@b.c ".into(), "a@b.c".into(), String::new()]),
            projects: Some(vec![
                (app.to_string_lossy().into(), None),
                (app.to_string_lossy().into(), None),
            ]),
            ..Settings::default()
        };
        let c = s.apply(base.clone()).expect("valid");
        assert_eq!(c.allowed_logins, vec!["a@b.c"]);
        assert_eq!(c.name.as_deref(), Some("keep"));
        assert_eq!(c.projects.len(), 1);
        assert_eq!(c.projects.get("my-app"), Some(&app));

        let code = |s: Settings| s.apply(base.clone()).map(|_| ()).map_err(|f| f.code);
        assert_eq!(
            code(Settings {
                allowed_logins: Some(vec![]),
                ..Settings::default()
            }),
            Err("no_logins")
        );
        assert_eq!(
            code(Settings {
                name: Some(Some(" x".into())),
                ..Settings::default()
            }),
            Err("bad_name")
        );
        assert_eq!(
            code(Settings {
                name: Some(None),
                ..Settings::default()
            }),
            Ok(())
        );
        for (path, key) in [
            ("/no/such/folder", None),
            ("relative", None),
            (app.to_str().expect("utf-8"), Some("a b")),
        ] {
            assert_eq!(
                code(Settings {
                    projects: Some(vec![(path.into(), key.map(str::to_owned))]),
                    ..Settings::default()
                }),
                Err("bad_project"),
                "{path} {key:?}"
            );
        }
        assert_eq!(
            code(Settings {
                herdr_socket: Some(Some("rel.sock".into())),
                ..Settings::default()
            }),
            Err("bad_path")
        );
        // Nothing here can move the backend off loopback.
        let mut open = base.clone();
        open.listen = "0.0.0.0:8742".parse().expect("addr");
        assert_eq!(
            Settings::default()
                .apply(open)
                .map(|_| ())
                .map_err(|f| f.code),
            Err("not_loopback")
        );
    }

    #[test]
    fn configure_writes_privately_and_keeps_a_backup() {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("conf/config.toml");
        let s = Settings {
            allowed_logins: Some(vec!["a@b.c".into()]),
            name: Some(Some("box".into())),
            ..Settings::default()
        };
        let first = configure(&path, &s).expect("written");
        assert_eq!(first["written"], true);
        assert_eq!(first["backup"], Value::Null);
        assert_eq!(first["config"]["allowed_logins"], json!(["a@b.c"]));
        let mode = std::fs::metadata(&path).expect("file").permissions().mode();
        assert_eq!(mode & 0o777, 0o600);

        let again = configure(&path, &s).expect("same");
        assert_eq!(again["written"], false);

        let other = Settings {
            name: Some(None),
            ..Settings::default()
        };
        let second = configure(&path, &other).expect("written");
        assert_eq!(second["written"], true);
        assert_eq!(second["config"]["name"], Value::Null);
        assert_eq!(second["config"]["allowed_logins"], json!(["a@b.c"]));
        assert!(path.with_extension("toml.bak").exists());

        std::fs::write(&path, "listen = [").expect("write");
        assert_eq!(
            configure(&path, &other).map_err(|f| f.code).err(),
            Some("config_unreadable")
        );
    }

    /// A stand-in `tailscale` for the serve tests: a shell script.
    fn fake_tailscale(dir: &Path, serve_status: &str, serve_bg: &str) -> String {
        let status = r#"{"BackendState": "Running", "CertDomains": ["box.tail1234.ts.net"],
            "Self": {"DNSName": "box.tail1234.ts.net.", "UserID": 1, "CapMap": {"https": null}},
            "User": {"1": {"LoginName": "a@b.c"}}}"#;
        let script = format!(
            "#!/bin/sh\n\
             case \"$1 $2\" in\n\
             'status --json') cat <<'X'\n{status}\nX\n;;\n\
             'serve status') cat {dir}/serve.json ;;\n\
             'serve --bg') {serve_bg} ;;\n\
             esac\n",
            dir = dir.display()
        );
        std::fs::write(dir.join("serve.json"), serve_status).expect("write");
        let path = dir.join("tailscale");
        std::fs::write(&path, script).expect("write");
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).expect("chmod");
        path.to_string_lossy().into_owned()
    }

    fn serve_json(target: &str) -> String {
        format!(
            r#"{{"TCP": {{"443": {{"HTTPS": true}}}}, "Web": {{"box.tail1234.ts.net:443": {{"Handlers": {{"/": {{"Proxy": "{target}"}}}}}}}}}}"#
        )
    }

    #[test]
    fn serve_answers_on_taken_and_approval() {
        let dir = tempfile::tempdir().expect("tempdir");
        let config = dir.path().join("none.toml");
        let wait = Duration::from_secs(10);
        let run = |cli: &str, replace| serve_with(&config, replace, Some(cli.to_owned()), wait);

        // Already forwarding to the backend: nothing runs.
        let cli = fake_tailscale(dir.path(), &serve_json("http://127.0.0.1:8742"), "exit 1");
        let v = run(&cli, false).expect("on");
        assert_eq!(
            (v["state"].as_str(), v["changed"].as_bool()),
            (Some("on"), Some(false))
        );

        // Forwarding elsewhere: left alone without --replace.
        let cli = fake_tailscale(dir.path(), &serve_json("http://127.0.0.1:3000"), "exit 1");
        let v = run(&cli, false).expect("taken");
        assert_eq!(v["state"], "taken");
        assert_eq!(v["current"], "http://127.0.0.1:3000");

        // Serve isn't approved: Tailscale prints a link and waits; the link comes back at once.
        let cli = fake_tailscale(
            dir.path(),
            "{}",
            "echo 'Serve is not enabled on your tailnet.'; echo 'To enable, visit:'; echo; \
             echo '         https://login.tailscale.com/f/serve?node=abc'; sleep 30",
        );
        let started = Instant::now();
        let v = run(&cli, false).expect("needs approval");
        assert_eq!(v["state"], "needs_approval");
        assert_eq!(
            v["approve_url"],
            "https://login.tailscale.com/f/serve?node=abc"
        );
        assert!(started.elapsed() < Duration::from_secs(5));

        // It works: Tailscale prints the computer's own address, which isn't an approval link.
        let ours = serve_json("http://127.0.0.1:8742");
        let cli = fake_tailscale(
            dir.path(),
            "{}",
            &format!(
                "echo 'Available within your tailnet:'; echo 'https://box.tail1234.ts.net/'; \
                 echo '{ours}' > {}/serve.json",
                dir.path().display()
            ),
        );
        let v = run(&cli, true).expect("on");
        assert_eq!(
            (v["state"].as_str(), v["changed"].as_bool()),
            (Some("on"), Some(true))
        );

        // It fails.
        let cli = fake_tailscale(dir.path(), "{}", "echo 'Access denied' >&2; exit 1");
        let f = run(&cli, false).expect_err("fails");
        assert_eq!(f.code, "serve_failed");
        assert!(f.message.contains("Access denied"), "{}", f.message);

        // No Tailscale at all.
        assert_eq!(
            serve_with(&config, false, None, wait)
                .map_err(|f| f.code)
                .err(),
            Some("tailscale_missing")
        );
    }

    #[test]
    fn approval_links_are_not_our_own_address() {
        let host = "box.tail1234.ts.net";
        assert_eq!(
            approval_link("  https://login.tailscale.com/f/serve?node=x", host).as_deref(),
            Some("https://login.tailscale.com/f/serve?node=x")
        );
        assert_eq!(approval_link("https://box.tail1234.ts.net/", host), None);
        assert_eq!(approval_link("Available within your tailnet:", host), None);
    }
}
