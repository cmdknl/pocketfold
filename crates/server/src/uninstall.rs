//! `pocketfold uninstall`: removes what setup and the install put on this computer, asking
//! before each step like setup does, and ends by saying what's left.
//!
//! herdr, Claude Code and Tailscale are left alone; of Tailscale's settings only the Serve rule
//! that forwards to this backend is removed.

use std::io;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};

use crate::Config;
use crate::setup::{self, Io, run_cmd, tilde};

/// Everything of ours that may be on this computer.
struct Places {
    service_file: PathBuf,
    config_path: PathBuf,
    /// The config's folder, when it's ours alone (the default place), so it can go as a whole.
    config_dir: Option<PathBuf>,
    state_dir: Option<PathBuf>,
    temp_dir: Option<PathBuf>,
    download_dir: PathBuf,
    exe: PathBuf,
}

impl Places {
    fn find(config_path: &Path) -> io::Result<Self> {
        let home = setup::home().ok_or_else(|| io::Error::other("HOME isn't set"))?;
        let registry = pocket_core::RegistryConfig::from_env();
        let default_dir = Config::default_path().and_then(|p| p.parent().map(Path::to_path_buf));
        let config_dir = config_path
            .parent()
            .filter(|d| Some(*d) == default_dir.as_deref())
            .map(Path::to_path_buf);
        Ok(Self {
            service_file: setup::installed_service_file(&home)
                .unwrap_or_else(|| setup::service_file(&home)),
            config_path: config_path.to_path_buf(),
            config_dir,
            state_dir: registry
                .as_ref()
                .and_then(|r| r.stats_file.as_ref()?.parent().map(Path::to_path_buf)),
            temp_dir: registry
                .as_ref()
                .and_then(|r| r.uploads_dir.as_ref()?.parent().map(Path::to_path_buf)),
            download_dir: home.join("pocket-download"),
            exe: std::env::current_exe()?.canonicalize()?,
        })
    }

    /// Settings, stats, quests and temporary files that exist now.
    fn data(&self) -> Vec<PathBuf> {
        let config = match &self.config_dir {
            Some(dir) => vec![dir.clone()],
            None => vec![
                self.config_path.clone(),
                self.config_path.with_extension("toml.bak"),
            ],
        };
        config
            .into_iter()
            .chain(self.state_dir.clone())
            .chain(self.temp_dir.clone())
            .filter(|p| p.exists())
            .collect()
    }

    /// Whether the program was installed some other way than by us.
    fn exe_not_ours(&self) -> Option<&'static str> {
        let has = |name: &str| self.exe.components().any(|c| c.as_os_str() == name);
        if has("Cellar") {
            Some("it came with Homebrew; remove it with: brew uninstall pocketfold")
        } else if has("target") {
            Some("it's a build, not an installed copy, so it stays")
        } else {
            None
        }
    }
}

/// Runs `pocketfold uninstall` on the terminal.
pub fn run(config_path: &Path) -> io::Result<()> {
    let stdin = io::stdin();
    let mut input = stdin.lock();
    let mut out = io::stdout();
    let mut io = Io {
        input: &mut input,
        out: &mut out,
        color: false,
    };
    let places = Places::find(config_path)?;
    uninstall(&mut io, &places)
}

fn uninstall(io: &mut Io, places: &Places) -> io::Result<()> {
    let listen = std::fs::read_to_string(&places.config_path)
        .ok()
        .and_then(|t| toml::from_str::<Config>(&t).ok())
        .map_or_else(crate::default_listen, |c| c.listen);
    io.say("Pocket Fold uninstall")?;
    io.say("This removes Pocket Fold from this computer, asking before each step.")?;
    io.say("herdr, Claude Code and Tailscale stay as they are.")?;

    if places.service_file.exists() {
        io.say("\nThe service:")?;
        if io.yes(
            &format!("  Stop it and remove {}?", tilde(&places.service_file)),
            true,
        )? {
            remove_service(io)?;
        }
    }
    if !setup::service_running() && setup::backend_answers(listen) {
        io.say(&format!(
            "! A backend still runs on {listen}, started by hand: stop it (Ctrl-C in its terminal)."
        ))?;
    }

    remove_serve_rule(io, listen)?;

    let data = places.data();
    if !data.is_empty() {
        io.say("\nSettings, stats, quests and temporary files:")?;
        for path in &data {
            io.say(&format!("  {}", tilde(path)))?;
        }
        if io.yes("  Remove them? They can't be brought back.", true)? {
            for path in &data {
                let removed = if path.is_dir() {
                    std::fs::remove_dir_all(path)
                } else {
                    std::fs::remove_file(path)
                };
                if let Err(e) = removed {
                    io.say(&format!("! {}: {e}", tilde(path)))?;
                }
            }
            io.say("✓ Removed.")?;
        }
    }

    io.say("\nThe program:")?;
    match places.exe_not_ours() {
        Some(why) => io.say(&format!("  {}: {why}.", tilde(&places.exe)))?,
        None => {
            let download = places.download_dir.exists();
            let question = if download {
                format!(
                    "  Remove {} and {}?",
                    tilde(&places.exe),
                    tilde(&places.download_dir)
                )
            } else {
                format!("  Remove {}?", tilde(&places.exe))
            };
            if io.yes(&question, true)? {
                // A running program can remove its own file on Linux and macOS.
                std::fs::remove_file(&places.exe)?;
                if download {
                    std::fs::remove_dir_all(&places.download_dir)?;
                }
                io.say("✓ Removed.")?;
            }
        }
    }

    let left = leftovers(places, listen);
    io.say("")?;
    if left.is_empty() {
        io.say("✓ Nothing of Pocket Fold is left on this computer.")?;
    } else {
        io.say("Still on this computer:")?;
        for item in &left {
            io.say(&format!("  - {item}"))?;
        }
    }
    io.say("In Pocket, remove this computer too, or delete the app.")
}

