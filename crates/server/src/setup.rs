//! `pocketfold setup`: interactive setup for a new computer.
//!
//! It only reads local state (herdr's status, Claude Code's folder, `tailscale status`) and sends
//! nothing anywhere. Every change (the config file, `tailscale serve`, the service) is shown and
//! asked for first, so it can be run again to change one thing.

use std::collections::{BTreeMap, HashMap};
use std::fmt::Write as _;
use std::io::{self, BufRead, IsTerminal, Write};
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::SystemTime;

use serde_json::Value;

use crate::Config;

/// launchd's name for the service on macOS.
pub const LAUNCHD_LABEL: &str = "io.github.cmdknl.pocketfold";
/// systemd's name for the service on Linux.
pub const SYSTEMD_UNIT: &str = "pocketfold.service";

/// What `tailscale status --json` says about this computer.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Tailnet {
    /// `Running` when logged in and connected.
    pub state: String,
    /// The login of the user this computer belongs to.
    pub login: Option<String>,
    /// This computer's tailnet name, without the trailing dot: what the app connects to.
    pub host: Option<String>,
    /// Tagged computers get no login from `tailscale serve`, so the API would refuse everyone.
    pub tagged: bool,
    /// HTTPS certificates are on (the app connects over HTTPS only).
    pub https: bool,
    /// The tailnet lets this computer use `tailscale serve`. Without it, `serve` prints a link to
    /// approve it and waits until someone does.
    pub serve_allowed: bool,
}

impl Tailnet {
    /// The tailnet's short name, as in the computer's name: `tail1234` from `box.tail1234.ts.net`.
    pub fn name(&self) -> Option<&str> {
        let (_, domain) = self.host.as_deref()?.split_once('.')?;
        Some(domain.strip_suffix(".ts.net").unwrap_or(domain))
    }
}

pub fn parse_tailscale_status(json: &str) -> Result<Tailnet, String> {
    let v: Value = serde_json::from_str(json).map_err(|e| format!("unexpected output: {e}"))?;
    let me = &v["Self"];
    let login = me["UserID"]
        .as_u64()
        .and_then(|id| v["User"][id.to_string()]["LoginName"].as_str())
        .filter(|l| !l.is_empty())
        .map(str::to_owned);
    let host = me["DNSName"]
        .as_str()
        .map(|h| h.trim_end_matches('.'))
        .filter(|h| !h.is_empty())
        .map(str::to_owned);
    let https = match (&host, v["CertDomains"].as_array()) {
        (Some(host), Some(domains)) => domains.iter().any(|d| d.as_str() == Some(host)),
        _ => false,
    };
    Ok(Tailnet {
        state: v["BackendState"].as_str().unwrap_or_default().to_owned(),
        login,
        host,
        tagged: me["Tags"].as_array().is_some_and(|t| !t.is_empty()),
        https,
        serve_allowed: has_cap(me, "https"),
    })
}

/// Whether a backend answers on `listen` (`/healthz` gives 204). A bare HTTP request, so setup
/// needs no HTTP client.
pub fn backend_answers(listen: SocketAddr) -> bool {
    use std::io::Read;
    let wait = std::time::Duration::from_secs(1);
    let Ok(mut stream) = std::net::TcpStream::connect_timeout(&listen, wait) else {
        return false;
    };
    let _ = stream.set_read_timeout(Some(wait));
    let _ = stream.set_write_timeout(Some(wait));
    if stream
        .write_all(b"GET /healthz HTTP/1.0\r\nHost: localhost\r\n\r\n")
        .is_err()
    {
        return false;
    }
    let mut head = Vec::new();
    let _ = stream.take(12).read_to_end(&mut head);
    head.starts_with(b"HTTP/1.") && head.get(9..12) == Some(b"204")
}

/// `GET <path>` on the local backend as `login`, the way `tailscale serve` passes a request on:
/// the JSON body of a 200, else `None`. For `status`, which counts the sessions the backend sees.
pub(crate) fn local_get(listen: SocketAddr, path: &str, login: &str) -> Option<Value> {
    use std::io::Read;
    if login.chars().any(char::is_control) {
        return None;
    }
    let wait = std::time::Duration::from_secs(2);
    let mut stream = std::net::TcpStream::connect_timeout(&listen, wait).ok()?;
    stream.set_read_timeout(Some(wait)).ok()?;
    stream.set_write_timeout(Some(wait)).ok()?;
    write!(
        stream,
        "GET {path} HTTP/1.0\r\nHost: localhost\r\n{}: {login}\r\n\r\n",
        crate::auth::LOGIN_HEADER
    )
    .ok()?;
    let mut response = Vec::new();
    stream.take(16 << 20).read_to_end(&mut response).ok()?;
    let text = String::from_utf8_lossy(&response);
    let (head, body) = text.split_once("\r\n\r\n")?;
    (head.get(9..12) == Some("200")).then_some(())?;
    serde_json::from_str(body).ok()
}

/// The config at `path`: `Ok(None)` when there's none, `Err` with the reason when it can't be
/// read or isn't valid.
pub(crate) fn read_config(path: &Path) -> Result<Option<Config>, String> {
    let text = match std::fs::read_to_string(path) {
        Ok(t) => t,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(e.to_string()),
    };
    let config: Config = toml::from_str(&text).map_err(|e| e.message().to_owned())?;
    config.validate().map_err(|e| e.to_string())?;
    Ok(Some(config))
}

/// Whether this computer has a capability: newer Tailscale lists them in `CapMap`, older in
/// `Capabilities`. `serve` itself checks `https`.
fn has_cap(me: &Value, cap: &str) -> bool {
    me["CapMap"].get(cap).is_some()
        || me["Capabilities"]
            .as_array()
            .is_some_and(|c| c.iter().any(|x| x.as_str() == Some(cap)))
}

/// Where `https://<host>/` forwards to, from `tailscale serve status --json`.
pub fn serve_target(json: &str, host: &str) -> Option<String> {
    let v: Value = serde_json::from_str(json).ok()?;
    v["Web"][format!("{host}:443")]["Handlers"]["/"]["Proxy"]
        .as_str()
        .map(str::to_owned)
}

/// Whether `https://<host>/` forwarding is all `tailscale serve` does on this computer, so
/// `tailscale serve reset` removes nothing else.
pub fn serve_only_ours(json: &str, host: &str) -> bool {
    let Ok(v) = serde_json::from_str::<Value>(json) else {
        return false;
    };
    let one_key = |x: &Value, key: &str| {
        x.as_object()
            .is_some_and(|o| o.len() == 1 && o.contains_key(key))
    };
    let web = &v["Web"];
    let only_root = one_key(&web[format!("{host}:443")]["Handlers"], "/");
    let others = v
        .as_object()
        .is_some_and(|o| o.keys().any(|k| !matches!(k.as_str(), "TCP" | "Web")));
    one_key(web, &format!("{host}:443")) && one_key(&v["TCP"], "443") && only_root && !others
}

/// The proxy target `tailscale serve --bg <port>` sets up.
pub fn serve_target_for(listen: SocketAddr) -> String {
    format!("http://127.0.0.1:{}", listen.port())
}

/// The link in the pairing QR code. The app adds the host when it opens the link; it holds no
/// secret, since the backend lets in only the allowed Tailscale logins. The name, if any, is a
/// suggestion the app may show until it has asked `/v0/info`.
///
/// The scheme `pocketfold://` is what the app registers. If the project is renamed, the app
/// keeps accepting this scheme (next to any new one), so codes printed by older backends and
/// links already saved keep working.
pub fn pair_url(host: &str, name: Option<&str>) -> String {
    let mut url = format!("pocketfold://add?host={}", percent_encode(host));
    if let Some(name) = name {
        url.push_str("&name=");
        url.push_str(&percent_encode(name));
    }
    url
}

/// Percent-encodes everything but RFC 3986's unreserved characters, byte by byte (UTF-8).
fn percent_encode(s: &str) -> String {
    s.bytes()
        .map(|b| match b {
            b'a'..=b'z' | b'A'..=b'Z' | b'0'..=b'9' | b'.' | b'-' | b'_' | b'~' => {
                char::from(b).to_string()
            }
            _ => format!("%{b:02X}"),
        })
        .collect()
}

/// `text` as a QR code in block characters, two rows per line. With `color`, it's black on white
/// whatever the terminal's colours, so a camera reads it on a dark terminal too.
pub fn qr_text(text: &str, color: bool) -> Option<String> {
    let art = qrcode::QrCode::new(text)
        .ok()?
        .render::<qrcode::render::unicode::Dense1x2>()
        .quiet_zone(true)
        .build();
    if !color {
        return Some(art);
    }
    Some(
        art.lines()
            .map(|l| format!("\x1b[30;107m{l}\x1b[0m"))
            .collect::<Vec<_>>()
            .join("\n"),
    )
}

/// The server section of `herdr status`: whether it runs, and its socket.
pub fn parse_herdr_status(text: &str) -> (bool, Option<PathBuf>) {
    let mut in_server = false;
    let (mut running, mut socket) = (false, None);
    for line in text.lines() {
        if !line.starts_with(' ') {
            in_server = line.trim() == "server:";
            continue;
        }
        if !in_server {
            continue;
        }
        match line.trim().split_once(": ") {
            Some(("status", s)) => running = s == "running",
            Some(("socket", s)) => socket = Some(PathBuf::from(s)),
            _ => {}
        }
    }
    (running, socket)
}

/// Whether `herdr integration status` lists the Claude integration as installed. `None` if it
/// isn't listed at all.
pub fn claude_integration_installed(text: &str) -> Option<bool> {
    let line = text.lines().find(|l| l.starts_with("claude:"))?;
    Some(!line.contains("not installed"))
}

/// The config file, with a comment per setting. Settings at their default are left out.
pub fn render_config(c: &Config) -> String {
    let q = |s: &str| toml::Value::String(s.to_owned()).to_string();
    let mut out = String::from(
        "# Pocket Fold backend. Written by `pocketfold setup`; safe to edit by hand.\n\n",
    );
    let _ = writeln!(
        out,
        "# The API. Loopback only: the phone reaches it through `tailscale serve`."
    );
    let _ = writeln!(out, "listen = {}", q(&c.listen.to_string()));
    let logins: Vec<String> = c.allowed_logins.iter().map(|l| q(l)).collect();
    let _ = writeln!(out, "# Tailscale logins allowed to use the API.");
    let _ = writeln!(out, "allowed_logins = [{}]", logins.join(", "));
    if c.quest_tools_listen != crate::default_quest_tools_listen() {
        let _ = writeln!(
            out,
            "# Quest leaders' tools. Never expose this with tailscale."
        );
        let _ = writeln!(
            out,
            "quest_tools_listen = {}",
            q(&c.quest_tools_listen.to_string())
        );
    }
    if let Some(p) = &c.herdr_socket {
        let _ = writeln!(out, "herdr_socket = {}", q(&p.to_string_lossy()));
    }
    if let Some(p) = &c.claude_config_dir {
        let _ = writeln!(out, "claude_config_dir = {}", q(&p.to_string_lossy()));
    }
    if let Some(name) = &c.name {
        let _ = writeln!(out, "# This computer's name in the app.");
        let _ = writeln!(out, "name = {}", q(name));
    }
    let _ = writeln!(
        out,
        "\n# Folders where the app may start new sessions, always in manual mode. It shows every\n\
         # Claude Code session in herdr, whatever is here."
    );
    let _ = writeln!(out, "[projects]");
    for (key, path) in &c.projects {
        // A bare key with a `.` would be a dotted key in TOML.
        let key = if key.contains('.') {
            q(key)
        } else {
            key.clone()
        };
        let _ = writeln!(out, "{key} = {}", q(&path.to_string_lossy()));
    }
    out
}

