//! `pocketfold update`: replaces this program with the newest release the way `install.sh`
//! does (downloaded with `curl` from the public releases, checked against the release's
//! SHA256SUMS), then restarts the
//! service so the backend actually runs the new version.

use std::io;
use std::path::{Path, PathBuf};

use crate::Config;
use crate::setup::{self, Io, run_cmd};

/// Where the releases are.
pub const REPO: &str = "cmdknl/pocketfold";

/// The releases page; `POCKETFOLD_RELEASES` points at another copy of it (for a test), as in
/// `install.sh`.
fn releases() -> String {
    std::env::var("POCKETFOLD_RELEASES")
        .ok()
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| format!("https://github.com/{REPO}/releases"))
}

/// The tag `/releases/latest` redirects to (`…/releases/tag/v0.3.0`).
pub fn tag_from_url(url: &str) -> Option<&str> {
    let tag = url.trim().rsplit_once("/tag/")?.1;
    parse_version(tag).map(|_| tag)
}

/// The release file for a system, as the release job names it.
pub fn asset_name(os: &str, arch: &str) -> Option<String> {
    let os = match os {
        "macos" => "macos",
        "linux" => "linux",
        _ => return None,
    };
    let arch = match arch {
        "aarch64" | "arm64" => "arm64",
        "x86_64" => "x86_64",
        _ => return None,
    };
    Some(format!("pocketfold-{os}-{arch}.tar.gz"))
}

/// `v0.1.4` or `0.1.4` as numbers, to compare.
pub fn parse_version(s: &str) -> Option<(u64, u64, u64)> {
    let mut parts = s.trim().trim_start_matches('v').split('.');
    let mut next = || parts.next()?.parse().ok();
    let version = (next()?, next()?, next()?);
    parts.next().is_none().then_some(version)
}

/// The checksum SHA256SUMS lists for a file (`<hash>  <file>`).
pub fn sum_for(sums: &str, file: &str) -> Option<String> {
    sums.lines().find_map(|line| {
        let (hash, name) = line.split_once(char::is_whitespace)?;
        (name.trim_start().trim_start_matches('*') == file).then(|| hash.to_ascii_lowercase())
    })
}

/// A file's SHA-256, with `sha256sum` or `shasum`, whichever this computer has. Given the file
/// itself, not a list, so macOS's own `sha256sum` works too.
fn sha256_of(path: &Path) -> Option<String> {
    let path = path.to_str()?;
    [
        ("sha256sum", vec![path]),
        ("shasum", vec!["-a", "256", path]),
    ]
    .into_iter()
    .find_map(|(program, args)| {
        let out = run_cmd(program, &args).filter(|o| o.status.success())?;
        let text = String::from_utf8_lossy(&out.stdout);
        Some(text.split_whitespace().next()?.to_ascii_lowercase())
    })
}

/// A temporary folder, removed when dropped.
struct TempDir(PathBuf);

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn curl(args: &[&str]) -> io::Result<String> {
    let out = run_cmd("curl", args).ok_or_else(|| {
        io::Error::other("updating needs curl. Install it with your package manager and try again.")
    })?;
    if !out.status.success() {
        let err = String::from_utf8_lossy(&out.stderr);
        return Err(io::Error::other(format!(
            "downloading from {} failed: {}",
            releases(),
            err.trim()
        )));
    }
    Ok(String::from_utf8_lossy(&out.stdout).trim().to_owned())
}

/// Runs `pocketfold update` on the terminal.
pub fn run(config_path: &Path) -> io::Result<()> {
    let stdin = io::stdin();
    let mut input = stdin.lock();
    let mut out = io::stdout();
    let mut io = Io {
        input: &mut input,
        out: &mut out,
        color: false,
    };
    update(&mut io, config_path)
}

fn update(io: &mut Io, config_path: &Path) -> io::Result<()> {
    let exe = std::env::current_exe()?.canonicalize()?;
    let has = |name: &str| exe.components().any(|c| c.as_os_str() == name);
    if has("Cellar") {
        return Err(io::Error::other(
            "this pocketfold came with Homebrew; update it with: brew upgrade pocketfold",
        ));
    }
    if has("target") {
        return Err(io::Error::other(format!(
            "{} is a build, not an installed copy; build it again instead",
            exe.display()
        )));
    }
    let os = if cfg!(target_os = "macos") {
        "macos"
    } else {
        "linux"
    };
    let asset = asset_name(os, std::env::consts::ARCH).ok_or_else(|| {
        io::Error::other(format!("there's no build for {}", std::env::consts::ARCH))
    })?;

    let current = env!("CARGO_PKG_VERSION");
    let releases = releases();
    let landed = curl(&[
        "-fsSL",
        "-o",
        "/dev/null",
        "-w",
        "%{url_effective}",
        &format!("{releases}/latest"),
    ])?;
    let tag = tag_from_url(&landed)
        .ok_or_else(|| io::Error::other(format!("there's no release yet at {releases}")))?
        .to_owned();
    let newer = match (parse_version(&tag), parse_version(current)) {
        (Some(latest), Some(mine)) => latest > mine,
        _ => true,
    };
    if !newer {
        io.say(&format!("✓ pocketfold {current} is the newest version."))?;
        return Ok(());
    }
    let latest = tag.trim_start_matches('v');
    io.say(&format!("Updating pocketfold {current} → {latest} …"))?;
    io.out.flush()?;

    let tmp =
        TempDir(std::env::temp_dir().join(format!("pocketfold-update-{}", std::process::id())));
    std::fs::create_dir_all(&tmp.0)?;
    let dir = tmp.0.to_string_lossy();
    for file in [asset.as_str(), "SHA256SUMS"] {
        let to = tmp.0.join(file);
        curl(&[
            "-fsSL",
            "-o",
            &to.to_string_lossy(),
            &format!("{releases}/download/{tag}/{file}"),
        ])?;
    }
    let sums = std::fs::read_to_string(tmp.0.join("SHA256SUMS"))?;
    let want = sum_for(&sums, &asset)
        .ok_or_else(|| io::Error::other(format!("{asset} isn't in the release's SHA256SUMS")))?;
    let got = sha256_of(&tmp.0.join(&asset)).ok_or_else(|| {
        io::Error::other("found neither sha256sum nor shasum to check the download")
    })?;
    if got != want {
        return Err(io::Error::other(
            "the download doesn't match its checksum; nothing was changed",
        ));
    }
    io.say("✓ The checksum matches.")?;
    let tar = run_cmd(
        "tar",
        &["-xzf", &tmp.0.join(&asset).to_string_lossy(), "-C", &dir],
    );
    if !tar.is_some_and(|o| o.status.success()) {
        return Err(io::Error::other("couldn't unpack the download"));
    }
    let new = tmp.0.join("pocketfold");
    let says = run_cmd(&new.to_string_lossy(), &["version"])
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_owned())
        .unwrap_or_default();
    if says != format!("pocketfold {latest}") {
        return Err(io::Error::other(format!(
            "the new file doesn't run as expected ({says:?}); nothing was changed"
        )));
    }

    // Copied next to the old one and renamed over it: the swap is a single step, and a running
    // backend keeps the file it started with.
    let staged = exe.with_file_name(".pocketfold.new");
    std::fs::copy(&new, &staged)?;
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&staged, std::fs::Permissions::from_mode(0o755))?;
    }
    std::fs::rename(&staged, &exe)?;
    io.say(&format!(
        "✓ Updated {}: {current} → {latest}",
        exe.display()
    ))?;
    restart(io, config_path, &exe, current, latest)
}

