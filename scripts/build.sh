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
APP="$ROOT/build/Ribbon.app"
MIN_MACOS="13.0"
MODULE_CACHE="${TMPDIR:-/tmp}/ribbon-swift-module-cache"

SWIFT_MAJOR="$(swiftc --version 2>/dev/null | sed -nE 's/.*Apple Swift version ([0-9]+)\..*/\1/p' | head -n 1 || true)"
if [ -n "$SWIFT_MAJOR" ] && [ "$SWIFT_MAJOR" -lt 6 ]; then
  echo "Error: Ribbon requires Swift 6+ (Xcode 16+ / Command Line Tools 16+), found Swift $SWIFT_MAJOR." >&2
  exit 1
fi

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
  swiftc -swift-version 6 -O -module-cache-path "$MODULE_CACHE" -target "${arch}-apple-macos${MIN_MACOS}" "$ROOT"/app/Sources/*.swift -o "$app_out"
  swiftc -swift-version 6 -O -module-cache-path "$MODULE_CACHE" -target "${arch}-apple-macos${MIN_MACOS}" "$ROOT/app/Sources/IPCProtocol.swift" "$ROOT/cli/main.swift" -o "$cli_out"
}

if [ "$UNIVERSAL" -eq 1 ]; then
  TMP_DIR="$(mktemp -d /tmp/ribbon-universal.XXXXXX)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  compile_for_arch "arm64" "$TMP_DIR/Ribbon-arm64" "$TMP_DIR/ribbon-cli-arm64"
  compile_for_arch "x86_64" "$TMP_DIR/Ribbon-x86_64" "$TMP_DIR/ribbon-cli-x86_64"
  lipo -create "$TMP_DIR/Ribbon-arm64" "$TMP_DIR/Ribbon-x86_64" -output "$APP/Contents/MacOS/Ribbon"
  lipo -create "$TMP_DIR/ribbon-cli-arm64" "$TMP_DIR/ribbon-cli-x86_64" -output "$APP/Contents/MacOS/ribbon-cli"
else
  ARCH="$(uname -m)"
  compile_for_arch "$ARCH" "$APP/Contents/MacOS/Ribbon" "$APP/Contents/MacOS/ribbon-cli"
fi

SIGN_ID="${RIBBON_SIGN_IDENTITY:-${TBC_SIGN_IDENTITY:-}}"
if [ -z "$SIGN_ID" ]; then
  FOUND_ID="$(security find-identity -v -p codesigning 2>/dev/null | grep -iE '"(Ribbon|TouchBar Canvas) Dev"' | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
  if [ -n "$FOUND_ID" ]; then
    SIGN_ID="$FOUND_ID"
  else
    SIGN_ID="-"
  fi
fi

codesign --force --sign "$SIGN_ID" "$APP/Contents/MacOS/ribbon-cli" >/dev/null
codesign --force --sign "$SIGN_ID" "$APP" >/dev/null

echo "Signed with: $SIGN_ID"
echo "Built: $APP"
