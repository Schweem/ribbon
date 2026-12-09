# TouchBar Canvas — v1 Architecture & Implementation Spec (Shipped Baseline)

> **Status:** v1 Foundation Complete (Stages 1–3 implemented).
> For the next pass (footgun remediation, icon system, and scriptable telemetry widgets), see [NEXT_PASS_SPEC.md](NEXT_PASS_SPEC.md).

> **Goal:** An extensible, config-driven Touch Bar engine on macOS with stock-parity controls, live hot-reload, OLED protection (pixel shift + idle dim), and dynamic context switching—designed so custom modules, external telemetry, and future GUI customization sit cleanly on top of the same core.

---

## 1. Design Principles & Constraints

1. **Zero external dependencies.** Build is a single `swiftc` invocation (`scripts/build.sh`) linking only system frameworks (`AppKit`, `CoreAudio`, `AudioToolbox`, `IOKit`, `CoreGraphics`, `Carbon.HIToolbox`, `ApplicationServices`) plus runtime `dlopen` for private frameworks (`DFRFoundation`, `DisplayServices`, `CoreBrightness`, `login`).
2. **Swift 6 concurrency clean.** All UI, Touch Bar, and state-management types are `@MainActor`. Timers, file-system sources, and CoreAudio property listeners hop cleanly onto `@MainActor`.
3. **Config-first, GUI-ready.** Everything is driven by a typed, `Codable` `AppConfig` loaded from JSON and hot-reloaded on save. A future in-app SwiftUI editor window can read/write the exact same `AppConfig` and `WidgetRegistry` without a separate binary or IPC layer.
4. **Never break the bar on a bad edit.** If a user saves malformed JSON, log the error, show a warning dot on the menu bar icon with details in the menu, and keep the last valid configuration running.
5. **Lifecycle hygiene.** Every widget implements `mount()` and `unmount()`. Timers, CoreAudio listeners, and background observers only run while a widget is actually on screen.
6. **OLED-first defaults.** Pure black background (`#000000`), subtle low-alpha pills, no static bright borders, `PixelShifter` and idle dimming enabled by default.

---

## 2. Current Directory Structure

```text
touchbar-canvas/
├── README.md
├── SPEC.md                             # This file (v1 baseline)
├── NEXT_PASS_SPEC.md                   # Next pass handover spec (polish, icon, telemetry)
├── app/
│   ├── Info.plist
│   └── Sources/
│       ├── main.swift                  # AppDelegate, menu bar UI, single-instance & signal handling
│       ├── AppIcons.swift              # Menu bar & Control Strip tray template glyphs
│       ├── PrivateTB.swift             # DFRFoundation runtime bridge
│       ├── PixelShift.swift            # OLED PixelShifter (periodic subtle orbit)
│       ├── Config.swift                # Codable AppConfig, ThemeConfig, IdleDimConfig, JSONValue, color parser
│       ├── FileWatcher.swift           # Debounced parent-directory DispatchSource watcher (symlink-aware)
│       ├── ConfigStore.swift           # File loader, default seeding, semantic validation, hot-reload
│       ├── Actions.swift               # ActionConfig + ActionRunner (state, keystroke, mediaKey, shell, app, url, lock)
│       ├── WidgetCore.swift            # TouchBarWidget, ResolvedTheme, WidgetContext, WidgetRegistry, TouchTile, PillLabel, ScrubPillView, ExpandableScrubView, ScrubBarView
│       ├── SystemServices.swift        # VolumeService (CoreAudio), PolledLevelService, BrightnessService (DisplayServices), KeyboardBrightnessService (CoreBrightness), BatteryService (IOKit), SystemKeyPoster
│       ├── StockWidgets.swift          # Built-in widgets: esc, ScrubControlWidget (volume/brightness/kbBrightness), media, clock, battery, button, stateButton, label, spacer
│       ├── TelemetryWidget.swift       # Scriptable file-watched & command-polled JSON telemetry/meter widget
│       ├── StateManager.swift          # Priority stack (peek > manual > appRule > default) + TriggerEngine (app focus, modifier peek)
│       └── TouchBarHost.swift          # Route B single-container NSTouchBar host, idle dim, pixel shift sync, Control Strip tray, wake/sleep observers
├── config/
│   └── default-config.json             # Reference copy of default config
└── scripts/
    ├── build.sh
    └── run.sh
```

