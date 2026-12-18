#!/bin/sh
# Makes the download: a Release build of Pocket Fold for Mac, signed with Developer ID, notarized
# and stapled, as a DMG. Ends with macOS's own verdict on it.
#
#     scripts/release.sh <notarytool keychain profile>
#
# It needs a "Developer ID Application" identity of the team in the keychain, and the profile that
# `xcrun notarytool store-credentials` made. No secret is read or printed here. The app and the
# service on this Mac are left alone: everything happens in build/release.
set -eu

profile="${1:?usage: scripts/release.sh <notarytool keychain profile>}"
cd "$(dirname "$0")/.."
out="$PWD/build/release"
app="$out/dmg/Pocket Fold.app"

say() { printf '\n== %s\n' "$*"; }
fail() { echo "error: $*" >&2; exit 1; }

# What is released is what is committed.
[ -z "$(git status --porcelain -- . ../crates ../Cargo.toml ../Cargo.lock)" ] ||
    fail "there are uncommitted changes in macos/ or crates/."

# The team comes from the keychain, so it isn't in the repo: the one valid "Developer ID
# Application" identity there. With identities of more than one team, POCKET_TEAM_ID says which.
# Then the certificate's hash, so one with the same name but revoked or of another team isn't taken.
identities=$(security find-identity -v -p codesigning |
    sed -n '/CSSMERR/d; s/^ *[0-9]*) \([0-9A-F]\{40\}\) "Developer ID Application: .*(\([0-9A-Z]\{10\}\))"$/\1 \2/p')
[ -n "$identities" ] || fail "no valid \"Developer ID Application\" identity in the keychain."
team="${POCKET_TEAM_ID:-}"
if [ -z "$team" ]; then
    teams=$(echo "$identities" | cut -d' ' -f2 | sort -u)
    [ "$(echo "$teams" | wc -l)" -eq 1 ] ||
        fail "Developer ID identities of more than one team in the keychain; say which with POCKET_TEAM_ID=<team id>."
    team=$teams
fi
identity=$(echo "$identities" | sed -n "s/ $team\$//p" | head -1)
[ -n "$identity" ] || fail "no valid \"Developer ID Application\" identity of team $team in the keychain."
echo "Signing as team $team."

# Before the last DMG is thrown away. macOS hides the profile while the screen is locked.
xcrun notarytool history --keychain-profile "$profile" > /dev/null ||
    fail "notarytool can't use the profile \"$profile\". Is the screen locked?"

say "Building"
rm -rf "$out"
mkdir -p "$out/dmg"
xcodebuild -project PocketFold.xcodeproj -scheme PocketFold -configuration Release \
    -derivedDataPath "$out/derived" clean build > "$out/build.log" 2>&1 ||
    { tail -30 "$out/build.log"; fail "the build failed ($out/build.log)."; }
ditto "$out/derived/Build/Products/Release/Pocket Fold.app" "$app"

# One number for the release: the app's version (MARKETING_VERSION) is the backend's.
app_version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
backend_version=$("$app/Contents/MacOS/pocketfold" version | sed 's/^pocketfold //')
[ "$app_version" = "$backend_version" ] ||
    fail "the app is $app_version but its pocketfold is $backend_version; set MARKETING_VERSION to $backend_version."

# No build paths in the download: the linker's debug map (the stabs that point the dSYM step at the
# object files) holds the source folders, with the home folder and user name in them. strip -S
# takes only that out; the symbols stay, so a crash log still names the functions. For file and
# line, the dSYM is kept here, outside the DMG and out of reach of the next run's rm -rf; the UUID
# in a crash log finds it. It holds those paths too, so it isn't published.
say "Stripping"
find "$app" -type f -exec file {} + | sed -n 's/: *Mach-O.*//p' | while read -r program; do
    strip -S "$program" 2> /dev/null   # it warns that the ad-hoc signature breaks; it's signed below
