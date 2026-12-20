#!/usr/bin/env bash
# HiDPI Override — macOS .app bundle builder & installer
# Copyright © 2026 HiDPI Override contributors.
# Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).
set -euo pipefail

CONFIG="debug"
INSTALL_TO_APPLICATIONS=0

for arg in "$@"; do
    case "$arg" in
        debug|release)
            CONFIG="$arg"
            ;;
        --install)
            INSTALL_TO_APPLICATIONS=1
            ;;
        *)
            echo "Usage: $0 [debug|release] [--install]" >&2
            exit 2
            ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$APP_ROOT/.." && pwd)"
BUILD_DIR="$APP_ROOT/build"
APP_BUNDLE="$BUILD_DIR/HiDPIOverride.app"
ICON_SRC="$APP_ROOT/Resources/AppIcon.icns"

# Optional local build override (gitignored). Copy build_config.env.example to build_config.env to customize.
if [[ -f "$APP_ROOT/build_config.env" ]]; then
    # shellcheck disable=SC1091
    source "$APP_ROOT/build_config.env"
fi

APP_BUNDLE_ID="${APP_BUNDLE_ID:-org.hidpioverride.HiDPIOverride}"
SIGNING_IDENTITY="${SIGNING_IDENTITY:--}"

# Verify provenance files exist when building from repository root
if [[ ! -f "$REPO_ROOT/LICENSE" || ! -f "$REPO_ROOT/NOTICE" ]]; then
    echo "Error: LICENSE and NOTICE files must be preserved at $REPO_ROOT (Apache-2.0)." >&2
    exit 1
fi

cd "$APP_ROOT"

if [[ ! -f "$ICON_SRC" || "$SCRIPT_DIR/generate_icon.swift" -nt "$ICON_SRC" ]]; then
    echo "[0/4] Generating AppIcon.icns..."
    swift "$SCRIPT_DIR/generate_icon.swift" "$ICON_SRC"
fi

echo "[1/4] Building HiDPIOverride ($CONFIG)..."
swift build -c "$CONFIG" --product HiDPIOverride
BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)"
BIN_FILE="$BIN_PATH/HiDPIOverride"

if [[ ! -x "$BIN_FILE" ]]; then
    echo "Error: built binary not found at $BIN_FILE" >&2
    exit 1
fi

echo "[2/4] Assembling .app bundle at $APP_BUNDLE..."
mkdir -p "$BUILD_DIR"
STAGE=""
trap 'if [[ -n "${STAGE:-}" ]]; then /usr/bin/find "$STAGE" -depth -delete; fi' EXIT
STAGE="$(mktemp -d "$BUILD_DIR/.hidpi.XXXXXXXX")"
CANDIDATE="$STAGE/HiDPIOverride.app"
CONTENTS="$CANDIDATE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_FILE" "$MACOS_DIR/HiDPIOverride"
chmod 755 "$MACOS_DIR/HiDPIOverride"
cp "$APP_ROOT/Resources/Info.plist" "$CONTENTS/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $APP_BUNDLE_ID" "$CONTENTS/Info.plist"
cp "$ICON_SRC" "$RESOURCES_DIR/AppIcon.icns"
cp "$REPO_ROOT/LICENSE" "$RESOURCES_DIR/LICENSE"
cp "$REPO_ROOT/NOTICE" "$RESOURCES_DIR/NOTICE"
printf 'APPL????' > "$CONTENTS/PkgInfo"

echo "[3/4] Signing ($SIGNING_IDENTITY)..."
codesign --force --deep --sign "$SIGNING_IDENTITY" "$CANDIDATE"

echo "[4/4] Verifying Info.plist, icon, provenance & signature..."
plutil -lint "$CONTENTS/Info.plist"
test -s "$RESOURCES_DIR/AppIcon.icns"
test -s "$RESOURCES_DIR/NOTICE"
codesign --verify --deep --strict --verbose=2 "$CANDIDATE"
swift "$SCRIPT_DIR/replace_app.swift" "$CANDIDATE" "$APP_BUNDLE"

if [[ "$INSTALL_TO_APPLICATIONS" -eq 1 ]]; then
    DEST="/Applications/HiDPIOverride.app"
    echo "[+] Installing to $DEST..."
    swift "$SCRIPT_DIR/replace_app.swift" "$APP_BUNDLE" "$DEST"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" >/dev/null 2>&1 || true
    echo "Installed: $DEST"
fi

echo "Done: $APP_BUNDLE"