---

## 3. Configuration Schema & Hot Reload

### 3.1 File Location
* Default: `~/.config/touchbar-canvas/config.json`
* Override: `TBC_CONFIG` environment variable (useful for testing/dev).
* On first launch, if the file does not exist, `ConfigStore` creates `~/.config/touchbar-canvas/` and writes the default configuration.

### 3.2 JSON Schema (v1)

See [config/default-config.json](config/default-config.json) for the canonical full example. Top-level keys:

* `version`: `Int` (`1`)
* `defaultState`: `String` (e.g. `"main"`)
* `manualOverrideMode`: `"untilAppChange"` | `"sticky"` (default `"untilAppChange"`)
* `pixelShift`: `{ "enabled": Bool, "intervalSeconds": Double }`
* `idleDim`: `{ "enabled": Bool, "timeoutSeconds": Double, "dimAlpha": Double }`
* `theme`: `{ "pillHeight", "cornerRadius", "foregroundAlpha", "pillBackgroundAlpha", "iconSize", "minButtonWidth", "itemSpacing" }`
* `triggers`:
  * `appRules`: `[{ "bundleId"?: String, "appName"?: String, "state": String }]` (`bundleId` supports trailing `*` prefix match)
  * `modifierPeeks`: `[{ "modifier": "option"|"control"|"command"|"shift"|"fn", "state": String }]`
* `states`: `[{ "id": String, "name": String, "native"?: Bool, "items"?: [ItemConfig] }]`

### 3.3 Extensible `ItemConfig` + `JSONValue`
`ItemConfig` separates shared layout/gesture fields from widget-specific `options`:

```swift
struct ItemConfig: Codable, Equatable, Sendable {
    let type: String
    let id: String?
    let width: Double?
    let color: String?                  // "#RRGGBB", "#RRGGBBAA", or named ("teal", "red", "white", ...)
    let background: String?
    let options: [String: JSONValue]?   // Widget-specific configuration
    let onTap: ActionConfig?
    let onLongPress: ActionConfig?
}
```

### 3.4 Hot-Reload Mechanics (`ConfigStore` + `FileWatcher`)
* Watches the **resolved parent directory** of `config.json` with `DispatchSource.makeFileSystemObjectSource` (`.write`, `.rename`, `.attrib`, `.delete`) on `.main` so atomic save-and-rename editors and symlinked dotfiles work reliably.
* Debounces reload events by `150ms` via `DispatchWorkItem` and compares raw bytes before re-applying.
* On decode error: logs `DecodingError` to `stderr`, keeps `currentConfig` live, and sets `lastError` so the menu bar icon shows a warning dot and details in the menu.

---

## 4. Core Architecture

### 4.1 Route B Single-Container Host (`TouchBarHost`)
Rather than tearing down and re-presenting `NSTouchBar` on every state change (which causes visible flashing), `TouchBarHost` presents a single `NSTouchBar` containing one `RootContainerView` → horizontal `NSStackView` (`contentStack`).
* Custom ↔ custom state switches swap `contentStack`'s arranged subviews in place with zero flash.
* Switching to a `native: true` state dismisses the system-modal `NSTouchBar`, yielding cleanly to stock macOS / frontmost app Touch Bar items.
* `RootContainerView.hitTest(_:)` wakes the bar from idle OLED dimming on any touch.

