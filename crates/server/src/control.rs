//! `pocketfold status`, `start`, `stop` and `restart`: the service setup installs, in plain
//! words, so nobody needs `launchctl` or `systemctl`.

use std::io;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};

use crate::Config;
use crate::setup::{self, Io, run_cmd, tilde};

/// What `pocketfold <action>` does.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Action {
    Status,
    Start,
    Stop,
    Restart,
}

/// Where the backend stands, from the service file, the service manager and `/healthz`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct State {
    /// Setup installed the service.
    pub installed: bool,
    /// The installed service starts at login (false without one).
    pub at_login: bool,
    /// The service manager runs it.
    pub service_runs: bool,
    /// A backend answers on the configured address.
    pub answers: bool,
}

impl State {
    /// The state in one line, and whether that's healthy.
    pub fn describe(self, listen: SocketAddr) -> (bool, String) {
        match self {
            State {
                service_runs: true,
                answers: true,
                at_login,
                ..
            } => (
                true,
                if at_login {
                    "✓ Running, starts when you log in."
                } else {
                    "✓ Running; doesn't start when you log in."
                }
                .to_owned(),
            ),
            State {
                service_runs: true,
                ..
            } => (
                false,
                format!(
                    "! The service runs, but the backend isn't answering on {listen}. Its log: {}",
                    setup::log_hint()
                ),
            ),
            State { answers: true, .. } => (
                true,
                format!("✓ Running on {listen}, started by hand (not as the service)."),
            ),
            State {
                installed: true,
                at_login,
                ..
            } => (false, stopped_text(at_login).to_owned()),
            State { .. } => (
                false,
                "Stopped, and there's no service. Install one with pocketfold setup, or run it in a terminal: pocketfold run".to_owned(),
            ),
        }
    }
}

/// The sentence for a stopped service.
fn stopped_text(at_login: bool) -> &'static str {
    if at_login {
        "Stopped. It starts again when you log in; start it now with: pocketfold start"
    } else {
        "Stopped. It doesn't start when you log in; start it with: pocketfold start"
    }
}

fn listen(config_path: &Path) -> SocketAddr {
    std::fs::read_to_string(config_path)
        .ok()
        .and_then(|t| toml::from_str::<Config>(&t).ok())
        .map_or_else(crate::default_listen, |c| c.listen)
}

fn state(listen: SocketAddr) -> State {
    let at_login = setup::starts_at_login();
    State {
        installed: at_login.is_some(),
        at_login: at_login.unwrap_or(false),
        service_runs: setup::service_running(),
        answers: setup::backend_answers(listen),
    }
}

/// Waits up to 10 seconds for the backend to answer, or with `up` false, to stop answering.
fn wait_until(listen: SocketAddr, up: bool) -> bool {
    (0..20).any(|i| {
        if i > 0 {
            std::thread::sleep(std::time::Duration::from_millis(500));
        }
        setup::backend_answers(listen) == up
    })
}

fn uid() -> String {
    run_cmd("id", &["-u"])
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_owned())
        .unwrap_or_default()
}

/// Runs `pocketfold <action>`. False when the backend didn't end up as asked (or, for
/// `status`, isn't running), for the exit code.
pub fn run(action: Action, config_path: &Path) -> io::Result<bool> {
    run_with(action, config_path, &mut io::stdout())
}

/// [`run`], writing to `out`.
pub fn run_with(action: Action, config_path: &Path, out: &mut dyn io::Write) -> io::Result<bool> {
    let mut input = io::empty();
    let mut io = Io {
        input: &mut input,
        out,
        color: false,
    };
    let listen = listen(config_path);
    match action {
        Action::Status => status(&mut io, listen),
        Action::Start => start(&mut io, listen),
        Action::Stop => stop(&mut io, listen),
        Action::Restart => restart(&mut io, listen),
    }
}

