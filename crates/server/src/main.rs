use std::io::{self, Write};
use std::path::PathBuf;
use std::process::ExitCode;
use std::sync::Arc;

use pocket_core::PocketService;
use pocket_server::control::{Action, Fail};
use pocket_server::machine::{self, Settings};
use pocket_server::{Config, demo::DemoService};

const USAGE: &str = "usage:
  pocketfold setup [--config <path>]
  pocketfold pair [--config <path>] [--link | --json]
  pocketfold status | start | stop | restart [--config <path>] [--json]
  pocketfold check [--config <path>] [--json]
  pocketfold configure [--config <path>] [--json] [--stdin] [--login <account>]...
                [--name <name> | --no-name] [--project <folder>[=<key>]]...
                [--herdr-socket <path>] [--claude-dir <path>]
  pocketfold serve [--config <path>] [--json] [--replace]
  pocketfold service install [--at-login on|off] [--config <path>] [--json]
  pocketfold service remove [--config <path>] [--json]
  pocketfold service at-login on|off [--config <path>] [--json]
  pocketfold update [--config <path>]
  pocketfold uninstall [--config <path>]
  pocketfold run [--config <path>] [--demo]
  pocketfold openapi
  pocketfold version

The config defaults to ~/.config/pocketfold/config.toml.";

enum Command {
    Setup {
        config: PathBuf,
    },
    Pair {
        config: PathBuf,
        link: bool,
    },
    Control {
        action: Action,
        config: PathBuf,
    },
    /// The commands a program drives; `json` picks JSON over sentences.
    Machine {
        what: Machine,
        config: PathBuf,
        json: bool,
    },
    Update {
        config: PathBuf,
    },
    Uninstall {
        config: PathBuf,
    },
    Run {
        config: PathBuf,
        demo: bool,
    },
    OpenApi,
    Version,
}

enum Machine {
    Check,
    Configure { settings: Settings, stdin: bool },
    Serve { replace: bool },
    ServiceInstall { at_login: Option<bool> },
    ServiceRemove,
    ServiceAtLogin(bool),
    Status,
    Pair,
    Control(Action),
}

fn default_config() -> Result<PathBuf, String> {
    Config::default_path().ok_or_else(|| "HOME isn't set; pass --config <path>".into())
}

