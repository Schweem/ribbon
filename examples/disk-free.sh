#!/bin/bash
set -euo pipefail

# Emit free disk space on / as TelemetryPayload JSON for command-mode testing.
LINE="$(df -k / | awk 'NR==2 {print $2, $4}')"
TOTAL_KB="${LINE%% *}"
AVAIL_KB="${LINE##* }"

awk -v total="$TOTAL_KB" -v avail="$AVAIL_KB" 'BEGIN {
  used = total - avail
  pct = (total > 0) ? (used / total) : 0
  avail_gb = avail / (1024 * 1024)
  color = (pct < 0.70) ? "green" : ((pct < 0.85) ? "yellow" : "red")
  printf "{\"symbol\":\"internaldrive\",\"label\":\"SSD\",\"value\":\"%.0fG\",\"progress\":%.3f,\"color\":\"%s\"}\n", avail_gb, pct, color
}'
