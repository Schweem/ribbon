#!/bin/bash
set -euo pipefail

# Zero-dependency Git repository status telemetry provider for TouchBar Canvas.
# Usage: ./examples/git-status.sh [repo_path]

TARGET_DIR="${1:-$PWD}"
NOW="$(date +%s)"

json_escape() {
  printf '%s' "$1" | awk '
    BEGIN { ORS="" }
    {
      gsub(/\\/, "\\\\")
      gsub(/"/, "\\\"")
      gsub(/\t/, "\\t")
      if (NR > 1) printf "\\n"
      printf "%s", $0
    }'
}

if [ ! -d "$TARGET_DIR" ] || ! git -C "$TARGET_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  printf '{"symbol":"arrow.triangle.branch","label":"git","value":"—","color":"gray","updatedAt":%s}\n' "$NOW"
  exit 0
fi

BRANCH="$(git -C "$TARGET_DIR" symbolic-ref --short HEAD 2>/dev/null || git -C "$TARGET_DIR" rev-parse --short HEAD 2>/dev/null || printf 'HEAD')"
if [ "${#BRANCH}" -gt 18 ]; then
  BRANCH="${BRANCH:0:17}…"
fi

STATUS_OUT="$(git -C "$TARGET_DIR" status --porcelain=v1 2>/dev/null || true)"
STAGED=0
MODIFIED=0
UNTRACKED=0

if [ -n "$STATUS_OUT" ]; then
  COUNTS="$(printf '%s\n' "$STATUS_OUT" | awk '
    {
      x = substr($0, 1, 1)
      y = substr($0, 2, 1)
      if (x == "?" && y == "?") {
        untracked++
      } else {
        if (x != " " && x != "") staged++
        if (y != " " && y != "") modified++
      }
    }
    END { printf "%d %d %d", staged+0, modified+0, untracked+0 }
  ')"
  read -r STAGED MODIFIED UNTRACKED <<< "$COUNTS"
fi

AHEAD=0
BEHIND=0
if AB="$(git -C "$TARGET_DIR" rev-list --left-right --count '@{upstream}...HEAD' 2>/dev/null)"; then
  read -r BEHIND AHEAD <<< "$AB"
fi

PARTS=()
DIRTY=$((STAGED + MODIFIED + UNTRACKED))
if [ "$STAGED" -gt 0 ]; then
  PARTS+=("+$STAGED")
fi
UNSTAGED=$((MODIFIED + UNTRACKED))
if [ "$UNSTAGED" -gt 0 ]; then
  PARTS+=("~$UNSTAGED")
fi
if [ "$AHEAD" -gt 0 ]; then
  PARTS+=("↑$AHEAD")
fi
if [ "$BEHIND" -gt 0 ]; then
  PARTS+=("↓$BEHIND")
fi

if [ "${#PARTS[@]}" -eq 0 ]; then
  VALUE="clean"
  COLOR="green"
else
  VALUE="${PARTS[*]}"
  if [ "$DIRTY" -gt 0 ]; then
    COLOR="orange"
  else
    COLOR="teal"
  fi
fi

ESC_BRANCH="$(json_escape "$BRANCH")"
ESC_VALUE="$(json_escape "$VALUE")"

printf '{"symbol":"arrow.triangle.branch","label":"%s","value":"%s","color":"%s","updatedAt":%s}\n' \
  "$ESC_BRANCH" "$ESC_VALUE" "$COLOR" "$NOW"
