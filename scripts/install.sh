#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/scripts/build.sh"

DEST_DIR="/Applications"
if [ ! -w "$DEST_DIR" ]; then
  DEST_DIR="$HOME/Applications"
  mkdir -p "$DEST_DIR"
fi
DEST_APP="$DEST_DIR/TouchBarCanvas.app"

pkill -x TouchBarCanvas 2>/dev/null || true
for _ in $(seq 1 20); do
  pgrep -x TouchBarCanvas >/dev/null 2>&1 || break
  sleep 0.1
done

rm -rf "$DEST_APP"
cp -R "$ROOT/build/TouchBarCanvas.app" "$DEST_APP"
echo "Installed: $DEST_APP"
open "$DEST_APP"
