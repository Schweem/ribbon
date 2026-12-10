# TouchBar Canvas — Pass 7 Handover Spec (Rich Daily-Driver Widgets & `controls` Tab Overhaul)

> **Purpose:** Self-contained implementation spec for a fresh agent session to complete **Pass 7**: ship five rich daily-driver Touch Bar widgets (`audioOutput`, `micMute`, `nowPlaying`, `pomodoro`, `appDock`) backed by clean, event-driven, lifecycle-safe services; overhaul the default `controls` tab to replace the redundant hardware sliders already present as inline expanders on `main`; add real zero-dependency telemetry provider scripts (`git-status.sh`, `system-stats.sh`, `claude-code-hook.sh`); and wire everything into `WidgetCatalog`, Settings live preview, and unit tests.
>
> **Roadmap Context:** Pass 7 is the fourth and final pass of the post-v1.1 sequence:
> * **Pass 4 (shipped):** In-App Settings, Launch at Login & Visual Layout Editor
> * **Pass 5 (shipped):** Power, Optimization, Hygiene & Settings Compositor Corner Respect
> * **Pass 6 (shipped):** External IPC & CLI (`tbc`)
> * **Pass 7 (this spec):** Rich Daily-Driver Widgets & `controls` Tab Overhaul
>
> **Baseline:** Read [README.md](README.md) and [SPEC.md](SPEC.md) first. The repo sits cleanly at Pass 6 (`3f42b70`, v1.3.0) with `./scripts/build.sh` and `./scripts/test.sh` compiling and passing with **0 warnings and 0 errors** under `-swift-version 6`.

---

## Global Invariants (Do Not Break)

1. **Zero external dependencies.** Keep `./scripts/build.sh` and `./scripts/test.sh` as direct `swiftc -swift-version 6` invocations linking only Apple system frameworks (`AppKit`, `CoreAudio`, `AudioToolbox`, `IOKit`, `CoreGraphics`, `Carbon.HIToolbox`, `ApplicationServices`) plus existing runtime `dlopen` bridges. Do not introduce `Package.swift` or third-party dependencies.
2. **True Swift 6 strict concurrency.** The app (`TouchBarCanvas`), the CLI (`tbc`), and the test suite (`app/Tests/`) MUST all compile with `-swift-version 6` with **zero warnings and zero errors**. Never create `DispatchSource` or background queue closures inside `@MainActor` methods without isolating them in a `nonisolated static` helper (Swift 6 inserts `_dispatch_assert_queue(main)` on closures inheriting `@MainActor`).
3. **Backwards-compatible `version: 1` JSON schema.** Existing `~/.config/touchbar-canvas/config.json` files MUST continue to load unchanged. Never auto-overwrite an existing user config file; the overhauled `controls` state applies to fresh installs (`default-config.json` / `AppConfig.default`) and **Settings → General → Reset to Defaults**.
4. **Zero wasted idle CPU & strict lifecycle hygiene.**
   * `AudioDeviceService` and `AppDockWidget` MUST be 100% event-driven (CoreAudio property listeners & `NSWorkspace` notifications) — zero polling timers.
   * `PomodoroService` MUST run its coalesced 1s timer ONLY while actively ticking (zero timers when idle or paused).
   * `NowPlayingService` MUST pause polling during idle dim, avoid spawning subprocesses when no supported player is running, stop querying a player for the session if macOS Automation permission (`-1743`) is denied, and skip redundant UI redraws when metadata is unchanged.
   * Every widget MUST clean up its subscriptions/observers in `unmount()`.
5. **Never break existing Touch Bar behavior.** Preserve Route B zero-flash state switching, Control Strip tray escape from `native`, HID-aware idle dim, OLED pixel shift, `tbc` IPC, and Settings live previews.

---

## Step 1 — `AudioDeviceService` + `audioOutput` & `micMute` Widgets

### Goal
Provide instant, 100% public CoreAudio switching of macOS audio output devices (e.g., MacBook Speakers ↔ AirPods ↔ USB DAC) and one-tap hardware microphone mute with live mute indicator.

