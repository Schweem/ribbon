#!/bin/bash
set -euo pipefail

CACHE_DIR="${HOME}/.cache/touchbar-canvas"
OUT_FILE="${CACHE_DIR}/ai-usage.json"
TMP_FILE="${OUT_FILE}.tmp.$$"

mkdir -p "$CACHE_DIR"
NOW="$(date +%s)"

cat > "$TMP_FILE" <<EOF
{
  "symbol": "sparkles",
  "title": "Claude",
  "updatedAt": ${NOW},
  "staleAfterSeconds": 900,
  "segments": [
    { "label": "5h", "value": "83%", "progress": 0.83, "detail": "3h 20m", "color": "green" },
    { "label": "7d", "value": "41%", "progress": 0.41, "detail": "2d 14h", "color": "yellow" }
  ]
}
EOF

mv "$TMP_FILE" "$OUT_FILE"
echo "Wrote $OUT_FILE (updatedAt=$NOW)"
