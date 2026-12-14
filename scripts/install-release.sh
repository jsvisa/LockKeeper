#!/bin/bash
# Install a prebuilt LockKeeper release without Homebrew.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/jsvisa/LockKeeper/main/scripts/install-release.sh | bash
#   curl -fsSL .../install-release.sh | bash -s -- <zip-url>
#   ./scripts/install-release.sh [zip-url]
#
# Why this path opens without a Gatekeeper prompt: the build is ad-hoc signed
# (no Apple Developer ID), so a zip downloaded by a browser gets the
# com.apple.quarantine attribute and Gatekeeper blocks the first launch.
# curl and unzip do not set quarantine, so the app installed here launches
# directly. The script still removes quarantine defensively (a no-op when it
# is absent) and refuses to install a bundle whose code seal is broken.

set -euo pipefail

APP_NAME=LockKeeper
VERSION=1.4.0
DEFAULT_URL="https://github.com/jsvisa/homebrew-tap/raw/main/dist/$APP_NAME-$VERSION.zip"
URL=${1:-$DEFAULT_URL}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo "==> downloading $URL"
curl -fL --progress-bar -o "$WORK/$APP_NAME.zip" "$URL"

echo "==> extracting"
unzip -q "$WORK/$APP_NAME.zip" -d "$WORK/unpacked"
SRC="$WORK/unpacked/$APP_NAME.app"
if [ ! -d "$SRC" ]; then
    echo "error: $APP_NAME.app not found in the zip" >&2
    exit 1
fi

echo "==> verifying code signature"
if ! codesign -v --strict "$SRC"; then
    echo "error: the downloaded app's code seal is invalid; not installing" >&2
    exit 1
fi

# Update an existing ~/Applications install in place (build.sh --install puts
# it there); otherwise prefer /Applications and fall back to ~/Applications
# when it is not writable (a standard user without admin rights).
DEST_DIR=/Applications
if [ -d "$HOME/Applications/$APP_NAME.app" ] && [ ! -d "/Applications/$APP_NAME.app" ]; then
    DEST_DIR="$HOME/Applications"
elif [ ! -w "$DEST_DIR" ]; then
    DEST_DIR="$HOME/Applications"
    mkdir -p "$DEST_DIR"
fi
DEST="$DEST_DIR/$APP_NAME.app"

# Quit a running copy so the bundle can be replaced cleanly.
if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
    echo "==> quitting the running $APP_NAME"
    osascript -e "quit app \"$APP_NAME\"" >/dev/null 2>&1 || pkill -x "$APP_NAME" || true
    sleep 1
fi

echo "==> installing to $DEST"
rm -rf "$DEST"
ditto "$SRC" "$DEST"
xattr -d com.apple.quarantine "$DEST" 2>/dev/null || true

echo "==> launching"
open "$DEST"
echo "installed $DEST"
