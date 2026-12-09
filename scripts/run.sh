#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/scripts/build.sh"
pkill -x TouchBarCanvas 2>/dev/null || true
for _ in $(seq 1 20); do
  pgrep -x TouchBarCanvas >/dev/null 2>&1 || break
  sleep 0.1
done
open "$ROOT/build/TouchBarCanvas.app"
