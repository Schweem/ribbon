# TouchBar Canvas

A zero-dependency, config-driven Touch Bar engine for macOS written in Swift 6.

Inspired by [touchbar-layers](../touchbar-layers/README.md), TouchBar Canvas provides a clean, OLED-friendly foundation for a customizable daily-driver Touch Bar—with stock-parity hardware controls, live JSON hot-reload, app-focus & modifier-peek state switching, and an extensible widget registry ready for custom scripts and telemetry.

## Quick Start

```bash
# Build only -> build/TouchBarCanvas.app
./scripts/build.sh

# Build, stop any running instance, and launch
./scripts/run.sh

# Build and install to /Applications (or ~/Applications)
# Pass --configure-touchbar to ensure macOS Control Strip is enabled for Native/Quit
# Pass --install-cli to symlink `tbc` into /usr/local/bin (or ~/.local/bin)
./scripts/install.sh --install-cli

# Run modular unit test suites in app/Tests/ (compiled with -swift-version 6)
./scripts/test.sh
```

**Requirements:**
- MacBook Pro with a Touch Bar running macOS 15+
- Xcode Command Line Tools (`swiftc`)

## Configuration & In-App Settings

Open **Settings…** (`Cmd+,`) from the TouchBar Canvas menu bar icon to configure everything visually:
- **General:** Launch at Login (`SMAppService`), default state, manual override mode, Accessibility / Control Strip diagnostics, and config file actions (Reveal, Open, Reload, Reset to Defaults).
- **Appearance & OLED:** Live-preview sliders for pill height, corner radius, opacity, icon size, spacing, Pixel Shift, and Idle Dimming.
- **Rules & Triggers:** Ordered app-focus rules (with Running Apps picker & `.app` chooser) and modifier-key peeks.
- **States & Layout:** Visual OLED Touch Bar strip preview, categorized widget palette (`WidgetCatalog`), metadata-driven widget options, tap/long-press action editor, and raw JSON options fallback.

You can also edit the JSON configuration directly at:

```text
~/.config/touchbar-canvas/config.json
```

Override the path for testing with `TBC_CONFIG=/path/to/config.json`.

Edits hot-reload automatically (~150ms debounce, including symlinked configs). If you save invalid JSON, the last good layout stays active and the menu bar icon shows a warning dot with details in the menu.

You can also toggle native Touch Bar passthrough per app directly from the menu bar (**Use Native Touch Bar for \<App\>**).

See [config/default-config.json](config/default-config.json) for the full default setup (including `main`, Option-peek `controls` "Quick Tools", and `native` stock passthrough).

### Built-In Daily-Driver Widgets

Alongside stock-parity controls (`brightness`, `kbBrightness`, `volume`, `media`, `clock`, `battery`, `esc`, `button`, `stateButton`, `label`, `spacer`), TouchBar Canvas ships five rich daily-driver widgets configurable via **Settings → States & Layout** or JSON:
- **`audioOutput`:** Event-driven CoreAudio output switcher (Speakers ↔ AirPods ↔ USB DAC); tap to cycle, long-press to open macOS Sound Settings.
- **`micMute`:** One-tap hardware microphone mute toggle with unmistakable red muted pill state and input-gain fallback for built-in/USB mics.
- **`nowPlaying`:** Live track & artist pill (MediaRemote + lazy running-player fallback for Spotify/Music/TV); tap to play/pause, swipe to skip, long-press to focus the player.
- **`pomodoro`:** Stateful focus timer with optional progress underline that keeps counting across Touch Bar state switches; tap to start/pause, long-press to reset.
- **`appDock`:** Zero-polling (`NSWorkspace`) dock of running MRU and/or pinned macOS app icons with active highlight and running indicators.

### Scriptable Telemetry (`telemetry`)

