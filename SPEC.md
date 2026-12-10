# TouchBar Canvas — Architecture & Baseline Spec (v1.4.0 Shipped)

> **Status:** v1.4.0 Foundation + Passes 1–7 Complete (Core engine, daily-driver reliability, unified icon system, scriptable telemetry, shared services/widgets refactor, screenshot overlay yield, Swift 6 strict concurrency enforcement, `ScreenshotOverlayMonitor` extraction, native SwiftUI Settings, Launch at Login & Visual Layout Editor, Pass 5 power/optimization/hygiene, compositor corner respect, modular `app/Tests/` suite, Pass 6 local Unix domain socket IPC server + `tbc` CLI, and Pass 7 rich daily-driver widgets, event-driven services, `controls` Quick Tools overhaul & zero-dependency telemetry scripts).

> **Goal:** An extensible, config-driven Touch Bar engine on macOS with stock-parity controls, live hot-reload, OLED protection (pixel shift + idle dim), and dynamic context switching—designed so custom modules, external telemetry, and future GUI/IPC layers sit cleanly on top of the same core.

---

## 1. Design Principles & Constraints

1. **Zero external dependencies.** Build is a single `swiftc` invocation (`scripts/build.sh`) linking only system frameworks (`AppKit`, `CoreAudio`, `AudioToolbox`, `IOKit`, `CoreGraphics`, `Carbon.HIToolbox`, `ApplicationServices`) plus runtime `dlopen` for private frameworks (`DFRFoundation`, `DisplayServices`, `CoreBrightness`, `login`).
2. **Swift 6 concurrency clean.** All UI, Touch Bar, and state-management types are `@MainActor`. Timers, file-system sources, and CoreAudio property listeners hop cleanly onto `@MainActor`.
3. **Config-first, GUI-ready.** Everything is driven by a typed, `Codable` `AppConfig` loaded from JSON and hot-reloaded on save. Future in-app SwiftUI editors or CLI/IPC layers can read/write the exact same `AppConfig` and `WidgetRegistry` without duplicating core logic.
4. **Never break the bar on a bad edit.** If a user saves malformed JSON, log the error, show a warning dot on the menu bar icon with details in the menu, and keep the last valid configuration running.
5. **Lifecycle hygiene.** Every widget implements `mount()` and `unmount()`. Timers, file watchers, subprocesses, CoreAudio listeners, and background observers only run while a widget is actually on screen.
6. **OLED-first defaults.** Pure black background (`#000000`), subtle low-alpha pills, no static bright borders, `PixelShifter` and idle dimming enabled by default.

---

## 2. Current Directory Structure

