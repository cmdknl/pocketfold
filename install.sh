#!/bin/sh
# Installs or updates pocketfold from the newest GitHub release, into ~/.local/bin.
#
#   curl -fsSL https://raw.githubusercontent.com/cmdknl/pocketfold/main/install.sh | sh
#
# Options, after `sh -s --`:
#   --dry-run       print what it would do, change nothing
#   --version vX.Y.Z  a given release instead of the newest
#
# Needs only curl: the releases are public. The download is checked against the release's
# SHA256SUMS. POCKETFOLD_RELEASES points it at another copy of the releases page (for a test).
set -eu

releases=${POCKETFOLD_RELEASES:-https://github.com/cmdknl/pocketfold/releases}
bin_dir=${POCKETFOLD_BIN_DIR:-$HOME/.local/bin}
dry_run=false
tag=

say() { printf '%s\n' "$*"; }
fail() { printf 'pocketfold install: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case $1 in
    --dry-run) dry_run=true ;;
    --version) [ $# -ge 2 ] || fail "--version needs a release, e.g. v0.1.4"; tag=$2; shift ;;
    -h|--help) say "Installs or updates pocketfold into $bin_dir. Options: --dry-run, --version vX.Y.Z"; exit 0 ;;
    *) fail "unknown option $1 (try --dry-run or --version vX.Y.Z)" ;;
  esac
  shift
done

# Runs a command, or only prints it with --dry-run.
run() {
  if $dry_run; then say "  would run: $*"; else "$@"; fi
}

case $(uname -s) in
  Darwin) os=macos ;;
  Linux) os=linux ;;
  *) fail "$(uname -s) isn't supported; pocketfold runs on Linux and macOS" ;;
esac
case $(uname -m) in
  arm64|aarch64) arch=arm64 ;;
  x86_64|amd64) arch=x86_64 ;;
  *) fail "$(uname -m) isn't supported; there are builds for arm64 and x86_64" ;;
esac
file=pocketfold-$os-$arch.tar.gz

command -v curl >/dev/null 2>&1 ||
  fail "this needs curl. Install it with your package manager, and paste the line again."

if command -v sha256sum >/dev/null 2>&1; then
  sum="sha256sum"
elif command -v shasum >/dev/null 2>&1; then
  sum="shasum -a 256"
else
  fail "found neither sha256sum nor shasum to check the download with"
fi

case $tag in ''|v*) ;; *) tag=v$tag ;; esac
if [ -z "$tag" ]; then
  # /releases/latest redirects to /releases/tag/<newest>.
  latest=$(curl -fsSL -o /dev/null -w '%{url_effective}' "$releases/latest") ||
    fail "can't reach $releases. Is this computer online?"
  tag=${latest##*/tag/}
  case $tag in v[0-9]*) ;; *) fail "there's no release yet at $releases" ;; esac
else
  curl -fsSL -o /dev/null "$releases/tag/$tag" 2>/dev/null || fail "there's no release $tag"
fi
old=$("$bin_dir/pocketfold" version 2>/dev/null | sed 's/^pocketfold //') || old=
say "pocketfold ${old:+$old -> }${tag#v} ($os, $arch), into $bin_dir"
$dry_run && say "Dry run: nothing is changed."

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

say "Downloading $file and SHA256SUMS …"
run curl -fsSL -o "$tmp/$file" "$releases/download/$tag/$file"
run curl -fsSL -o "$tmp/SHA256SUMS" "$releases/download/$tag/SHA256SUMS"

# Through a file: macOS's own sha256sum doesn't read the list from a pipe.
say "Checking it against SHA256SUMS …"
if $dry_run; then
  say "  would run: grep \" $file\$\" SHA256SUMS > check.txt && $sum -c check.txt"
else
  (
    cd "$tmp"
    grep " $file\$" SHA256SUMS > check.txt || fail "$file isn't in the release's SHA256SUMS"
    $sum -c check.txt >/dev/null || fail "the checksum doesn't match; nothing was installed"
  )
  say "✓ The checksum matches."
fi

run mkdir -p "$bin_dir"
run tar -xzf "$tmp/$file" -C "$tmp"
# Copied next to the old one and renamed over it, so a running backend keeps its file.
run cp "$tmp/pocketfold" "$bin_dir/.pocketfold.new"
run chmod 755 "$bin_dir/.pocketfold.new"
run mv -f "$bin_dir/.pocketfold.new" "$bin_dir/pocketfold"
$dry_run && exit 0

say "✓ Installed: $("$bin_dir/pocketfold" version)"
case ":$PATH:" in
  *":$bin_dir:"*) ;;
  *)
    say ""
    say "$bin_dir isn't on your PATH yet. Add it, then open a new terminal:"
    case ${SHELL:-} in
      */zsh) say "  echo 'export PATH=\"$bin_dir:\$PATH\"' >> ~/.zshrc" ;;
      *) say "  echo 'export PATH=\"$bin_dir:\$PATH\"' >> ~/.bashrc" ;;
    esac
    ;;
esac

# A running service still runs the old file until it restarts. Only a service that runs the file
# just replaced is restarted: one that runs another copy (the Mac app's, another folder's) isn't
# ours to restart.
label=io.github.cmdknl.pocketfold
service_program() {
  if [ "$os" = macos ]; then
    for f in "$HOME/Library/LaunchAgents/$label.plist" \
      "$HOME/Library/Application Support/pocketfold/$label.plist"; do
      [ -f "$f" ] && plutil -extract ProgramArguments.0 raw -o - "$f" 2>/dev/null && return
    done
  else
    systemctl --user show pocketfold -p ExecStart --value 2>/dev/null |
      sed -n 's/^{ path=\(.*\) ; argv\[\]=.*/\1/p' | head -n 1
  fi
}
if [ "$os" = macos ] && launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1; then
  running=true
elif [ "$os" = linux ] && systemctl --user is-active --quiet pocketfold 2>/dev/null; then
  running=true
else
  running=false
fi
if $running; then
  program=$(service_program) || program=
  if [ -n "$program" ] && [ "$program" -ef "$bin_dir/pocketfold" ]; then
    if [ "$os" = macos ]; then
      launchctl kickstart -k "gui/$(id -u)/$label"
    else
      systemctl --user restart pocketfold
    fi && say "✓ Restarted the service, so it runs the new version."
  else
    say "A service runs another copy of pocketfold (${program:-unknown}); it was left alone."
  fi
elif [ -n "$old" ] && curl -fsS -o /dev/null http://127.0.0.1:8742/healthz 2>/dev/null; then
  say "A backend you started yourself answers on 127.0.0.1:8742. If it's this copy, stop it and start it again so it runs the new version."
fi
[ -z "$old" ] && say "" && say "Next: pocketfold setup"
exit 0