### Files
* **New:** `app/Sources/AudioDeviceService.swift`
* **New:** `app/Sources/RichWidgets.swift` (will host all 5 Pass 7 widgets cleanly, keeping `StockWidgets.swift` focused on core stock-parity widgets)
* **Edit:**
  * `app/Sources/WidgetCore.swift`
  * `app/Sources/TouchBarHost.swift`
  * `app/Sources/StockWidgets.swift` (register new widget types in `StockWidgets.registerAll(in:)`)
  * `app/Tests/TestSupport.swift`

### Spec
1. **`AudioDeviceService` (`app/Sources/AudioDeviceService.swift`):**
   * Pure value models (`Equatable, Sendable`):
     * `enum AudioTransportKind: String, Equatable, Sendable { case builtIn, bluetooth, usb, hdmi, displayPort, airPlay, aggregate, virtual, unknown }`
     * `struct AudioOutputDevice: Equatable, Sendable`:
       * `let id: AudioDeviceID`
       * `let uid: String`
       * `let name: String`
       * `let transport: AudioTransportKind`
     * `struct AudioOutputState: Equatable, Sendable`:
       * `let devices: [AudioOutputDevice]`
       * `let defaultDeviceID: AudioDeviceID`
       * `var currentDevice: AudioOutputDevice? { devices.first { $0.id == defaultDeviceID } }`
     * `struct MicMuteState: Equatable, Sendable`:
       * `let deviceID: AudioDeviceID`
       * `let deviceName: String?`
       * `let isMuted: Bool`
       * `let isSupported: Bool`
   * Pure testable static helpers on `AudioDeviceService`:
     * `static func transportKind(from raw: UInt32) -> AudioTransportKind` (maps `kAudioDeviceTransportTypeBuiltIn`, `Bluetooth`/`BluetoothLE`, `USB`, `HDMI`, `DisplayPort`, `AirPlay`, `Aggregate`, `Virtual`).
     * `static func symbolName(for device: AudioOutputDevice) -> String`:
       * `.bluetooth` → if lowercased name contains `"airpods"` return `"airpodspro"` (or `"airpodsmax"` if `"max"`), else `"headphones"`.
       * `.builtIn` → `"laptopcomputer"` (or `"speaker.wave.2.fill"`).
       * `.usb` → `"cable.connector"`.
       * `.hdmi`, `.displayPort` → `"display"`.
       * `.airPlay` → `"airplayaudio"`.
       * otherwise → `"hifispeaker.fill"`.
     * `static func shortDeviceName(_ name: String) -> String`:
       * Strips verbose boilerplate like `"MacBook Pro Speakers"` → `"Speakers"`, `"External Headphones"` → `"Headphones"`, trimming whitespace cleanly.
     * `static func nextOutputDevice(currentID: AudioDeviceID, devices: [AudioOutputDevice], excludeNames: [String] = []) -> AudioOutputDevice?`:
       * Filters out devices whose name matches any case-insensitive substring in `excludeNames`.
       * Returns the next device cyclically after `currentID` (or the first eligible device if `currentID` isn't found). Returns `nil` if `< 2` eligible devices (or returns the sole eligible device if `currentID` isn't it).
   * `@MainActor final class AudioDeviceService`:
     * Separate subscriber maps for output (`outputSubscribers`) and mic (`micSubscribers`).
     * Registers CoreAudio `AudioObjectPropertyListenerBlock` on `kAudioObjectSystemObject` for `kAudioHardwarePropertyDevices`, `kAudioHardwarePropertyDefaultOutputDevice`, and `kAudioHardwarePropertyDefaultInputDevice` ONLY when at least one subscriber exists; removes all listeners when both subscriber maps become empty.
     * Also listens to `kAudioDevicePropertyMute` and `kAudioDevicePropertyVolumeScalar` on the active default input device (`kAudioDevicePropertyScopeInput`) while `micSubscribers` is non-empty, detaching/reattaching cleanly on default input device changes.
     * `func setDefaultOutputDevice(_ deviceID: AudioDeviceID) -> Bool`: sets `kAudioHardwarePropertyDefaultOutputDevice` on `kAudioObjectSystemObject` and refreshes state.
     * `func cycleOutputDevice(excludeNames: [String] = [])`: finds next device via `Self.nextOutputDevice(...)` and switches to it.
     * `func toggleMicMute()`:
       * If active input device supports settable `kAudioDevicePropertyMute` on `kAudioDevicePropertyScopeInput` (element `0` / main or channel `1`), toggle it.
       * Fallback (for built-in / USB mics without a settable hardware mute property): read/write `kAudioDevicePropertyVolumeScalar` (or `kAudioHardwareServiceDeviceProperty_VirtualMainVolume`) on `kAudioDevicePropertyScopeInput`, caching the last non-zero input gain (`savedInputVolumes[uid]`, default `0.75`) so unmuting restores the prior mic gain cleanly!
