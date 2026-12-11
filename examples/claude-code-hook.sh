#!/bin/bash
set -euo pipefail

# Ribbon live status hook for Claude Code (or any CLI coding agent).
# Pushes live status to a telemetry widget configured with:
#   { "type": "telemetry", "options": { "source": "ipc", "key": "claude", "placeholder": "Idle" } }
#
# Usage:
#   ./examples/claude-code-hook.sh start [label]
#   ./examples/claude-code-hook.sh tool <tool_name>
#   ./examples/claude-code-hook.sh done [label]
#   ./examples/claude-code-hook.sh clear
#
# Set RIBBON_KEY to override the IPC telemetry key (default: "claude").

KEY="${RIBBON_KEY:-claude}"
ACTION="${1:-}"
shift || true
DETAIL="${*:-}"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

find_ribbon() {
  if command -v ribbon >/dev/null 2>&1; then
    command -v ribbon
    return 0
  fi
  local candidates=(
    "/usr/local/bin/ribbon"
    "$HOME/.local/bin/ribbon"
    "/Applications/Ribbon.app/Contents/MacOS/ribbon-cli"
    "$HOME/Applications/Ribbon.app/Contents/MacOS/ribbon-cli"
    "$SCRIPT_DIR/../build/Ribbon.app/Contents/MacOS/ribbon-cli"
  )
  for path in "${candidates[@]}"; do
    if [ -x "$path" ]; then
      printf '%s\n' "$path"
      return 0
    fi
  done
  return 1
}

if ! RIBBON_BIN="$(find_ribbon)"; then
  exit 0
fi

case "$ACTION" in
  start)
    LABEL="${DETAIL:-Thinking}"
    "$RIBBON_BIN" push "$KEY" --symbol "sparkles" --label "Claude" --value "$LABEL" --color "teal" >/dev/null 2>&1 || true
    ;;
  tool)
    TOOL_NAME="${DETAIL:-Running}"
    "$RIBBON_BIN" push "$KEY" --symbol "hammer.fill" --label "Claude" --value "$TOOL_NAME" --color "orange" >/dev/null 2>&1 || true
    ;;
  done)
    LABEL="${DETAIL:-Done}"
    "$RIBBON_BIN" push "$KEY" --symbol "checkmark.circle.fill" --label "Claude" --value "$LABEL" --color "green" >/dev/null 2>&1 || true
    ;;
  clear)
    "$RIBBON_BIN" clear "$KEY" >/dev/null 2>&1 || true
    ;;
  *)
    cat >&2 <<EOF
Usage: $(basename "$0") <start [label]|tool <name>|done [label]|clear>
EOF
    exit 2
    ;;
esac
