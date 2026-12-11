# Architecture

Ribbon is a native, config-driven Touch Bar engine for macOS (T1 & T2 Macs, macOS 13+). This document covers its design principles, core subsystems, and codebase layout.

---

## Design Principles & Constraints

1. **Zero external dependencies.** The build is a single `swiftc` invocation (`scripts/build.sh`) linking only system frameworks (`AppKit`, `CoreAudio`, `AudioToolbox`, `IOKit`, `CoreGraphics`, `Carbon.HIToolbox`, `ApplicationServices`) plus runtime `dlopen` for private frameworks (`DFRFoundation`, `DisplayServices`, `CoreBrightness`, `login`).
2. **Swift 6 concurrency clean.** Compiled with `-swift-version 6`. All UI, Touch Bar, and state-management types are `@MainActor`. Timers, file-system sources, and CoreAudio property listeners hop cleanly onto `@MainActor`.
3. **Config-first, GUI-ready.** Everything is driven by a typed, `Codable` `AppConfig` loaded from JSON and hot-reloaded on save. Both the native SwiftUI Settings editor and the IPC/CLI layer read and write the same `AppConfig`, `ConfigStore`, and `WidgetCatalog` without duplicating core logic.
4. **Never break the bar on a bad edit.** Malformed JSON keeps the last valid configuration running and surfaces a warning dot and error details in the menu bar.
5. **Lifecycle hygiene.** Every widget implements `mount()` and `unmount()`. Timers, file watchers, subprocesses, CoreAudio listeners, and background observers only run while a widget is mounted on screen. All repeating timers use coalescing (`timer.tolerance`).
6. **OLED-first defaults.** Pure black background (`#000000`), low-alpha pills, no static bright borders, and `PixelShifter` + idle dimming enabled by default.

---

## Core Engine

### Route B Single-Container Host (`TouchBarHost`)

Rather than tearing down and re-presenting `NSTouchBar` on every state change (which causes visible flashing), `TouchBarHost` presents a single `NSTouchBar` containing one `RootContainerView` → horizontal `NSStackView` (`contentStack`):

* **Custom ↔ custom switches** swap `contentStack`'s arranged subviews in place with zero flash.
* **Custom → `native: true` switches** dismiss the system-modal `NSTouchBar`, pause `PixelShifter`, clear idle-dim wake monitors, and keep the Control Strip tray icon visible so one tap returns to Ribbon.
* **OLED protection:** `PixelShifter` applies a periodic subtle orbit; `RootContainerView.hitTest(_:)` and HID-aware wake monitoring restore brightness from idle dimming on interaction.

### Widget Protocol & Registry (`WidgetCore`, `WidgetCatalog`)

* `TouchBarWidget` exposes `view: NSView`, `handlesConfigGestures: Bool`, `managesOwnWidth: Bool`, `mount()`, and `unmount()`.
* Widgets with `handlesConfigGestures == false` that define `onTap` or `onLongPress` are automatically wrapped in `TouchTile` (gesture disambiguation + subtle tactile touch-down highlight).
* `WidgetCatalog` provides metadata descriptors, option schemas, and OLED preview helpers shared with the SwiftUI Layout Editor.

### Dynamic State Resolution (`StateManager`, `ScreenshotOverlayMonitor`)

Effective state is resolved via a 5-layer priority stack (highest wins):

1. **System overlay yield (`systemOverlayStateId`)** — `ScreenshotOverlayMonitor` watches `com.apple.screencaptureui` / `com.apple.screenshot.launcher` via workspace notifications, `runningApplications` KVO, `CGWindowListCopyWindowInfo`, and adaptive polling, yielding to `native` while a screenshot overlay is visible and restoring immediately on dismissal.
2. **Modifier peek (`peekStateId`)** — Transient state while holding a configured modifier alone (`120ms` debounce, cancelled if a chorded key is pressed).
3. **Manual override (`manualStateId`)** — Set by `stateButton`, `switchState`, `toggleNative`, menu bar, or `ribbon state`. Cleared on app switches when `manualOverrideMode == "untilAppChange"`.
4. **App-focus rule (`appRuleStateId`)** — Updated on `NSWorkspace.didActivateApplicationNotification`.
5. **Default state (`config.defaultState`)**.

### Config Loading & Hot Reload (`Config`, `ConfigStore`, `FileWatcher`)

