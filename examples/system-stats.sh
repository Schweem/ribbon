#!/bin/bash
set -euo pipefail

# Zero-dependency macOS CPU & Memory multi-segment TelemetryPayload provider.
# Usage: ./examples/system-stats.sh

NOW="$(date +%s)"

NCPU="$(sysctl -n hw.ncpu 2>/dev/null || printf '1')"
[ "$NCPU" -ge 1 ] 2>/dev/null || NCPU=1

CPU_SUM=""
if PS_OUT="$(ps -A -o %cpu= 2>/dev/null)"; then
  CPU_SUM="$(printf '%s\n' "$PS_OUT" | awk '{ s += $1 } END { printf "%.2f", s + 0 }')"
else
  LOAD1="$(sysctl -n vm.loadavg 2>/dev/null | awk '{ gsub(/[^0-9.]/, "", $2); print $2 + 0 }' || printf '0')"
  CPU_SUM="$(awk -v l="$LOAD1" 'BEGIN { printf "%.2f", l * 100.0 }')"
fi
MEM_TOTAL="$(sysctl -n hw.memsize 2>/dev/null || printf '0')"
PAGE_SIZE="$(pagesize 2>/dev/null || printf '4096')"

VM_OUT="$(vm_stat 2>/dev/null || true)"
MEM_USED_PAGES="$(printf '%s\n' "$VM_OUT" | awk '
  /Pages active:/ { gsub(/\./, "", $3); active = $3 }
  /Pages wired down:/ { gsub(/\./, "", $4); wired = $4 }
  /Pages occupied by compressor:/ { gsub(/\./, "", $5); comp = $5 }
  END { printf "%.0f", active + wired + comp }
')"

awk -v now="$NOW" -v cpu_sum="$CPU_SUM" -v ncpu="$NCPU" \
    -v mem_total="$MEM_TOTAL" -v page_size="$PAGE_SIZE" -v used_pages="$MEM_USED_PAGES" '
BEGIN {
  cpu_pct = (ncpu > 0) ? (cpu_sum / ncpu) : 0
  if (cpu_pct < 0) cpu_pct = 0
  if (cpu_pct > 100) cpu_pct = 100
  cpu_prog = cpu_pct / 100.0
  cpu_col = (cpu_pct < 60) ? "green" : ((cpu_pct < 85) ? "yellow" : "red")

  mem_used = used_pages * page_size
  mem_pct = (mem_total > 0) ? ((mem_used / mem_total) * 100.0) : 0
  if (mem_pct < 0) mem_pct = 0
  if (mem_pct > 100) mem_pct = 100
  mem_prog = mem_pct / 100.0
  mem_col = (mem_pct < 70) ? "green" : ((mem_pct < 85) ? "yellow" : "red")

  printf "{\"symbol\":\"cpu\",\"updatedAt\":%s,\"segments\":[", now
  printf "{\"label\":\"CPU\",\"value\":\"%.0f%%\",\"progress\":%.3f,\"color\":\"%s\"},", cpu_pct, cpu_prog, cpu_col
  printf "{\"label\":\"RAM\",\"value\":\"%.0f%%\",\"progress\":%.3f,\"color\":\"%s\"}", mem_pct, mem_prog, mem_col
  printf "]}\n"
}'
