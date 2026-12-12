#!/bin/bash
# Build LockKeeper.app from source.
#
# Usage:
#   ./scripts/build.sh            -> build into dist/LockKeeper.app
#   ./scripts/build.sh --install  -> build, then install to ~/Applications and relaunch
#
# Requires Xcode command line tools. The app is ad-hoc signed (no identity needed).

set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME=LockKeeper
APP=dist/$APP_NAME.app
INSTALL_DIR="$HOME/Applications"
AGENT_LABEL=local.lockkeeper

rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> compiling Sources/main.swift"
swiftc -O -swift-version 5 Sources/main.swift -o "$APP/Contents/MacOS/$APP_NAME"

cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ -f Resources/AppIcon.icns ]; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi
for f in menubar-icon.png menubar-icon-fill.png; do
    [ -f "Resources/$f" ] && cp "Resources/$f" "$APP/Contents/Resources/$f"
done
mkdir -p "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/zh-Hans.lproj"

echo "==> codesign (ad-hoc)"
codesign --force --sign - "$APP"

echo "built $APP"

if [ "${1:-}" = "--install" ]; then
    echo "==> installing to $INSTALL_DIR"
    rm -rf "$INSTALL_DIR/$APP_NAME.app"
    cp -R "$APP" "$INSTALL_DIR/$APP_NAME.app"

    if [ -f "$HOME/Library/LaunchAgents/$AGENT_LABEL.plist" ]; then
        echo "==> restarting launchd agent $AGENT_LABEL"
        launchctl bootout "gui/$(id -u)/$AGENT_LABEL" 2>/dev/null || true
        launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/$AGENT_LABEL.plist"
    else
        echo "==> launching app"
        open "$INSTALL_DIR/$APP_NAME.app"
    fi
    echo "installed and running"
fi