```text
touchbar-canvas/
├── README.md
├── SPEC.md                             # This file (v1.4.0 shipped baseline)
├── NEXT_PASS_SPEC.md                   # Pass 7 handover spec (implemented in v1.4.0)
├── app/
│   ├── Info.plist
│   ├── Resources/
│   │   └── AppIcon.icns                # Compiled macOS app bundle icon
│   ├── Sources/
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
│       ├── AudioDeviceService.swift    # Event-driven CoreAudio output switcher & hardware/gain-fallback microphone mute service
│       ├── PomodoroService.swift       # Stateful Pomodoro focus timer engine & active-only coalesced 1s timer service
│       ├── NowPlayingService.swift     # Multi-backend Now Playing metadata service (MediaRemote + lazy running-player osascript)
│       ├── StockWidgets.swift          # Built-in stock-parity widgets + WidgetRegistry registration
│       ├── RichWidgets.swift           # Rich daily-driver widgets: audioOutput, micMute, pomodoro, nowPlaying, appDock
│       ├── TelemetryWidget.swift       # Scriptable file-watched, command-polled, and IPC-pushed JSON telemetry/meter widget
│       ├── IPCProtocol.swift           # Shared NDJSON IPC protocol, socket path resolver, and TelemetryPayload types
│       ├── IPCTelemetryStore.swift     # In-memory pub/sub store for live push telemetry over IPC
│       ├── IPCServer.swift             # Event-driven AF_UNIX DispatchSource server (0600) and IPCRouter
│       ├── ScreenshotOverlayMonitor.swift # Isolated macOS screenshot overlay visibility & adaptive probe monitor
│       ├── StateManager.swift          # 5-layer priority stack + TriggerEngine (app focus, modifier peek, overlay delegation)
│       ├── TouchBarHost.swift          # Route B single-container NSTouchBar host, idle dim, pixel shift sync, Control Strip tray, wake/sleep observers
│       ├── WidgetCatalog.swift         # Metadata-driven descriptor & option schema catalog for built-in widgets
│       ├── LaunchAtLogin.swift         # SMAppService Launch at Login & Accessibility / Control Strip diagnostics
│       ├── SettingsModel.swift         # ObservableObject bridge between ConfigStore/StateManager and SwiftUI Settings
│       ├── SettingsWindowController.swift # LSUIElement NSWindow host with Edit/Window menu shortcuts & teardown-on-close
│       ├── SettingsView.swift          # Root SwiftUI Settings container & error/warning banner
│       ├── SettingsGeneralTab.swift    # General tab: Launch at Login, Default State, Override Mode, System Status, Config File
│       ├── SettingsAppearanceTab.swift # Appearance & OLED tab: live-debounced theme & OLED protection sliders
│       ├── SettingsTriggersTab.swift   # Rules & Triggers tab: App Focus Rules & Modifier Peeks editor
│       └── SettingsLayoutTab.swift     # States & Layout tab: state sidebar, OLED strip preview, widget inspector & action editor
│   └── Tests/
│       ├── TestSupport.swift           # Shared assertion, run-loop, temp-dir & WidgetContext helpers
│       ├── ConfigTests.swift           # Default config, validation, hot-reload, save/flush & AppConfig mutations
│       ├── StateManagerTests.swift     # 5-layer priority stack, wildcard/appName rules, peek & toggleNative
│       ├── TelemetryTests.swift        # Decoding, staleness, autoColor, file/command byte-diffing & FileWatcher
│       ├── CatalogAndSystemTests.swift # PixelShifter, stepped fallback, WidgetCatalog & diagnostics
│       ├── Pass5Tests.swift            # Idle-dim decision, overlay poll schedule, clock alignment & corner metrics
│       ├── IPCTests.swift              # IPCProtocol, IPCTelemetryStore/.ipc widget, IPCRouter & AF_UNIX server tests
│       ├── Pass7Tests.swift            # AudioDeviceService, PomodoroEngine, NowPlayingService, AppDockModel, catalog & script tests
│       └── TestMain.swift              # @main entry point running all suites
├── cli/
│   └── main.swift                      # Zero-dependency companion `tbc` CLI (built with IPCProtocol.swift only)
├── config/
│   └── default-config.json             # Canonical default config (bundled into app Resources on build)
├── examples/
│   ├── mock-ai-usage.sh                # File-mode multi-segment telemetry example
│   ├── disk-free.sh                    # Command-mode telemetry example
│   ├── git-status.sh                   # Zero-dependency Git branch & dirty/ahead-behind telemetry script
│   ├── system-stats.sh                 # Zero-dependency macOS CPU & RAM multi-segment telemetry script
│   ├── claude-code-hook.sh             # Live `tbc push` hook helper for Claude Code / CLI coding agents
│   └── tbc-integrations.md             # Copy-pasteable tmux, Neovim, AI agent, and Raycast `tbc` recipes
└── scripts/
    ├── build.sh                        # Single swiftc build + codesign + bundle assembly
    ├── run.sh                          # Build, stop running instance, launch
    ├── install.sh                      # Build and install to /Applications (or ~/Applications)
    ├── test.sh                         # Headless unit check harness
    └── generate-icon.swift             # CoreGraphics + iconutil AppIcon.icns generator
```

