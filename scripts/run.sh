#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/scripts/build.sh"
pkill -x Ribbon 2>/dev/null || true
for _ in $(seq 1 20); do
  pgrep -x Ribbon >/dev/null 2>&1 || break
  sleep 0.1
done
open "$ROOT/build/Ribbon.app"
