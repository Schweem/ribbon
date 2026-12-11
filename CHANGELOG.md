# Changelog

All notable milestones for Ribbon.

## v1.4.0 — Rich Daily-Driver Widgets, IPC & Settings (Passes 4–7)

### Pass 7 — Rich Daily-Driver Widgets & Telemetry Scripts
* Added five daily-driver widgets: `audioOutput`, `micMute`, `nowPlaying`, `pomodoro`, and `appDock`, backed by event-driven/lifecycle-safe services (`AudioDeviceService`, `PomodoroService`, `NowPlayingService`).
* Overhauled the default `controls` ("Quick Tools") state and registered all new widgets in `WidgetCatalog` with OLED layout previews.
* Added zero-dependency telemetry scripts (`examples/git-status.sh`, `examples/system-stats.sh`, `examples/claude-code-hook.sh`) and `Pass7Tests`.

### Pass 6 — External IPC & `ribbon` CLI
* Added event-driven local `AF_UNIX` NDJSON IPC server (`IPCProtocol`, `IPCServer`, `IPCRouter`) with `0600` permissions.
* Added in-memory push telemetry (`IPCTelemetryStore` + `telemetry` `"source": "ipc"` mode).
* Added zero-dependency `ribbon` CLI (`cli/main.swift`), `--install-cli` symlink support in `scripts/install.sh`, integration recipes, and `IPCTests`.

### Pass 5 — Power, Optimization, Hygiene & Corner Respect
* Fixed HID-aware idle-dim wake loop and clean Control Strip tray teardown.
* Added universal timer coalescing (`timer.tolerance`), minute-aligned `ClockWidget`, event-driven `BatteryPowerSourceMonitor` (IOKit), pause-aware `PolledLevelService` with `BrightnessService` display ID caching, zero-resident-polling `ScreenshotOverlayMonitor`, and `TelemetryWidget` command-mode byte-diffing.
* Added Settings UI `NSConvolutionOverride1` corner-radius respect and modularized tests into `app/Tests/`.

### Pass 4 — Native Settings, Launch at Login & Visual Layout Editor
* Added native SwiftUI **Settings…** window (`SettingsWindowController`, `SettingsModel`, and 4 modular tabs: General, Appearance & OLED, Rules & Triggers, States & Layout).
* Added `SMAppService` Launch at Login (`LaunchAtLogin.swift`), metadata-driven `WidgetCatalog.swift`, and `ConfigStore` save / debounced mutation helpers.

## Hardening Passes 1–3
* **Pass 3:** Enforced `-swift-version 6` strict concurrency in `build.sh` and `test.sh`; fixed `toggleNative()` from app-rule `native`, `TelemetryWidget` identical-bytes staleness refresh, and `ActionRunner.runShell` stdio/`PATH` hygiene; extracted `ScreenshotOverlayMonitor.swift`.
* **Pass 2:** Extracted shared `FileWatcher`, `PolledLevelService`, and unified `ScrubControlWidget`; added `systemOverlay` screenshot yield; expanded unit tests and added `scripts/install.sh`.
* **Pass 1:** Fixed widget lifecycle cleanup, muted downward volume scrub edge case, state override handling, and telemetry pipe race/timeout cleanup.

## v1.1 — Daily Driver, Brand Icons & Telemetry
* Fixed one-way `native` trap with persistent Control Strip tray icon, `handleTrayTap`, and peek clearing.
* Added auto-unmute on volume scrub, built-in display targeting, `managesOwnWidth`, `TouchTile` gesture disambiguation & highlight, single-instance guard, `SIGTERM`/`SIGINT` teardown, semantic config validation, and `Ribbon Dev` signing auto-detection.
* Added unified icon system (menu bar template glyph with error dot, Control Strip tray icon, compiled `AppIcon.icns`).
* Added `TelemetryWidget` (`file` + `command` modes, multi-segment payloads, staleness, `autoColor`) and initial example scripts.

## v1.0 — Foundation
* Core Route B `TouchBarHost`, `ConfigStore` hot-reload, `ActionRunner`, OLED pixel shift & idle dim.
* `SystemServices` (`VolumeService`, `BrightnessService`, `KeyboardBrightnessService`, `BatteryService`, `SystemKeyPoster`) and stock-parity widgets.
* `StateManager` dynamic switching, app-focus rules, modifier peek, and Accessibility helper.