fn parse_args(mut args: impl Iterator<Item = String>) -> Result<Command, String> {
    match args.next().as_deref() {
        Some("openapi") => match args.next() {
            None => Ok(Command::OpenApi),
            Some(extra) => Err(format!("unexpected argument `{extra}`")),
        },
        Some("version" | "--version" | "-V") => Ok(Command::Version),
        Some(
            command @ ("setup" | "pair" | "update" | "uninstall" | "status" | "start" | "stop"
            | "restart" | "check" | "configure" | "serve" | "service"),
        ) => {
            let on_off = |word: Option<String>, what: &str| match word.as_deref() {
                Some("on") => Ok(true),
                Some("off") => Ok(false),
                _ => Err(format!("{what} needs on or off")),
            };
            let mut what = None;
            if command == "service" {
                what = Some(match args.next().as_deref() {
                    Some("install") => Machine::ServiceInstall { at_login: None },
                    Some("remove") => Machine::ServiceRemove,
                    Some("at-login") => {
                        Machine::ServiceAtLogin(on_off(args.next(), "service at-login")?)
                    }
                    _ => return Err("service needs install, remove or at-login".into()),
                });
            }
            let (mut config, mut link, mut json, mut replace, mut stdin) =
                (None, false, false, false, false);
            let mut settings = Settings::default();
            let configure = command == "configure";
            while let Some(arg) = args.next() {
                let mut value = |flag: &str| args.next().ok_or(format!("{flag} needs a value"));
                match arg.as_str() {
                    "--config" => config = Some(value("--config")?.into()),
                    "--link" if command == "pair" => link = true,
                    "--json" if !matches!(command, "setup" | "update" | "uninstall") => json = true,
                    "--replace" if command == "serve" => replace = true,
                    "--at-login" if matches!(what, Some(Machine::ServiceInstall { .. })) => {
                        what = Some(Machine::ServiceInstall {
                            at_login: Some(on_off(args.next(), "--at-login")?),
                        });
                    }
                    "--stdin" if configure => stdin = true,
                    "--login" if configure => settings
                        .allowed_logins
                        .get_or_insert_with(Vec::new)
                        .push(value("--login")?),
                    "--name" if configure => settings.name = Some(Some(value("--name")?)),
                    "--no-name" if configure => settings.name = Some(None),
                    "--project" if configure => {
                        let typed = value("--project")?;
                        // `<folder>=<key>`, when what follows the last `=` is a key.
                        let project = match typed.rsplit_once('=') {
                            Some((path, key)) if !path.is_empty() && is_key(key) => {
                                (path.to_owned(), Some(key.to_owned()))
                            }
                            _ => (typed, None),
                        };
                        settings.projects.get_or_insert_with(Vec::new).push(project);
                    }
                    "--herdr-socket" if configure => {
                        settings.herdr_socket = Some(Some(value("--herdr-socket")?.into()));
                    }
                    "--claude-dir" if configure => {
                        settings.claude_config_dir = Some(Some(value("--claude-dir")?.into()));
                    }
                    _ => return Err(format!("unexpected argument `{arg}`")),
                }
            }
            if link && json {
                return Err("--link and --json don't go together".into());
            }
            let config = config.map_or_else(default_config, Ok)?;
            let action = |c: &str| match c {
                "status" => Action::Status,
                "start" => Action::Start,
                "stop" => Action::Stop,
                _ => Action::Restart,
            };
            Ok(match command {
                "setup" => Command::Setup { config },
                "update" => Command::Update { config },
                "uninstall" => Command::Uninstall { config },
                "pair" if !json => Command::Pair { config, link },
                "status" | "start" | "stop" | "restart" if !json => Command::Control {
                    action: action(command),
                    config,
                },
                other => Command::Machine {
                    what: match other {
                        "check" => Machine::Check,
                        "configure" => Machine::Configure { settings, stdin },
                        "serve" => Machine::Serve { replace },
                        "service" => what.ok_or("service needs install, remove or at-login")?,
                        "pair" => Machine::Pair,
                        "status" => Machine::Status,
                        c => Machine::Control(action(c)),
                    },
                    config,
                    json,
                },
            })
        }
        Some("run") => {
            let (mut config, mut demo) = (None, false);
            while let Some(arg) = args.next() {
                match arg.as_str() {
                    "--config" => config = Some(args.next().ok_or("--config needs a path")?.into()),
                    "--demo" => demo = true,
                    _ => return Err(format!("unexpected argument `{arg}`")),
                }
            }
            Ok(Command::Run {
                config: config.map_or_else(default_config, Ok)?,
                demo,
            })
        }
        _ => Err("missing command".into()),
    }
}

fn is_key(key: &str) -> bool {
    !key.is_empty()
        && key
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'))
}

