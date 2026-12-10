#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ARCH="$(uname -m)"
BIN="/tmp/touchbar-canvas-tests"
trap 'rm -f "$BIN"' EXIT

SOURCES=()
for f in "$ROOT"/app/Sources/*.swift; do
  [ "$(basename "$f")" = "main.swift" ] && continue
  SOURCES+=("$f")
done

TESTS=()
for f in "$ROOT"/app/Tests/*.swift; do
  TESTS+=("$f")
done

swiftc -swift-version 6 -O -module-cache-path /tmp/swift-module-cache -target "${ARCH}-apple-macos15.0" \
  "${SOURCES[@]}" "${TESTS[@]}" -o "$BIN"

TBC_ROOT="$ROOT" "$BIN"