2. **`AudioOutputWidget` (`type: "audioOutput"` in `RichWidgets.swift`):**
   * Options:
     * `showName: Bool` (default `true`)
     * `shortName: Bool` (default `true` — uses `AudioDeviceService.shortDeviceName`)
     * `maxWidth: Double` (default `130`, clamped `60...240`)
     * `exclude: String` or `[String]` (comma-separated or JSON array of device name substrings to skip when cycling)
     * `iconSize: Double`
   * Visuals: `PillLabel` (or compact icon + single-line truncating label inside OLED pill) showing active output device SF Symbol + name.
   * Gestures (`handlesConfigGestures = true`):
     * Tap: calls `item.onTap` if configured, otherwise `context.audioDevices.cycleOutputDevice(excludeNames:)`.
     * Long-press: calls `item.onLongPress` if configured, otherwise opens macOS Sound Settings (`x-apple.systempreferences:com.apple.Sound-Settings.extension`).
3. **`MicMuteWidget` (`type: "micMute"` in `RichWidgets.swift`):**
   * Options:
     * `showLabel: Bool` (default `false` — compact icon-only pill by default; when `true`, shows `"Muted"` / `"Mic"` or short device name)
     * `mutedColor: String` (default `"red"`)
     * `activeColor: String` (default theme foreground)
     * `iconSize: Double`
     * `minWidth: Double`
   * Visuals:
     * Unmuted: `mic.fill`, subtle default pill background & foreground color.
     * Muted: `mic.slash.fill`, red-tinted foreground (`mutedColor`) + subtle translucent red pill tint (`NSColor.systemRed.withAlphaComponent(0.24)`) so mute state is unmistakable at a glance.
   * Gestures (`handlesConfigGestures = true`):
     * Tap: calls `item.onTap` if configured, otherwise `context.audioDevices.toggleMicMute()`.
     * Long-press: calls `item.onLongPress` if configured, otherwise opens Sound Input Settings (`x-apple.systempreferences:com.apple.Sound-Settings.extension`).

---

## Step 2 — `PomodoroService` & `pomodoro` Focus Timer Widget

### Goal
Add a stateful, OLED-friendly Pomodoro focus timer that survives Touch Bar state switches (e.g. peeking `controls` → returning to `main` or `native` keeps the countdown running).

### Files
* **New:** `app/Sources/PomodoroService.swift`
* **Edit:**
  * `app/Sources/RichWidgets.swift` (add `PomodoroWidget`)
  * `app/Sources/WidgetCore.swift` & `app/Sources/TouchBarHost.swift` (own & inject `PomodoroService`)
  * `app/Tests/TestSupport.swift`

