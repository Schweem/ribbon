#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ARCH="$(uname -m)"
MODULE_CACHE="${TMPDIR:-/tmp}/touchbar-canvas-swift-module-cache"
BIN="/tmp/touchbar-canvas-tests"
CLI_BIN="/tmp/tbc-test-cli"
trap 'rm -f "$BIN" "$CLI_BIN"' EXIT

SOURCES=()
for f in "$ROOT"/app/Sources/*.swift; do
  [ "$(basename "$f")" = "main.swift" ] && continue
  SOURCES+=("$f")
done

TESTS=()
for f in "$ROOT"/app/Tests/*.swift; do
  TESTS+=("$f")
done

swiftc -swift-version 6 -O -module-cache-path "$MODULE_CACHE" -target "${ARCH}-apple-macos13.0" \
  "${SOURCES[@]}" "${TESTS[@]}" -o "$BIN"

TBC_ROOT="$ROOT" "$BIN"

swiftc -swift-version 6 -O -module-cache-path "$MODULE_CACHE" -target "${ARCH}-apple-macos13.0" \
  "$ROOT/app/Sources/IPCProtocol.swift" "$ROOT/cli/main.swift" -o "$CLI_BIN"

"$CLI_BIN" --help >/dev/null
"$CLI_BIN" --version >/dev/null
echo "[PASS] tbc CLI smoke check"

"$ROOT/examples/git-status.sh" "$ROOT" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["symbol"]=="arrow.triangle.branch" and d["label"] and d["value"]'
"$ROOT/examples/system-stats.sh" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["symbol"]=="cpu" and len(d["segments"])==2'
echo "[PASS] telemetry provider scripts JSON smoke check"
