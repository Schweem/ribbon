#!/bin/bash
set -euo pipefail

# TouchBar Canvas live status hook for Claude Code (or any CLI coding agent).
# Pushes live status to a telemetry widget configured with:
#   { "type": "telemetry", "options": { "source": "ipc", "key": "claude", "placeholder": "Idle" } }
#
# Usage:
#   ./examples/claude-code-hook.sh start [label]
#   ./examples/claude-code-hook.sh tool <tool_name>
#   ./examples/claude-code-hook.sh done [label]
#   ./examples/claude-code-hook.sh clear
#
# Set TBC_KEY to override the IPC telemetry key (default: "claude").

KEY="${TBC_KEY:-claude}"
ACTION="${1:-}"
shift || true
DETAIL="${*:-}"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

find_tbc() {
  if command -v tbc >/dev/null 2>&1; then
    command -v tbc
    return 0
  fi
  local candidates=(
    "/usr/local/bin/tbc"
    "$HOME/.local/bin/tbc"
    "/Applications/TouchBarCanvas.app/Contents/MacOS/tbc"
    "$HOME/Applications/TouchBarCanvas.app/Contents/MacOS/tbc"
    "$SCRIPT_DIR/../build/TouchBarCanvas.app/Contents/MacOS/tbc"
  )
  for path in "${candidates[@]}"; do
    if [ -x "$path" ]; then
      printf '%s\n' "$path"
      return 0
    fi
  done
  return 1
}

if ! TBC_BIN="$(find_tbc)"; then
  exit 0
fi

case "$ACTION" in
  start)
    LABEL="${DETAIL:-Thinking}"
    "$TBC_BIN" push "$KEY" --symbol "sparkles" --label "Claude" --value "$LABEL" --color "teal" >/dev/null 2>&1 || true
    ;;
  tool)
    TOOL_NAME="${DETAIL:-Running}"
    "$TBC_BIN" push "$KEY" --symbol "hammer.fill" --label "Claude" --value "$TOOL_NAME" --color "orange" >/dev/null 2>&1 || true
    ;;
  done)
    LABEL="${DETAIL:-Done}"
    "$TBC_BIN" push "$KEY" --symbol "checkmark.circle.fill" --label "Claude" --value "$LABEL" --color "green" >/dev/null 2>&1 || true
    ;;
  clear)
    "$TBC_BIN" clear "$KEY" >/dev/null 2>&1 || true
    ;;
  *)
    cat >&2 <<EOF
Usage: $(basename "$0") <start [label]|tool <name>|done [label]|clear>
EOF
    exit 2
    ;;
esac