Add file-watched, command-polled, or IPC-pushed JSON status/gauge tiles without any external dependencies compiled into the app. Ready-to-use zero-dependency scripts in `examples/`:
- [examples/git-status.sh](examples/git-status.sh) — Git branch + dirty/ahead-behind indicator (`command` mode)
- [examples/system-stats.sh](examples/system-stats.sh) — Multi-segment CPU & RAM gauges (`command` mode)
- [examples/claude-code-hook.sh](examples/claude-code-hook.sh) — Live `tbc push` hook helper for Claude Code / CLI agents (`ipc` mode)
- [examples/disk-free.sh](examples/disk-free.sh) & [examples/mock-ai-usage.sh](examples/mock-ai-usage.sh) — Disk space & file-watched multi-segment examples

```json
{
  "type": "telemetry",
  "options": {
    "source": "file",
    "path": "~/.cache/touchbar-canvas/ai-usage.json",
    "staleAfterSeconds": 900,
    "placeholder": "AI N/A"
  }
}
```

```json
{
  "type": "telemetry",
  "options": {
    "source": "command",
    "command": "/path/to/touchbar-canvas/examples/disk-free.sh",
    "intervalSeconds": 30
  }
}
```

### CLI & External IPC (`tbc`)

TouchBar Canvas runs an event-driven local Unix domain socket server (`/tmp/touchbar-canvas-<uid>.sock`, `0600` permissions, overridable via `TBC_SOCKET`) controlled by the bundled `tbc` CLI (`TouchBarCanvas.app/Contents/MacOS/tbc`):

```bash
tbc ping
tbc status --json
tbc states
tbc state controls          # switch to a state (use 'auto' to clear override)
tbc toggle-native           # toggle native macOS Touch Bar passthrough
tbc reload                  # reload config.json immediately
tbc settings layout         # open Settings directly to a tab

# Push live data into a telemetry widget configured with "source": "ipc", "key": "claude"
tbc push claude --symbol sparkles --label 5h --value 82% --progress 0.82
tbc clear claude
```

See [examples/tbc-integrations.md](examples/tbc-integrations.md) for tmux, Neovim, AI coding agent, and Raycast recipes.

## Permissions

- **Volume, brightness, keyboard backlight, battery, clock, app switching, and app launch** work without extra permissions.
- **Synthetic keys (`esc`, `keystroke`) and global modifier peek** require granting TouchBar Canvas access under **System Settings → Privacy & Security → Accessibility** (accessible from the menu bar when not yet trusted).

> **Dev note:** Ad-hoc signing (`codesign --sign -`) changes the binary hash on every rebuild and can invalidate macOS Accessibility grants until re-enabled. To keep Accessibility grants across rebuilds, create a persistent self-signed code-signing certificate named `TouchBar Canvas Dev` in **Keychain Access → Certificate Assistant → Create a Certificate…** (Identity Type: Self Signed Root, Certificate Type: Code Signing) — `scripts/build.sh` will automatically pick it up (or set `TBC_SIGN_IDENTITY`).

## Power & Efficiency

- **Event-driven updates:** Battery uses IOKit power-source run-loop notifications, the clock aligns to minute boundaries (1s only when displaying seconds), and `ScreenshotOverlayMonitor` drops to zero resident polling when idle with Accessibility granted.
- **Coalesced timers & idle hygiene:** Active timers set `timer.tolerance` for macOS CPU coalescing; HID-aware idle dimming avoids false dims while typing/mousing and pauses hardware brightness polling while dimmed; brightness display IDs are cached across polls and refreshed on display changes; command-mode telemetry skips redundant JSON decoding/view rebuilds when output bytes are unchanged.
- **Compositor corner respect:** Settings UI chrome automatically adapts to macOS `NSConvolutionOverride1` corner-radius overrides while keeping OLED Touch Bar previews strictly bound to `theme.cornerRadius`.

## Architecture & Roadmap

- [SPEC.md](SPEC.md) — Current v1.4.0 shipped architecture, config schema, services, built-in widgets, telemetry, Settings & Visual Layout Editor, external IPC & `tbc` CLI, and modular `app/Tests/`.
- [NEXT_PASS_SPEC.md](NEXT_PASS_SPEC.md) — Pass 7 implementation spec (shipped in v1.4.0).
