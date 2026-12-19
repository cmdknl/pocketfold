# A one-line install with updates

Status: **built**, 0.3.1. The repository is public, so the releases download with `curl` alone.

## What it is

- **Install:** `curl -fsSL https://raw.githubusercontent.com/cmdknl/pocketfold/main/install.sh | sh`.
  `install.sh` (POSIX `sh`) picks the file for the system (Linux or macOS, x86_64 or arm64), finds
  the newest release through the redirect of `releases/latest`, downloads the file and
  `SHA256SUMS`, checks one against the other, and puts `pocketfold` in `~/.local/bin` (moved over
  the old one, so a running backend keeps its file). It restarts the service only when the
  service runs the file it just replaced; a service that runs another copy (the Mac app's, another
  folder's) is left alone. It says when `~/.local/bin` isn't on `PATH`, and ends with
  `pocketfold setup` on a first install. Options after `sh -s --`: `--dry-run`, `--version vX.Y.Z`.
- **Update:** `pocketfold update` does the same from inside the program, then restarts the
  service (again only when it runs this copy) and waits for the backend to answer. Pasting the
  install line again also updates.
- **The Mac app:** `https://github.com/cmdknl/pocketfold/releases/latest/download/PocketFold.dmg`.
  That link follows the newest release. The workflow makes each release as a draft; it's published
  by hand once the DMG (built and notarized on a Mac) is attached.
- **Packages:** `packaging/render.sh vX.Y.Z` fills in a Homebrew formula and a PKGBUILD with the
  release's download URLs and checksums. Neither a tap nor an AUR package exists yet.

`POCKETFOLD_RELEASES` points `install.sh` and `update` at another copy of the releases page
(default `https://github.com/cmdknl/pocketfold/releases`), for testing against a stand-in server.
`POCKETFOLD_BIN_DIR` installs somewhere other than `~/.local/bin`.

## Security

`curl | sh` over HTTPS from GitHub, a short script people can read first, and `--dry-run`. The
checksums come from the same place as the files, so they catch a broken download, not a tampered
release. Real protection would be a signature: minisign with a key in the script, or GitHub's
artifact attestations (free for public repositories). Not done yet.

## Not worth it

Our own apt, rpm or pacman repositories. Users are mostly on Macs, where the app or Homebrew
covers updates; on Linux the script plus `pocketfold update` is enough.

## Testing

Before a release: on a clean Mac (Apple's own `sha256sum`, BSD `sed` and `tar`, zsh) and on Arch,
with and without `--dry-run`, and run twice (updating over itself).