fn status(io: &mut Io, listen: SocketAddr) -> io::Result<bool> {
    let now = state(listen);
    let (ok, text) = now.describe(listen);
    io.say(&text)?;
    io.say(&format!(
        "  This program: pocketfold {}",
        env!("CARGO_PKG_VERSION")
    ))?;
    if let Some(file) = setup::home().and_then(|h| setup::installed_service_file(&h)) {
        io.say(&format!(
            "  Service: {}; log: {}",
            tilde(&file),
            setup::log_hint()
        ))?;
    }
    if let Some((_, host, target, _)) = crate::uninstall::serve_state() {
        match target {
            Some(t) if t == setup::serve_target_for(listen) => {
                io.say(&format!("  The phone reaches it at https://{host}"))?;
            }
            Some(t) => io.say(&format!(
                "! https://{host} forwards to {t}, not to this backend, so the phone can't reach it."
            ))?,
            None => io.say(&format!(
                "! https://{host} doesn't forward to it yet, so the phone can't reach it. Run: tailscale serve --bg {}",
                listen.port()
            ))?,
        }
    }
    Ok(ok)
}

fn start(io: &mut Io, listen: SocketAddr) -> io::Result<bool> {
    let now = state(listen);
    if now.service_runs || now.answers {
        let (ok, text) = now.describe(listen);
        io.say(&text)?;
        return Ok(ok);
    }
    if !now.installed {
        io.say(&now.describe(listen).1)?;
        return Ok(false);
    }
    io.say("Starting …")?;
    io.out.flush()?;
    let started = if cfg!(target_os = "macos") {
        let file = setup::home()
            .and_then(|h| setup::installed_service_file(&h))
            .ok_or_else(|| io::Error::other("the service's file is gone"))?;
        setup::report(
            io,
            run_cmd(
                "launchctl",
                &[
                    "bootstrap",
                    &format!("gui/{}", uid()),
                    &file.to_string_lossy(),
                ],
            ),
        )?
    } else {
        setup::report(
            io,
            run_cmd("systemctl", &["--user", "start", setup::SYSTEMD_UNIT]),
        )?
    };
    if !started {
        return Ok(false);
    }
    wait_until(listen, true);
    let (ok, text) = state(listen).describe(listen);
    io.say(&text)?;
    Ok(ok)
}

fn stop(io: &mut Io, listen: SocketAddr) -> io::Result<bool> {
    let now = state(listen);
    if !now.service_runs {
        if now.answers {
            io.say(&format!(
                "The backend on {listen} was started by hand, not as the service: stop it where it runs (Ctrl-C in its terminal)."
            ))?;
            return Ok(false);
        }
        io.say("✓ It isn't running.")?;
        return Ok(true);
    }
    io.say("Stopping …")?;
    io.out.flush()?;
    let stopped = match stop_service() {
        Ok(()) => true,
        Err(e) => {
            io.say(&format!("! {e}"))?;
            false
        }
    };
    if !stopped {
        return Ok(false);
    }
    if !wait_until(listen, false) {
        io.say(&format!(
            "! The service stopped, but something still answers on {listen}."
        ))?;
        return Ok(false);
    }
    io.say(&format!("✓ {}", stopped_text(now.at_login)))?;
    Ok(true)
}

fn restart(io: &mut Io, listen: SocketAddr) -> io::Result<bool> {
    if !setup::service_running() {
        return start(io, listen);
    }
    io.say("Restarting …")?;
    io.out.flush()?;
    if !setup::restart_service(io)? {
        return Ok(false);
    }
    // Give the old process a moment to go, so the check below sees the new one.
    std::thread::sleep(std::time::Duration::from_millis(500));
    wait_until(listen, true);
    let (ok, text) = state(listen).describe(listen);
    io.say(&text)?;
    Ok(ok)
}

// ---- For `status --json` and the app ----