/// A project key from a folder name: letters, digits, `.`, `_` and `-`.
pub fn project_key(path: &Path) -> String {
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    let key: String = name
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-') {
                c
            } else {
                '-'
            }
        })
        .collect();
    if key.is_empty() {
        "project".into()
    } else {
        key
    }
}

pub fn systemd_unit(exe: &Path, config: &Path) -> String {
    format!(
        "[Unit]\n\
         Description=Pocket Fold backend\n\
         \n\
         [Service]\n\
         ExecStart={} run --config {}\n\
         Restart=always\n\
         RestartSec=5\n\
         \n\
         [Install]\n\
         WantedBy=default.target\n",
        systemd_quote(exe),
        systemd_quote(config),
    )
}

fn systemd_quote(p: &Path) -> String {
    let s = p.to_string_lossy();
    if s.chars()
        .all(|c| c.is_ascii_alphanumeric() || "/._-".contains(c))
    {
        s.into_owned()
    } else {
        format!("\"{}\"", s.replace('\\', "\\\\").replace('"', "\\\""))
    }
}

pub fn launchd_plist(exe: &Path, config: &Path, log: &Path) -> String {
    let x = |p: &Path| {
        p.to_string_lossy()
            .replace('&', "&amp;")
            .replace('<', "&lt;")
            .replace('>', "&gt;")
    };
    format!(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>{LAUNCHD_LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>{}</string>
    <string>run</string>
    <string>--config</string>
    <string>{}</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>5</integer>
  <key>StandardOutPath</key>
  <string>{}</string>
  <key>StandardErrorPath</key>
  <string>{}</string>
</dict>
</plist>
"#,
        x(exe),
        x(config),
        x(log),
        x(log)
    )
}

/// The binary a service should run: Homebrew's stable link, not the versioned Cellar path.
pub fn service_exe(exe: &Path) -> PathBuf {
    let s = exe.to_string_lossy();
    match s.find("/Cellar/") {
        Some(i) => PathBuf::from(format!("{}/bin/pocketfold", &s[..i])),
        None => exe.to_path_buf(),
    }
}

/// Writes `text` to `path` (mode 600, folder 700) through a temporary file, so a crash never
/// leaves half a file. An existing file is kept as `<name>.bak`.
pub fn write_private(path: &Path, text: &str) -> io::Result<()> {
    use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
    let dir = path.parent().ok_or_else(|| io::Error::other("no folder"))?;
    if !dir.exists() {
        std::fs::create_dir_all(dir)?;
        std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700))?;
    }
    let tmp = path.with_extension("toml.tmp");
    let mut f = std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&tmp)?;
    f.write_all(text.as_bytes())?;
    f.sync_all()?;
    if path.exists() {
        std::fs::copy(path, path.with_extension("toml.bak"))?;
    }
    std::fs::rename(&tmp, path)
}

// ---- The interactive part ----

pub(crate) struct Io<'a> {
    pub(crate) input: &'a mut dyn BufRead,
    pub(crate) out: &'a mut dyn Write,
    /// The output is a terminal, so the QR code can set its own colours.
    pub(crate) color: bool,
}

impl Io<'_> {
    pub(crate) fn say(&mut self, text: &str) -> io::Result<()> {
        writeln!(self.out, "{text}")
    }

    /// One line of input; `None` once the input is closed.
    pub(crate) fn line(&mut self, prompt: &str) -> io::Result<Option<String>> {
        write!(self.out, "{prompt}")?;
        self.out.flush()?;
        let mut s = String::new();
        if self.input.read_line(&mut s)? == 0 {
            writeln!(self.out)?;
            return Ok(None);
        }
        Ok(Some(s.trim().to_owned()))
    }

    /// A yes/no question. A closed input stops setup, so nothing is decided by accident.
    pub(crate) fn yes(&mut self, question: &str, default: bool) -> io::Result<bool> {
        let hint = if default { "[Y/n]" } else { "[y/N]" };
        loop {
            let Some(answer) = self.line(&format!("{question} {hint} "))? else {
                return Err(stopped());
            };
            match answer.to_ascii_lowercase().as_str() {
                "" => return Ok(default),
                "y" | "yes" => return Ok(true),
                "n" | "no" => return Ok(false),
                _ => self.say("Please answer y or n.")?,
            }
        }
    }
}

pub(crate) fn stopped() -> io::Error {
    io::Error::new(
        io::ErrorKind::UnexpectedEof,
        "setup stopped; nothing more was changed",
    )
}

/// A command to start. Every command the backend starts goes through here.
///
/// `TAILSCALE_BE_CLI=1`: on a Mac, the Tailscale app's program acts as the command-line tool
/// only when TERM or SHLVL is set, or this. Started from Finder or launchd, none is, so it tries
/// to open its window, prints that another one runs, and exits 0. Only Tailscale reads it.
pub(crate) fn command(program: &str) -> Command {
    let mut c = Command::new(program);
    c.env("TAILSCALE_BE_CLI", "1");
    c
}

pub(crate) fn run_cmd(program: &str, args: &[&str]) -> Option<std::process::Output> {
    command(program).args(args).output().ok()
}

/// For a command that may wait for the user: its output goes straight to the terminal, so a link
/// or question it prints is seen. `None` when it couldn't start.
fn run_visible(program: &str, args: &[&str]) -> Option<std::process::ExitStatus> {
    command(program)
        .args(args)
        .stdin(std::process::Stdio::null())
        .status()
        .ok()
}

pub(crate) fn home() -> Option<PathBuf> {
    std::env::var_os("HOME").map(PathBuf::from)
}

pub(crate) fn expand_tilde(input: &str) -> PathBuf {
    match (input.strip_prefix("~/"), home()) {
        (Some(rest), Some(home)) => home.join(rest),
        _ if input == "~" => home().unwrap_or_else(|| PathBuf::from(input)),
        _ => PathBuf::from(input),
    }
}

/// The Tailscale CLI. On a Mac the app's own comes first: a `tailscale` on the PATH (from
/// Homebrew, say) can be older than the app it talks to.
pub(crate) fn tailscale_cli() -> Option<String> {
    let app = "/Applications/Tailscale.app/Contents/MacOS/Tailscale";
    if cfg!(target_os = "macos") && Path::new(app).exists() {
        return Some(app.to_owned());
    }
    if run_cmd("tailscale", &["version"]).is_some_and(|o| o.status.success()) {
        return Some("tailscale".into());
    }
    off_path("tailscale")
}

/// A program missing from the PATH, in the folders it's usually installed in. An app started
/// from Finder, or a service, has a short PATH (`/usr/bin:/bin:/usr/sbin:/sbin`) without them.
fn off_path(name: &str) -> Option<String> {
    let home = home();
    [
        home.as_ref().map(|h| h.join(".local/bin").join(name)),
        home.as_ref().map(|h| h.join(".cargo/bin").join(name)),
        Some(Path::new("/opt/homebrew/bin").join(name)),
        Some(Path::new("/usr/local/bin").join(name)),
    ]
    .into_iter()
    .flatten()
    .find(|p| p.is_file())
    .map(|p| p.to_string_lossy().into_owned())
}

/// Runs the interactive setup on the terminal.
pub fn run(config_path: &Path) -> io::Result<()> {
    let stdin = io::stdin();
    let mut input = stdin.lock();
    let mut out = io::stdout();
    let color = out.is_terminal();
    let mut io = Io {
        input: &mut input,
        out: &mut out,
        color,
    };
    interactive(&mut io, config_path)
}

