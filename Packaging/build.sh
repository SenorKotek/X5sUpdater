#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export CLANG_MODULE_CACHE_PATH="$ROOT/.cache/modules"
export SWIFTPM_MODULECACHE_OVERRIDE="$ROOT/.cache/modules"
mkdir -p "$ROOT/.cache/modules" "$ROOT/.cache/spm" "$ROOT/.cache/config" "$ROOT/.cache/security"
FLAGS=(--build-system native --disable-sandbox --package-path "$ROOT" --cache-path "$ROOT/.cache/spm" --config-path "$ROOT/.cache/config" --security-path "$ROOT/.cache/security")
swift build "${FLAGS[@]}" --configuration release
BIN_DIR="$(swift build "${FLAGS[@]}" --configuration release --show-bin-path)"
"$BIN_DIR/x5s-selftest"
mkdir -p "$ROOT/dist"
STAGING="$(mktemp -d "$ROOT/dist/.build.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
APP="$STAGING/X5sUpdater.app"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN_DIR/X5sUpdater" "$APP/Contents/MacOS/X5sUpdater"
cp "$ROOT/Packaging/Info.plist" "$APP/Contents/Info.plist"
codesign --force --sign - --identifier local.kotek.x5supdater "$APP"
codesign --verify --strict "$APP"
DEST="$ROOT/dist/X5sUpdater.app"
if [[ -d "$DEST" ]]; then
    mv "$DEST" "$STAGING/previous.app"
fi
if ! mv "$APP" "$DEST"; then
    if [[ -d "$STAGING/previous.app" ]]; then
        mv "$STAGING/previous.app" "$DEST"
    fi
    exit 1
fi
printf '\nApp: %s\n' "$DEST"
