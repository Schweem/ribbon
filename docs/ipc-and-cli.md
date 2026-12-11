# IPC Protocol, `ribbon` CLI & Integrations

Ribbon exposes an event-driven local Unix domain socket and a zero-dependency companion `ribbon` CLI so terminal tools, editors, launchers, and AI coding agents can switch Touch Bar states and push live telemetry with zero polling.

Install the CLI onto your `PATH` with:

```bash
./scripts/install.sh --install-cli
```

(The binary is also built directly at `build/Ribbon.app/Contents/MacOS/ribbon-cli`.)

---

## `ribbon` CLI Reference

```text
ribbon [global options] <command> [args]
```

### Global Options

* `--socket <path>` — Override Unix socket path (default: `$RIBBON_SOCKET` or `/tmp/ribbon-<uid>.sock`)
* `--json` — Output raw JSON (for scripting / `jq`)
* `-h`, `--help` — Show help
* `--version` — Show CLI version

### Commands

| Command | Description |
|---|---|
| `ribbon ping` | Verify Ribbon is running |
| `ribbon status` | Show active state, priority layer, config path, and active telemetry keys |
| `ribbon states` | List configured states |
| `ribbon state <id\|auto>` | Switch to state `<id>`, or pass `auto` to clear manual override |
| `ribbon toggle-native` | Toggle between native macOS Touch Bar and custom state |
| `ribbon reload` | Reload `config.json` immediately |
| `ribbon settings [general\|appearance\|triggers\|layout]` | Open Settings (optionally to a specific tab) |
| `ribbon push <key> [options]` | Push a live `TelemetryPayload` to an IPC telemetry widget |
| `ribbon clear <key>` | Clear pushed telemetry for `<key>` (restores placeholder) |

### `ribbon push` Options

* `--json '<json>'` — Decode a raw `TelemetryPayload` JSON string
* `--stdin` — Read `TelemetryPayload` JSON from stdin (max 64 KiB)
* `--symbol <sf>` — SF Symbol name
* `--title <str>` — Tile title
* `--label <str>` — Metric label
* `--value <str>` — Metric value
* `--progress <0..1>` — Meter fill progress (`0.0` to `1.0`)
* `--detail <str>` — Secondary detail text
* `--color <spec>` — Hex or named color (e.g. `#00C7BE`, `teal`, `orange`)
* `--stale-after <sec>` — Staleness threshold in seconds
* `--updated-at <unix>` — Explicit Unix timestamp in seconds

---

## Unix Socket & NDJSON Protocol

* **Transport:** Event-driven `AF_UNIX` `SOCK_STREAM` server (`DispatchSource.makeReadSource`, zero idle CPU) bound at `/tmp/ribbon-<uid>.sock` (overridable via `RIBBON_SOCKET`) with `0600` permissions, 64 KiB per-request limit, and clean `unlink` on shutdown.
* **Framing:** Single-line newline-delimited JSON (`IPCRequest` → `IPCResponse`).
* **Supported `cmd` values:** `ping`, `status`, `listStates`, `setState`, `clearManual`, `toggleNative`, `reload`, `openSettings`, `pushTelemetry`, `clearTelemetry`.
* **Push telemetry semantics:** `IPCTelemetryStore` caches pushed `TelemetryPayload` entries in memory by `key`, immediately delivers cached values on widget `mount()`, skips redundant redraws on identical payload values, and restores placeholders on `clearTelemetry`.

Example raw request over `nc`:

```bash
printf '{"cmd":"status"}\n' | nc -U "/tmp/ribbon-$(id -u).sock"
```

---

## Integration Recipes

### 1. Add an IPC Telemetry Widget to `config.json`

```json
{
  "type": "telemetry",
  "options": {
    "source": "ipc",
    "key": "claude",
    "placeholder": "AI Idle",
    "staleAfterSeconds": 900,
    "autoColor": "remaining"
  }
}
```

### 2. tmux Hooks

Push the active tmux session & window name into a `"source": "ipc", "key": "tmux"` telemetry tile whenever you switch windows or panes:

```tmux
# ~/.tmux.conf
set-hook -g window-linked          'run-shell -b "ribbon push tmux --symbol terminal --label #S --value #W >/dev/null 2>&1 || true"'
set-hook -g session-window-changed 'run-shell -b "ribbon push tmux --symbol terminal --label #S --value #W >/dev/null 2>&1 || true"'
set-hook -g client-detached        'run-shell -b "ribbon clear tmux >/dev/null 2>&1 || true"'
```

Or switch directly to a custom `tmux` Touch Bar state on focus:

```tmux
set-hook -g client-attached 'run-shell -b "ribbon state tmux >/dev/null 2>&1 || true"'
set-hook -g client-detached 'run-shell -b "ribbon state auto >/dev/null 2>&1 || true"'
```

### 3. Neovim (Mode & LSP Diagnostics Push)

Drop into your Neovim config (`init.lua`) to push the current filename and error/warning counts to a `"key": "nvim"` telemetry tile:

```lua
local function push_ribbon_nvim()
  local errors = #vim.diagnostic.get(0, { severity = vim.diagnostic.severity.ERROR })
  local warns = #vim.diagnostic.get(0, { severity = vim.diagnostic.severity.WARN })
  local name = vim.fn.expand("%:t")
  if name == "" then name = "[No Name]" end
  local color = errors > 0 and "red" or (warns > 0 and "orange" or "green")
  local value = string.format("E:%d W:%d", errors, warns)
  vim.fn.jobstart({ "ribbon", "push", "nvim", "--symbol", "chevron.left.forwardslash.chevron.right", "--label", name, "--value", value, "--color", color })
end

vim.api.nvim_create_autocmd({ "BufEnter", "DiagnosticChanged", "FocusGained" }, {
  callback = push_ribbon_nvim,
})
```

### 4. AI Coding Agent / Shell Script

Push a live progress gauge and status label directly from a hook or cron script (see also [examples/claude-code-hook.sh](../examples/claude-code-hook.sh)):

```bash
ribbon push claude \
  --symbol sparkles \
  --label 5h \
  --value 82% \
  --progress 0.82 \
  --detail "resets 2h"
```

Or push multi-segment JSON via `--stdin`:

```bash
cat <<'EOF' | ribbon push claude --stdin
{
  "symbol": "sparkles",
  "segments": [
    { "label": "5h", "value": "82%", "progress": 0.82 },
    { "label": "7d", "value": "64%", "progress": 0.64 }
  ]
}
EOF
```

Clear the tile when done:

```bash
ribbon clear claude
```

### 5. Raycast Script Command

Save as `toggle-native-touchbar.sh` in your Raycast Script Commands folder:

```bash
#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Toggle Native Touch Bar
# @raycast.mode silent

# Optional parameters:
# @raycast.icon ⌨️
# @raycast.packageName Ribbon

ribbon toggle-native
```