fn remove_service(io: &mut Io) -> io::Result<()> {
    match crate::control::remove_service() {
        Ok(Some(true)) => io.say("✓ Stopped and removed."),
        Ok(Some(false)) => {
            io.say("! Removed the file, but the service may still run until you log out.")
        }
        Ok(None) => Ok(()),
        Err(fail) => io.say(&format!("! {}", fail.message)),
    }
}

/// This computer's tailnet name and what `https://<host>/` forwards to, with the raw status.
pub(crate) fn serve_state() -> Option<(String, String, Option<String>, String)> {
    let cli = setup::tailscale_cli()?;
    let status = run_cmd(&cli, &["status", "--json"])?;
    let host = setup::parse_tailscale_status(&String::from_utf8_lossy(&status.stdout))
        .ok()?
        .host?;
    let serve = run_cmd(&cli, &["serve", "status", "--json"])?;
    let json = String::from_utf8_lossy(&serve.stdout).into_owned();
    let target = setup::serve_target(&json, &host);
    Some((cli, host, target, json))
}

fn remove_serve_rule(io: &mut Io, listen: SocketAddr) -> io::Result<()> {
    let Some((cli, host, Some(target), json)) = serve_state() else {
        return Ok(());
    };
    io.say("\nTailscale serve:")?;
    if target != setup::serve_target_for(listen) {
        return io.say(&format!(
            "  https://{host} forwards to {target}, not to this backend: left alone."
        ));
    }
    io.say(&format!(
        "  https://{host} forwards to this backend ({target})."
    ))?;
    if !io.yes("  Remove that rule?", true)? {
        return Ok(());
    }
    // `reset` only when the rule is all there is; otherwise just port 443, which is ours.
    let args: &[&str] = if setup::serve_only_ours(&json, &host) {
        &["serve", "reset"]
    } else {
        &["serve", "--https=443", "off"]
    };
    let _ = run_cmd(&cli, args);
    match serve_state() {
        Some((_, _, Some(now), _)) if now == target => io.say(
            "! It's still there. Look with `tailscale serve status`, and remove it with `tailscale serve --https=443 off`.",
        ),
        _ => io.say("✓ Removed."),
    }
}

/// What of ours is still here, in words.
fn leftovers(places: &Places, listen: SocketAddr) -> Vec<String> {
    let mut left = Vec::new();
    if places.service_file.exists() {
        left.push(format!("the service, {}", tilde(&places.service_file)));
    } else if setup::service_running() {
        left.push("the service still runs (until you log out)".to_owned());
    }
    if setup::backend_answers(listen) {
        left.push(format!("a backend that answers on {listen}"));
    }
    if let Some((_, host, Some(target), _)) = serve_state()
        && target == setup::serve_target_for(listen)
    {
        left.push(format!("the Serve rule https://{host} → {target}"));
    }
    left.extend(places.data().iter().map(|p| tilde(p)));
    if places.exe.exists() {
        left.push(format!("the program, {}", tilde(&places.exe)));
    }
    if places.download_dir.exists() {
        left.push(tilde(&places.download_dir));
    }
    left
}

#[cfg(test)]
mod tests {
    use super::*;

    fn places(dir: &Path) -> Places {
        Places {
            service_file: dir.join("svc/pocketfold.service"),
            config_path: dir.join("config/pocketfold/config.toml"),
            config_dir: Some(dir.join("config/pocketfold")),
            state_dir: Some(dir.join("state/pocketfold")),
            temp_dir: Some(dir.join("run/pocketfold")),
            download_dir: dir.join("pocket-download"),
            exe: dir.join("bin/pocketfold"),
        }
    }

    #[test]
    fn data_lists_what_exists() {
        let dir = tempfile::tempdir().expect("tempdir");
        let p = places(dir.path());
        assert!(p.data().is_empty());
        std::fs::create_dir_all(dir.path().join("config/pocketfold")).expect("mkdir");
        std::fs::create_dir_all(dir.path().join("state/pocketfold")).expect("mkdir");
        assert_eq!(
            p.data(),
            vec![
                dir.path().join("config/pocketfold"),
                dir.path().join("state/pocketfold")
            ]
        );
        // A config elsewhere: only the file and its backup, never its folder.
        let custom = Places {
            config_path: dir.path().join("repo/config.local.toml"),
            config_dir: None,
            ..places(dir.path())
        };
        std::fs::create_dir_all(dir.path().join("repo")).expect("mkdir");
        std::fs::write(dir.path().join("repo/config.local.toml"), "").expect("write");
        assert_eq!(
            custom.data(),
            vec![
                dir.path().join("repo/config.local.toml"),
                dir.path().join("state/pocketfold")
            ]
        );
    }

    #[test]
    fn programs_installed_otherwise_stay() {
        let dir = tempfile::tempdir().expect("tempdir");
        let p = |exe: &str| Places {
            exe: PathBuf::from(exe),
            ..places(dir.path())
        };
        assert!(p("/home/u/.local/bin/pocketfold").exe_not_ours().is_none());
        assert!(
            p("/opt/homebrew/Cellar/pocketfold/0.1.4/bin/pocketfold")
                .exe_not_ours()
                .is_some_and(|w| w.contains("brew uninstall"))
        );
        assert!(
            p("/home/u/pocketfold/target/debug/pocketfold")
                .exe_not_ours()
                .is_some()
        );
    }
}