/// Where the backend stands, with why it isn't answering and which program runs.
#[derive(Debug, Clone)]
pub struct Report {
    pub state: State,
    pub listen: SocketAddr,
    /// Healthy, as [`State::describe`] says.
    pub ok: bool,
    pub message: String,
    /// Why the backend isn't answering: `stopped`, `no_config`, `config_unreadable`,
    /// `port_busy`, `herdr_not_running` or `unknown`. `None` while it answers.
    pub problem: Option<&'static str>,
    /// The program that runs on the backend's address now.
    pub exe: Option<PathBuf>,
    /// The program the installed service runs.
    pub service_exe: Option<PathBuf>,
    pub service_file: Option<PathBuf>,
    /// Whether the installed service starts at login; `None` without one.
    pub starts_at_login: Option<bool>,
    /// The version the running backend reports (`/v0/info`).
    pub running_version: Option<String>,
    /// How many Claude Code sessions the running backend sees.
    pub sessions: Option<usize>,
}

impl Report {
    pub fn started_by(&self) -> Option<&'static str> {
        match self.state {
            State { answers: false, .. } => None,
            State {
                service_runs: true, ..
            } => Some("service"),
            _ => Some("hand"),
        }
    }
}

pub fn report(config_path: &Path) -> Report {
    let config = setup::read_config(config_path);
    let listen = match &config {
        Ok(Some(c)) => c.listen,
        _ => listen(config_path),
    };
    let state = state(listen);
    let (ok, mut message) = state.describe(listen);
    let message_ok = message.trim_start_matches(['✓', '!', ' ']).to_owned();
    message = message_ok;
    let problem = if state.answers {
        None
    } else {
        let (code, text) = problem(config_path, &config, listen, state);
        if let Some(text) = text {
            message = text;
        }
        Some(code)
    };
    let service_file = setup::home().and_then(|h| setup::installed_service_file(&h));
    let service_exe = service_file
        .as_ref()
        .and_then(|f| std::fs::read_to_string(f).ok())
        .and_then(|text| service_program(&text));
    let (mut running_version, mut sessions) = (None, None);
    if state.answers
        && let Ok(Some(c)) = &config
        && let Some(login) = c.allowed_logins.first()
    {
        running_version = setup::local_get(listen, "/v0/info", login)
            .and_then(|v| v["version"].as_str().map(str::to_owned));
        sessions = setup::local_get(listen, "/v0/agents", login)
            .and_then(|v| v["agents"].as_array().map(Vec::len));
    }
    Report {
        state,
        listen,
        ok,
        message,
        problem,
        exe: state.answers.then(|| listener_exe(listen.port())).flatten(),
        service_exe,
        service_file,
        starts_at_login: state.installed.then_some(state.at_login),
        running_version,
        sessions,
    }
}

/// Why nothing answers on `listen`, and a sentence when there's more to say than
/// [`State::describe`] does.
fn problem(
    config_path: &Path,
    config: &Result<Option<Config>, String>,
    listen: SocketAddr,
    state: State,
) -> (&'static str, Option<String>) {
    match config {
        Ok(None) => {
            return (
                "no_config",
                Some(format!(
                    "There's no config yet ({}). Run: pocketfold setup",
                    tilde(config_path)
                )),
            );
        }
        Err(e) => {
            return (
                "config_unreadable",
                Some(format!(
                    "The config {} can't be read: {e}. Run pocketfold setup, or fix it by hand.",
                    tilde(config_path)
                )),
            );
        }
        Ok(Some(_)) => {}
    }
    if std::net::TcpListener::bind(listen).is_err() {
        return (
            "port_busy",
            Some(format!(
                "Something else listens on {listen}, so the backend can't. To see what it is: {}",
                setup::port_owner_hint(listen.port())
            )),
        );
    }
    if !state.service_runs && !service_failed() {
        return ("stopped", None);
    }
    if !setup::probe_herdr().running {
        return (
            "herdr_not_running",
            Some("herdr isn't running, and the backend needs it. Start herdr.".into()),
        );
    }
    ("unknown", None)
}