### 4.2 `TouchBarWidget` Protocol & `WidgetRegistry`
* Widgets expose `view: NSView`, `handlesConfigGestures: Bool`, `mount()`, and `unmount()`.
* Special token `type == "flexibleSpace"` inserts an expanding spacer view directly into `contentStack`.
* Unknown `type` renders a muted `?<type>` pill instead of crashing.
* Widgets with `handlesConfigGestures == false` that define `onTap` or `onLongPress` are automatically wrapped in `TouchTile`.

### 4.3 `ActionConfig` & `ActionRunner`
Supported actions:

| `action` | Parameters | Behavior |
|---|---|---|
| `switchState` | `state: String` | Calls `StateManager.selectManual(_:)` |
| `toggleNative` | — | Toggles between the native state and previous custom state |
| `keystroke` | `keyCode: Int`, `modifiers?: [String]` | Synthetic `CGEvent` keyDown + keyUp |
| `mediaKey` | `key: String` | System-defined NX media key (`play`, `next`, `prev`, `mute`, `volUp`, `volDown`, `brightUp`, `brightDown`, `kbBrightUp`, `kbBrightDown`) |
| `launchApp` | `app: String` | Opens `/path/to/App.app` or bundle identifier via `NSWorkspace` |
| `openURL` | `url: String` | Opens URL via `NSWorkspace.shared.open` |
| `shell` | `command: String` | Runs `/bin/zsh -lc <command>` asynchronously on background queue |
| `lockScreen` | — | Calls `SACLockScreenImmediate` (`login.framework`), fallback `Ctrl+Cmd+Q` |
| `reloadConfig` | — | Forces immediate `ConfigStore.reload(force: true)` |

---

## 5. System Services (`SystemServices.swift`)

Shared services owned by `TouchBarHost` and injected via `WidgetContext`:

* **`VolumeService` (CoreAudio):** Reads/writes `VirtualMainVolume` and `kAudioDevicePropertyMute` on the default output device, registers live `AudioObjectPropertyListenerBlock`s only while subscribed, with NX key fallback.
* **`BrightnessService` (DisplayServices):** Runtime `dlopen` of `DisplayServicesGetBrightness` / `DisplayServicesSetBrightness` + 2s polling while mounted + NX key fallback.
* **`KeyboardBrightnessService` (CoreBrightness):** Runtime `dlopen` of `KeyboardBrightnessClient` (`brightnessForKeyboard:` / `setBrightness:forKeyboard:`) + 2s polling while mounted + NX key fallback.
* **`BatteryService` (IOKit.ps):** Reads percentage, charging state, and AC power status on demand.
* **`SystemKeyPoster`:** Posts synthetic `CGEvent` keyboard events and NX system-defined media keys.

---

## 6. Built-In Widgets (`StockWidgets.swift`)

| `type` | Styles / Visuals | Key `options` |
|---|---|---|
| `esc` | Compact `"esc"` pill sending `kVK_Escape` | `label`, `minWidth` |
| `volume` | `expand` (inline expanding slider), `pill` (scrub pill with `fill`/`line` gauge), `bar` (always-visible slider) | `style`, `expandedWidth`, `fillStyle`, `showBar`, `showPercent`, `barWidth`, `tapAction` (`"mute"`), `iconSize` |
| `brightness` | Same 3 styles (`expand`, `pill`, `bar`) for display brightness | `style`, `expandedWidth`, `fillStyle`, `showBar`, `showPercent`, `barWidth`, `tapAction` (`"toggle"`), `iconSize` |
| `kbBrightness` | Same 3 styles (`expand`, `pill`, `bar`) for keyboard backlight | Same as `brightness` |
| `media` | `grouped` (unified 3-segment capsule), `full` (3 separate pills), or default compact play/pause + swipe | `style`, `segmentWidth`, `iconSize` |
| `clock` | Monospaced `NSTextField` refreshed every 5s | `format` (default `"HH:mm"`), `fontSize` |
| `battery` | Dynamic SF Symbol + `%`, color-coded charging/low | `onlyOnBattery`, `hideWhenFull` |
| `button` | `PillLabel` with SF Symbol and/or text | `label`, `symbol`, `minWidth`, `iconSize` |
| `stateButton` | `PillLabel` highlighted when `target` is active | `label`, `symbol`, `target`, `minWidth`, `iconSize` |
| `label` | Static text/symbol display | `text`, `symbol`, `fontSize` |
| `spacer` | Fixed-width empty view | `width` (default `12`) |
| `telemetry` (`meter`) | File-watched or command-polled JSON status/gauge pill | `source` (`"file"`\|`"command"`), `path`, `command`, `intervalSeconds`, `timeoutSeconds`, `staleAfterSeconds`, `placeholder`, `barWidth`, `autoColor` |

