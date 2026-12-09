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
./scripts/install.sh

# Run unit checks (compiled with -swift-version 6)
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

See [config/default-config.json](config/default-config.json) for the full default setup (including `main`, Option-peek `controls`, and `native` stock passthrough).

### Scriptable Telemetry (`telemetry`)

Add file-watched or command-polled JSON status/gauge tiles without any external dependencies compiled into the app. See [examples/mock-ai-usage.sh](examples/mock-ai-usage.sh) and [examples/disk-free.sh](examples/disk-free.sh):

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

## Permissions

- **Volume, brightness, keyboard backlight, battery, clock, app switching, and app launch** work without extra permissions.
- **Synthetic keys (`esc`, `keystroke`) and global modifier peek** require granting TouchBar Canvas access under **System Settings → Privacy & Security → Accessibility** (accessible from the menu bar when not yet trusted).

> **Dev note:** Ad-hoc signing (`codesign --sign -`) changes the binary hash on every rebuild and can invalidate macOS Accessibility grants until re-enabled. To keep Accessibility grants across rebuilds, create a persistent self-signed code-signing certificate named `TouchBar Canvas Dev` in **Keychain Access → Certificate Assistant → Create a Certificate…** (Identity Type: Self Signed Root, Certificate Type: Code Signing) — `scripts/build.sh` will automatically pick it up (or set `TBC_SIGN_IDENTITY`).

## Architecture & Roadmap

- [SPEC.md](SPEC.md) — Current v1.2 shipped architecture, config schema, services, built-in widgets, telemetry, Settings & Visual Layout Editor, and Pass 5–7 roadmap.
- [NEXT_PASS_SPEC.md](NEXT_PASS_SPEC.md) — Pass 4 handover spec (shipped).