* `FileWatcher` monitors the resolved parent directory using `DispatchSource.makeFileSystemObjectSource` (`.write`, `.rename`, `.attrib`, `.delete`) on `.main`, handling atomic saves and symlinks cleanly.
* `ConfigStore` debounces reloads (`150ms`), byte-diffs file contents, runs semantic validation, and exposes `save(_:)` / debounced `applyAndScheduleSave` for the Settings UI.

---

## System Services

Shared services are owned by `TouchBarHost` and injected into widgets via `WidgetContext`:

* **`VolumeService` (CoreAudio):** Reads/writes `VirtualMainVolume` and `kAudioDevicePropertyMute` on the default output device, auto-unmutes when scrubbing up while muted, registers `AudioObjectPropertyListenerBlock` only while subscribed, with stepped NX key fallback.
* **`PolledLevelService`:** Shared subscriber/coalesced-polling/stepped-fallback base class for hardware brightness services, paused automatically during idle dim.
* **`BrightnessService` (DisplayServices):** Runtime `dlopen` of `DisplayServicesGetBrightness` / `DisplayServicesSetBrightness` targeting the cached built-in display (`CGDisplayIsBuiltin`, invalidated on screen parameter changes), with NX key fallback.
* **`KeyboardBrightnessService` (CoreBrightness):** Runtime `dlopen` of `KeyboardBrightnessClient` with unavailable (`< 0`) guard and NX key fallback.
* **`BatteryService` & `BatteryPowerSourceMonitor` (IOKit.ps):** On-demand battery/charging/AC queries with event-driven `IOPSNotificationCreateRunLoopSource` updates (60s coalesced fallback).
* **`AudioDeviceService`:** Event-driven CoreAudio output enumerator/switcher and microphone mute controller (hardware `kAudioDevicePropertyMute` with saved-gain fallback). HAL listeners are registered only while subscribed.
* **`PomodoroService`:** Stateful focus timer backed by pure `PomodoroEngine` (`work` → `shortBreak` / `longBreak`), persisting across state switches, with a coalesced 1s timer that runs strictly while ticking.
* **`NowPlayingService`:** Multi-backend track/artist service combining best-effort `MediaRemote.framework` (macOS 15.0–15.3) with a lazy running-player `osascript` backend (`Spotify`, `Music`, `TV`) for macOS 15.4+. Zero subprocesses when no supported player is running, paused during idle dim, and caches Automation `-1743` denials per bundle ID for the session.
* **`SystemKeyPoster`:** Synthetic `CGEvent` keyboard events, NX media keys, and accumulated stepped fallbacks.

---

## Codebase Map

| Area | Location | Responsibilities |
|---|---|---|
| App lifecycle & host | `app/Sources/main.swift`, `TouchBarHost.swift`, `PrivateTB.swift`, `PixelShift.swift`, `AppIcons.swift`, `LaunchAtLogin.swift` | Menu bar UI, single-instance & signal handling, `DFRFoundation` bridge, Route B Touch Bar host, OLED shift/dim, `SMAppService` Launch at Login |
| Config & actions | `app/Sources/Config.swift`, `ConfigStore.swift`, `FileWatcher.swift`, `Actions.swift`, `config/default-config.json` | Codable schema, validation, parent-directory hot-reload, `ActionRunner` |
| State & triggers | `app/Sources/StateManager.swift`, `ScreenshotOverlayMonitor.swift` | 5-layer priority stack, app rules, modifier peek, screenshot overlay yield |
| Services | `app/Sources/SystemServices.swift`, `AudioDeviceService.swift`, `PomodoroService.swift`, `NowPlayingService.swift` | Hardware & media backends injected via `WidgetContext` |
| Widgets | `app/Sources/WidgetCore.swift`, `StockWidgets.swift`, `RichWidgets.swift`, `TelemetryWidget.swift`, `WidgetCatalog.swift` | Widget protocol, shared views (`TouchTile`, scrubbers), built-in & telemetry widgets, catalog metadata |
| IPC & CLI | `app/Sources/IPCProtocol.swift`, `IPCTelemetryStore.swift`, `IPCServer.swift`, `cli/main.swift` | `AF_UNIX` NDJSON server, in-memory push telemetry store, zero-AppKit `ribbon` CLI |
| Settings UI | `app/Sources/SettingsModel.swift`, `SettingsWindowController.swift`, `SettingsView.swift`, `Settings*Tab.swift` | Native SwiftUI Settings window, live-debounced theme/OLED sliders, triggers editor, visual layout editor |
| Tests & build | `app/Tests/`, `scripts/`, `justfile` | Modular headless unit test suite (`./scripts/test.sh`), single-`swiftc` build, codesign & install scripts |