---

## 3. Configuration Schema & Hot Reload

### 3.1 File Location
* Default: `~/.config/touchbar-canvas/config.json`
* Override: `TBC_CONFIG` environment variable (useful for testing/dev).
* On first launch, if the file does not exist, `ConfigStore` creates `~/.config/touchbar-canvas/` and copies the bundled `default-config.json` verbatim (falling back to encoding `AppConfig.default`).

### 3.2 JSON Schema (v1)

See [config/default-config.json](config/default-config.json) for the canonical full example. Top-level keys:

* `version`: `Int` (`1`)
* `defaultState`: `String` (e.g. `"main"`)
* `manualOverrideMode`: `"untilAppChange"` | `"sticky"` (default `"untilAppChange"`)
* `pixelShift`: `{ "enabled": Bool, "intervalSeconds": Double }`
* `idleDim`: `{ "enabled": Bool, "timeoutSeconds": Double, "dimAlpha": Double }`
* `theme`: `{ "pillHeight", "cornerRadius", "foregroundAlpha", "pillBackgroundAlpha", "iconSize", "minButtonWidth", "itemSpacing" }`
* `triggers`:
  * `appRules`: `[{ "bundleId"?: String, "appName"?: String, "state": String }]` (`bundleId` supports trailing `*` prefix match; `appName` is case-insensitive)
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
* Runs semantic validation (`ConfigStore.validateConfig(_:)`) for empty/duplicate states, missing `defaultState`, unknown rule/peek/button targets, unrecognized modifier names, and invalid keycodes.
* On decode error: logs `DecodingError` to `stderr`, keeps `currentConfig` live, and sets `lastError` so the menu bar icon shows a warning dot and details in the menu.

---

## 4. Core Architecture

### 4.1 Route B Single-Container Host (`TouchBarHost`)
Rather than tearing down and re-presenting `NSTouchBar` on every state change (which causes visible flashing), `TouchBarHost` presents a single `NSTouchBar` containing one `RootContainerView` → horizontal `NSStackView` (`contentStack`).
* Custom ↔ custom state switches swap `contentStack`'s arranged subviews in place with zero flash.
* Switching to a `native: true` state dismisses the system-modal `NSTouchBar`, pauses `PixelShifter`, clears idle-dim wake monitors, and keeps the Control Strip tray icon visible so one tap returns to TouchBar Canvas.
* `RootContainerView.hitTest(_:)` wakes the bar from idle OLED dimming on any touch.

### 4.2 `TouchBarWidget` Protocol & `WidgetRegistry`
* Widgets expose `view: NSView`, `handlesConfigGestures: Bool`, `managesOwnWidth: Bool`, `mount()`, and `unmount()`.
* Special token `type == "flexibleSpace"` inserts an expanding spacer view directly into `contentStack`.
* Unknown `type` renders a muted `?<type>` pill instead of crashing.
* Widgets with `handlesConfigGestures == false` that define `onTap` or `onLongPress` are automatically wrapped in `TouchTile` (with gesture disambiguation and subtle tactile touch-down highlight).

### 4.3 `ActionConfig` & `ActionRunner`
Supported actions:

| `action` | Parameters | Behavior |
|---|---|---|
| `switchState` | `state: String` | Calls `StateManager.selectManual(_:)` |
| `toggleNative` | — | Toggles between the native state and previous custom state |
| `keystroke` | `keyCode: Int`, `modifiers?: [String]` | Synthetic `CGEvent` keyDown + keyUp (bounds-checked) |
| `mediaKey` | `key: String` | System-defined NX media key (`play`, `next`, `prev`, `mute`, `volUp`, `volDown`, `brightUp`, `brightDown`, `kbBrightUp`, `kbBrightDown`) |
| `launchApp` | `app: String` | Opens `/path/to/App.app` (with `Apps.app` → `Launchpad.app` fallback) or bundle identifier via `NSWorkspace` |
| `openURL` | `url: String` | Opens URL via `NSWorkspace.shared.open` |
| `shell` | `command: String` | Runs `/bin/zsh -lc <command>` asynchronously on background queue |
| `lockScreen` | — | Calls `SACLockScreenImmediate` (`login.framework`), fallback `Ctrl+Cmd+Q` |
| `reloadConfig` | — | Forces immediate `ConfigStore.reload(force: true)` |