### Spec
1. **Pure State Machine (`PomodoroConfig`, `PomodoroPhase`, `PomodoroSnapshot`, `PomodoroEngine` in `PomodoroService.swift`):**
   * `struct PomodoroConfig: Equatable, Sendable`:
     * `var workSeconds: Int = 25 * 60`
     * `var shortBreakSeconds: Int = 5 * 60`
     * `var longBreakSeconds: Int = 15 * 60`
     * `var sessionsBeforeLongBreak: Int = 4`
   * `enum PomodoroPhase: String, Equatable, Sendable { case idle, work, shortBreak, longBreak }`
   * `struct PomodoroSnapshot: Equatable, Sendable`:
     * `let phase: PomodoroPhase`
     * `let remainingSeconds: Int`
     * `let totalSeconds: Int`
     * `let isPaused: Bool`
     * `let completedWorkSessions: Int`
     * Computed `progress: Double` (`0...1` elapsed fraction, `0` when idle or `totalSeconds <= 0`).
     * Computed `formattedTime: String` (`"MM:SS"` using `%02d:%02d`).
   * `struct PomodoroEngine: Equatable, Sendable`:
     * `mutating func startOrToggle()`:
       * `.idle` → starts `.work` with `workSeconds`, `isPaused = false`.
       * active phase → toggles `isPaused`.
     * `mutating func reset()` → returns to `.idle`, `remainingSeconds = config.workSeconds`, `isPaused = false`, `completedWorkSessions = 0`.
     * `mutating func skipPhase()` → advances `.work` → `.shortBreak` (or `.longBreak` when `(completedWorkSessions + 1) % sessionsBeforeLongBreak == 0`), `.shortBreak`/`.longBreak` → `.work` (starts paused or immediately — start running for seamless flow, or `.idle`? Start next phase running so skip feels crisp!).
     * `@discardableResult mutating func tick(elapsedSeconds: Int = 1) -> PomodoroPhase?`:
       * No-op if `.idle` or `isPaused`.
       * Decrements `remainingSeconds`; when `<= 0`, increments `completedWorkSessions` (if finishing `.work`), transitions to the next phase (paused at the start of the break/next work session so the user taps to start, OR auto-starts configurable — default: transitions to next phase with `isPaused = true` so a missed chime doesn't silently burn through a break!), and returns the completed phase so the service can play a chime.
2. **`@MainActor final class PomodoroService`:**
   * Owns `private var engine = PomodoroEngine()`.
   * `var snapshot: PomodoroSnapshot { engine.snapshot }`
   * Subscriber pub/sub (`addSubscriber`, `removeSubscriber`).
   * `configure(_ config: PomodoroConfig, playSound: Bool)` (updates config without clobbering an actively running countdown; when `.idle`, updates displayed `remainingSeconds`).
   * Uses a single coalesced 1s `Timer` (`tolerance = 0.15`) that runs ONLY when `engine.isTicking` (`phase != .idle && !isPaused`), invalidating immediately on pause, reset, or phase completion.
   * On phase completion, plays `NSSound(named: NSSound.Name("Glass"))?.play()` when `playSound == true`.
   * Exposes `startOrToggle()`, `reset()`, `skipPhase()`.
3. **`PomodoroWidget` (`type: "pomodoro"` in `RichWidgets.swift`):**
   * Options:
     * `workMinutes: Double` (default `25`, clamped `1...120`)
     * `shortBreakMinutes: Double` (default `5`, clamped `1...60`)
     * `longBreakMinutes: Double` (default `15`, clamped `1...60`)
     * `sessionsBeforeLongBreak: Double` (default `4`, clamped `1...12`)
     * `playSound: Bool` (default `true`)
     * `showProgressBar: Bool` (default `true` — thin 2pt bottom progress underline or compact inline bar)
     * `iconSize: Double`
   * Visuals:
     * `.idle`: `timer` icon + `"25:00"` in muted default foreground.
     * `.work` (running): `flame.fill` + monospaced `MM:SS` in coral/orange (`systemOrange` / custom `item.color`).
     * `.shortBreak` / `.longBreak` (running): `cup.and.saucer.fill` + `MM:SS` in `systemGreen`.
     * Paused: `pause.fill` + `MM:SS` in `systemYellow` (or dimmed phase color).
   * Gestures (`handlesConfigGestures = true`):
     * Tap: `context.pomodoro.startOrToggle()` (unless `item.onTap` overrides).
     * Long-press: `context.pomodoro.reset()` (unless `item.onLongPress` overrides).

---

## Step 3 — `NowPlayingService` & `nowPlaying` Widget

### Goal
Display the currently playing track/artist in a sleek Touch Bar pill with tap-to-play/pause and swipe-to-skip, working reliably on macOS 15.4+ despite Apple's MediaRemote private entitlement restrictions.

### Files
* **New:** `app/Sources/NowPlayingService.swift`
* **Edit:**
  * `app/Sources/RichWidgets.swift` (add `NowPlayingWidget`)
  * `app/Sources/WidgetCore.swift` & `app/Sources/TouchBarHost.swift` (own, pause during idle dim, and inject `NowPlayingService`)
  * `app/Tests/TestSupport.swift`

### Spec
1. **Models & Pure Helpers (`NowPlayingService.swift`):**
   * `struct NowPlayingInfo: Equatable, Sendable`:
     * `let title: String`
     * `let artist: String?`
     * `let appName: String?`
     * `let isPlaying: Bool`
     * `var isEmpty: Bool { title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }`
   * Pure testable formatting & parsing helpers:
     * `static func formatDisplayText(_ info: NowPlayingInfo, showArtist: Bool, maxChars: Int = 36) -> String`:
       * Joins `title` and `artist` cleanly (`"\(title) — \(artist)"` when `showArtist && artist non-empty`, else `title`), truncating cleanly with `"…"` if exceeding `maxChars`.
     * `static func parseAppleScriptResponse(_ raw: String, appName: String) -> NowPlayingInfo?`:
       * Parses unit-separator (`\u{1F}`) delimited `<state>\u{1F}<title>\u{1F}<artist>` output from `osascript`, returning `nil` when stopped or title is empty.
2. **`@MainActor final class NowPlayingService`:**
   * Multi-backend resolution (all zero external dependencies):
     1. **IPC override (`ipcTelemetry` key `"nowPlaying"` optional or direct push):** If the user pushes to `tbc push nowPlaying` (or future IPC), we can leave `telemetry` `"key": "nowPlaying"` separate and keep `NowPlayingService` self-contained.
     2. **Best-effort `MediaRemote.framework` probe (macOS 15.0–15.3):** Attempt runtime `dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY)` for `MRMediaRemoteGetNowPlayingInfo` + `MRMediaRemoteRegisterForNowPlayingNotifications`. If it yields a non-empty track, use it event-driven! (Safely no-ops on macOS 15.4+ where MediaRemote returns empty for non-entitled binaries.)
     3. **Lazy running-player `osascript` backend (macOS 15.4+ reliable fallback):**
        * Checks `NSWorkspace.shared.runningApplications` for known players in priority order: `com.spotify.client` ("Spotify"), `com.apple.Music` ("Music"), `com.apple.TV` ("TV").
        * If **no** supported player is currently running, does **zero** subprocess spawns and publishes `nil` immediately!
        * When at least one supported player IS running AND `subscribers` is non-empty AND `!isPaused`:
          * Runs a lightweight `/usr/bin/osascript` query on `.utility` queue (2s timeout, killed cleanly on unmount/teardown, never overlapping).
          * If stderr contains `-1743` (not authorized to send Apple events / Automation denied), records that bundle ID in `deniedBundleIds` for the rest of the session so it NEVER repeatedly prompts or spams failures!
          * Compares raw stdout bytes / decoded `NowPlayingInfo` and notifies subscribers ONLY when `info != currentInfo`.
        * Coalesced poll interval: `4.0s` (`tolerance = 1.0s`), plus immediate refresh when `NSWorkspace` launches/terminates a supported player or after a user tap/swipe on the widget (`0.35s` delayed refresh so play/pause/skip reflects immediately!).
        * Exposes `setPaused(_ paused: Bool)` wired into `TouchBarHost`'s idle-dim pause/resume alongside `brightnessService` and `kbBrightnessService`!
3. **`NowPlayingWidget` (`type: "nowPlaying"` in `RichWidgets.swift`):**
   * Options:
     * `showArtist: Bool` (default `true`)
     * `maxWidth: Double` (default `200`, clamped `80...360`)
     * `hideWhenIdle: Bool` (default `false` — when `true`, collapses width / hides pill cleanly when nothing is playing, same pattern as `BatteryWidget`)
     * `placeholder: String` (default `"Not Playing"`)
     * `iconSize: Double`
   * Visuals:
     * OLED pill with leading SF Symbol (`pause.fill` when playing, `play.fill` when paused, `music.note` when idle) + single-line `NSTextField` (`byTruncatingTail`) bounded by `maxWidth`.
   * Gestures (`handlesConfigGestures = true`):
     * Tap: calls `item.onTap` if configured, otherwise `SystemKeyPoster.postMediaKey(SystemKeyPoster.nxPlay)` + schedules quick `nowPlaying.refreshSoon()`.
     * Horizontal swipe (`TouchTile` `onPanDelta` with `>= 28pt` threshold per gesture): right → `nxNext`, left → `nxPrev` + `nowPlaying.refreshSoon()`.
     * Long-press: calls `item.onLongPress` if configured, otherwise activates the active player app (`NSWorkspace`) if known.

---

## Step 4 — `AppDockWidget` (`appDock`)

### Goal
Provide an event-driven, zero-polling Touch Bar app dock showing running apps and/or user-pinned favorite apps with crisp app icons and active-app indicator.

### Files
* **Edit:**
  * `app/Sources/RichWidgets.swift` (add `AppDockModel` + `AppDockWidget`)
  * `app/Sources/StockWidgets.swift` (register `"appDock"`)

### Spec
1. **Pure Selection & Ordering Logic (`AppDockEntry`, `AppDockMode`, `AppDockModel` in `RichWidgets.swift`):**
   * `enum AppDockMode: String, Equatable, Sendable { case running, pinned, pinnedAndRunning }`
   * `struct AppDockEntry: Equatable, Sendable`:
     * `let bundleId: String`
     * `let name: String`
     * `let isRunning: Bool`
     * `let isActive: Bool`
   * `static func parseBundleList(_ raw: JSONValue?) -> [String]`:
     * Accepts either `.array([.string(...)])` or comma-separated `.string("com.apple.Safari, com.apple.Terminal")`, trimming whitespace and dropping empties.
   * `static func selectEntries(mode: AppDockMode, pinnedBundleIds: [String], runningApps: [AppDockEntry], mruOrder: [String], excludeBundleIds: Set<String>, maxApps: Int) -> [AppDockEntry]`:
     * Deduplicates by `bundleId`, respects `excludeBundleIds`, preserves pinned order for pinned entries, sorts running entries by `mruOrder` (most recently activated first, falling back to input order), and caps at `max(1, min(12, maxApps))`.
2. **`AppDockWidget` (`type: "appDock"`):**
   * `managesOwnWidth = true`, `handlesConfigGestures = true`.
   * Options:
     * `mode: String` (`"running"` | `"pinned"` | `"pinnedAndRunning"`, default `"running"`)
     * `apps: String` / `[String]` (pinned bundle IDs or `/Applications/Foo.app` paths)
     * `excludeBundleIds: String` / `[String]` (optional exclusions)
     * `maxApps: Double` (default `6`, clamped `1...12`)
     * `iconSize: Double` (default `18`, clamped `14...24`)
     * `showRunningIndicator: Bool` (default `true` — subtle 3pt dot under running apps in pinned modes; subtle brighter pill highlight on active frontmost app)
     * `toggleHideOnActive: Bool` (default `false` — tapping already-frontmost app hides it when `true`)
   * Event-driven lifecycle:
     * In `mount()`: subscribes to `NSWorkspace.shared.notificationCenter` for `didLaunchApplicationNotification`, `didTerminateApplicationNotification`, `didActivateApplicationNotification`, `didHideApplicationNotification`, `didUnhideApplicationNotification`. Updates an internal MRU list on activation and rebuilds the compact horizontal `NSStackView` of icon tiles.
     * In `unmount()`: removes all `NSWorkspace` observers cleanly.
   * Tap behavior:
     * If running and already active and `toggleHideOnActive`: calls `runningApp.hide()`.
     * Else if running: calls `runningApp.activate()`.
     * Else (pinned & not running): launches via `NSWorkspace.shared.urlForApplication(withBundleIdentifier:)` + `openApplication(at:configuration:)`.

---

## Step 5 — `controls` Tab Overhaul, `WidgetCatalog`, Real Telemetry Providers, Tests & Docs

### Goal
Replace the redundant sliders on `controls` with the new Pass 7 daily-driver widgets, register all 5 widgets in `WidgetCatalog`, ship 3 real telemetry scripts in `examples/`, add thorough unit tests (`Pass7Tests.swift`), bump version to `1.4.0`, and update docs.

### Files
* **New:**
  * `examples/git-status.sh`
  * `examples/system-stats.sh`
  * `examples/claude-code-hook.sh`
  * `app/Tests/Pass7Tests.swift`
* **Edit:**
  * `config/default-config.json`
  * `app/Sources/Config.swift` (`AppConfig.default` MUST mirror `config/default-config.json`)
  * `app/Sources/WidgetCatalog.swift`
  * `app/Sources/IPCProtocol.swift` (`IPCConstants.cliVersion = "1.4.0"`)
  * `app/Tests/TestMain.swift`
  * `app/Tests/CatalogAndSystemTests.swift` (verify new widgets in catalog if checked)
  * `scripts/test.sh` (add smoke checks verifying `examples/git-status.sh` and `examples/system-stats.sh` output valid JSON)
  * `app/Info.plist` (`CFBundleShortVersionString` → `1.4.0`, `CFBundleVersion` → `5`)
  * `SPEC.md`
  * `README.md`

### Spec
1. **Overhaul Default `controls` State (`config/default-config.json` & `Config.swift`):**
   Replace the 3 redundant `bar` sliders (`brightness`, `kbBrightness`, `volume`) on `controls` with:
   ```json
   {
     "id": "controls",
     "name": "Quick Tools",
     "items": [
       { "type": "audioOutput", "options": { "shortName": true, "maxWidth": 130 } },
       { "type": "micMute", "options": { "showLabel": false } },
       { "type": "pomodoro", "options": { "workMinutes": 25, "shortBreakMinutes": 5 } },
       { "type": "flexibleSpace" },
       { "type": "nowPlaying", "options": { "showArtist": true, "maxWidth": 200 } },
       { "type": "flexibleSpace" },
       { "type": "button", "options": { "symbol": "lock.fill", "minWidth": 48 }, "onTap": { "action": "lockScreen" } },
       { "type": "stateButton", "options": { "label": "Stock", "target": "native" }, "onTap": { "action": "toggleNative" } }
     ]
   }
   ```
   *(Keep state `id: "controls"` so existing triggers, `modifierPeeks`, `tbc state controls`, and `StateManagerTests` stay 100% compatible!)*
2. **Register All 5 Widgets in `WidgetCatalog.swift`:**
   * `audioOutput` (`.hardware`, symbol `"airpodspro"`, title `"Audio Out"`, typed options: `showName`, `shortName`, `maxWidth`, `exclude`, `iconSize`).
   * `micMute` (`.hardware`, symbol `"mic.fill"`, title `"Mic"`, typed options: `showLabel`, `mutedColor`, `iconSize`, `minWidth`).
   * `nowPlaying` (`.media`, symbol `"music.note"`, title `"Now Playing"`, typed options: `showArtist`, `maxWidth`, `hideWhenIdle`, `placeholder`, `iconSize`).
   * `pomodoro` (`.info`, symbol `"timer"`, title `"25:00"`, typed options: `workMinutes`, `shortBreakMinutes`, `longBreakMinutes`, `sessionsBeforeLongBreak`, `playSound`, `showProgressBar`, `iconSize`).
   * `appDock` (`.actions`, symbol `"square.grid.3x1.below.line.grid.1x2"`, title `"App Dock"`, typed options: `mode`, `apps`, `excludeBundleIds`, `maxApps`, `iconSize`, `showRunningIndicator`, `toggleHideOnActive`).
   * Update `WidgetCatalog.displayTitle(for:)` so the Visual Layout Editor OLED preview renders realistic compact previews (e.g. `"Speakers"`, `"25:00"`, `"Now Playing"`, `"App Dock"`).
3. **Real Telemetry Provider Scripts (`examples/`, all `chmod +x`):**
   * `examples/git-status.sh [repo_path]`:
     * Zero external deps (uses only `git`, `awk`/`wc` — no `jq` required!).
     * Emits valid `TelemetryPayload` JSON: `symbol: "arrow.triangle.branch"`, `label: <branch>`, `value: "clean"` or `"+N ~M"` / `"↑A ↓B"`, `color: "green" | "orange" | "teal"`, `updatedAt: <epoch>`.
     * Fails gracefully (placeholder JSON) when path is not a git repo.
   * `examples/system-stats.sh`:
     * Zero external deps (uses `sysctl`, `vm_stat`, `ps` / `top`).
     * Emits multi-segment `TelemetryPayload` JSON with CPU % and Memory % segments (`progress` `0..1`, `autoColor`-friendly).
   * `examples/claude-code-hook.sh`:
     * Executable hook helper accepting `start <label>`, `tool <name>`, `done`, or `clear` and calling `tbc push claude ...` / `tbc clear claude` (auto-detecting `tbc` on `PATH` or inside `/Applications/TouchBarCanvas.app/Contents/MacOS/tbc`).
4. **Unit Tests (`app/Tests/Pass7Tests.swift`):**
   * `AudioDeviceService` pure helpers: `transportKind`, `symbolName` (AirPods, headphones, built-in, USB, display, AirPlay), `shortDeviceName`, `nextOutputDevice` (cycling, wrap-around, `excludeNames`, single/empty device list).
   * `PomodoroEngine` state machine: idle → work → pause → resume → tick to 0 transitions to paused `shortBreak` & increments `completedWorkSessions` → after Nth work session transitions to `longBreak` → `skipPhase` → `reset`, `formattedTime` & `progress` bounds.
   * `NowPlayingService` pure helpers: `formatDisplayText` (with/without artist, ellipsis truncation), `parseAppleScriptResponse` (playing, paused, stopped/empty, malformed).
   * `AppDockModel`: `parseBundleList` (array vs comma-separated string), `selectEntries` (`running` MRU order, `pinned`, `pinnedAndRunning`, deduplication, `excludeBundleIds`, `maxApps` cap).
   * `WidgetCatalog` + `default-config.json` parity: verify all 5 new widget types exist in `WidgetCatalog.all`, have valid `defaultItem`s, and can be instantiated by `WidgetRegistry.make(for:context:)` without falling back to `StaticWidget`.
   * Verify `examples/git-status.sh` and `examples/system-stats.sh` execute cleanly and decode into `TelemetryPayload`!
5. **Version Bump & Documentation:**
   * Bump `app/Info.plist` to `1.4.0` (`CFBundleVersion` = `5`) and `IPCConstants.cliVersion` to `"1.4.0"`.
   * Update `SPEC.md`:
     * Add `AudioDeviceService.swift`, `PomodoroService.swift`, `NowPlayingService.swift`, `RichWidgets.swift`, `Pass7Tests.swift`, and the 3 new `examples/*.sh` scripts to Section 2.
     * Add the 5 new widgets to Section 6's Built-In Widgets table and document the new services in Section 5.
     * Mark **Pass 7** shipped in Section 8 and update Section 9 roadmap cleanly.
   * Update `README.md` to highlight the new built-in widgets (`audioOutput`, `micMute`, `nowPlaying`, `pomodoro`, `appDock`) and real telemetry scripts.

---

## Execution Order & Verification Checklist

Execute in order: **Step 1 → Step 2 → Step 3 → Step 4 → Step 5**.

### Automated Verification
- [ ] `./scripts/build.sh` compiles both `TouchBarCanvas` and `tbc` under `-swift-version 6` with **0 warnings and 0 errors** (and signs with `Touchbar Canvas Dev` if present).
- [ ] `./scripts/test.sh` compiles `app/Sources/` + `app/Tests/` and `cli/main.swift` under `-swift-version 6` with **0 warnings and 0 errors**, and all unit test suites (including `Pass7Tests` and script JSON output validation) pass.
- [ ] No external dependencies added; `git status` shows no untracked build artifacts.

### Manual Hardware Smoke Test (Before Final Commit)
- [ ] Launch via `./scripts/run.sh` (or open Settings → States & Layout to inspect/add the new widgets, or test with `TBC_CONFIG=config/default-config.json` to preview the overhauled `controls` tab without touching `~/.config/touchbar-canvas/config.json`).
- [ ] Hold **Option** to peek `controls` (or run `tbc state controls`):
  * Tap **Audio Output** pill: confirm macOS default output device cycles cleanly and icon/name update immediately.
  * Tap **Mic Mute** pill: confirm red muted state toggles cleanly and persists across state switches.
  * Tap **Pomodoro** pill: confirm countdown starts, persists when releasing Option back to `main`, pauses on second tap, and resets on long-press.
  * Play music in Music or Spotify: confirm **Now Playing** shows track/artist, tap toggles play/pause, swipe skips track.
- [ ] Add an **App Dock** widget in Settings → States & Layout: confirm live running app icons render crisply, tapping switches apps immediately, and launching/quitting an app updates the dock with zero polling.
- [ ] Run `./examples/git-status.sh` and `./examples/system-stats.sh` in terminal and verify clean JSON output.