/// systemd gave up on the service (it kept failing). launchd keeps trying instead.
fn service_failed() -> bool {
    !cfg!(target_os = "macos")
        && run_cmd(
            "systemctl",
            &["--user", "is-failed", "--quiet", setup::SYSTEMD_UNIT],
        )
        .is_some_and(|o| o.status.success())
}

/// The words a service file runs: systemd's `ExecStart` (with its quoting undone), or launchd's
/// `ProgramArguments`.
fn service_args(text: &str) -> Vec<String> {
    if let Some(line) = text.lines().find_map(|l| l.strip_prefix("ExecStart=")) {
        let mut words = Vec::new();
        let mut chars = line.chars().peekable();
        loop {
            while chars.next_if(|c| c.is_whitespace()).is_some() {}
            let Some(first) = chars.next() else {
                return words;
            };
            let mut word = String::new();
            if first == '"' {
                while let Some(c) = chars.next() {
                    match c {
                        '\\' => word.extend(chars.next()),
                        '"' => break,
                        c => word.push(c),
                    }
                }
            } else {
                word.push(first);
                while let Some(c) = chars.next_if(|c| !c.is_whitespace()) {
                    word.push(c);
                }
            }
            words.push(word);
        }
    }
    let Some((_, rest)) = text.split_once("<key>ProgramArguments</key>") else {
        return Vec::new();
    };
    let array = rest.split_once("</array>").map_or(rest, |(a, _)| a);
    array
        .split("<string>")
        .skip(1)
        .filter_map(|s| s.split_once("</string>"))
        .map(|(word, _)| {
            word.replace("&lt;", "<")
                .replace("&gt;", ">")
                .replace("&amp;", "&")
        })
        .collect()
}

/// The program a service file runs.
pub fn service_program(text: &str) -> Option<PathBuf> {
    service_args(text).into_iter().next().map(PathBuf::from)
}

/// The config a service file runs with (`--config`).
pub fn service_config(text: &str) -> Option<PathBuf> {
    let args = service_args(text);
    let at = args.iter().position(|a| a == "--config")?;
    args.get(at + 1).map(PathBuf::from)
}

/// Whether the installed service runs with the config at `config_path`. Writing another config
/// (a scratch file, a test) must not restart it.
pub fn service_reads(config_path: &Path) -> bool {
    let Some(home) = setup::home() else {
        return false;
    };
    setup::installed_service_file(&home)
        .and_then(|f| std::fs::read_to_string(f).ok())
        .and_then(|text| service_config(&text))
        .is_some_and(|c| same_file(&c, config_path))
}

/// The program the installed service runs; `None` without a service.
pub fn installed_service_program() -> Option<PathBuf> {
    let file = setup::installed_service_file(&setup::home()?)?;
    service_program(&std::fs::read_to_string(file).ok()?)
}

/// Whether two paths name the same file (also through a link, such as Homebrew's).
pub fn same_file(a: &Path, b: &Path) -> bool {
    a == b || matches!((a.canonicalize(), b.canonicalize()), (Ok(x), Ok(y)) if x == y)
}

/// The program listening on `port` on this computer, if it's this user's.
fn listener_exe(port: u16) -> Option<PathBuf> {
    if cfg!(target_os = "macos") {
        let out = run_cmd(
            "lsof",
            &["-nP", "-t", &format!("-iTCP:{port}"), "-sTCP:LISTEN"],
        )?;
        let pid = String::from_utf8_lossy(&out.stdout)
            .lines()
            .next()?
            .trim()
            .to_owned();
        let out = run_cmd("ps", &["-o", "comm=", "-p", &pid])?;
        let comm = String::from_utf8_lossy(&out.stdout).trim().to_owned();
        (!comm.is_empty()).then(|| PathBuf::from(comm))
    } else {
        let out = run_cmd("ss", &["-ltnpH", &format!("sport = :{port}")])?;
        let text = String::from_utf8_lossy(&out.stdout);
        let pid: String = text
            .split_once("pid=")?
            .1
            .chars()
            .take_while(char::is_ascii_digit)
            .collect();
        let exe = std::fs::read_link(format!("/proc/{pid}/exe")).ok()?;
        // A program replaced by an update while it runs.
        let s = exe.to_string_lossy();
        Some(PathBuf::from(s.strip_suffix(" (deleted)").unwrap_or(&s)))
    }
}