fn main() -> ExitCode {
    let command = match parse_args(std::env::args().skip(1)) {
        Ok(c) => c,
        Err(e) => {
            if std::env::args().any(|a| a == "--json") {
                let error = serde_json::json!({"error": "usage", "message": format!("{e}.")});
                let _ = writeln!(io::stdout(), "{error:#}");
            } else {
                eprintln!("error: {e}\n{USAGE}");
            }
            return ExitCode::from(2);
        }
    };
    match command {
        Command::Version => finish(
            writeln!(io::stdout(), "pocketfold {}", env!("CARGO_PKG_VERSION")),
            "",
        ),
        Command::Setup { config } => finish(pocket_server::setup::run(&config), "\n"),
        Command::Pair { config, link } => finish(pocket_server::setup::pair(&config, link), ""),
        Command::Control { action, config } => match pocket_server::control::run(action, &config) {
            Ok(true) => ExitCode::SUCCESS,
            Ok(false) => ExitCode::FAILURE,
            Err(e) => finish(Err(e), "! "),
        },
        Command::Machine { what, config, json } => {
            let answer = match what {
                Machine::Check => machine::check(&config),
                Machine::Configure { settings, stdin } => read_stdin(stdin)
                    .and_then(|from_stdin| machine::configure(&config, &from_stdin.and(settings))),
                Machine::Serve { replace } => machine::serve(&config, replace),
                Machine::ServiceInstall { at_login } => machine::service_install(&config, at_login),
                Machine::ServiceAtLogin(on) => machine::service_at_login(&config, on),
                Machine::ServiceRemove => machine::service_remove(&config),
                Machine::Status => machine::status(&config),
                Machine::Pair => machine::pair(&config),
                Machine::Control(action) => machine::control(action, &config),
            };
            match machine::print(&answer, json) {
                Ok(code) => ExitCode::from(code),
                Err(e) => finish(Err(e), "! "),
            }
        }
        Command::Update { config } => finish(pocket_server::update::run(&config), "! "),
        Command::Uninstall { config } => finish(pocket_server::uninstall::run(&config), "\n"),
        Command::OpenApi => match pocket_server::openapi().to_pretty_json() {
            Ok(json) => finish(writeln!(io::stdout(), "{json}"), ""),
            Err(e) => {
                eprintln!("error: {e}");
                ExitCode::FAILURE
            }
        },
        Command::Run { config, demo } => {
            tracing_subscriber::fmt()
                .with_env_filter(
                    tracing_subscriber::EnvFilter::try_from_default_env()
                        .unwrap_or_else(|_| "info".into()),
                )
                .init();
            match run(config, demo) {
                Ok(()) => ExitCode::SUCCESS,
                Err(e) => {
                    tracing::error!("{e}");
                    ExitCode::FAILURE
                }
            }
        }
    }
}

/// The settings `configure --stdin` reads, or none.
fn read_stdin(stdin: bool) -> Result<Settings, Fail> {
    if !stdin {
        return Ok(Settings::default());
    }
    let mut text = String::new();
    io::Read::read_to_string(&mut io::stdin(), &mut text)
        .map_err(|e| Fail::new("bad_input", format!("Reading stdin: {e}")))?;
    Settings::from_json(&text)
}

/// The exit code for a command's result, with its error on stderr. Output piped into something
/// that stopped reading (`pocketfold status | head -1`) ends quietly, as with other tools.
fn finish(result: io::Result<()>, prefix: &str) -> ExitCode {
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) if e.kind() == io::ErrorKind::BrokenPipe => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("{prefix}{e}");
            ExitCode::FAILURE
        }
    }
}

#[tokio::main]
async fn run(config: PathBuf, demo: bool) -> Result<(), Box<dyn std::error::Error>> {
    let config = Config::load(&config)?;
    let service: Arc<dyn PocketService> = if demo {
        tracing::warn!("serving canned demo data (--demo)");
        DemoService::new()
    } else {
        let mut registry_config = pocket_core::RegistryConfig::from_env()
            .ok_or("cannot locate herdr socket or ~/.claude (is HOME set?)")?;
        registry_config.projects = config.projects.clone();
        if let Some(socket) = &config.herdr_socket {
            registry_config.herdr_socket = socket.clone();
        }
        if let Some(dir) = &config.claude_config_dir {
            registry_config.projects_dir = dir.join("projects");
            registry_config.sessions_dir = dir.join("sessions");
        }
        registry_config.quest_tools_url = Some(format!("http://{}/mcp", config.quest_tools_listen));
        pocket_core::Registry::start(registry_config).await?
    };
    pocket_server::run(service, &config).await?;
    Ok(())
}