done
found=$(LC_ALL=C grep -r -a -l -e "$HOME" -e /Users/ "$app" || true)
[ -z "$found" ] || fail "build paths left in: $found"
dsyms="$PWD/build/dsyms"
mkdir -p "$dsyms"
ditto -c -k --keepParent "$out/derived/Build/Products/Release/Pocket Fold.app.dSYM" \
    "$dsyms/PocketFold-$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")-$(git rev-parse --short HEAD).dSYM.zip"

# Inside out: first the backend, then the app around it. Each with the hardened runtime, which
# notarization asks for, and Apple's timestamp, so the signature outlives the certificate.
#
# No entitlements, on purpose. The app isn't sandboxed, and the hardened runtime only needs an
# entitlement for what neither program does: JIT or unsigned executable memory, loading code signed
# by others, DYLD_ variables, Apple events, the camera, the microphone and the like. Starting other
# programs (the backend, and from there Tailscale's tool, herdr, launchctl), the network and the
# login item need none. Signing again without an entitlements file also drops the get-task-allow
# that Xcode adds to a local build; with it notarization is refused.
say "Signing"
sign() { codesign --force --sign "$identity" --options runtime --timestamp "$@"; }
sign --identifier io.github.cmdknl.pocketfold.mac.pocketfold "$app/Contents/MacOS/pocketfold"
sign "$app"
codesign --verify --strict --verbose=2 "$app"
find "$app" -type f -exec file {} + | sed -n 's/: *Mach-O.*//p' | while read -r program; do
    codesign -dv "$program" 2>&1 | grep -q "flags=.*runtime" || fail "$program has no hardened runtime."
    codesign -dv "$program" 2>&1 | grep -q "TeamIdentifier=$team" || fail "$program isn't signed by $team."
    [ -z "$(codesign -d --entitlements - --xml "$program" 2>/dev/null)" ] || fail "$program has entitlements."
done

# notarytool can end well when Apple said no, so its answer is read.
notarize() {
    xcrun notarytool submit "$1" --keychain-profile "$profile" --wait --output-format json > "$out/notary.json" ||
        { cat "$out/notary.json"; fail "notarytool failed."; }
    id=$(plutil -extract id raw "$out/notary.json")
    status=$(plutil -extract status raw "$out/notary.json")
    echo "$(basename "$1"): $status ($id)"
    [ "$status" = Accepted ] || { xcrun notarytool log "$id" --keychain-profile "$profile"; fail "Apple didn't accept it."; }
}

# Twice: the app has to carry its own ticket before it goes into the DMG, so that it also opens
# offline once it's copied out.
say "Notarizing the app"
ditto -c -k --keepParent "$app" "$out/PocketFold.zip"
notarize "$out/PocketFold.zip"
xcrun stapler staple "$app"

say "Making and notarizing the DMG"
# No version in the file name: the phone's guide links to
# github.com/cmdknl/pocketfold/releases/latest/download/PocketFold.dmg. The version is in the
# volume's name, the dSYM's and the last lines below.
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
dmg="$out/PocketFold.dmg"
ln -s /Applications "$out/dmg/Applications"
hdiutil create -quiet -volname "Pocket Fold $version" -srcfolder "$out/dmg" -fs HFS+ -format UDZO "$dmg"
codesign --sign "$identity" --timestamp "$dmg"
notarize "$dmg"
xcrun stapler staple "$dmg"

say "Checking"
xcrun stapler validate "$app"
xcrun stapler validate "$dmg"
spctl -a -vv "$app"
spctl -a -vv -t open --context context:primary-signature "$dmg"
echo "Pocket Fold $version ($(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")), $("$app/Contents/MacOS/pocketfold" version), commit $(git rev-parse --short HEAD)"
shasum -a 256 "$dmg"
ls "$dsyms"/*-"$(git rev-parse --short HEAD)".dSYM.zip