---

## 5. System Services (`SystemServices.swift`)

Shared services owned by `TouchBarHost` and injected via `WidgetContext`:

* **`VolumeService` (CoreAudio):** Reads/writes `VirtualMainVolume` and `kAudioDevicePropertyMute` on the default output device, auto-unmutes when scrubbing up while muted, registers live `AudioObjectPropertyListenerBlock`s only while subscribed, with stepped NX key fallback (`SystemKeyPoster.postSteppedFallback`).
* **`PolledLevelService`:** Shared subscriber/coalesced-polling/stepped-fallback base class for hardware brightness services, pauseable during idle dim.
* **`BrightnessService` (DisplayServices):** Runtime `dlopen` of `DisplayServicesGetBrightness` / `DisplayServicesSetBrightness` targeting the cached built-in display (`CGDisplayIsBuiltin`, invalidated on screen parameter changes), with NX key fallback.
* **`KeyboardBrightnessService` (CoreBrightness):** Runtime `dlopen` of `KeyboardBrightnessClient` (`brightnessForKeyboard:` / `setBrightness:forKeyboard:`) with unavailable (`< 0`) guard and NX key fallback.
* **`BatteryService` & `BatteryPowerSourceMonitor` (IOKit.ps):** Reads percentage, charging state, and AC power status on demand, with event-driven `IOPSNotificationCreateRunLoopSource` notifications (60s coalesced timer fallback).
* **`AudioDeviceService` (`AudioDeviceService.swift`):** 100% event-driven CoreAudio output device enumerator/switcher and microphone mute controller (uses settable `kAudioDevicePropertyMute` on input scope when available, falling back cleanly to saving/zeroing/restoring input gain via `VirtualMainVolume` / `VolumeScalar`). Registers HAL listeners only while subscribed.
* **`PomodoroService` (`PomodoroService.swift`):** Stateful focus timer backed by pure `PomodoroEngine` (`work` → `shortBreak` / `longBreak`), persisting across Touch Bar state switches. Runs its coalesced 1s timer (`tolerance = 0.15s`) strictly while ticking (zero timers when idle or paused) and plays a subtle `"Glass"` chime on phase completion.
* **`NowPlayingService` (`NowPlayingService.swift`):** Multi-backend track/artist metadata service combining best-effort `MediaRemote.framework` (macOS 15.0–15.3) with a lazy running-player `osascript` backend (`Spotify`, `Music`, `TV`) for macOS 15.4+. Zero subprocesses when no supported player is running, pauses during idle dim, records Automation `-1743` denials per bundle ID for the session, and skips redundant subscriber notifications when metadata is unchanged.
* **`SystemKeyPoster`:** Posts synthetic `CGEvent` keyboard events, NX system-defined media keys, and accumulated stepped fallbacks.

---

## 6. Built-In Widgets (`StockWidgets.swift`, `RichWidgets.swift` & `TelemetryWidget.swift`)