/// What the pairing QR code holds, and what stands in its way.
#[derive(Debug, Clone)]
pub struct Pairing {
    pub host: String,
    pub name: Option<String>,
    pub link: String,
    /// `(code, sentence)`: `serve_not_ours`, `backend_not_running`.
    pub warnings: Vec<(&'static str, String)>,
}

/// The pairing link for this computer, after checking that `tailscale serve` forwards to the
/// backend and that it runs.
pub fn pairing(config_path: &Path) -> Result<Pairing, crate::control::Fail> {
    let config = read_config(config_path).ok().flatten();
    let listen = config
        .as_ref()
        .map_or_else(crate::default_listen, |c| c.listen);
    let name = config.and_then(|c| c.name);
    let tailscale = probe_tailscale();
    let Some(host) = tailscale.connected().and_then(|t| t.host.clone()) else {
        return Err(crate::control::Fail::new(
            "tailscale_not_ready",
            format!("{} So there's no host to pair with.", tailscale.message()),
        ));
    };
    let mut warnings = Vec::new();
    if !probe_serve(&tailscale, listen).ours {
        warnings.push((
            "serve_not_ours",
            format!(
                "https://{host} doesn't forward to the backend, so the phone can't reach it yet. Run: tailscale serve --bg {}",
                listen.port()
            ),
        ));
    }
    if !backend_answers(listen) {
        warnings.push((
            "backend_not_running",
            format!(
                "The backend isn't running on {listen}, so a scan leads to \"can't reach\". Start it first (setup can install it as a service)."
            ),
        ));
    }
    Ok(Pairing {
        link: pair_url(&host, name.as_deref()),
        host,
        name,
        warnings,
    })
}

/// `pocketfold pair`: the QR code that adds this computer in the app, after checking that
/// `tailscale serve` forwards to the backend. With `link_only`, only the link goes to stdout (for
/// a script) and the checks to stderr.
pub fn pair(config_path: &Path, link_only: bool) -> io::Result<()> {
    let mut input = io::empty();
    let (mut stdout, mut stderr) = (io::stdout(), io::stderr());
    let color = !link_only && stdout.is_terminal();
    let out: &mut dyn Write = if link_only { &mut stderr } else { &mut stdout };
    let mut io = Io {
        input: &mut input,
        out,
        color,
    };
    let p = pairing(config_path).map_err(|f| io::Error::other(f.message))?;
    io.say(&format!("✓ Tailscale is connected as {}.", p.host))?;
    for (_, warning) in &p.warnings {
        io.say(&format!("! {warning}"))?;
    }
    if link_only {
        return writeln!(io::stdout(), "{}", p.link);
    }
    show_pairing(&mut io, &p.host, p.name.as_deref())
}

fn show_pairing(io: &mut Io, host: &str, name: Option<&str>) -> io::Result<()> {
    if let Some(qr) = qr_text(&pair_url(host, name), io.color) {
        io.say("\nIn Pocket on your phone: tap SCAN QR CODE.")?;
        io.say("(The iPhone's Camera app reads it too.)\n")?;
        io.say(&qr)?;
    }
    io.say(&format!("Or enter this host in the app: {host}"))
}

fn interactive(io: &mut Io, config_path: &Path) -> io::Result<()> {
    io.say("Pocket Fold setup")?;
    io.say(
        "This reads herdr's status, Claude Code's folder, `tailscale status` and the git folders in\n\
         your home folder, on this computer.",
    )?;
    io.say("Nothing is sent anywhere, and nothing changes until you say yes.\n")?;

    // The current config, if any.
    let existing_text = std::fs::read_to_string(config_path).ok();
    let existing = match &existing_text {
        Some(text) => match toml::from_str::<Config>(text) {
            Ok(c) => {
                io.say(&format!("Current config, {}:\n", config_path.display()))?;
                io.say(text.trim_end())?;
                io.say("")?;
                Some(c)
            }
            Err(e) => {
                io.say(&format!(
                    "{} exists but can't be read: {e}",
                    config_path.display()
                ))?;
                if !io.yes(
                    "Start from a fresh config (the old one is kept as .bak)?",
                    false,
                )? {
                    return Ok(());
                }
                None
            }
        },
        None => None,
    };
    let mut config = existing.clone().unwrap_or_else(new_config);

    check_herdr(io, &mut config)?;
    check_claude(io, &mut config)?;
    let tailnet = check_tailscale(io)?;
    choose_logins(io, &mut config, tailnet.as_ref())?;
    choose_projects(io, &mut config)?;
    choose_name(io, &mut config, tailnet.as_ref())?;

    // Write the config.
    if let Err(e) = config.validate() {
        io.say(&format!(
            "The config isn't valid: {e}. Nothing was written."
        ))?;
        return Ok(());
    }
    let text = render_config(&config);
    let mut written = false;
    if existing_text.as_deref() == Some(text.as_str()) {
        io.say(&format!("\n{} is unchanged.", config_path.display()))?;
    } else {
        io.say(&format!("\nNew config, {}:\n", config_path.display()))?;
        io.say(text.trim_end())?;
        io.say("")?;
        let question = if existing_text.is_some() {
            "Replace the current config with this? (the old one is kept as config.toml.bak)"
        } else {
            "Write this config?"
        };
        if io.yes(question, existing_text.is_none())? {
            write_private(config_path, &text)?;
            written = true;
            io.say("Written.")?;
        } else {
            io.say("Not written.")?;
            if existing_text.is_none() {
                return Ok(());
            }
        }
    }

    let served = match &tailnet {
        Some(t) => offer_serve(io, t, config.listen)?,
        None => false,
    };
    let service = offer_service(io, config_path, &config)?;
    let running = check_running(io, config_path, config.listen, service, written)?;

    io.say("\nDone.")?;
    match tailnet.and_then(|t| t.host) {
        Some(_) if served && !running => io.say(
            "Once the backend runs, show the code that adds this computer in Pocket: pocketfold pair",
        )?,
        Some(host) if served => {
            show_pairing(io, &host, config.name.as_deref())?;
            io.say(&format!(
                "To check from the phone (Tailscale on), open https://{host}/v0/agents in Safari.\nShow the code again later: pocketfold pair"
            ))?;
        }
        Some(host) => io.say(&format!(
            "The phone can't reach the backend until you run: tailscale serve --bg {}\nThen, in the app, enter this host: {host}",
            config.listen.port()
        ))?,
        None => io.say("In the app, enter this computer's tailnet name (`tailscale status` shows it).")?,
    }
    Ok(())
}

// ---- What setup checks, shared with `check --json` ----

/// How a checked item stands, for an app to show as found / missing / needs you.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ItemState {
    Ok,
    Missing,
    NeedsYou,
}

impl ItemState {
    pub fn code(self) -> &'static str {
        match self {
            Self::Ok => "ok",
            Self::Missing => "missing",
            Self::NeedsYou => "needs_you",
        }
    }

    fn mark(self) -> &'static str {
        match self {
            Self::Ok => "✓",
            _ => "!",
        }
    }
}

/// herdr, as setup sees it.
#[derive(Debug, Clone)]
pub struct HerdrCheck {
    pub state: ItemState,
    pub message: String,
    /// A tip, not a problem.
    pub tip: Option<String>,
    pub cli: Option<String>,
    pub running: bool,
    pub socket: Option<PathBuf>,
    pub socket_is_default: bool,
    pub claude_integration: Option<bool>,
}

/// The herdr command: on the PATH, or where installers put it. An app started from the Dock has
/// a short PATH without `~/.local/bin` or Homebrew's folder.
pub(crate) fn herdr_cli() -> Option<String> {
    if run_cmd("herdr", &["--version"]).is_some() {
        return Some("herdr".into());
    }
    off_path("herdr")
}

pub fn probe_herdr() -> HerdrCheck {
    let Some(cli) = herdr_cli() else {
        return HerdrCheck {
            state: ItemState::Missing,
            message: "herdr isn't installed (looked on the PATH and in ~/.local/bin, ~/.cargo/bin, /opt/homebrew/bin and /usr/local/bin). Install it from https://github.com/herdrdev/herdr; the backend needs it running.".into(),
            tip: None,
            cli: None,
            running: false,
            socket: None,
            socket_is_default: true,
            claude_integration: None,
        };
    };
    let status = run_cmd(&cli, &["status"]);
    let (running, socket) = status
        .map(|o| parse_herdr_status(&String::from_utf8_lossy(&o.stdout)))
        .unwrap_or((false, None));
    let default = herdr_client::HerdrClient::default_path();
    let socket_is_default = socket.is_none() || socket == default;
    // Without it the backend still finds sessions, but herdr's own session ids and statuses are
    // more reliable. It changes Claude Code's hooks, so setup only suggests it.
    let claude_integration = run_cmd(&cli, &["integration", "status"])
        .and_then(|o| claude_integration_installed(&String::from_utf8_lossy(&o.stdout)));
    let (state, message) = if running {
        (ItemState::Ok, "herdr is running.".to_owned())
    } else {
        (
            ItemState::NeedsYou,
            "herdr isn't running. Start it (`herdr`) before the backend; setup can go on without it.".to_owned(),
        )
    };
    HerdrCheck {
        state,
        message,
        tip: (claude_integration == Some(false)).then(|| {
            "herdr's Claude Code integration isn't installed. It gives herdr each session's id and status, which the backend uses when it can. To install it: herdr integration install claude".to_owned()
        }),
        cli: Some(cli),
        running,
        socket,
        socket_is_default,
        claude_integration,
    }
}

/// Claude Code's folder, as setup sees it.
#[derive(Debug, Clone)]
pub struct ClaudeCheck {
    pub state: ItemState,
    pub message: String,
    pub dir: Option<PathBuf>,
    /// `$CLAUDE_CONFIG_DIR`, when it's set and the config doesn't have it: a service won't see it.
    pub unsaved_env_dir: Option<PathBuf>,
}

pub fn probe_claude(config: &Config) -> ClaudeCheck {
    let unsaved_env_dir = std::env::var_os("CLAUDE_CONFIG_DIR")
        .map(PathBuf::from)
        .filter(|d| d.is_absolute() && config.claude_config_dir.is_none());
    let Some(dir) = claude_dir(config) else {
        return ClaudeCheck {
            state: ItemState::Missing,
            message: "HOME isn't set, so Claude Code's folder can't be found.".into(),
            dir: None,
            unsaved_env_dir,
        };
    };
    let (state, message) = if dir.join("projects").is_dir() {
        (
            ItemState::Ok,
            format!("Claude Code's folder: {}", dir.display()),
        )
    } else {
        (
            ItemState::NeedsYou,
            format!(
                "{} has no sessions yet. Install Claude Code, log in and run it once; setup can go on.",
                dir.display()
            ),
        )
    };
    ClaudeCheck {
        state,
        message,
        dir: Some(dir),
        unsaved_env_dir,
    }
}

/// Tailscale, as setup sees it.
#[derive(Debug, Clone)]
pub struct TailscaleCheck {
    pub state: ItemState,
    pub cli: Option<String>,
    /// What `tailscale status` says, if it said anything.
    pub tailnet: Option<Tailnet>,
    /// What stands in the way, most important first, each as a code (for a program) and a
    /// sentence. Empty when all is well. The codes are in docs/cli-json.md.
    pub problems: Vec<(&'static str, String)>,
}

impl TailscaleCheck {
    /// Connected, with the computer's details.
    pub fn connected(&self) -> Option<&Tailnet> {
        self.tailnet.as_ref().filter(|t| t.state == "Running")
    }