---

## 7. Dynamic State Resolution & Triggers (`StateManager.swift`)

Priority stack (highest wins):
1. **Peek state** (`peekStateId`) — transient state while holding a configured modifier alone (`120ms` debounce, cancelled if a chorded key is pressed).
2. **Manual override** (`manualStateId`) — set by `stateButton`, `switchState`, or menu bar. Cleared on app-rule match when `manualOverrideMode == "untilAppChange"`.
3. **App-focus rule** (`appRuleStateId`) — updated on `NSWorkspace.didActivateApplicationNotification`.
4. **Default state** (`config.defaultState`).

---

## 8. v1 Implementation Status

### Stage 1 — Core Engine & Config Hot-Reload
- [x] `Config.swift` (`AppConfig`, `StateConfig`, `ItemConfig`, `JSONValue`, `ActionConfig`, `ThemeConfig`, `IdleDimConfig`, color parser, default config).
- [x] `ConfigStore.swift` (load/seed `~/.config/touchbar-canvas/config.json`, parent-dir `DispatchSource` hot-reload with debounce + safe fallback on decode error).
- [x] `WidgetCore.swift` (`TouchBarWidget`, `ResolvedTheme`, `WidgetContext`, `WidgetRegistry`, `TouchTile`, `PillLabel`, `ScrubPillView`, `ExpandableScrubView`, `ScrubBarView`).
- [x] `Actions.swift` (`ActionRunner` supporting all v1 actions).
- [x] `TouchBarHost.swift` (Route B single-container host, `mount()`/`unmount()` lifecycle, idle OLED dimming, pixel shift integration).
- [x] `main.swift` menu bar with dynamic state list, `Open Config`, `Reload Config`, pixel shift toggle, Accessibility link, and error indicator.

### Stage 2 — System Services & Stock-Parity Widgets
- [x] `SystemServices.swift` (`VolumeService`, `BrightnessService`, `KeyboardBrightnessService`, `BatteryService`, `SystemKeyPoster`).
- [x] `StockWidgets.swift` (`esc`, `volume`, `brightness`, `kbBrightness`, `media`, `clock`, `battery`, `button`, `stateButton`, `label`, `spacer`).
- [x] `config/default-config.json` exercising `main`, `controls`, and `native`.

### Stage 3 — Dynamic Switching & Trigger Engine
- [x] `StateManager.swift` with priority stack (`peek > manual > appRule > default`), `NSWorkspace` frontmost-app observer, and debounced `flagsChanged` modifier-peek monitor.
- [x] Accessibility trust check + menu bar helper item.

---

## 9. Next Pass

See [NEXT_PASS_SPEC.md](NEXT_PASS_SPEC.md) for the prioritized roadmap:
1. **Dialed Daily Driver** (footgun fixes, gesture polish, stable signing, single-instance/signal hygiene)
2. **Icon & Brand Cohesion** (menu bar template icon, Control Strip tray icon, `.icns` app icon)
3. **Scriptable Telemetry Widget** (file-watched & command-polled JSON status/gauge tiles for AI usage limits, git/CI, and custom meters)
