#!/usr/bin/env bash
# Fills in the Homebrew formula and the PKGBUILD for a published release: its version, the
# files' download URLs and their checksums. Writes them to packaging/out/.
#   packaging/render.sh v0.1.0
set -euo pipefail

tag=${1:?usage: packaging/render.sh v0.x.y}
version=${tag#v}
repo=${REPO:-cmdknl/pocketfold}
here=$(cd "$(dirname "$0")" && pwd)
out="$here/out"

download="https://github.com/$repo/releases/download/$tag"
sums=$(curl -fsSL "$download/SHA256SUMS")

args=(-e "s|@VERSION@|$version|g")
for name in linux-x86_64 linux-arm64 macos-arm64 macos-x86_64; do
  file="pocketfold-$name.tar.gz"
  sha=$(awk -v f="$file" '$2 == f { print $1 }' <<<"$sums")
  if [ -z "$sha" ]; then
    echo "$tag's SHA256SUMS has no $file" >&2
    exit 1
  fi
  args+=(-e "s|@SHA_$name@|$sha|g" -e "s|@URL_$name@|$download/$file|g")
done

mkdir -p "$out"
sed "${args[@]}" "$here/homebrew/pocketfold.rb.in" >"$out/pocketfold.rb"
sed "${args[@]}" "$here/arch/PKGBUILD.in" >"$out/PKGBUILD"
echo "Wrote $out/pocketfold.rb and $out/PKGBUILD for $tag."
echo "Copy pocketfold.rb to Formula/ in the tap repo and push it."
