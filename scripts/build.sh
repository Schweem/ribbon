#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/TouchBarCanvas.app"
ARCH="$(uname -m)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$ROOT/app/Info.plist" "$APP/Contents/Info.plist"

swiftc -O -module-cache-path /tmp/swift-module-cache -target "${ARCH}-apple-macos15.0" "$ROOT"/app/Sources/*.swift -o "$APP/Contents/MacOS/TouchBarCanvas"
codesign --force --sign - "$APP" >/dev/null

echo "Built: $APP"