/// Gets the new version running: restarts the service when it runs this file (`exe`), or says
/// what to do. A service that runs another copy (the Mac app's, another folder's) is left alone.
fn restart(io: &mut Io, config_path: &Path, exe: &Path, old: &str, new: &str) -> io::Result<()> {
    let listen = std::fs::read_to_string(config_path)
        .ok()
        .and_then(|t| toml::from_str::<Config>(&t).ok())
        .map_or_else(crate::default_listen, |c| c.listen);
    let service = crate::control::installed_service_program();
    if let Some(other) = service
        .as_deref()
        .filter(|p| !crate::control::same_file(p, exe))
    {
        io.say(&format!(
            "The service runs another copy ({}), so it was left alone.",
            other.display()
        ))?;
    } else if service.is_some() && setup::service_running() {
        io.say("  Restarting the service …")?;
        io.out.flush()?;
        if setup::restart_service(io)? {
            let up = (0..20).any(|i| {
                if i > 0 {
                    std::thread::sleep(std::time::Duration::from_millis(500));
                }
                setup::backend_answers(listen)
            });
            if up {
                io.say(&format!("✓ The backend runs {new}."))?;
            } else {
                io.say(&format!(
                    "! The service restarted, but the backend isn't answering. Its log: {}",
                    setup::log_hint()
                ))?;
            }
        }
    } else if setup::backend_answers(listen) {
        io.say(&format!(
            "A backend started by hand runs on {listen}. If it's this program (it was {old}), stop it and start it again so it runs {new}."
        ))?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn release_files() {
        assert_eq!(
            asset_name("macos", "aarch64").as_deref(),
            Some("pocketfold-macos-arm64.tar.gz")
        );
        assert_eq!(
            asset_name("linux", "x86_64").as_deref(),
            Some("pocketfold-linux-x86_64.tar.gz")
        );
        assert_eq!(asset_name("linux", "riscv64"), None);
        assert_eq!(asset_name("windows", "x86_64"), None);
    }

    #[test]
    fn versions() {
        assert_eq!(parse_version("v0.1.4"), Some((0, 1, 4)));
        assert_eq!(parse_version("0.10.0"), Some((0, 10, 0)));
        assert!(parse_version("v0.10.0") > parse_version("v0.9.9"));
        assert_eq!(parse_version("0.1"), None);
        assert_eq!(parse_version("0.1.4.1"), None);
        assert_eq!(parse_version("v0.1.x"), None);
    }

    #[test]
    fn the_newest_tag_from_the_redirect() {
        let base = "https://github.com/cmdknl/pocketfold/releases";
        assert_eq!(
            tag_from_url(&format!("{base}/tag/v0.3.0\n")),
            Some("v0.3.0")
        );
        // No release yet: /latest lands on the releases list instead.
        assert_eq!(tag_from_url(base), None);
        assert_eq!(tag_from_url(&format!("{base}/tag/nightly")), None);
    }

    #[test]
    fn checksums() {
        let sums = "AB12  pocketfold-linux-x86_64.tar.gz\ncd34 *pocketfold-macos-arm64.tar.gz\n";
        assert_eq!(
            sum_for(sums, "pocketfold-linux-x86_64.tar.gz").as_deref(),
            Some("ab12")
        );
        assert_eq!(
            sum_for(sums, "pocketfold-macos-arm64.tar.gz").as_deref(),
            Some("cd34")
        );
        assert_eq!(sum_for(sums, "pocketfold-linux-arm64.tar.gz"), None);
    }

    #[test]
    fn a_file_checksum() {
        let dir = tempfile::tempdir().expect("tempdir");
        let file = dir.path().join("x");
        std::fs::write(&file, "abc").expect("write");
        assert_eq!(
            sha256_of(&file).as_deref(),
            Some("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        );
    }
}
