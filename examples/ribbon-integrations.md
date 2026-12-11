# Ribbon CLI Integration Recipes

Once `ribbon` is linked onto your `PATH` (e.g. `./scripts/install.sh --install-cli`), you can drive Touch Bar states and push live IPC telemetry from terminal tools, editors, launchers, and AI coding agents with zero polling.

---

## 1. Add an IPC Telemetry Widget to `config.json`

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

---

## 2. tmux Hooks

Push the active tmux session & window name into a `"source": "ipc", "key": "tmux"` telemetry tile whenever you switch windows or panes:

```tmux
# ~/.tmux.conf
set-hook -g window-linked       'run-shell -b "ribbon push tmux --symbol terminal --label #S --value #W >/dev/null 2>&1 || true"'
set-hook -g session-window-changed 'run-shell -b "ribbon push tmux --symbol terminal --label #S --value #W >/dev/null 2>&1 || true"'
set-hook -g client-detached     'run-shell -b "ribbon clear tmux >/dev/null 2>&1 || true"'
```

Or switch directly to a custom `tmux` Touch Bar state on focus:

```tmux
set-hook -g client-attached 'run-shell -b "ribbon state tmux >/dev/null 2>&1 || true"'
set-hook -g client-detached 'run-shell -b "ribbon state auto >/dev/null 2>&1 || true"'
```

---

## 3. Neovim (Mode & LSP Diagnostics Push)

Drop into your Neovim config (`init.lua`) to push current filename and error/warning counts to a `"key": "nvim"` telemetry tile:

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

---

## 4. AI Coding Agent / Shell Script

Push a live progress gauge and status label directly from a hook or cron script:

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

---

## 5. Raycast Script Command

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