| `type` | Styles / Visuals | Key `options` |
|---|---|---|
| `esc` | Compact `"esc"` pill sending `kVK_Escape` | `label`, `minWidth` |
| `volume` | `expand` (inline expanding slider), `pill` (scrub pill with `fill`/`line` gauge), `bar` (always-visible slider) | `style`, `expandedWidth`, `fillStyle`, `showBar`, `showPercent`, `barWidth`, `tapAction` (`"mute"`), `iconSize` |
| `brightness` | Same 3 styles (`expand`, `pill`, `bar`) for built-in display brightness | `style`, `expandedWidth`, `fillStyle`, `showBar`, `showPercent`, `barWidth`, `tapAction` (`"toggle"`), `iconSize` |
| `kbBrightness` | Same 3 styles (`expand`, `pill`, `bar`) for keyboard backlight | Same as `brightness` |
| `audioOutput` | Event-driven OLED pill showing active CoreAudio output icon + name; tap cycles outputs, long-press opens Sound Settings | `showName`, `shortName`, `maxWidth`, `exclude`, `iconSize` |
| `micMute` | Event-driven hardware mic mute toggle with unmistakable red muted state; long-press opens Sound Settings | `showLabel`, `mutedColor`, `activeColor`, `iconSize`, `minWidth` |
| `media` | `grouped` (unified 3-segment capsule), `full` (3 separate pills), or default compact play/pause + swipe | `style`, `segmentWidth`, `iconSize` |
| `nowPlaying` | Live track/artist pill; tap play/pause, swipe right/left for next/prev, long-press activates player app | `showArtist`, `maxWidth`, `hideWhenIdle`, `placeholder`, `iconSize` |
| `clock` | Monospaced `NSTextField` aligned to minute boundaries (1s when seconds shown) | `format` (default `"HH:mm"`), `fontSize` |
| `battery` | Dynamic SF Symbol + `%`, color-coded charging/low, event-driven IOKit updates, cleanly detaches when hidden | `onlyOnBattery`, `hideWhenFull` |
| `pomodoro` | Stateful focus timer pill with optional 2pt progress bar; tap start/pause, long-press reset | `workMinutes`, `shortBreakMinutes`, `longBreakMinutes`, `sessionsBeforeLongBreak`, `playSound`, `showProgressBar`, `iconSize` |
| `appDock` | Event-driven (`NSWorkspace`) horizontal dock of running MRU and/or pinned macOS app icons with active highlight & running dots | `mode` (`"running"`\|`"pinned"`\|`"pinnedAndRunning"`), `apps`, `excludeBundleIds`, `maxApps`, `iconSize`, `showRunningIndicator`, `toggleHideOnActive` |
| `button` | `PillLabel` with SF Symbol and/or text | `label`, `symbol`, `minWidth`, `iconSize` |
| `stateButton` | `PillLabel` highlighted when `target` is active | `label`, `symbol`, `target`, `minWidth`, `iconSize` |
| `label` | Static text/symbol display | `text`, `symbol`, `fontSize` |
| `spacer` | Fixed-width empty view | `width` (default `12`) |
| `telemetry` (`meter`) | File-watched, command-polled, or IPC-pushed JSON status/gauge pill (single or multi-segment, staleness dimming + `~`, autoColor) | `source` (`"file"`\|`"command"`\|`"ipc"`), `path`, `command`, `key`, `intervalSeconds`, `timeoutSeconds`, `staleAfterSeconds`, `placeholder`, `barWidth`, `autoColor` |

---

## 7. Dynamic State Resolution & Triggers (`StateManager.swift` & `ScreenshotOverlayMonitor.swift`)

5-layer priority stack (highest wins):
1. **System overlay yield** (`systemOverlayStateId`) — `ScreenshotOverlayMonitor` watches `com.apple.screencaptureui` / `com.apple.screenshot.launcher` via workspace notifications, `runningApplications` KVO, `CGWindowListCopyWindowInfo`, and adaptive polling, yielding to `native` while a screenshot overlay is visible and restoring immediately on dismissal.
2. **Peek state** (`peekStateId`) — transient state while holding a configured modifier alone (`120ms` debounce, cancelled if a chorded key is pressed).
3. **Manual override** (`manualStateId`) — set by `stateButton`, `switchState`, `toggleNative`, or menu bar. Cleared on app switches when `manualOverrideMode == "untilAppChange"`.
4. **App-focus rule** (`appRuleStateId`) — updated on `NSWorkspace.didActivateApplicationNotification`. Users can also toggle per-app native passthrough directly from the menu bar (**Use Native Touch Bar for \<App\>**).
5. **Default state** (`config.defaultState`).

