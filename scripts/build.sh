#!/bin/bash
# Build LockKeeper.app from source.
#
# Usage:
#   ./scripts/build.sh            -> build into dist/LockKeeper.app
#   ./scripts/build.sh --install  -> build, then install to ~/Applications and relaunch
#   ./scripts/build.sh --zip      -> build, then package dist/LockKeeper-<version>.zip
#                                    and verify the seal survives an unzip round-trip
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

echo "==> swift build (release)"
swift build -c release
cp ".build/release/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"

cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ -f Resources/AppIcon.icns ]; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi
for f in Resources/menubar-icon*.png; do
    [ -f "$f" ] && cp "$f" "$APP/Contents/Resources/${f##*/}"
done
mkdir -p "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/zh-Hans.lproj"

echo "==> codesign (ad-hoc)"
codesign --force --sign - "$APP"

echo "built $APP"

if [ "${1:-}" = "--zip" ]; then
    VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
    ZIP=dist/$APP_NAME-$VERSION.zip
    echo "==> packaging $ZIP"
    # -X drops extended attributes. Recent macOS stamps every new file with a
    # protected com.apple.provenance xattr that xattr -c cannot remove; without
    # -X, zip (and ditto -c -k alike) stores it as AppleDouble ._* entries,
    # which a plain unzip (Homebrew, most users) turns into real files inside
    # the bundle and breaks the code seal ("a sealed resource is missing or
    # invalid"; Gatekeeper then reports the app as damaged). Do not switch to
    # ditto -c -k for the same reason.
    (cd dist && zip -qrX "$APP_NAME-$VERSION.zip" "$APP_NAME.app")

    if unzip -Z1 "$ZIP" | grep -q '/\._\|^\._\|__MACOSX'; then
        echo "error: $ZIP contains AppleDouble entries" >&2
        exit 1
    fi

    # Self-check: extract the way Homebrew does and require a valid seal.
    VERIFY_DIR=$(mktemp -d)
    trap 'rm -rf "$VERIFY_DIR"' EXIT
    unzip -q "$ZIP" -d "$VERIFY_DIR"
    echo "==> codesign -v on the unzipped copy"
    codesign -v --strict "$VERIFY_DIR/$APP_NAME.app"
    echo "seal OK: unzipped $APP_NAME.app is valid on disk"
    echo "==> sha256"
    shasum -a 256 "$ZIP"
fi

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