    /// The headline: the first problem, or that it's connected.
    pub fn message(&self) -> String {
        match (
            self.problems.first(),
            self.connected().and_then(|t| t.host.as_deref()),
        ) {
            (Some((_, p)), _) => p.clone(),
            (None, Some(host)) => format!("Tailscale is connected as {host}."),
            (None, None) => "Tailscale is connected.".into(),
        }
    }
}

pub fn probe_tailscale() -> TailscaleCheck {
    probe_tailscale_with(tailscale_cli())
}

/// Why Tailscale isn't connected, from its `BackendState`.
fn not_connected(state: &str) -> (&'static str, String) {
    match state {
        "NeedsLogin" => (
            "signed_out",
            "Tailscale is signed out. Sign in (`tailscale up`, or the Tailscale app), then try again.".into(),
        ),
        // On a Mac this is also what a quit Tailscale app answers: its background part keeps
        // answering `Stopped`, so the two can't be told apart.
        "Stopped" if cfg!(target_os = "macos") => (
            "switched_off",
            "Tailscale is off. Open Tailscale and switch it on.".into(),
        ),
        "Stopped" => (
            "switched_off",
            "Tailscale is signed in but switched off. Turn it on with `tailscale up`.".into(),
        ),
        "NeedsMachineAuth" => (
            "needs_machine_approval",
            "This computer waits for an admin to approve it in the Tailscale admin console.".into(),
        ),
        "Starting" => (
            "starting",
            "Tailscale is still connecting; try again in a moment.".into(),
        ),
        other => (
            "not_connected",
            format!("Tailscale isn't connected (state: {other}). Run `tailscale up`, then try again."),
        ),
    }
}

pub(crate) fn probe_tailscale_with(cli: Option<String>) -> TailscaleCheck {
    let fail = |state, cli, code, problem: String| TailscaleCheck {
        state,
        cli,
        tailnet: None,
        problems: vec![(code, problem)],
    };
    let Some(cli) = cli else {
        return fail(
            ItemState::Missing,
            None,
            "not_installed",
            "Tailscale isn't installed (https://tailscale.com/download). The app reaches the backend only through it.".into(),
        );
    };
    let Some(out) = run_cmd(&cli, &["status", "--json"]) else {
        return fail(
            ItemState::NeedsYou,
            Some(cli),
            "unknown",
            "`tailscale status` didn't run.".into(),
        );
    };
    let tailnet = match parse_tailscale_status(&String::from_utf8_lossy(&out.stdout)) {
        Ok(t) => t,
        // It ran but couldn't reach Tailscale's own service (tailscaled, or the app on a Mac).
        Err(_) if !out.status.success() => {
            return fail(
                ItemState::NeedsYou,
                Some(cli),
                "not_running",
                "Tailscale isn't running. Open the Tailscale app, or start tailscaled.".into(),
            );
        }
        Err(_) => {
            let said = String::from_utf8_lossy(&out.stdout);
            let said = said.lines().map(str::trim).find(|l| !l.is_empty());
            return fail(
                ItemState::NeedsYou,
                Some(cli),
                "unknown",
                match said {
                    Some(line) => format!(
                        "Tailscale's tool gave an answer Pocket can't read. It said: {line}"
                    ),
                    None => "Tailscale's tool gave an answer Pocket can't read.".into(),
                },
            );
        }
    };
    let mut problems = Vec::new();
    if tailnet.state != "Running" {
        problems.push(not_connected(&tailnet.state));
    } else {
        if tailnet.host.is_none() {
            problems.push((
                "no_name",
                "Tailscale gives this computer no name; turn on MagicDNS in the admin console."
                    .into(),
            ));
        }
        if tailnet.tagged {
            problems.push(("tagged", "This computer is tagged. `tailscale serve` sends no login for tagged computers, so the backend would refuse every request.".into()));
        }
        if !tailnet.https {
            problems.push(("https_off", "HTTPS certificates are off. Turn them on under DNS in the Tailscale admin console; the app connects over HTTPS only.".into()));
        }
    }
    TailscaleCheck {
        state: if problems.is_empty() {
            ItemState::Ok
        } else {
            ItemState::NeedsYou
        },
        cli: Some(cli),
        tailnet: Some(tailnet),
        problems,
    }
}

/// What `https://<host>/` forwards to now, if Tailscale says.
pub(crate) fn current_serve_target(cli: &str, host: &str) -> Option<String> {
    run_cmd(cli, &["serve", "status", "--json"])
        .and_then(|o| serve_target(&String::from_utf8_lossy(&o.stdout), host))
}

/// The `tailscale serve` rule, as setup sees it.
#[derive(Debug, Clone)]
pub struct ServeCheck {
    pub state: ItemState,
    pub message: String,
    pub target: Option<String>,
    pub ours: bool,
}

pub fn probe_serve(tailscale: &TailscaleCheck, listen: SocketAddr) -> ServeCheck {
    let (Some(cli), Some(host)) = (
        tailscale.cli.as_deref(),
        tailscale.connected().and_then(|t| t.host.as_deref()),
    ) else {
        return ServeCheck {
            state: ItemState::Missing,
            message: "Tailscale isn't ready, so `tailscale serve` can't be checked.".into(),
            target: None,
            ours: false,
        };
    };
    let target = current_serve_target(cli, host);
    let want = serve_target_for(listen);
    let (state, message) = match &target {
        Some(t) if *t == want => (
            ItemState::Ok,
            format!("https://{host} forwards to the backend ({want})."),
        ),
        Some(other) => (
            ItemState::NeedsYou,
            format!("https://{host} forwards to {other} now. Changing it stops that from working."),
        ),
        None => (
            ItemState::Missing,
            format!("https://{host} doesn't forward to the backend yet."),
        ),
    };
    ServeCheck {
        state,
        message,
        ours: target.as_deref() == Some(want.as_str()),
        target,
    }
}

/// The name setup suggests: the config's, or the first part of the tailnet name.
pub fn suggested_name(config: Option<&Config>, tailnet: Option<&Tailnet>) -> Option<String> {
    config.and_then(|c| c.name.clone()).or_else(|| {
        tailnet
            .and_then(|t| t.host.as_deref())
            .and_then(|h| h.split('.').next())
            .filter(|n| crate::valid_name(n))
            .map(str::to_owned)
    })
}

/// The folders setup offers for starting sessions, most recently used first. `stay_out`: don't
/// look inside the folders macOS guards ([`GUARDED_FOLDERS`]), for a program that mustn't set off
/// macOS's "would like to access" question; folders there that Claude Code ran in are still
/// listed, as its transcripts record them, without checking that they still exist.
pub fn offered_folders(config: &Config, stay_out: bool) -> Vec<(PathBuf, SystemTime)> {
    match home() {
        Some(home) => {
            let projects_dir = claude_dir(config).map(|d| d.join("projects"));
            let here = std::env::current_dir().ok();
            let guarded: Vec<PathBuf> = if stay_out {
                GUARDED_FOLDERS.iter().map(|f| home.join(f)).collect()
            } else {
                Vec::new()
            };
            recent_folders(&home, projects_dir.as_deref(), here.as_deref(), &guarded)
        }
        None => Vec::new(),
    }
}

/// Folders in the home folder that macOS asks the user about before a program may look inside.
pub const GUARDED_FOLDERS: [&str; 6] = [
    "Desktop",
    "Documents",
    "Downloads",
    "Pictures",
    "Movies",
    "Music",
];

/// A config with the defaults, for a computer that has none yet.
pub fn new_config() -> Config {
    Config {
        listen: crate::default_listen(),
        allowed_logins: Vec::new(),
        projects: BTreeMap::new(),
        quest_tools_listen: crate::default_quest_tools_listen(),
        herdr_socket: None,
        claude_config_dir: None,
        name: None,
    }
}

fn check_herdr(io: &mut Io, config: &mut Config) -> io::Result<()> {
    let herdr = probe_herdr();
    io.say(&format!("{} {}", herdr.state.mark(), herdr.message))?;
    if let Some(tip) = &herdr.tip {
        io.say(&format!("  Tip: {tip}"))?;
    }
    if let Some(socket) = herdr.socket
        && !herdr.socket_is_default
        && config.herdr_socket.as_ref() != Some(&socket)
    {
        io.say(&format!(
            "  Its socket is {}, not the default.",
            socket.display()
        ))?;
        if io.yes("  Use that socket?", true)? {
            config.herdr_socket = Some(socket);
        }
    }
    Ok(())
}

/// Claude Code's folder: from the config, `$CLAUDE_CONFIG_DIR`, or `~/.claude`.
fn claude_dir(config: &Config) -> Option<PathBuf> {
    config
        .claude_config_dir
        .clone()
        .or_else(|| std::env::var_os("CLAUDE_CONFIG_DIR").map(PathBuf::from))
        .or_else(|| home().map(|h| h.join(".claude")))
}

fn check_claude(io: &mut Io, config: &mut Config) -> io::Result<()> {
    let claude = probe_claude(config);
    io.say(&format!("{} {}", claude.state.mark(), claude.message))?;
    // A service doesn't see the shell's CLAUDE_CONFIG_DIR, so keep it in the config.
    if let Some(env_dir) = claude.unsaved_env_dir {
        io.say("  CLAUDE_CONFIG_DIR is set in this shell; a service won't see it.")?;
        if io.yes("  Save it in the config?", true)? {
            config.claude_config_dir = Some(env_dir);
        }
    }
    Ok(())
}

/// Prints what Tailscale says; the tailnet when it's connected.
fn check_tailscale(io: &mut Io) -> io::Result<Option<Tailnet>> {
    let tailscale = probe_tailscale();
    if let Some(host) = tailscale.connected().and_then(|t| t.host.as_deref()) {
        io.say(&format!("✓ Tailscale is connected as {host}."))?;
    }
    for (_, problem) in &tailscale.problems {
        io.say(&format!("! {problem}"))?;
    }
    Ok(tailscale.connected().cloned())
}

fn choose_logins(io: &mut Io, config: &mut Config, tailnet: Option<&Tailnet>) -> io::Result<()> {
    io.say("\nWho may use Pocket on this computer (Tailscale accounts):")?;
    if !config.allowed_logins.is_empty() {
        let current = config.allowed_logins.clone();
        for login in current {
            if !io.yes(&format!("  Keep {login}?"), true)? {
                config.allowed_logins.retain(|l| l != &login);
            }
        }
    }
    if let Some(t) = tailnet
        && let Some(login) = &t.login
        && !config.allowed_logins.contains(login)
    {
        io.say(&format!(
            "  This computer is on Tailscale as {login}{}.\n  \
             The iPhone's Tailscale app must be logged in with an account you allow here.",
            t.name()
                .map(|n| format!(", tailnet {n}"))
                .unwrap_or_default()
        ))?;
        if io.yes(&format!("  Allow {login}?"), true)? {
            config.allowed_logins.push(login.clone());
        }
    }
    loop {
        let prompt = if config.allowed_logins.is_empty() {
            "  Type a Tailscale account to allow (at least one is needed): "
        } else {
            "  Another account to allow (Enter to go on): "
        };
        let Some(login) = io.line(prompt)? else {
            return Err(stopped());
        };
        if login.is_empty() {
            if config.allowed_logins.is_empty() {
                continue;
            }
            return Ok(());
        }
        if !config.allowed_logins.contains(&login) {
            config.allowed_logins.push(login);
        }
    }
}

fn choose_name(io: &mut Io, config: &mut Config, tailnet: Option<&Tailnet>) -> io::Result<()> {
    let suggested = suggested_name(Some(config), tailnet);
    io.say("\nThis computer's name in the app, to tell your computers apart:")?;
    loop {
        let prompt = match &suggested {
            Some(s) => format!("  Name [{s}]: "),
            None => "  Name (Enter to skip): ".to_owned(),
        };
        let Some(input) = io.line(&prompt)? else {
            return Err(stopped());
        };
        if input.is_empty() {
            config.name = suggested;
            return Ok(());
        }
        if crate::valid_name(&input) {
            config.name = Some(input);
            return Ok(());
        }
        io.say(&format!(
            "  Up to {} characters, please.",
            crate::MAX_NAME_CHARS
        ))?;
    }
}

fn choose_projects(io: &mut Io, config: &mut Config) -> io::Result<()> {
    io.say(
        "\nStarting sessions from the phone:\n  \
         Pocket shows every Claude Code session in herdr on this computer. Here you choose the\n  \
         folders where the phone may also start new sessions (always in manual mode). Leave it\n  \
         empty and you can only follow and answer.",
    )?;
    let current = config.projects.clone();
    for (key, path) in current {
        if !io.yes(&format!("  Keep {key} = {}?", path.display()), true)? {
            config.projects.remove(&key);
        }
    }
    let found: Vec<(PathBuf, SystemTime)> = offered_folders(config, false)
        .into_iter()
        .filter(|(p, _)| !config.projects.values().any(|q| q == p))
        .collect();
    let now = SystemTime::now();
    let list = |io: &mut Io, range: std::ops::Range<usize>| -> io::Result<()> {
        let width = found.iter().map(|(p, _)| tilde(p).chars().count()).max();
        for (i, (path, when)) in found.iter().enumerate().take(range.end).skip(range.start) {
            io.say(&format!(
                "  {:>3}  {:<w$}  {}",
                i + 1,
                tilde(path),
                ago(now, *when),
                w = width.unwrap_or(0)
            ))?;
        }
        Ok(())
    };
    let shown = found.len().min(MAX_SUGGESTIONS);
    if !found.is_empty() {
        io.say("  Folders you worked in lately (Claude Code sessions and git):")?;
        list(io, 0..shown)?;
        if found.len() > shown {
            io.say(&format!(
                "       (and {} more: type m to see them, or a path)",
                found.len() - shown
            ))?;
        }
    }
    io.say(&format!(
        "  Type {}a path (~ works{}).",
        if found.is_empty() { "" } else { "numbers, or " },
        if cfg!(target_os = "macos") {
            "; you can also drag a folder from Finder into this window"
        } else {
            ""
        }
    ))?;
    let mut added = false;
    loop {
        let prompt = if added {
            "  Add another (Enter when you're done): "
        } else {
            "  Add a folder (Enter to go on): "
        };
        let Some(input) = io.line(prompt)? else {
            return Err(stopped());
        };
        if input.is_empty() {
            return Ok(());
        }
        if input.eq_ignore_ascii_case("m") && found.len() > shown {
            list(io, shown..found.len())?;
            continue;
        }
        // One or more numbers from the list, e.g. `1 4 7`.
        let picks: Option<Vec<usize>> = input
            .split(|c: char| c == ',' || c.is_whitespace())
            .filter(|w| !w.is_empty())
            .map(|w| w.parse().ok())
            .collect();
        if let Some(picks) = picks {
            for n in picks {
                match n.checked_sub(1).and_then(|i| found.get(i)) {
                    Some((path, _)) => added |= add_project(io, config, path.clone(), false)?,
                    None => io.say(&format!("  No folder has the number {n}."))?,
                }
            }
            continue;
        }
        match expand_tilde(&clean_path_input(&input)).canonicalize() {
            Ok(path) if path.is_dir() => added |= add_project(io, config, path, true)?,
            _ => io.say("  That isn't a folder.")?,
        }
    }
}

/// How many folders setup lists to pick from; `m` shows the rest.
const MAX_SUGGESTIONS: usize = 10;

/// Adds a folder under a free name; asks for the name when `ask`. Returns whether it was added.
fn add_project(io: &mut Io, config: &mut Config, path: PathBuf, ask: bool) -> io::Result<bool> {
    if let Some((key, _)) = config.projects.iter().find(|(_, p)| **p == path) {
        io.say(&format!("  Already there, as {key}."))?;
        return Ok(false);
    }
    let key = free_key(&config.projects, &path);
    let name = if ask {
        let Some(name) = io.line(&format!("  Name it [{key}]: "))? else {
            return Err(stopped());
        };
        if name.is_empty() { key } else { name }
    } else {
        key
    };
    if !valid_key(&name) || config.projects.contains_key(&name) {
        io.say("  Names are letters, digits, `.`, `_` or `-`, and unique.")?;
        return Ok(false);
    }
    io.say(&format!("  Added {name} ({}).", tilde(&path)))?;
    config.projects.insert(name, path);
    Ok(true)
}

/// A project key not in use yet, from the folder's name.
pub(crate) fn free_key(projects: &BTreeMap<String, PathBuf>, path: &Path) -> String {
    let mut key = project_key(path);
    while projects.contains_key(&key) {
        key.push_str("-2");
    }
    key
}

/// Project keys are letters, digits, `.`, `_` and `-`.
pub(crate) fn valid_key(key: &str) -> bool {
    !key.is_empty()
        && key
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'))
}

/// Git folders one or two levels under `home` (`~/app`, `~/code/app`), sorted. Hidden folders
/// and `~/Library` are skipped.
pub fn find_repos(home: &Path, guarded: &[PathBuf]) -> Vec<PathBuf> {
    fn dirs(dir: &Path) -> Vec<PathBuf> {
        let Ok(entries) = std::fs::read_dir(dir) else {
            return Vec::new();
        };
        entries
            .flatten()
            .filter(|e| e.file_type().is_ok_and(|t| t.is_dir()))
            .filter(|e| !e.file_name().to_string_lossy().starts_with('.'))
            .map(|e| e.path())
            .collect()
    }
    let mut repos = Vec::new();
    for dir in dirs(home) {
        if dir.file_name().is_some_and(|n| n == "Library") || guarded.contains(&dir) {
            continue;
        }
        if dir.join(".git").exists() {
            repos.push(dir);
        } else {
            repos.extend(dirs(&dir).into_iter().filter(|d| d.join(".git").exists()));
        }
    }
    repos.sort();
    repos
}

/// Folders to offer, most recently worked in first: where Claude Code ran (the newest transcript
/// under `projects_dir`), the git folders [`find_repos`] finds, and `here` if it's a git folder.
/// A git folder's time is when its index last changed (a commit, an add, a checkout). Folders
/// that no longer exist, hidden ones (Claude's worktrees in `.claude/worktrees`) and the home
/// folder itself are left out.
pub fn recent_folders(
    home: &Path,
    projects_dir: Option<&Path>,
    here: Option<&Path>,
    guarded: &[PathBuf],
) -> Vec<(PathBuf, SystemTime)> {
    let mut times: HashMap<PathBuf, SystemTime> = HashMap::new();
    let raw_home = home;
    let home = home.canonicalize().unwrap_or_else(|_| home.to_path_buf());
    let mut note = |path: &Path, when: SystemTime| {
        let inside_guarded = guarded.iter().any(|g| path.starts_with(g));
        if inside_guarded {
            // Taken as recorded: looking would set off macOS's question.
            let hidden = path.strip_prefix(raw_home).map_or(true, |rest| {
                rest.components()
                    .any(|c| c.as_os_str().to_string_lossy().starts_with('.'))
            });
            if !hidden && !guarded.iter().any(|g| path == g) {
                let t = times.entry(path.to_path_buf()).or_insert(when);
                *t = (*t).max(when);
            }
            return;
        }
        let Ok(path) = path.canonicalize() else {
            return;
        };
        let hidden = path
            .strip_prefix(&home)
            .unwrap_or(&path)
            .components()
            .any(|c| c.as_os_str().to_string_lossy().starts_with('.'));
        if hidden || !path.is_dir() || path == home {
            return;
        }
        let t = times.entry(path).or_insert(when);
        *t = (*t).max(when);
    };
    for (cwd, when) in projects_dir.map(claude_folders).unwrap_or_default() {
        note(&cwd, when);
    }
    let git_time = |dir: &Path| {
        let git = dir.join(".git");
        std::fs::metadata(git.join("index"))
            .or_else(|_| std::fs::metadata(&git))
            .and_then(|m| m.modified())
            .unwrap_or(SystemTime::UNIX_EPOCH)
    };
    for dir in here
        .filter(|d| !guarded.iter().any(|g| d.starts_with(g)))
        .filter(|d| d.join(".git").exists())
        .map(Path::to_path_buf)
        .into_iter()
        .chain(find_repos(&home, guarded))
    {
        note(&dir, git_time(&dir));
    }
    let mut found: Vec<_> = times.into_iter().collect();
    found.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    found
}

/// The folders Claude Code ran in, with each one's newest transcript time. The folder names under
/// `projects/` can't be turned back into paths (`/` and `-` both become `-`), so the path comes
/// from the `cwd` the newest transcript records.
fn claude_folders(projects_dir: &Path) -> Vec<(PathBuf, SystemTime)> {
    let Ok(entries) = std::fs::read_dir(projects_dir) else {
        return Vec::new();
    };
    entries
        .flatten()
        .filter_map(|project| {
            let newest = std::fs::read_dir(project.path())
                .ok()?
                .flatten()
                .filter(|f| f.path().extension().is_some_and(|e| e == "jsonl"))
                .filter_map(|f| Some((f.metadata().ok()?.modified().ok()?, f.path())))
                .max()?;
            let file = std::fs::File::open(&newest.1).ok()?;
            let cwd = io::BufReader::new(file)
                .lines()
                .take(50)
                .map_while(Result::ok)
                .find_map(|line| {
                    let v: Value = serde_json::from_str(&line).ok()?;
                    v["cwd"].as_str().map(PathBuf::from)
                })?;
            Some((cwd, newest.0))
        })
        .collect()
}

/// How long ago, roughly: "just now", "5 minutes ago", "yesterday", "3 weeks ago".
pub fn ago(now: SystemTime, then: SystemTime) -> String {
    let secs = now.duration_since(then).map_or(0, |d| d.as_secs());
    let (n, unit) = match secs {
        0..60 => return "just now".to_owned(),
        60..3_600 => (secs / 60, "minute"),
        3_600..86_400 => (secs / 3_600, "hour"),
        86_400..172_800 => return "yesterday".to_owned(),
        172_800..1_209_600 => (secs / 86_400, "day"),
        1_209_600..5_184_000 => (secs / 604_800, "week"),
        5_184_000..31_536_000 => (secs / 2_592_000, "month"),
        _ => (secs / 31_536_000, "year"),
    };
    format!("{n} {unit}{} ago", if n == 1 { "" } else { "s" })
}

/// A path as typed, pasted or dragged into the terminal: without surrounding quotes, and with
/// the shell escapes Terminal adds (`My\ App`) undone.
pub fn clean_path_input(input: &str) -> String {
    let s = input.trim();
    for q in ['\'', '"'] {
        if let Some(inner) = s.strip_prefix(q).and_then(|r| r.strip_suffix(q)) {
            return inner.to_owned();
        }
    }
    let mut out = String::with_capacity(s.len());
    let mut chars = s.chars();
    while let Some(c) = chars.next() {
        match c {
            '\\' => out.extend(chars.next()),
            c => out.push(c),
        }
    }
    out
}

/// A path with the home folder shown as `~`.
pub(crate) fn tilde(path: &Path) -> String {
    match home().and_then(|h| path.strip_prefix(h).ok().map(Path::to_path_buf)) {
        Some(rest) => format!("~/{}", rest.display()),
        None => path.display().to_string(),
    }
}

/// Offers `tailscale serve`. Returns whether the tailnet name forwards to the backend now.
fn offer_serve(io: &mut Io, tailnet: &Tailnet, listen: SocketAddr) -> io::Result<bool> {
    let Some(host) = &tailnet.host else {
        return Ok(false);
    };
    let Some(cli) = tailscale_cli() else {
        return Ok(false);
    };
    let want = serve_target_for(listen);
    let current = run_cmd(&cli, &["serve", "status", "--json"])
        .and_then(|o| serve_target(&String::from_utf8_lossy(&o.stdout), host));
    io.say("\nTailscale serve:")?;
    if current.as_deref() == Some(want.as_str()) {
        io.say(&format!("✓ https://{host} already forwards to {want}."))?;
        return Ok(true);
    }
    io.say(&format!(
        "  `tailscale serve --bg {port}` makes https://{host} forward to the backend.\n  \
         Only devices on your tailnet can reach it. Setup never uses `tailscale funnel`,\n  \
         which would put it on the public internet; don't use funnel for this.",
        port = listen.port()
    ))?;
    let question = match &current {
        Some(other) => {
            io.say(&format!(
                "! https://{host} forwards to {other} now. Changing it stops that from working."
            ))?;
            "  Replace it with the backend?"
        }
        None => "  Run it now?",
    };
    if !io.yes(question, current.is_none())? {
        io.say(&format!(
            "  Skipped. Later: tailscale serve --bg {}",
            listen.port()
        ))?;
        return Ok(false);
    }
    let port = listen.port().to_string();
    if !tailnet.serve_allowed {
        io.say(
            "  Serve isn't turned on for your tailnet yet. Tailscale prints a link below: open it in a\n  \
             browser, approve, and setup goes on by itself. (Ctrl-C stops setup; the config is saved.)",
        )?;
    }
    io.say(&format!("  Running tailscale serve --bg {port} …"))?;
    io.out.flush()?;
    match run_visible(&cli, &["serve", "--bg", &port]) {
        Some(status) if status.success() => io.say("✓ Done.").map(|()| true),
        Some(_) => {
            io.say("! It failed (see above).")?;
            if cfg!(target_os = "linux") {
                io.say("  On Linux, serve needs root unless you are the operator: sudo tailscale set --operator=$USER")?;
            }
            Ok(false)
        }
        None => io.say("! tailscale didn't run.").map(|()| false),
    }
}

/// Offers to install the service. Returns whether it's installed now.
fn offer_service(io: &mut Io, config_path: &Path, config: &Config) -> io::Result<bool> {
    let Some((file, text, exe)) = crate::control::service_plan(config_path) else {
        return Ok(false);
    };
    io.say("\nAlways on:")?;
    if std::fs::read_to_string(&file).ok().as_deref() == Some(text.as_str()) {
        io.say(&format!("✓ The service is installed ({}).", file.display()))?;
        if service_running() {
            return Ok(true);
        }
        // Installed but stopped: start it, by the same steps as installing.
        return match crate::control::install_service(config_path, config, None) {
            Ok(_) => {
                io.say("✓ Started it.")?;
                Ok(true)
            }
            Err(fail) => {
                io.say(&format!(
                    "! It's stopped, and starting it failed: {}",
                    fail.message
                ))?;
                Ok(false)
            }
        };
    }
    io.say(&format!(
        "  A {} starts the backend when you log in and restarts it if it stops.\n  \
         It runs {}.",
        if cfg!(target_os = "macos") {
            "launchd agent"
        } else {
            "systemd user service"
        },
        exe.display()
    ))?;
    // Said before the question, so it can be answered with that in mind.
    if let Some(warning) = crate::control::build_folder_warning(&exe) {
        io.say(&format!("! {warning}"))?;
    }
    if !io.yes(
        "  Install it? Without it, you start the backend yourself and keep its terminal open.",
        true,
    )? {
        return Ok(false);
    }
    match crate::control::install_service(config_path, config, None) {
        Ok(installed) => {
            io.say(&format!("✓ Installed: {}", installed.file.display()))?;
            io.say(&format!(
                "  Log: {}. Check, stop or start it: pocketfold status, stop, start",
                log_hint()
            ))?;
            Ok(true)
        }
        Err(fail) => {
            io.say(&format!("! {}", fail.message))?;
            Ok(false)
        }
    }
}

/// Ends setup with whether the backend runs. If it doesn't, says how to start it and waits; if
/// the config just changed, restarts the service so it reads it.
fn check_running(
    io: &mut Io,
    config_path: &Path,
    listen: SocketAddr,
    service: bool,
    written: bool,
) -> io::Result<bool> {
    let pause = std::time::Duration::from_millis(500);
    // Polls for a few seconds: a service just started or restarted needs a moment.
    let answers = |tries: u32| {
        (0..tries).any(|i| {
            if i > 0 {
                std::thread::sleep(pause);
            }
            backend_answers(listen)
        })
    };
    io.say("\nThe backend:")?;
    if written && service && answers(1) {
        io.say("  Restarting the service, so it reads the new config …")?;
        io.out.flush()?;
        restart_service(io)?;
    }
    let mut tries = if service { 20 } else { 1 };
    loop {
        if answers(tries) {
            if service {
                io.say(if starts_at_login() == Some(false) {
                    "✓ The backend is running (as a service that doesn't start when you log in)."
                } else {
                    "✓ The backend is running (and starts when you log in)."
                })?;
            } else {
                io.say("✓ The backend is running. It isn't a service, so it stops when its terminal closes or you log out.")?;
                if written {
                    io.say("  Restart it, so it reads the new config.")?;
                }
            }
            return Ok(true);
        }
        if service {
            io.say(&format!(
                "! The backend isn't running, though the service is installed. Its log: {}",
                log_hint()
            ))?;
            return Ok(false);
        }
        io.say(&format!(
            "! The backend isn't running yet. Start it in another terminal, and leave that terminal open:\n    pocketfold run --config {}",
            config_path.display()
        ))?;
        match io.line("  Press Enter once it runs, or type s to skip: ")? {
            Some(answer) if answer.is_empty() => tries = 10,
            _ => {
                io.say("  Skipped: the phone can't reach this computer until the backend runs.")?;
                return Ok(false);
            }
        }
    }
}

pub(crate) fn restart_service(io: &mut Io) -> io::Result<bool> {
    if cfg!(target_os = "macos") {
        let uid = run_cmd("id", &["-u"])
            .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_owned())
            .unwrap_or_default();
        report(
            io,
            run_cmd(
                "launchctl",
                &["kickstart", "-k", &format!("gui/{uid}/{LAUNCHD_LABEL}")],
            ),
        )
    } else {
        report(
            io,
            run_cmd("systemctl", &["--user", "restart", SYSTEMD_UNIT]),
        )
    }
}

