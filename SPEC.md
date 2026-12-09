# TouchBar Canvas — Architecture & Implementation Spec

> **Goal:** Turn the minimal [touchbar-canvas](file:///Users/schweem/Documents/dev/touchbar-dev/touchbar-canvas) scaffold into an extensible, config-driven Touch Bar engine on macOS with stock-parity controls, live hot-reload, OLED pixel shifting, and dynamic context switching—designed so custom modules and future GUI customization sit cleanly on top of the same core.

---

## 1. Design Principles & Constraints

1. **Zero external dependencies.** Build stays a single `swiftc` invocation (`scripts/build.sh`) linking only system frameworks (`AppKit`, `CoreAudio`, `AudioToolbox`, `IOKit`, `CoreGraphics`) plus runtime `dlopen` for private frameworks (`DFRFoundation`, `DisplayServices`, `login`).
2. **Swift 6 concurrency clean.** All UI, Touch Bar, and state-management types are `@MainActor`. Timers, file-system sources, and CoreAudio property listeners hop cleanly onto `@MainActor`.
3. **Config-first, GUI-ready.** Everything is driven by a typed, Codable `AppConfig` loaded from JSON and hot-reloaded on save. A future in-app SwiftUI editor window will read/write the exact same `AppConfig` and `WidgetRegistry` without a separate binary or IPC layer.
4. **Never break the bar on a bad edit.** If a user saves malformed JSON, log the error, show a subtle warning indicator in the menu bar (`TB·⚠`), and keep the last valid configuration running.
5. **Lifecycle hygiene.** Every widget implements `mount()` and `unmount()`. Timers, CoreAudio listeners, and background observers only run while a widget is actually on screen.
6. **OLED-first defaults.** Pure black background (`#000000`), subtle low-alpha pills, no static bright borders, and `PixelShifter` enabled by default.

---

## 2. Target Directory Structure

```text
touchbar-canvas/
├── SPEC.md
├── app/
│   ├── Info.plist
│   └── Sources/
│       ├── main.swift                  # AppDelegate, menu bar UI, startup/teardown
│       ├── PrivateTB.swift             # DFRFoundation runtime bridge (existing)
│       ├── PixelShift.swift            # OLED PixelShifter + PixelShiftContainer (existing)
│       ├── Config.swift                # Codable AppConfig, StateConfig, ItemConfig, JSONValue, default config
│       ├── ConfigStore.swift           # File loader, default seeding, directory DispatchSource hot-reload
│       ├── Actions.swift               # ActionConfig + ActionRunner (state, keystroke, mediaKey, shell, app, url, lock)
│       ├── WidgetCore.swift            # TouchBarWidget protocol, WidgetContext, WidgetRegistry, TouchTile, PillLabel
│       ├── SystemServices.swift        # CoreAudio VolumeService, DisplayServices BrightnessService, BatteryService, SystemKeyPoster
│       ├── StockWidgets.swift          # Built-in widgets: esc, volume, brightness, media, clock, battery, button, stateButton, label, spacer
│       ├── StateManager.swift          # Priority stack (peek > manual > appRule > default) + TriggerEngine (app focus, modifier peek)
│       └── TouchBarHost.swift          # NSTouchBar presentation, mount/unmount lifecycle, Control Strip tray, wake observers
├── config/
│   └── default-config.json             # Reference copy of default config
└── scripts/
    ├── build.sh
    └── run.sh
```

> Note: Existing `Widgets.swift` is split into `WidgetCore.swift` (reusable primitives: `TouchTile`, `PillLabel`, `ScrubBarView`, protocol, registry) and `StockWidgets.swift` (concrete built-in widgets).

---

## 3. Configuration Schema & Hot Reload

### 3.1 File Location
* Default: `~/.config/touchbar-canvas/config.json`
* Override: `TBC_CONFIG` environment variable (useful for testing/dev).
* On first launch, if the file does not exist, `ConfigStore` creates `~/.config/touchbar-canvas/` and writes the built-in default configuration.

### 3.2 JSON Schema (v1)

```json
{
  "version": 1,
  "defaultState": "main",
  "manualOverrideMode": "untilAppChange",
  "pixelShift": {
    "enabled": true,
    "intervalSeconds": 90
  },
  "triggers": {
    "appRules": [
      { "bundleId": "com.apple.dt.Xcode", "state": "native" }
    ],
    "modifierPeeks": [
      { "modifier": "option", "state": "controls" }
    ]
  },
  "states": [
    {
      "id": "main",
      "name": "Main",
      "native": false,
      "items": [
        { "type": "esc" },
        { "type": "spacer", "width": 8 },
        { "type": "media", "options": { "style": "compact" } },
        { "type": "flexibleSpace" },
        { "type": "brightness", "options": { "showBar": true } },
        { "type": "volume", "options": { "showBar": true } },
        { "type": "battery", "options": { "onlyOnBattery": false } },
        { "type": "clock", "options": { "format": "HH:mm" } },
        { "type": "stateButton", "options": { "label": "Stock", "target": "native" } }
      ]
    },
    {
      "id": "controls",
      "name": "System Controls",
      "items": [
        { "type": "brightness", "width": 160, "options": { "showBar": true, "showPercent": true } },
        { "type": "spacer", "width": 12 },
        { "type": "volume", "width": 160, "options": { "showBar": true, "showPercent": true } },
        { "type": "flexibleSpace" },
        { "type": "media", "options": { "style": "full" } },
        { "type": "flexibleSpace" },
        { "type": "button", "options": { "symbol": "lock.fill" }, "onTap": { "action": "lockScreen" } }
      ]
    },
    {
      "id": "native",
      "name": "Native (Stock)",
      "native": true
    }
  ]
}
```

### 3.3 Extensible `ItemConfig` + `JSONValue`
To ensure future custom modules never need to edit core config structs, `ItemConfig` separates shared layout/gesture fields from widget-specific `options`:

```swift
enum JSONValue: Codable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    var stringValue: String? { ... }
    var doubleValue: Double? { ... }
    var intValue: Int? { ... }
    var boolValue: Bool? { ... }
}

struct ItemConfig: Codable {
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

### 3.4 Hot-Reload Mechanics (`ConfigStore`)
* Watch the **parent directory** of `config.json` with `DispatchSource.makeFileSystemObjectSource(fileDescriptor:eventMask: [.write, .rename, .attrib], queue: .main)` (handles atomic save-and-rename editors like Vim, Neovim, VS Code, and Xcode).
* Debounce reload events by `150ms` using `DispatchWorkItem`.
* Compare raw file hash/bytes before re-applying so unrelated edits in the same directory do not cause unnecessary bar rebuilds.
* If decode fails:
  * Log exact `DecodingError` to `stderr`.
  * Retain `currentConfig`.
  * Set `lastError: String?` so the menu bar shows `TB·⚠` and a disabled menu item with the error summary.

---

## 4. Core Primitives

### 4.1 `TouchBarWidget` Protocol & `WidgetRegistry`

```swift
@MainActor
protocol TouchBarWidget: AnyObject {
    /// Root NSView rendered inside the NSCustomTouchBarItem (Host wraps it in PixelShifter).
    var view: NSView { get }
    /// Called after the Touch Bar is presented. Start timers/listeners here.
    func mount()
    /// Called before the Touch Bar is dismissed or rebuilt. Stop all timers/listeners here.
    func unmount()
}

@MainActor
struct WidgetContext {
    let host: TouchBarHost
    let stateManager: StateManager
    let actions: ActionRunner
    let volume: VolumeService
    let brightness: BrightnessService
}

@MainActor
final class WidgetRegistry {
    typealias Factory = (ItemConfig, WidgetContext) -> any TouchBarWidget
    private var factories: [String: Factory] = [:]

    func register(_ type: String, factory: @escaping Factory)
    func make(for item: ItemConfig, context: WidgetContext) -> (any TouchBarWidget)?
}
```

* Special layout token: `type == "flexibleSpace"` maps directly to `NSTouchBarItem.Identifier.flexibleSpace` in `TouchBarHost` (no widget instance created).
* Unknown `type` in config: renders a subtle muted `?<type>` pill instead of crashing, making config typos immediately visible.
* If `item.width` is specified, `TouchBarHost` applies a `widthAnchor.constraint(equalToConstant: w)` to the widget's view (unless the widget already handles width internally).
* If `item.onTap` or `item.onLongPress` is set on a widget that doesn't consume gestures itself, `WidgetCore` wraps it with `TouchTile`.

### 4.2 `ActionConfig` & `ActionRunner`

Supported action types in v1:

| `action` | Parameters | Behavior |
|---|---|---|
| `switchState` | `state: String` | Switches manual/base state via `StateManager.selectManual(_:)` |
| `toggleNative` | — | Toggles between `"native"` and the previous custom state |
| `keystroke` | `keyCode: Int`, `modifiers?: [String]` | Posts synthetic `CGEvent` keyDown + keyUp (`command`, `shift`, `option`, `control`) |
| `mediaKey` | `key: String` | Posts system-defined NX media key (`play`, `next`, `prev`, `mute`, `volUp`, `volDown`, `brightUp`, `brightDown`, `kbBrightUp`, `kbBrightDown`) |
| `launchApp` | `app: String` | Opens `/path/to/App.app` or bundle identifier via `NSWorkspace` |
| `openURL` | `url: String` | Opens URL via `NSWorkspace.shared.open` |
| `shell` | `command: String` | Executes `/bin/zsh -lc <command>` asynchronously on a background queue (non-blocking) |
| `lockScreen` | — | Calls `SACLockScreenImmediate` from private `login.framework` (fallback: `Ctrl+Cmd+Q` keystroke) |
| `reloadConfig` | — | Triggers immediate `ConfigStore.reload()` |

---

## 5. System Services (`SystemServices.swift`)

Shared singleton-like services owned by `AppDelegate` / `WidgetContext` so multiple widgets don't duplicate hardware listeners:

### 5.1 `VolumeService` (CoreAudio)
* Uses `AudioObjectGetPropertyData` / `AudioObjectSetPropertyData` on `kAudioObjectSystemObject` → `kAudioHardwarePropertyDefaultOutputDevice`.
* Volume: `kAudioHardwareServiceDeviceProperty_VirtualMainVolume` (Float32 `0.0...1.0`) on `kAudioDevicePropertyScopeOutput`, element `kAudioObjectPropertyElementMain`.
  * Fallback for devices without virtual main volume (e.g. certain USB DACs): send `NX_KEYTYPE_SOUND_UP` / `DOWN` steps.
* Mute: `kAudioDevicePropertyMute` (UInt32 `0`/`1`).
* Live updates: registers `AudioObjectAddPropertyListenerBlock` on default output device change + volume/mute changes on the active device; dispatches updates to `@MainActor` subscribers only while subscribers exist.

### 5.2 `BrightnessService` (DisplayServices + fallback)
* Dynamically loads `/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices`:
  * `DisplayServicesGetBrightness(CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32`
  * `DisplayServicesSetBrightness(CGDirectDisplayID, Float) -> Int32`
* Targets `CGMainDisplayID()`.
* Reads current brightness on mount and polls lightly (e.g. every 2s while mounted) since macOS doesn't expose a public brightness-change notification, plus updates immediately during scrubbing.
* Fallback if `DisplayServices` symbols are unavailable: emits `NX_KEYTYPE_BRIGHTNESS_UP` / `DOWN` via `SystemKeyPoster`.

### 5.3 `SystemKeyPoster`
* Posts `NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: 0xa00), timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: (key << 16) | (down ? 0xa00 : 0xb00), data2: -1)` via `cgEvent?.post(tap: .cghidEventTap)`.
* Posts standard `CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode, keyDown: Bool)` for `esc` and `keystroke`.

### 5.4 Permissions Handling
* Check `AXIsProcessTrusted()` without prompting spam on launch.
* If untrusted, log a clear note and show a menu bar entry `"Grant Accessibility (for Esc/Peek)..."` that opens System Settings → Privacy & Security → Accessibility (`x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`).
* CoreAudio volume, DisplayServices brightness, battery, clock, app-focus switching, and app launching all work **without** Accessibility permissions.

---

## 6. Stock-Parity Starter Widgets (`StockWidgets.swift`)

All widgets use `TouchTile` for direct touch input and update their subviews in place (no bar teardown/flicker).

| `type` | Visuals | Interactions | Key `options` |
|---|---|---|---|
| `esc` | Compact `"esc"` pill | Tap → sends `kVK_Escape` (keyCode `53`) | `label` (default `"esc"`) |
| `volume` | Dynamic SF Symbol (`speaker.slash.fill` / `wave.1..3`) + optional `ScrubBarView` + optional `%` | **Tap:** toggle mute<br>**Pan:** smooth scrub volume<br>**Long-press:** optional action | `showBar` (bool, default `true`), `showPercent` (bool, default `false`), `barWidth` (double, default `72`) |
| `brightness` | SF Symbol (`sun.min.fill` / `sun.max.fill`) + optional `ScrubBarView` + optional `%` | **Pan:** smooth scrub brightness<br>**Tap:** step or toggle preset (e.g. 50%/100%) | `showBar` (bool, default `true`), `showPercent` (bool, default `false`), `barWidth` (double, default `72`) |
| `media` | `style: "compact"`: single play/pause icon (or prev/play/next tight); `style: "full"`: 3 separate `backward.fill`, `playpause.fill`, `forward.fill` buttons | **Compact:** tap = play/pause, swipe left/right = prev/next<br>**Full:** tap each button | `style`: `"compact"` \| `"full"` |
| `clock` | Monospaced `NSTextField` | Optional `onTap` / `onLongPress` | `format` (default `"HH:mm"`), `fontSize` (default `18`) |
| `battery` | Charging bolt / battery SF Symbol + `%`; white normally, orange `<20%`, red `<10%`, green when charging | Optional `onTap` | `onlyOnBattery` (bool, default `false`), `hideWhenFull` (bool, default `false`) |
| `button` | `PillLabel` with optional SF Symbol (`symbol`) and/or `label` | `onTap`, `onLongPress` | `label`, `symbol` |
| `stateButton` | `PillLabel` highlighted when `target` is active | Tap → `switchState(target)` | `label`, `symbol`, `target` |
| `label` | Static text/symbol display | Optional `onTap` | `text`, `symbol`, `fontSize` |
| `spacer` | Empty fixed-width `NSView` | None | `width` (default `12`) |

---

## 7. Dynamic State Resolution & Triggers (`StateManager.swift`)

### 7.1 Priority Stack
`StateManager` computes `effectiveStateId` from four layers (highest priority wins):

1. **Peek state** (`peekStateId: String?`) — transient state pushed while a modifier key is held; cleared immediately on release.
2. **Manual override** (`manualStateId: String?`) — set when the user taps a `stateButton` or selects a state from the menu bar.
   * When `manualOverrideMode == "untilAppChange"`, `manualStateId` is cleared whenever the frontmost app changes and matches an `appRule`.
   * When `manualOverrideMode == "sticky"`, `manualStateId` stays active until the user switches back or picks `"Auto"` in the menu bar.
3. **App-focus match** (`appRuleStateId: String?`) — updated on `NSWorkspace.didActivateApplicationNotification`. Matches `bundleId` (exact match, or trailing `*` prefix match like `"com.jetbrains.*"`) or `appName` (case-insensitive).
4. **Default state** (`config.defaultState`) — fallback if nothing else matches.

`TouchBarHost` only rebuilds the `NSTouchBar` when `effectiveStateId` actually changes (or when `config` itself reloads).

### 7.2 Trigger Engine
* **App Focus Observer:** Observes `NSWorkspace.shared.notificationCenter` for `didActivateApplicationNotification`. Reads `NSWorkspace.shared.frontmostApplication?.bundleIdentifier` on startup too.
* **Modifier Peek Monitor:** Uses `NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged)` (and local monitor) to check configured `modifierPeeks` (`option`, `control`, `command`, `shift`, `fn`).
  * Only triggers when the exact configured modifier flag is pressed *alone* (not during normal shortcuts like `Cmd+C`, and debounced by ~120ms so quick key chords don't flicker the Touch Bar!).
  * **macOS `Fn` caveat:** If the user wants `fn` as a peek trigger, macOS System Settings → Keyboard → Touch Bar Settings must not hijack `Fn` for Quick Actions/F-keys; otherwise `option` or `control` works reliably out of the box.

---

## 8. Menu Bar UI (`main.swift`)

Minimal, high-utility menu under `TB·<StateName>` (or `TB·⚠` on config error):
* List of all states from `config.states` (checkmark on active state; shows `(auto)` hint when driven by an app rule).
* `Open Config File` (`NSWorkspace.shared.open(configURL)`) & `Reload Config` (`⌘R`).
* `OLED Pixel Shift` toggle.
* If `!AXIsProcessTrusted()`: `Grant Accessibility Permission…` item.
* `Quit (Restore Stock Touch Bar)` (`⌘Q`).

---

## 9. Implementation Plan (Handover Stages)

### Stage 1 — Core Engine & Config Hot-Reload
- [ ] Add `Config.swift` (`AppConfig`, `StateConfig`, `ItemConfig`, `JSONValue`, `ActionConfig`, color parser, default config generator).
- [ ] Add `ConfigStore.swift` (load/seed `~/.config/touchbar-canvas/config.json`, parent-dir `DispatchSource` hot-reload with debounce + safe fallback on decode error).
- [ ] Add `WidgetCore.swift` (`TouchBarWidget`, `WidgetContext`, `WidgetRegistry`, `TouchTile`, `PillLabel`, `ScrubBarView`).
- [ ] Add `Actions.swift` (`ActionRunner` supporting all v1 actions).
- [ ] Refactor `TouchBarHost.swift` to construct items via `WidgetRegistry`, enforce `mount()` / `unmount()` lifecycle, and wrap views with `PixelShifter`.
- [ ] Update `main.swift` menu bar with dynamic state list, `Open Config`, `Reload Config`, and error indicator.
- [ ] **Verify:** `./touchbar-canvas/scripts/build.sh` compiles cleanly under Swift 6 with zero warnings/errors.

### Stage 2 — System Services & Stock-Parity Widgets
- [ ] Add `SystemServices.swift` (`VolumeService` via CoreAudio + listener block, `BrightnessService` via `DisplayServices` `dlopen` + NX fallback, `BatteryService` via `IOKit.ps`, `SystemKeyPoster`).
- [ ] Add `StockWidgets.swift` implementing and registering: `esc`, `volume`, `brightness`, `media`, `clock`, `battery`, `button`, `stateButton`, `label`, `spacer`.
- [ ] Ship `config/default-config.json` exercising the full default layout (`main`, `controls`, `native`).
- [ ] **Verify:** Build cleanly; test live config edit hot-reload, volume/brightness scrubbing, mute tap, media keys, and `"Stock"` ↔ custom toggling.

### Stage 3 — Dynamic Switching & Trigger Engine
- [ ] Add `StateManager.swift` with priority stack (`peek > manual > appRule > default`), `NSWorkspace` frontmost-app observer, and debounced `flagsChanged` modifier-peek monitor.
- [ ] Wire Accessibility trust check + menu bar helper item.
- [ ] **Verify:** Build cleanly; verify app-switching triggers (e.g. yielding to `native` in a configured app), modifier hold-to-peek without flickering during normal shortcuts, and clean teardown restoring stock Touch Bar on quit.

---

## 10. Extension Path (Post-v1)

Once Stages 1–3 are solid, this architecture directly unlocks:
* **Custom modules:** Drop a new `.swift` file in `app/Sources/`, conform to `TouchBarWidget`, register one line in `WidgetRegistry` (e.g., mic-mute indicator, audio output switcher, CPU sparkline, git/build status pill).
* **External IPC / CLI:** Add a `DistributedNotificationCenter` or Unix socket listener that calls `StateManager` or updates a `"dynamic"` widget by `id` from shell scripts / tmux / Neovim.
* **In-app Settings GUI:** Add a SwiftUI `NSWindow` inside the same menu-bar app bound to `ConfigStore` and `WidgetRegistry` for visual drag-and-drop layout editing.