---

## 7.5 External IPC & `tbc` CLI (`IPCProtocol.swift`, `IPCTelemetryStore.swift`, `IPCServer.swift`, `cli/main.swift`)

* **Transport:** Event-driven `AF_UNIX` `SOCK_STREAM` server (`DispatchSource.makeReadSource`, zero idle CPU) bound at `/tmp/touchbar-canvas-<uid>.sock` (overridable via `TBC_SOCKET`) with `0600` permissions, 64 KiB per-request limit, and clean `unlink` on shutdown.
* **NDJSON Protocol:** Single-line JSON `IPCRequest` → `IPCResponse` supporting `ping`, `status`, `listStates`, `setState`, `clearManual`, `toggleNative`, `reload`, `openSettings`, `pushTelemetry`, and `clearTelemetry`.
* **Push Telemetry (`"source": "ipc"`):** `IPCTelemetryStore` holds pushed `TelemetryPayload` entries in memory by `key`, immediately delivers cached values on widget `mount()`, skips redundant redraws on identical payload bytes, and restores placeholders on `clearTelemetry`.
* **Companion `tbc` CLI:** Compiled alongside `TouchBarCanvas.app` into `Contents/MacOS/tbc` using only `IPCProtocol.swift` + `cli/main.swift` (zero AppKit dependency), with optional `/usr/local/bin/tbc` or `~/.local/bin/tbc` symlink via `./scripts/install.sh --install-cli`. See [examples/tbc-integrations.md](examples/tbc-integrations.md) for tmux, Neovim, AI agent, and Raycast recipes.

---

## 8. Shipped Implementation Status

### v1 Foundation (Stages 1–3)
- [x] Core engine, `ConfigStore` hot-reload, Route B `TouchBarHost`, `ActionRunner`, OLED pixel shift & idle dim.
- [x] `SystemServices` (`VolumeService`, `BrightnessService`, `KeyboardBrightnessService`, `BatteryService`, `SystemKeyPoster`) and stock-parity widgets.
- [x] `StateManager` dynamic switching, app rules, modifier peek, and Accessibility helper.

### v1.1 Daily Driver, Brand Icons & Telemetry
- [x] One-way `native` trap fixed (persistent Control Strip tray icon + `handleTrayTap` + peek clearing).
- [x] Auto-unmute on volume scrub, built-in display targeting, `managesOwnWidth`, `TouchTile` gesture disambiguation & highlight, single-instance guard, `SIGTERM`/`SIGINT` clean teardown, semantic config validation, dev signing auto-detect.
- [x] Unified icon system: menu bar template glyph (with error/warning dot), Control Strip tray icon, compiled `AppIcon.icns`.
- [x] `TelemetryWidget` (`file` + `command` modes, multi-segment payloads, staleness, `autoColor`) + `examples/mock-ai-usage.sh` & `examples/disk-free.sh`.