// ---- Installing and removing the service, for setup and the app ----

/// A step that didn't work: a short code for a program, and a sentence for a person.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Fail {
    pub code: &'static str,
    pub message: String,
}

impl Fail {
    pub fn new(code: &'static str, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }
}

/// The service file for `config_path` (where the installed one is, else where a new one goes),
/// its text, and the program it runs.
pub fn service_plan(config_path: &Path) -> Option<(PathBuf, String, PathBuf)> {
    let home = setup::home()?;
    let exe = setup::service_exe(&std::env::current_exe().ok()?);
    let file = setup::installed_service_file(&home).unwrap_or_else(|| setup::service_file(&home));
    let text = if cfg!(target_os = "macos") {
        let log = home.join("Library/Logs/pocketfold.log");
        setup::launchd_plist(&exe, config_path, &log)
    } else {
        setup::systemd_unit(&exe, config_path)
    };
    Some((file, text, exe))
}

/// A warning when the service would run a program in a build folder.
pub fn build_folder_warning(exe: &Path) -> Option<String> {
    exe.components().any(|c| c.as_os_str() == "target").then(|| {
        "That binary is in a build folder; the next build or `cargo clean` would break the service. Install it first (see docs/install.md).".to_owned()
    })
}

/// What [`install_service`] did.
#[derive(Debug, Clone)]
pub struct Installed {
    pub file: PathBuf,
    pub exe: PathBuf,
    /// False when the same service was installed already, with the same setting.
    pub changed: bool,
    pub starts_at_login: bool,
    pub warnings: Vec<String>,
}

/// Installs the service (launchd on macOS, systemd on Linux) and starts it. A service already
/// installed for another program (an older install) is stopped and replaced. `at_login`: whether
/// it starts at login; `None` keeps the installed service's setting, or for a new one, yes.
/// Only the setting changing leaves a running service running.
pub fn install_service(
    config_path: &Path,
    config: &Config,
    at_login: Option<bool>,
) -> Result<Installed, Fail> {
    let (_, text, exe) = service_plan(config_path).ok_or_else(|| {
        Fail::new(
            "no_home",
            "HOME isn't set, so there's nowhere to install it.",
        )
    })?;
    let home = setup::home().ok_or_else(|| Fail::new("no_home", "HOME isn't set."))?;
    let warnings: Vec<String> = build_folder_warning(&exe).into_iter().collect();
    let current = setup::starts_at_login();
    let want = at_login.or(current).unwrap_or(true);
    let file = file_for(&home, want);
    let old = setup::installed_service_file(&home);
    let same_text = old
        .as_ref()
        .and_then(|f| std::fs::read_to_string(f).ok())
        .as_deref()
        == Some(&text);
    let installed = |changed| Installed {
        file: file.clone(),
        exe: exe.clone(),
        changed,
        starts_at_login: want,
        warnings: warnings.clone(),
    };
    if same_text && setup::service_running() {
        let changed = set_starts_at_login(want)?;
        return Ok(installed(changed));
    }
    // An older service holds the ports; stop it, so the check below sees only other programs.
    if !same_text && old.is_some() && setup::service_running() {
        stop_service().map_err(|e| Fail::new("service_manager_failed", e))?;
        wait_until(config.listen, false);
    }
    // Something on either port is most likely a backend started by hand.
    for addr in [config.listen, config.quest_tools_listen] {
        if std::net::TcpListener::bind(addr).is_err() {
            return Err(Fail::new(
                "port_busy",
                format!(
                    "Something already listens on {addr}, probably a backend you started. Stop it first, then try again. To see what it is: {}",
                    setup::port_owner_hint(addr.port())
                ),
            ));
        }
    }
    let io_fail =
        |p: &Path, e: io::Error| Fail::new("write_failed", format!("{}: {e}", p.display()));
    if std::fs::read_to_string(&file).ok().as_deref() != Some(text.as_str()) {
        if let Some(dir) = file.parent() {
            std::fs::create_dir_all(dir).map_err(|e| io_fail(dir, e))?;
        }
        std::fs::write(&file, &text).map_err(|e| io_fail(&file, e))?;
    }
    // macOS: the copy in the other place (the setting changed) goes.
    if let Some(old) = old.filter(|o| *o != file) {
        std::fs::remove_file(&old).map_err(|e| io_fail(&old, e))?;
    }
    // Installed but stopped (`stop`, or a failure systemd gave up on) starts here too, so
    // install always ends with the service running.
    start_service(&file, want, !same_text).map_err(|e| Fail::new("service_manager_failed", e))?;
    Ok(installed(!same_text || current != Some(want)))
}

/// Where the service's file goes with `at_login`.
fn file_for(home: &Path, at_login: bool) -> PathBuf {
    if cfg!(target_os = "macos") && !at_login {
        setup::parked_service_file(home)
    } else {
        setup::service_file(home)
    }
}

/// Loads the service from `file` and starts it. `at_login`: whether it starts at login too.
/// `reload`: the file changed, so systemd reads it again.
pub(crate) fn start_service(file: &Path, at_login: bool, reload: bool) -> Result<(), String> {
    if cfg!(target_os = "macos") {
        let domain = format!("gui/{}", uid());
        // Unload an older copy first; this fails harmlessly when none is loaded.
        let _ = run_cmd(
            "launchctl",
            &["bootout", &format!("{domain}/{}", setup::LAUNCHD_LABEL)],
        );
        manager(run_cmd(
            "launchctl",
            &["bootstrap", &domain, &file.to_string_lossy()],
        ))
    } else {
        if reload {
            manager(run_cmd("systemctl", &["--user", "daemon-reload"]))?;
        }
        if at_login {
            manager(run_cmd(
                "systemctl",
                &["--user", "enable", "--now", setup::SYSTEMD_UNIT],
            ))
        } else {
            manager(run_cmd(
                "systemctl",
                &["--user", "disable", setup::SYSTEMD_UNIT],
            ))?;
            manager(run_cmd(
                "systemctl",
                &["--user", "start", setup::SYSTEMD_UNIT],
            ))
        }
    }
}

/// Sets whether the installed service starts at login, without starting or stopping it.
/// Returns whether that changed anything. On macOS the file moves in or out of
/// `~/Library/LaunchAgents` (a loaded service keeps running: launchd has read it already); on
/// Linux, systemd enables or disables it.
pub fn set_starts_at_login(on: bool) -> Result<bool, Fail> {
    let home = setup::home().ok_or_else(|| Fail::new("no_home", "HOME isn't set."))?;
    let Some(current) = setup::starts_at_login() else {
        return Err(Fail::new(
            "no_service",
            "There's no service installed. Install it first: pocketfold service install",
        ));
    };
    if current == on {
        return Ok(false);
    }
    if cfg!(target_os = "macos") {
        move_service_file(&home, on).map_err(|e| Fail::new("write_failed", e.to_string()))?;
    } else {
        manager(run_cmd(
            "systemctl",
            &[
                "--user",
                if on { "enable" } else { "disable" },
                setup::SYSTEMD_UNIT,
            ],
        ))
        .map_err(|e| Fail::new("service_manager_failed", e))?;
    }
    Ok(true)
}

/// macOS: moves the service's file to where `on` wants it.
fn move_service_file(home: &Path, on: bool) -> io::Result<()> {
    let (from, to) = if on {
        (setup::parked_service_file(home), setup::service_file(home))
    } else {
        (setup::service_file(home), setup::parked_service_file(home))
    };
    if let Some(dir) = to.parent() {
        std::fs::create_dir_all(dir)?;
    }
    std::fs::rename(&from, &to)
}

/// Stops the service and removes its file (and on macOS its log). Returns whether it's
/// stopped now; on Linux it may run until logout if systemd didn't stop it. `Ok(None)` when
/// there was no service.
pub fn remove_service() -> Result<Option<bool>, Fail> {
    let home = setup::home().ok_or_else(|| Fail::new("no_home", "HOME isn't set."))?;
    let Some(file) = setup::installed_service_file(&home) else {
        return Ok(None);
    };
    let stopped = if cfg!(target_os = "macos") {
        // Fails harmlessly when it isn't loaded.
        let _ = run_cmd(
            "launchctl",
            &[
                "bootout",
                &format!("gui/{}/{}", uid(), setup::LAUNCHD_LABEL),
            ],
        );
        true
    } else {
        manager(run_cmd(
            "systemctl",
            &["--user", "disable", "--now", setup::SYSTEMD_UNIT],
        ))
        .is_ok()
    };
    let rm = |p: &Path| {
        std::fs::remove_file(p)
            .map_err(|e| Fail::new("write_failed", format!("{}: {e}", p.display())))
    };
    rm(&file)?;
    let parked = setup::parked_service_file(&home);
    if cfg!(target_os = "macos") && parked.exists() {
        rm(&parked)?;
    }
    let log = home.join("Library/Logs/pocketfold.log");
    if cfg!(target_os = "macos") && log.exists() {
        rm(&log)?;
    }
    if !cfg!(target_os = "macos") {
        let _ = run_cmd("systemctl", &["--user", "daemon-reload"]);
    }
    Ok(Some(stopped && !setup::service_running()))
}

/// Stops the service now; it stays installed, and starts again at the next login if it's set to.
fn stop_service() -> Result<(), String> {
    if cfg!(target_os = "macos") {
        // `bootout`, since launchd restarts a killed agent (KeepAlive).
        manager(run_cmd(
            "launchctl",
            &[
                "bootout",
                &format!("gui/{}/{}", uid(), setup::LAUNCHD_LABEL),
            ],
        ))
    } else {
        manager(run_cmd(
            "systemctl",
            &["--user", "stop", setup::SYSTEMD_UNIT],
        ))
    }
}

/// A service manager command's outcome, with its error in words.
fn manager(out: Option<std::process::Output>) -> Result<(), String> {
    match out {
        Some(o) if o.status.success() => Ok(()),
        Some(o) => Err(format!(
            "It failed: {}",
            String::from_utf8_lossy(&o.stderr).trim()
        )),
        None => Err("The service manager didn't run.".into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn states_in_words() {
        let listen: SocketAddr = "127.0.0.1:8742".parse().expect("addr");
        let say = |installed, service_runs, answers| {
            State {
                installed,
                at_login: installed,
                service_runs,
                answers,
            }
            .describe(listen)
        };
        assert_eq!(
            say(true, true, true),
            (true, "✓ Running, starts when you log in.".to_owned())
        );
        let (ok, text) = say(true, true, false);
        assert!(!ok && text.contains("isn't answering"), "{text}");
        let (ok, text) = say(false, false, true);
        assert!(ok && text.contains("started by hand"), "{text}");
        let (ok, text) = say(true, false, false);
        assert!(!ok && text.starts_with("Stopped.") && text.contains("pocketfold start"));
        let (ok, text) = say(false, false, false);
        assert!(!ok && text.contains("no service") && text.contains("pocketfold setup"));
        // A service that doesn't start at login says so.
        let off = |service_runs, answers| {
            State {
                installed: true,
                at_login: false,
                service_runs,
                answers,
            }
            .describe(listen)
            .1
        };
        assert_eq!(off(true, true), "✓ Running; doesn't start when you log in.");
        assert!(off(false, false).contains("doesn't start when you log in"));
    }

    #[test]
    fn the_program_a_service_runs() {
        let config = Path::new("/home/a/.config/pocketfold/config.toml");
        for exe in [
            "/home/a/.local/bin/pocketfold",
            "/Applications/Pocket for Mac.app/Contents/MacOS/pocketfold",
            "/odd/\"quoted\" & <bits>/pocketfold",
        ] {
            let exe = Path::new(exe);
            let unit = setup::systemd_unit(exe, config);
            assert_eq!(service_program(&unit).as_deref(), Some(exe), "{unit}");
            let plist = setup::launchd_plist(exe, config, Path::new("/tmp/log"));
            assert_eq!(service_program(&plist).as_deref(), Some(exe), "{plist}");
            // And the config, also when it has spaces and odd characters.
            let odd = exe.with_file_name("my \"config\" & <x>.toml");
            for c in [config, odd.as_path()] {
                let unit = setup::systemd_unit(exe, c);
                assert_eq!(service_config(&unit).as_deref(), Some(c), "{unit}");
                let plist = setup::launchd_plist(exe, c, Path::new("/tmp/log"));
                assert_eq!(service_config(&plist).as_deref(), Some(c), "{plist}");
            }
        }
        assert_eq!(service_program("nothing here"), None);
        assert_eq!(service_config("nothing here"), None);
    }

    #[test]
    fn same_file_through_a_link() {
        let dir = tempfile::tempdir().expect("tempdir");
        let (a, b, link) = (
            dir.path().join("a"),
            dir.path().join("b"),
            dir.path().join("link"),
        );
        std::fs::write(&a, "").expect("write");
        std::fs::write(&b, "").expect("write");
        std::os::unix::fs::symlink(&a, &link).expect("symlink");
        assert!(same_file(&a, &a));
        assert!(same_file(&link, &a));
        assert!(!same_file(&a, &b));
        assert!(!same_file(&dir.path().join("missing"), &a));
    }

    #[test]
    fn the_login_setting_moves_the_file_on_macos() {
        let home = tempfile::tempdir().expect("tempdir");
        let h = home.path();
        let (at_login, parked) = (setup::service_file(h), setup::parked_service_file(h));
        std::fs::create_dir_all(at_login.parent().expect("dir")).expect("mkdir");
        std::fs::write(&at_login, "the plist").expect("write");
        // Parked: out of the folder launchd loads at login, with its parent made.
        move_service_file(h, false).expect("off");
        assert!(!at_login.exists());
        assert_eq!(
            std::fs::read_to_string(&parked).expect("parked"),
            "the plist"
        );
        assert!(parked.starts_with(h.join("Library/Application Support")));
        move_service_file(h, true).expect("on");
        assert!(!parked.exists());
        assert_eq!(
            std::fs::read_to_string(&at_login).expect("back"),
            "the plist"
        );
    }

    #[test]
    fn why_the_backend_isnt_answering() {
        // Picked fresh at each use: tests run side by side, and a port picked early can be taken.
        let free = || {
            std::net::TcpListener::bind("127.0.0.1:0")
                .and_then(|l| l.local_addr())
                .expect("a free port")
        };
        let stopped = State {
            installed: false,
            at_login: false,
            service_runs: false,
            answers: false,
        };
        let path = Path::new("/nowhere/config.toml");
        let code = |config: Result<Option<Config>, String>, listen| {
            problem(path, &config, listen, stopped).0
        };
        assert_eq!(code(Ok(None), free()), "no_config");
        assert_eq!(code(Err("bad".into()), free()), "config_unreadable");
        let held = std::net::TcpListener::bind("127.0.0.1:0").expect("bind");
        let busy = held.local_addr().expect("addr");
        assert_eq!(code(Ok(Some(setup::new_config())), busy), "port_busy");
        drop(held);
        assert_eq!(code(Ok(Some(setup::new_config())), free()), "stopped");
    }
}
