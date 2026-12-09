#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/scripts/build.sh"
pkill -x TouchBarCanvas 2>/dev/null || true
open "$ROOT/build/TouchBarCanvas.app"