/// Where the service's log is.
pub(crate) fn log_hint() -> &'static str {
    if cfg!(target_os = "macos") {
        "~/Library/Logs/pocketfold.log"
    } else {
        "journalctl --user -u pocketfold"
    }
}

/// Whether the service setup installs is loaded and running now.
pub(crate) fn service_running() -> bool {
    if cfg!(target_os = "macos") {
        let uid = run_cmd("id", &["-u"])
            .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_owned())
            .unwrap_or_default();
        run_cmd(
            "launchctl",
            &["print", &format!("gui/{uid}/{LAUNCHD_LABEL}")],
        )
        .is_some_and(|o| o.status.success())
    } else {
        run_cmd(
            "systemctl",
            &["--user", "is-active", "--quiet", SYSTEMD_UNIT],
        )
        .is_some_and(|o| o.status.success())
    }
}

/// The service's file, where setup installs it: where launchd and systemd look. On macOS, the
/// file of a service that starts at login.
pub(crate) fn service_file(home: &Path) -> PathBuf {
    if cfg!(target_os = "macos") {
        home.join(format!("Library/LaunchAgents/{LAUNCHD_LABEL}.plist"))
    } else {
        home.join(".config/systemd/user").join(SYSTEMD_UNIT)
    }
}

/// macOS: where the service's file is kept while it doesn't start at login. launchd loads every
/// file in `~/Library/LaunchAgents` at login, and `KeepAlive` starts a job as soon as it's loaded,
/// so leaving out `RunAtLoad` isn't enough: the file has to be somewhere launchd doesn't look.
/// `start` loads it from here (`launchctl bootstrap` takes any path).
pub(crate) fn parked_service_file(home: &Path) -> PathBuf {
    home.join(format!(
        "Library/Application Support/pocketfold/{LAUNCHD_LABEL}.plist"
    ))
}

