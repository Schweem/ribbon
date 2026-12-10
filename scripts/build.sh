#!/bin/bash
set -euo pipefail

UNIVERSAL=0
for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=1 ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/TouchBarCanvas.app"
MIN_MACOS="13.0"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/app/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/config/default-config.json" "$APP/Contents/Resources/default-config.json"
if [ -d "$ROOT/app/Resources" ]; then
  cp -R "$ROOT/app/Resources/." "$APP/Contents/Resources/"
fi

compile_for_arch() {
  local arch="$1"
  local app_out="$2"
  local cli_out="$3"
  swiftc -swift-version 6 -O -module-cache-path /tmp/swift-module-cache -target "${arch}-apple-macos${MIN_MACOS}" "$ROOT"/app/Sources/*.swift -o "$app_out"
  swiftc -swift-version 6 -O -module-cache-path /tmp/swift-module-cache -target "${arch}-apple-macos${MIN_MACOS}" "$ROOT/app/Sources/IPCProtocol.swift" "$ROOT/cli/main.swift" -o "$cli_out"
}

if [ "$UNIVERSAL" -eq 1 ]; then
  TMP_DIR="$(mktemp -d /tmp/tbc-universal.XXXXXX)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  compile_for_arch "arm64" "$TMP_DIR/TouchBarCanvas-arm64" "$TMP_DIR/tbc-arm64"
  compile_for_arch "x86_64" "$TMP_DIR/TouchBarCanvas-x86_64" "$TMP_DIR/tbc-x86_64"
  lipo -create "$TMP_DIR/TouchBarCanvas-arm64" "$TMP_DIR/TouchBarCanvas-x86_64" -output "$APP/Contents/MacOS/TouchBarCanvas"
  lipo -create "$TMP_DIR/tbc-arm64" "$TMP_DIR/tbc-x86_64" -output "$APP/Contents/MacOS/tbc"
else
  ARCH="$(uname -m)"
  compile_for_arch "$ARCH" "$APP/Contents/MacOS/TouchBarCanvas" "$APP/Contents/MacOS/tbc"
fi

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
