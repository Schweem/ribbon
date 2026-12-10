#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/TouchBarCanvas.app"
ARCH="$(uname -m)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/app/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/config/default-config.json" "$APP/Contents/Resources/default-config.json"
if [ -d "$ROOT/app/Resources" ]; then
  cp -R "$ROOT/app/Resources/." "$APP/Contents/Resources/"
fi

swiftc -swift-version 6 -O -module-cache-path /tmp/swift-module-cache -target "${ARCH}-apple-macos15.0" "$ROOT"/app/Sources/*.swift -o "$APP/Contents/MacOS/TouchBarCanvas"
swiftc -swift-version 6 -O -module-cache-path /tmp/swift-module-cache -target "${ARCH}-apple-macos15.0" "$ROOT/app/Sources/IPCProtocol.swift" "$ROOT/cli/main.swift" -o "$APP/Contents/MacOS/tbc"

SIGN_ID="${TBC_SIGN_IDENTITY:-}"
if [ -z "$SIGN_ID" ]; then
  FOUND_ID="$(security find-identity -v -p codesigning 2>/dev/null | grep -i '"TouchBar Canvas Dev"' | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
  if [ -n "$FOUND_ID" ]; then
    SIGN_ID="$FOUND_ID"
  else
    SIGN_ID="-"
  fi
fi

codesign --force --sign "$SIGN_ID" "$APP/Contents/MacOS/tbc" >/dev/null
codesign --force --sign "$SIGN_ID" "$APP" >/dev/null

echo "Signed with: $SIGN_ID"
echo "Built: $APP"