/// The installed service's file, wherever it is.
pub(crate) fn installed_service_file(home: &Path) -> Option<PathBuf> {
    let at_login = service_file(home);
    let parked = parked_service_file(home);
    if at_login.exists() {
        Some(at_login)
    } else if cfg!(target_os = "macos") && parked.exists() {
        Some(parked)
    } else {
        None
    }
}

/// Whether the installed service starts at login; `None` without one. On macOS, where its file
/// is; on Linux, whether systemd has it enabled. A service from before this setting existed
/// starts at login.
pub(crate) fn starts_at_login() -> Option<bool> {
    let home = home()?;
    let file = installed_service_file(&home)?;
    Some(if cfg!(target_os = "macos") {
        file == service_file(&home)
    } else {
        run_cmd("systemctl", &["--user", "is-enabled", SYSTEMD_UNIT])
            .is_some_and(|o| String::from_utf8_lossy(&o.stdout).trim() == "enabled")
    })
}

pub(crate) fn port_owner_hint(port: u16) -> String {
    if cfg!(target_os = "macos") {
        format!("lsof -nP -iTCP:{port} -sTCP:LISTEN")
    } else {
        format!("ss -ltnp 'sport = :{port}'")
    }
}

pub(crate) fn report(io: &mut Io, out: Option<std::process::Output>) -> io::Result<bool> {
    match out {
        Some(o) if o.status.success() => Ok(true),
        Some(o) => {
            io.say(&format!(
                "! It failed: {}",
                String::from_utf8_lossy(&o.stderr).trim()
            ))?;
            Ok(false)
        }
        None => {
            io.say("! The service manager didn't run.")?;
            Ok(false)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const STATUS: &str = r#"{
      "BackendState": "Running",
      "CertDomains": ["box.tail1234.ts.net"],
      "Self": {"DNSName": "box.tail1234.ts.net.", "UserID": 123, "Tags": null,
               "CapMap": {"https": null, "https://tailscale.com/cap/ssh": null}},
      "User": {"123": {"ID": 123, "LoginName": "you@example.com", "DisplayName": "You"}}
    }"#;

    #[test]
    fn tailscale_status() {
        let t = parse_tailscale_status(STATUS).expect("parse");
        assert_eq!(
            t,
            Tailnet {
                state: "Running".into(),
                login: Some("you@example.com".into()),
                host: Some("box.tail1234.ts.net".into()),
                tagged: false,
                https: true,
                serve_allowed: true,
            }
        );
        assert_eq!(t.name(), Some("tail1234"));
        let tagged = r#"{"BackendState": "Running", "Self": {"DNSName": "x.ts.net.", "UserID": 9, "Tags": ["tag:server"]}, "User": {}}"#;
        let t = parse_tailscale_status(tagged).expect("parse");
        assert!(t.tagged && !t.https && t.login.is_none());
        assert!(
            !t.serve_allowed,
            "a new tailnet: serve would wait for approval"
        );
        let older = r#"{"BackendState": "Running", "Self": {"Capabilities": ["https"]}}"#;
        assert!(parse_tailscale_status(older).expect("parse").serve_allowed);
        let stopped =
            parse_tailscale_status(r#"{"BackendState": "Stopped", "Self": {}}"#).expect("parse");
        assert_eq!(stopped.state, "Stopped");
        assert_eq!(stopped.host, None);
        assert!(parse_tailscale_status("not json").is_err());
    }

    #[test]
    fn tailscale_serve_status() {
        let json = r#"{"TCP": {"443": {"HTTPS": true}, "3443": {"HTTPS": true}},
          "Web": {"box.ts.net:3443": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:3050"}}},
                  "box.ts.net:443": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:8742"}}}}}"#;
        assert_eq!(
            serve_target(json, "box.ts.net").as_deref(),
            Some("http://127.0.0.1:8742")
        );
        assert_eq!(serve_target(json, "other.ts.net"), None);
        assert_eq!(serve_target("{}", "box.ts.net"), None);
        assert_eq!(
            serve_target_for("127.0.0.1:8742".parse().expect("addr")),
            "http://127.0.0.1:8742"
        );
    }

    #[test]
    fn only_our_serve_rule() {
        let ours = r#"{"TCP": {"443": {"HTTPS": true}},
          "Web": {"box.ts.net:443": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:8742"}}}}}"#;
        assert!(serve_only_ours(ours, "box.ts.net"));
        let more_ports = r#"{"TCP": {"443": {"HTTPS": true}, "3443": {"HTTPS": true}},
          "Web": {"box.ts.net:3443": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:3050"}}},
                  "box.ts.net:443": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:8742"}}}}}"#;
        assert!(!serve_only_ours(more_ports, "box.ts.net"));
        let more_paths = r#"{"TCP": {"443": {"HTTPS": true}},
          "Web": {"box.ts.net:443": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:8742"}, "/x": {"Path": "/srv"}}}}}"#;
        assert!(!serve_only_ours(more_paths, "box.ts.net"));
        let funnel = r#"{"TCP": {"443": {"HTTPS": true}}, "AllowFunnel": {"box.ts.net:443": true},
          "Web": {"box.ts.net:443": {"Handlers": {"/": {"Proxy": "http://127.0.0.1:8742"}}}}}"#;
        assert!(!serve_only_ours(funnel, "box.ts.net"));
        assert!(!serve_only_ours("{}", "box.ts.net"));
    }

    #[test]
    fn herdr_status() {
        let text = "client:\n  version: 0.9.1\n\nserver:\n  status: running\n  socket: /home/u/.config/herdr/herdr.sock\n\nupdate:\n  restart_needed: no\n";
        assert_eq!(
            parse_herdr_status(text),
            (true, Some("/home/u/.config/herdr/herdr.sock".into()))
        );
        assert_eq!(
            parse_herdr_status("server:\n  status: not running\n"),
            (false, None)
        );
    }

    #[test]
    fn herdr_integration_status() {
        let text = "pi: current (v9) (/h/.pi/x.ts)\nclaude: current (v10) (/h/.claude/hooks/herdr-agent-state.sh)\n";
        assert_eq!(claude_integration_installed(text), Some(true));
        assert_eq!(
            claude_integration_installed("claude: not installed (/Users/u/.claude/hooks/x.sh)\n"),
            Some(false)
        );
        assert_eq!(claude_integration_installed("pi: current\n"), None);
    }

    #[test]
    fn config_round_trip() {
        let config = Config {
            listen: crate::default_listen(),
            allowed_logins: vec!["you@example.com".into(), "a \"quoted\" one".into()],
            projects: [
                ("my-app".to_owned(), PathBuf::from("/home/you/code/my app")),
                ("x.y_z".to_owned(), PathBuf::from("/srv/x")),
            ]
            .into(),
            quest_tools_listen: crate::default_quest_tools_listen(),
            herdr_socket: Some("/home/you/.config/herdr/sessions/w/herdr.sock".into()),
            claude_config_dir: None,
            name: Some("Mac \"mini\"".into()),
        };
        let text = render_config(&config);
        assert!(!text.contains("quest_tools_listen"), "defaults stay out");
        assert!(!text.contains("claude_config_dir"));
        let back: Config = toml::from_str(&text).expect("parse");
        back.validate().expect("valid");
        assert_eq!(back.listen, config.listen);
        assert_eq!(back.allowed_logins, config.allowed_logins);
        assert_eq!(back.projects, config.projects);
        assert_eq!(back.herdr_socket, config.herdr_socket);
        assert_eq!(back.claude_config_dir, None);
        assert_eq!(back.name, config.name);
        assert_eq!(render_config(&back), text, "stable when run again");

        let custom = Config {
            quest_tools_listen: "127.0.0.1:9000".parse().expect("addr"),
            ..back
        };
        let back: Config = toml::from_str(&render_config(&custom)).expect("parse");
        assert_eq!(back.quest_tools_listen.port(), 9000);
    }

    #[test]
    fn writes_private_files_and_keeps_a_backup() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("pocketfold/config.toml");
        write_private(&path, "one").expect("write");
        write_private(&path, "two").expect("write");
        assert_eq!(std::fs::read_to_string(&path).expect("read"), "two");
        assert_eq!(
            std::fs::read_to_string(path.with_extension("toml.bak")).expect("read"),
            "one"
        );
        let mode = |p: &Path| std::fs::metadata(p).expect("meta").permissions().mode() & 0o777;
        assert_eq!(mode(&path), 0o600);
        assert_eq!(mode(path.parent().expect("dir")), 0o700);
    }

    #[test]
    fn keys_and_services() {
        assert_eq!(project_key(Path::new("/home/u/My App!")), "My-App-");
        assert_eq!(project_key(Path::new("/")), "project");
        assert_eq!(
            service_exe(Path::new(
                "/opt/homebrew/Cellar/pocketfold/0.1.0/bin/pocketfold"
            )),
            PathBuf::from("/opt/homebrew/bin/pocketfold")
        );
        assert_eq!(
            service_exe(Path::new("/home/u/.local/bin/pocketfold")),
            PathBuf::from("/home/u/.local/bin/pocketfold")
        );
        let unit = systemd_unit(
            Path::new("/home/u/.local/bin/pocketfold"),
            Path::new("/home/u/my config/config.toml"),
        );
        assert!(unit.contains(
            "ExecStart=/home/u/.local/bin/pocketfold run --config \"/home/u/my config/config.toml\"\n"
        ));
        let plist = launchd_plist(
            Path::new("/opt/homebrew/bin/pocketfold"),
            Path::new("/Users/u/a&b/config.toml"),
            Path::new("/Users/u/Library/Logs/pocketfold.log"),
        );
        assert!(plist.contains("<string>/Users/u/a&amp;b/config.toml</string>"));
        assert!(plist.contains(LAUNCHD_LABEL));
    }

    #[test]
    fn closed_input_stops() {
        let mut input: &[u8] = b"";
        let mut out = Vec::new();
        let mut io = Io {
            input: &mut input,
            out: &mut out,
            color: false,
        };
        assert!(io.yes("Go?", true).is_err());
        let mut input: &[u8] = b"maybe\ny\n";
        let mut io = Io {
            input: &mut input,
            out: &mut out,
            color: false,
        };
        assert!(io.yes("Go?", false).expect("io"));
    }

    #[test]
    fn folders_most_recent_first() {
        use std::time::Duration;
        let home = tempfile::tempdir().expect("tempdir");
        let h = home.path().canonicalize().expect("canonical");
        let now = SystemTime::now();
        let days = |n: u64| now - Duration::from_secs(n * 86_400);
        let touch = |path: &Path, when: SystemTime| {
            std::fs::create_dir_all(path.parent().expect("parent")).expect("mkdir");
            std::fs::write(path, "").expect("write");
            std::fs::File::options()
                .write(true)
                .open(path)
                .and_then(|f| f.set_modified(when))
                .expect("set time");
        };
        // Git folders: an old work repo, a recent one, and one Claude also ran in.
        touch(&h.join("work/old/.git/index"), days(400));
        touch(&h.join("code/fresh/.git/index"), days(3));
        touch(&h.join("code/both/.git/index"), days(200));
        // Claude Code's transcripts; the newest one's `cwd` names the folder.
        std::fs::create_dir_all(h.join("pocket-test")).expect("mkdir");
        let projects = h.join(".claude/projects");
        let transcript = |dir: &str, file: &str, cwd: &Path, when| {
            let path = projects.join(dir).join(file);
            touch(&path, when);
            let lines = format!(
                "{{\"type\":\"summary\"}}\n{{\"type\":\"user\",\"cwd\":{:?}}}\n",
                cwd.to_string_lossy()
            );
            std::fs::write(&path, lines).expect("write");
            std::fs::File::options()
                .write(true)
                .open(&path)
                .and_then(|f| f.set_modified(when))
                .expect("set time");
        };
        transcript("-pocket-test", "a.jsonl", &h.join("pocket-test"), days(10));
        transcript("-pocket-test", "b.jsonl", &h.join("pocket-test"), now);
        transcript("-code-both", "c.jsonl", &h.join("code/both"), days(1));
        transcript("-gone", "d.jsonl", &h.join("gone"), now);
        transcript("-home", "e.jsonl", &h, now);
        let worktree = h.join("code/both/.claude/worktrees/x");
        std::fs::create_dir_all(&worktree).expect("mkdir");
        transcript("-worktree", "g.jsonl", &worktree, now);
        // A folder without a cwd in its transcript is skipped.
        touch(&projects.join("-empty/f.jsonl"), now);

        let found = recent_folders(&h, Some(&projects), None, &[]);
        let paths: Vec<_> = found.iter().map(|(p, _)| p.clone()).collect();
        assert_eq!(
            paths,
            vec![
                h.join("pocket-test"),
                h.join("code/both"),
                h.join("code/fresh"),
                h.join("work/old"),
            ]
        );
        assert_eq!(ago(now, found[1].1), "yesterday");
        assert_eq!(ago(now, found[3].1), "1 year ago");
        // Without Claude's folder: the git folders alone, still newest first.
        let git_only: Vec<_> = recent_folders(&h, None, None, &[])
            .into_iter()
            .map(|(p, _)| p)
            .collect();
        assert_eq!(
            git_only,
            vec![
                h.join("code/fresh"),
                h.join("code/both"),
                h.join("work/old")
            ]
        );
    }

    #[test]
    fn how_long_ago() {
        use std::time::Duration;
        let now = SystemTime::now();
        let ago_secs = |s: u64| ago(now, now - Duration::from_secs(s));
        assert_eq!(ago_secs(5), "just now");
        assert_eq!(ago_secs(60), "1 minute ago");
        assert_eq!(ago_secs(7_200), "2 hours ago");
        assert_eq!(ago_secs(90_000), "yesterday");
        assert_eq!(ago_secs(3 * 86_400), "3 days ago");
        assert_eq!(ago_secs(21 * 86_400), "3 weeks ago");
        assert_eq!(ago_secs(90 * 86_400), "3 months ago");
        assert_eq!(ago_secs(800 * 86_400), "2 years ago");
        // A clock that went back counts as now.
        assert_eq!(ago(now, now + Duration::from_secs(60)), "just now");
    }

    #[test]
    fn dragged_and_quoted_paths() {
        assert_eq!(clean_path_input("/Users/u/My\\ App "), "/Users/u/My App");
        assert_eq!(clean_path_input("'/Users/u/My App'"), "/Users/u/My App");
        assert_eq!(clean_path_input("\"~/code/x\""), "~/code/x");
        assert_eq!(clean_path_input("~/a\\(1\\)"), "~/a(1)");
        assert_eq!(clean_path_input("/plain/path"), "/plain/path");
    }

    #[test]
    fn git_folders_one_or_two_levels_down() {
        let home = tempfile::tempdir().expect("tempdir");
        let h = home.path();
        for dir in [
            "app/.git",
            "code/one/.git",
            "code/two/.git",
            "code/two/inner/.git",
            "code/plain",
            "deep/a/b/.git",
            ".hidden/x/.git",
            "Library/y/.git",
        ] {
            std::fs::create_dir_all(h.join(dir)).expect("mkdir");
        }
        assert_eq!(
            find_repos(h, &[]),
            vec![h.join("app"), h.join("code/one"), h.join("code/two")]
        );
    }

    #[test]
    fn folders_macos_guards_are_left_unopened() {
        use std::os::unix::fs::PermissionsExt;
        let home = tempfile::tempdir().expect("tempdir");
        let h = home.path().canonicalize().expect("canonical");
        let docs = h.join("Documents");
        std::fs::create_dir_all(docs.join("repo/.git")).expect("mkdir");
        std::fs::create_dir_all(h.join("code/app/.git")).expect("mkdir");
        let projects = h.join(".claude/projects/-x");
        std::fs::create_dir_all(&projects).expect("mkdir");
        std::fs::write(
            projects.join("a.jsonl"),
            format!("{{\"cwd\":{:?}}}\n", docs.join("claude-ran-here")),
        )
        .expect("write");
        // Locked, as macOS would until the user answers; a look inside would fail and drop it.
        std::fs::set_permissions(&docs, std::fs::Permissions::from_mode(0o000)).expect("chmod");
        let found: Vec<_> = recent_folders(
            &h,
            Some(&h.join(".claude/projects")),
            Some(&docs.join("repo")),
            std::slice::from_ref(&docs),
        )
        .into_iter()
        .map(|(p, _)| p)
        .collect();
        std::fs::set_permissions(&docs, std::fs::Permissions::from_mode(0o755)).expect("chmod");
        assert!(found.contains(&docs.join("claude-ran-here")), "{found:?}");
        assert!(found.contains(&h.join("code/app")), "{found:?}");
        assert!(!found.contains(&docs.join("repo")), "{found:?}");
        assert_eq!(
            find_repos(&h, std::slice::from_ref(&docs)),
            vec![h.join("code/app")]
        );
    }

    #[test]
    fn tailscale_problems_have_codes() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().expect("tempdir");
        let codes = |script: &str| {
            let path = dir.path().join(format!("ts{}", script.len()));
            std::fs::write(&path, format!("#!/bin/sh\n{script}\n")).expect("write");
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).expect("chmod");
            probe_tailscale_with(Some(path.to_string_lossy().into_owned()))
                .problems
                .into_iter()
                .map(|(code, _)| code)
                .collect::<Vec<_>>()
        };
        let status = |state: &str, me: &str| {
            format!(
                "cat <<'X'\n{{\"BackendState\": \"{state}\", \"CertDomains\": [\"box.t.ts.net\"], \"Self\": {me}, \"User\": {{}}}}\nX"
            )
        };
        assert_eq!(probe_tailscale_with(None).problems[0].0, "not_installed");
        // The Mac app's program: the command-line tool only with TAILSCALE_BE_CLI (or a
        // terminal's TERM/SHLVL), else a GUI complaint and exit 0.
        let mac_app = |rest: &str| {
            format!(
                "if [ \"$TAILSCALE_BE_CLI\" != 1 ]; then echo 'The Tailscale GUI failed to start.'; exit 0; fi\n{rest}"
            )
        };
        assert_eq!(codes(&mac_app(&status("Stopped", "{}"))), ["switched_off"]);
        assert_eq!(
            codes("echo 'The Tailscale GUI failed to start.'"),
            ["unknown"]
        );
        assert_eq!(
            codes("echo 'failed to connect to local tailscaled' >&2; exit 1"),
            ["not_running"]
        );
        assert_eq!(codes(&status("NeedsLogin", "{}")), ["signed_out"]);
        assert_eq!(codes(&status("Stopped", "{}")), ["switched_off"]);
        assert_eq!(codes(&status("Starting", "{}")), ["starting"]);
        assert_eq!(
            codes(&status("Running", r#"{"Tags": ["tag:server"]}"#)),
            ["no_name", "tagged", "https_off"]
        );
        assert_eq!(
            codes(&status(
                "Running",
                r#"{"DNSName": "box.t.ts.net.", "Tags": ["tag:s"]}"#
            )),
            ["tagged"]
        );
        let fine = r#"{"DNSName": "box.t.ts.net.", "UserID": 1, "Capabilities": ["https"]}"#;
        assert_eq!(codes(&status("Running", fine)), Vec::<&str>::new());
    }

    #[test]
    fn adding_folders() {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("my app");
        let mut config = crate::Config {
            listen: crate::default_listen(),
            allowed_logins: Vec::new(),
            projects: BTreeMap::new(),
            quest_tools_listen: crate::default_quest_tools_listen(),
            herdr_socket: None,
            claude_config_dir: None,
            name: None,
        };
        let mut input: &[u8] = b"\nbad name!\n";
        let mut out = Vec::new();
        let mut io = Io {
            input: &mut input,
            out: &mut out,
            color: false,
        };
        assert!(add_project(&mut io, &mut config, path.clone(), false).expect("io"));
        assert_eq!(config.projects.get("my-app"), Some(&path));
        assert!(
            !add_project(&mut io, &mut config, path.clone(), true).expect("io"),
            "already there"
        );
        let other = dir.path().join("my-app");
        assert!(
            add_project(&mut io, &mut config, other.clone(), true).expect("io"),
            "Enter takes the free name"
        );
        assert_eq!(config.projects.get("my-app-2"), Some(&other));
        assert!(!add_project(&mut io, &mut config, dir.path().join("z"), true).expect("io"));
        let text = String::from_utf8(out).expect("utf8");
        assert!(text.contains("Already there, as my-app."), "{text}");
        assert!(text.contains("Names are letters"), "{text}");
    }

    #[test]
    fn a_stopped_backend_doesnt_answer() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind");
        let addr = listener.local_addr().expect("addr");
        drop(listener);
        assert!(!backend_answers(addr));

        // Something else on the port, answering but not with 204, doesn't count either.
        for (reply, ok) in [
            (&b"HTTP/1.1 204 No Content\r\n\r\n"[..], true),
            (b"HTTP/1.1 404 Not Found\r\n\r\n", false),
            (b"SSH-2.0-OpenSSH\r\n", false),
        ] {
            let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind");
            let addr = listener.local_addr().expect("addr");
            let server = std::thread::spawn(move || {
                use std::io::Read;
                let (mut s, _) = listener.accept().expect("accept");
                let mut buf = [0; 256];
                let _ = s.read(&mut buf);
                s.write_all(reply).expect("reply");
            });
            assert_eq!(backend_answers(addr), ok);
            server.join().expect("server");
        }
    }

    #[test]
    fn setup_ends_saying_whether_the_backend_runs() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").expect("bind");
        let addr = listener.local_addr().expect("addr");
        drop(listener);
        let mut input: &[u8] = b"\ns\n";
        let mut out = Vec::new();
        let mut io = Io {
            input: &mut input,
            out: &mut out,
            color: false,
        };
        let running =
            check_running(&mut io, Path::new("/c/config.toml"), addr, false, true).expect("io");
        assert!(!running);
        let text = String::from_utf8(out).expect("utf8");
        assert_eq!(
            text.matches("pocketfold run --config /c/config.toml")
                .count(),
            2,
            "asked again after Enter: {text}"
        );
        assert!(text.contains("Skipped"), "{text}");
    }

    #[test]
    fn pairing_link_and_code() {
        assert_eq!(
            pair_url("mybox.tail1234.ts.net", None),
            "pocketfold://add?host=mybox.tail1234.ts.net"
        );
        assert_eq!(pair_url("a b&c", None), "pocketfold://add?host=a%20b%26c");
        assert_eq!(
            pair_url("mybox.ts.net", Some("Mac mini & co")),
            "pocketfold://add?host=mybox.ts.net&name=Mac%20mini%20%26%20co"
        );
        assert_eq!(
            pair_url("h", Some("Café Lisboa")),
            "pocketfold://add?host=h&name=Caf%C3%A9%20Lisboa"
        );

        let plain = qr_text(&pair_url("mybox.tail1234.ts.net", None), false).expect("qr");
        let lines: Vec<&str> = plain.lines().collect();
        // Two rows per line, with a quiet zone around: about twice as wide as tall.
        let width = lines[0].chars().count();
        assert!(lines.iter().all(|l| l.chars().count() == width));
        assert!(
            width >= 2 * lines.len() - 2 && width <= 2 * lines.len() + 2,
            "{width}x{}",
            lines.len()
        );
        assert!(plain.contains('█'));

        let colored = qr_text("x", true).expect("qr");
        assert!(
            colored
                .lines()
                .all(|l| l.starts_with("\x1b[30;107m") && l.ends_with("\x1b[0m"))
        );
    }
}