### Hardening & Feature Passes 1–7
- [x] **Pass 1:** Fixed lifecycle cleanup, muted downward scrub edge case, state override handling, and telemetry pipe race/timeout cleanup.
- [x] **Pass 2:** Extracted shared `FileWatcher`, `PolledLevelService`, and unified `ScrubControlWidget`; added `systemOverlay` screenshot yield; expanded `scripts/test.sh` and added `scripts/install.sh`.
- [x] **Pass 3 (Phase 3):** Enforced `-swift-version 6` strict concurrency in `build.sh` & `test.sh` (`@MainActor PrivateTB`); fixed `toggleNative()` from app-rule `native`, `TelemetryWidget` identical-bytes rewrite staleness refresh, and `ActionRunner.runShell` stdio/`PATH` hygiene; extracted `ScreenshotOverlayMonitor.swift`; added `.gitignore` and untracked `build/`; expanded `scripts/test.sh` across `ConfigStore`, `StateManager`, `TelemetryWidget`, and `FileWatcher`.
- [x] **Pass 4:** Added native SwiftUI **Settings…** & Visual Layout Editor (`SettingsWindowController`, `SettingsModel`, 4 modular tabs), `SMAppService` Launch at Login (`LaunchAtLogin.swift`), metadata-driven `WidgetCatalog.swift`, generalized `ConfigStore.save(_:)` / debounced `applyAndScheduleSave` / `AppConfig` mutation helpers, and Pass 4 unit checks in `scripts/test.sh`.
- [x] **Pass 5:** Fixed HID-aware idle-dim wake loop and clean Control Strip tray teardown; added universal timer coalescing (`timer.tolerance`), minute-aligned `ClockWidget`, event-driven `BatteryPowerSourceMonitor` (IOKit), pause-aware `PolledLevelService` with `BrightnessService` display ID caching, zero-resident-polling `ScreenshotOverlayMonitor`, `TelemetryWidget` command-mode byte-diffing, Settings UI `NSConvolutionOverride1` corner-radius respect, and modular `app/Tests/` suite.
- [x] **Pass 6:** Added local Unix domain socket IPC server (`IPCProtocol`, `IPCServer`, `IPCRouter`), in-memory push telemetry (`IPCTelemetryStore` + `telemetry` `"source": "ipc"` mode), zero-dependency `tbc` CLI (`cli/main.swift`), `--install-cli` symlink support, `examples/tbc-integrations.md`, and `IPCTests` unit/e2e test suite.
- [x] **Pass 7:** Shipped five rich daily-driver widgets (`audioOutput`, `micMute`, `nowPlaying`, `pomodoro`, `appDock`) backed by event-driven/lifecycle-safe services (`AudioDeviceService`, `PomodoroService`, `NowPlayingService`); overhauled the default `controls` ("Quick Tools") tab; registered all 5 widgets in `WidgetCatalog` with OLED layout previews; added zero-dependency telemetry provider scripts (`examples/git-status.sh`, `examples/system-stats.sh`, `examples/claude-code-hook.sh`) and `Pass7Tests`.

---

## 9. Roadmap

### Completed Post-v1.1 Multi-Pass Sequence
All four planned post-v1.1 passes have now shipped (v1.4.0):
* **Pass 4 (shipped):** In-App Settings, Launch at Login & Visual Layout Editor.
* **Pass 5 (shipped):** Power, Optimization, Hygiene & Settings Compositor Corner Respect.
* **Pass 6 (shipped):** External IPC & CLI (`tbc`).
* **Pass 7 (shipped):** Rich Daily-Driver Widgets (`audioOutput`, `micMute`, `nowPlaying`, `pomodoro`, `appDock`), `controls` Quick Tools overhaul, and zero-dependency telemetry scripts.

### Product Positioning & Differentiation (vs. MTMR)
* **Note for upcoming passes:** Identify and sharpen a clear core differentiator vs. **MTMR** (*My TouchBar My Rules*), which already covers JSON-configured Touch Bar presets and AppleScript/shell widgets. Potential angles to evaluate in Passes 5–7:
  * **Modern Swift 6 / macOS 15+ native foundation & zero-dependency build** (vs. unmaintained/legacy Objective-C/Swift 4 codebases that break on modern macOS).
  * **First-class visual layout editor + live OLED preview** (no hand-editing raw JSON required for daily users).
  * **Push-based live IPC (`tbc`) & file-watched telemetry** (event-driven state & meter updates for AI coding agents, tmux, Neovim, Raycast—instead of polling-heavy shell scripts).
  * **OLED burn-in protection, zero-flash Route B state switching, and native screenshot-overlay yielding** out of the box.
