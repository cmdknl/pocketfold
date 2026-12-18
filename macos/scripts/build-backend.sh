#!/bin/sh
# Xcode build phase: builds pocketfold from crates/ with cargo and puts it in the app, at
# Contents/MacOS/pocketfold. Cargo keeps its own build folder, inside Xcode's, so it doesn't
# wait for (or disturb) a cargo run in the repository.
set -eu

root="$(cd "$SRCROOT/.." && pwd)"
PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
if ! command -v cargo >/dev/null; then
    echo "error: cargo isn't installed (https://rustup.rs). Pocket for Mac builds pocketfold from crates/."
    exit 1
fi

# Without Xcode's own variables, so cargo builds as it does in a terminal. Rust writes the paths of
# its sources into the program; the home folder of whoever built it stays out of them.
env -i HOME="$HOME" PATH="$PATH" MACOSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET" \
    CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$HOME=~" \
    cargo build --release --locked -p pocket-server \
    --manifest-path "$root/Cargo.toml" --target-dir "$OBJROOT/cargo"

# Signed beside its place and moved in, so a server that runs from this app isn't changed under
# its feet (macOS kills a program whose file changes).
to="$TARGET_BUILD_DIR/$EXECUTABLE_FOLDER_PATH/pocketfold"
mkdir -p "$(dirname "$to")"
cp "$OBJROOT/cargo/release/pocketfold" "$to.new"
codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$to.new"
mv -f "$to.new" "$to"
