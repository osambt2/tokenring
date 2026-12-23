#!/usr/bin/env bash
# Builds Tokenring.app from the Swift package. Works with the Command Line Tools only.
#
#   scripts/build-app.sh              release build into build/Tokenring.app
#   scripts/build-app.sh --install    also copy it to /Applications and launch it
#   VERSION=0.2.0 scripts/build-app.sh
#
# Signing: ad-hoc, so the app runs on the Mac that built it.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION="${VERSION:-0.1.0}"
BUILD="${BUILD:-$(date +%Y%m%d%H%M)}"
APP="$ROOT/build/Tokenring.app"

echo "› Building release binary…"
LOG="$(mktemp -t tokenring-build)"
if ! swift build -c release --product Tokenring >"$LOG" 2>&1; then
    grep -E "error" "$LOG" | sed 's/\x1b\[[0-9;]*m//g' | head -20 >&2
    echo "✗ Build failed (full log: $LOG)" >&2
    exit 1
fi
rm -f "$LOG"
BIN="$(swift build -c release --product Tokenring --show-bin-path)/Tokenring"
[[ -x "$BIN" ]] || { echo "Build failed: $BIN not found" >&2; exit 1; }

echo "› Assembling $APP…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Tokenring"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "› Signing (ad-hoc)…"
codesign --force --deep --sign - --timestamp=none "$APP"
codesign --verify --strict "$APP"

echo "✓ Built $APP ($VERSION, build $BUILD)"

if [[ "${1:-}" == "--install" ]]; then
    echo "› Installing to /Applications…"
    pkill -x Tokenring 2>/dev/null || true
    rm -rf /Applications/Tokenring.app
    cp -R "$APP" /Applications/
    open /Applications/Tokenring.app
    echo "✓ Installed and launched. Look for the rings in your menu bar."
fi
