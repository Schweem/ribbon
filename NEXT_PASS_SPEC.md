# TouchBar Canvas — Pass 5 Handover Spec (Power, Optimization, Hygiene & Compositor Corner Respect)

> **Purpose:** Self-contained implementation spec for a fresh agent session to complete **Pass 5**: eliminate background polling waste, fix the idle-dim wake loop, add universal timer coalescing and event-driven battery/clock updates, clean up Control Strip teardown and display ID caching, respect macOS `NSConvolutionOverride1` in Settings UI chrome, and extract the test suite into modular `app/Tests/` files.
>
> **Roadmap Context:** Pass 5 is the second of the 4-pass post-v1.1 sequence:
> * **Pass 4 (shipped):** In-App Settings, Launch at Login & Visual Layout Editor
> * **Pass 5 (this spec):** Power, Optimization, Hygiene & Settings Compositor Corner Respect
> * **Pass 6:** External IPC & CLI (`tbc`)
> * **Pass 7:** Rich Daily-Driver Widgets (Now Playing, Audio Output / Mic Mute, App Dock, Pomodoro, real telemetry providers) replacing the redundant sliders on the `controls` tab
>
> **Baseline:** Read [README.md](README.md) and [SPEC.md](SPEC.md) first. The repo sits cleanly at Pass 4 (`4a67a40`) with `./scripts/build.sh` and `./scripts/test.sh` compiling and passing with **0 warnings and 0 errors** under `-swift-version 6`.

---

## Global Invariants (Do Not Break)

1. **Zero external dependencies.** Keep `./scripts/build.sh` and `./scripts/test.sh` as single `swiftc -swift-version 6` invocations linking only Apple system frameworks + existing runtime `dlopen` bridges. Do not introduce `Package.swift` or third-party dependencies.
2. **True Swift 6 strict concurrency.** Both `./scripts/build.sh` and `./scripts/test.sh` MUST compile with `-swift-version 6` with **zero warnings and zero errors**.
3. **Backwards-compatible `version: 1` JSON schema.** Pass 5 makes **no** breaking or additive changes to `~/.config/touchbar-canvas/config.json`.
4. **Never break the live Touch Bar.** No regressions to Route B zero-flash state switching, Control Strip tray escape from `native`, OLED pixel shift, or Settings live previews.
5. **Zero idle cost when Settings is closed.** Keep `SettingsWindowController` tearing down `NSHostingController` / `SettingsModel` on close.
6. **Accurate OLED Touch Bar previews.** Compositor corner scaling (`NSConvolutionOverride1`) applies ONLY to Settings window chrome containers, never to the simulated Touch Bar pills inside the OLED previews (those must remain strictly bound to `theme.cornerRadius`).

---

## Step 1 — HID-Aware Idle-Dim Loop Fix & Clean Tray Teardown

### Problem
1. **Idle-dim wake loop:** In `TouchBarHost.swift`, `idleDimTimer` counts down for `timeoutSeconds` regardless of keyboard/mouse activity because `activityWakeMonitors` are only installed *after* dimming. While actively typing or mousing without touching the Touch Bar, the bar dims every `timeoutSeconds` (`0.5s` fade) and immediately wakes on the next keystroke/mouse movement (`0.12s` fade), creating a distracting periodic flash loop.
2. **Control Strip tray leak on exit:** `TouchBarHost.teardown()` dismisses the system-modal `NSTouchBar` but does not remove `trayItem` via `PrivateTB.removeTrayItem(_:)` or clear `setControlStripPresence(Self.trayId, false)`.

### Files
* `app/Sources/TouchBarHost.swift`
* `app/Sources/PrivateTB.swift` (already exposes `removeTrayItem` & `setControlStripPresence` — verify no changes needed)

### Spec
1. **Pure testable idle-dim decision helper on `TouchBarHost`:**
   * Define:
     ```swift
     enum IdleDimDecision: Equatable, Sendable {
         case dimNow
         case reschedule(after: TimeInterval)
     }
     ```
   * Add:
     ```swift
     static func nextIdleDimDecision(
         timeout: TimeInterval,
         hidIdle: TimeInterval,
         touchIdle: TimeInterval
     ) -> IdleDimDecision
     ```
     * Clamp `hidIdle = max(0, hidIdle)` and `touchIdle = max(0, touchIdle)`.
     * Compute `effectiveIdle = min(hidIdle, touchIdle)` (so either normal keyboard/mouse/trackpad input OR direct Touch Bar touch counts as user activity).
     * If `effectiveIdle + 0.5 >= timeout`, return `.dimNow`.
     * Otherwise return `.reschedule(after: max(1.0, timeout - effectiveIdle))`.
2. **HID-aware idle-dim scheduling in `TouchBarHost`:**
   * Add `private var lastTouchBarInteractionAt: Date = Date()`.
   * Update `noteUserInteraction()`:
     * Set `lastTouchBarInteractionAt = Date()`.
     * Remove `activityWakeMonitors`.
     * If `isDimmed`: set `isDimmed = false`, unpause `brightnessService.setPaused(false)` and `kbBrightnessService.setPaused(false)` (see Step 2), and animate `rootContainer.alphaValue = 1.0` (`0.12s`).
     * Call `resetIdleDimTimer()`.
   * Refactor `resetIdleDimTimer(delay: TimeInterval? = nil)`:
     * Invalidate any existing `idleDimTimer`.
     * Guard `dimConfig.enabled`, `dimConfig.timeoutSeconds > 0`, `bar != nil`; otherwise restore `alphaValue = 1.0`, `isDimmed = false`, unpause brightness services, and return.
     * Schedule one-shot `idleDimTimer` for `let wait = max(1.0, delay ?? dimConfig.timeoutSeconds)` with `tolerance = min(5.0, wait * 0.1)`.
     * When the timer fires:
       * Query `let hidIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .anyInputEventType)` (zero-overhead system idle check; requires no Accessibility permission).
       * Compute `let touchIdle = Date().timeIntervalSince(lastTouchBarInteractionAt)`.
       * Switch on `Self.nextIdleDimDecision(timeout: dimConfig.timeoutSeconds, hidIdle: hidIdle, touchIdle: touchIdle)`:
         * `.reschedule(let remaining)`: call `resetIdleDimTimer(delay: remaining)` — do **not** dim!
         * `.dimNow`: set `isDimmed = true`, pause `brightnessService.setPaused(true)` and `kbBrightnessService.setPaused(true)`, call `installActivityWakeMonitors()`, and animate `rootContainer.alphaValue` to `CGFloat(max(0.15, min(1.0, dimConfig.dimAlpha)))` (`0.5s`).
   * Ensure `apply()` (both native branch and custom branch), `handleSleep()`, and `teardown()` leave `brightnessService` and `kbBrightnessService` cleanly unpaused when leaving dimmed state (note: `unmountAll()` already removes subscribers and stops polling when native/sleeping).
3. **Clean Control Strip tray teardown in `TouchBarHost.teardown()`:**
   * Pause `pixelShifter.setPaused(true)`.
   * After dismissing `bar`, if `let trayItem`:
     ```swift
     PrivateTB.setControlStripPresence(Self.trayId, false)
     PrivateTB.removeTrayItem(trayItem)
     self.trayItem = nil
     ```

---

## Step 2 — Timer Coalescing, Event-Driven Battery/Clock & Brightness Display Caching

### Problem
1. Every `Timer.scheduledTimer` across the app currently leaves `timer.tolerance == 0`, preventing macOS from coalescing CPU wakeups.
2. `ClockWidget` wakes every `5.0s` (720 wakeups/hr) even when displaying `"HH:mm"`, and can lag up to 5 seconds behind the minute rollover.
3. `BatteryWidget` polls `IOPSCopyPowerSourcesInfo()` every `30.0s` instead of listening to IOKit's power source run-loop notification.
4. `PolledLevelService` (`BrightnessService` & `KeyboardBrightnessService`) polls hardware every `2.0s` even while the Touch Bar is idle-dimmed, and `BrightnessService` re-enumerates `CGGetOnlineDisplayList` on every poll/scrub.

### Files
* `app/Sources/PixelShift.swift`
* `app/Sources/StockWidgets.swift`
* `app/Sources/SystemServices.swift`

### Spec
1. **`PixelShifter` (`PixelShift.swift`):**
   * In `syncTimer()`, set `timer.tolerance = min(15.0, interval * 0.25)`.
2. **Minute-aligned `ClockWidget` (`StockWidgets.swift`):**
   * Make `ClockWidget` `internal` (or expose pure static helpers on an internal helper type / `ClockWidget`) so unit tests can test it directly:
     * `static func formatIncludesSeconds(_ format: String) -> Bool`:
       * Scan characters of `format`, toggling `inLiteral` on single quotes (`'`, handling escaped `''`).
       * Outside quoted literals, return `true` if any character is `"s"`, `"S"`, or `"A"`; otherwise `false`.
     * `static func nextFireInterval(now: Date, includesSeconds: Bool, calendar: Calendar = .current) -> TimeInterval`:
       * If `includesSeconds`: return `1.0`.
       * Otherwise: compute seconds into the current minute (`now.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)` — handle negative/sub-second safely via `let rem = now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60); let normalized = rem < 0 ? rem + 60 : rem; return max(0.2, (60.0 - normalized) + 0.05)`). Adding a tiny `+0.05s` cushion guarantees `DateFormatter` always formats the new minute on wakeup.
   * Scheduling behavior in `ClockWidget`:
     * On `mount()`: call `update()`, schedule the next tick, and register `NotificationCenter.default` observers for `NSNotification.Name.NSSystemClockDidChange` and `NSNotification.Name.NSCalendarDayChanged` (both call `update()` + reschedule).
     * When `includesSeconds == true`: repeating `1.0s` timer with `tolerance = 0.1`.
     * When `includesSeconds == false`: one-shot timer scheduled for `nextFireInterval(now: Date(), includesSeconds: false)` with `tolerance = 0.25`; on fire, call `update()` and schedule the next minute-aligned one-shot timer (zero drift, ~60 wakeups/hr instead of 720/hr, and crisp rollover right at `:00`).
     * On `unmount()`: invalidate `timer` and remove clock/day notification observers.
3. **Event-driven `BatteryWidget` (`SystemServices.swift` & `StockWidgets.swift`):**
   * Add a small `@MainActor final class BatteryPowerSourceMonitor` in `SystemServices.swift`:
     * Uses `IOPSNotificationCreateRunLoopSource(callback, context)` with a `@convention(c)` callback and a retained/weak-box `Unmanaged` context (zero Swift 6 concurrency warnings, safe teardown with `CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)` + `CFRunLoopSourceInvalidate(source)`).
     * Expose `func start(onChange: @escaping @MainActor () -> Void) -> Bool` (returns `true` if the run-loop source was created and attached, `false` if unavailable) and `func stop()`.
     * Ensure `deinit` or `stop()` cleans up the `CFRunLoopSource` and `Unmanaged` box without leaks or use-after-free.
   * In `BatteryWidget`:
     * On `mount()`: call `update()`, start `BatteryPowerSourceMonitor { [weak self] in self?.update() }`.
     * Only if `monitor.start(...)` returns `false`, start a fallback `60.0s` repeating timer with `tolerance = 10.0`.
     * On `unmount()`: stop `monitor` and invalidate fallback `timer`.
4. **Pause-aware `PolledLevelService` (`SystemServices.swift`):**
   * Add `private(set) var isPaused = false`.
   * Add `func setPaused(_ paused: Bool)`:
     * Guard `isPaused != paused`.
     * Set `isPaused = paused`.
     * If `paused`: call `stopPolling()`.
     * Else if `!subscribers.isEmpty`: call `refresh()` immediately, then `startPolling()`.
   * In `addSubscriber`: only call `startPolling()` if `!isPaused`.
   * In `startPolling()`: set `timer.tolerance = 0.5` on the `2.0s` `pollTimer`.
5. **Display ID caching in `BrightnessService` (`SystemServices.swift`):**
   * Add `private var cachedDisplayID: CGDirectDisplayID?` and `private var screenObserver: NSObjectProtocol?`.
   * Add `private func targetDisplayID() -> CGDirectDisplayID`: returns `cachedDisplayID` if set, otherwise resolves via `Self.resolveTargetDisplayID()`, caches it, and returns it.
   * Add `func invalidateCachedDisplayID()` setting `cachedDisplayID = nil`.
   * Observe `NSApplication.didChangeScreenParametersNotification` on `.main` (registered on first `addSubscriber` / `startPolling` or `init`, cleaned up appropriately; simplest is registering in `init` since `BrightnessService` is a singleton owned by `TouchBarHost`, or lazily when subscribers > 0 and removing when subscribers == 0 to preserve lifecycle hygiene): when display configuration changes, call `invalidateCachedDisplayID()` and `refresh()`.
   * In `readHardwareLevel()` and `writeHardwareLevel(_:)`:
     * Try `getFn`/`setFn` with `targetDisplayID()`.
     * If the call fails (non-zero return), call `invalidateCachedDisplayID()` and retry once with the freshly resolved ID before returning `nil`/`false`.

---

## Step 3 — `ScreenshotOverlayMonitor` Resident-Polling Optimization

### Problem
On modern macOS, `com.apple.screencaptureui` frequently remains resident in memory indefinitely after the user takes a single screenshot. Currently `ScreenshotOverlayMonitor.updateScreenshotWatchTimer` falls into `else if hasRunningProcess { desiredInterval = 0.40 }`, calling `CGWindowListCopyWindowInfo` 2.5 times per second for the remainder of the session even with zero screenshot UI on screen.

### Files
* `app/Sources/ScreenshotOverlayMonitor.swift`

### Spec
1. **Pure testable poll-schedule helper on `ScreenshotOverlayMonitor`:**
   * Define:
     ```swift
     struct PollSchedule: Equatable, Sendable {
         let interval: TimeInterval
         let tolerance: TimeInterval
     }

     static func desiredPollSchedule(
         isOverlayVisible: Bool,
         inProbe: Bool,
         hasRunningProcess: Bool,
         isAccessibilityTrusted: Bool
     ) -> PollSchedule
     ```
   * Rules:
     * `isOverlayVisible == true`: `PollSchedule(interval: 0.04, tolerance: 0.01)` (fast exit detection while overlay is on screen).
     * `inProbe == true`: `PollSchedule(interval: 0.08, tolerance: 0.02)` (short active probe after `Cmd+Shift+3/4/5`, launch, activation, KVO, or post-dismissal cooldown).
     * `hasRunningProcess && !isAccessibilityTrusted`: `PollSchedule(interval: 2.0, tolerance: 0.5)` (low-cost coalesced fallback ONLY when Accessibility isn't granted to observe `Cmd+Shift+3/4/5`).
     * Otherwise (`!hasRunningProcess` OR `hasRunningProcess && isAccessibilityTrusted`): `PollSchedule(interval: 0, tolerance: 0)` (**zero resident polling**).
2. **Post-dismissal cooldown & timer tolerance:**
   * In `syncOverlay(notify:)`: when `isOverlayVisible` transitions from `true` → `false`, extend `screenshotProbeUntil` by `0.75s` (brief cooldown so rapid back-to-back captures feel instant before polling drops to `0`).
   * In `updateScreenshotWatchTimer(hasRunningProcess:)`:
     * Compute `schedule = Self.desiredPollSchedule(isOverlayVisible: isOverlayVisible, inProbe: Date() < screenshotProbeUntil, hasRunningProcess: hasRunningProcess, isAccessibilityTrusted: AXIsProcessTrusted())`.
     * If `schedule.interval <= 0`: invalidate and clear `screenshotWatchTimer` and `screenshotWatchInterval = 0`.
     * Otherwise, when creating/replacing `screenshotWatchTimer`, set `timer.tolerance = schedule.tolerance`.
   * In `reinstallMonitors()` (called by `StateManager.refreshGlobalMonitorsIfNeeded()` whenever Accessibility trust changes): also call `updateScreenshotWatchTimer(hasRunningProcess: !Self.runningScreenshotPIDs().isEmpty)` so granting Accessibility immediately stops any 2s fallback timer.

---

## Step 4 — `TelemetryWidget` Command-Mode Byte-Diffing & Timer Tolerance

### Problem
1. File mode in `TelemetryWidget.readFile` already compares `lastRawBytes == data` to skip redundant JSON decoding and `NSStackView` teardown/rebuilding, but command mode (`runCommand`) decodes and rebuilds the entire widget view hierarchy on every poll even when stdout bytes are identical.
2. `pollTimer` and `stalenessTimer` have `tolerance == 0`.

### Files
* `app/Sources/TelemetryWidget.swift`

### Spec
1. **Timer tolerance:**
   * In `mount()` (`.command` branch): set `pollTimer?.tolerance = min(2.0, interval * 0.15)`.
   * In `startStalenessTimer()`: set `stalenessTimer?.tolerance = 5.0`.
2. **Testable command-output byte-diffing:**
   * Extract internal method on `TelemetryWidget`:
     ```swift
     @discardableResult
     func applyCommandOutput(_ data: Data, now: TimeInterval = Date().timeIntervalSince1970) -> Bool
     ```
     * Returns `true` if `renderPayload(_:)` was executed, `false` if skipped (or failed decode).
     * **Identical-bytes fast path:** If `let lastRawBytes, lastRawBytes == data`, `let payload = lastPayload`:
       * Update `lastPayloadReceivedAt = now` (a fresh successful command run with unchanged output is still fresh — do **not** let it falsely go stale when `payload.updatedAt == nil`).
       * Check `let stale = isStale(payload, now: now)`. If `stale != lastRenderedStale`, call `renderPayload(payload, now: now)` and return `true`.
       * Otherwise return `false` without re-decoding JSON or rebuilding `contentStack`!
     * **Changed-bytes path:** Decode `TelemetryPayload`:
       * On success: store `lastRawBytes = data`, `lastPayload = decoded`, `lastPayloadReceivedAt = now`, call `renderPayload(decoded, now: now)`, return `true`.
       * On decode failure: if `lastPayload == nil`, call `renderPlaceholder()`. Return `false`.
   * Update `runCommand`'s completion block on `@MainActor` to simply call `self.applyCommandOutput(collected)`.
   * Update `isStale(_:now:)` / `renderPayload(_:now:)` to accept `now: TimeInterval = Date().timeIntervalSince1970` so unit tests can verify staleness transitions deterministically without sleeping.

---

## Step 5 — Settings UI Compositor Corner Radius (`NSConvolutionOverride1`) Respect

### Problem
Users who customize macOS window corner rounding via global defaults (`defaults write -g NSConvolutionOverride1 -float <radius>`, unset to restore) get updated outer `NSWindow` corners automatically, while internal SwiftUI chrome containers inside Settings (`SettingsView`, `SettingsAppearanceTab`, `SettingsLayoutTab`) stay fixed at hardcoded corner radii (`8`, `10`, `6`, `4`, `Capsule()`).

### Files
* `app/Sources/SettingsModel.swift`
* `app/Sources/SettingsView.swift`
* `app/Sources/SettingsAppearanceTab.swift`
* `app/Sources/SettingsLayoutTab.swift`

### Spec
1. **Pure `SettingsCornerMetrics` type (in `SettingsModel.swift`):**
   ```swift
   struct SettingsCornerMetrics: Equatable, Sendable {
       static let defaultsKey = "NSConvolutionOverride1"
       static let baselineWindowRadius: CGFloat = 12.0

       let overrideRadius: CGFloat?

       var scale: CGFloat {
           guard let overrideRadius else { return 1.0 }
           return min(1.0, max(0.0, overrideRadius / Self.baselineWindowRadius))
       }

       func radius(_ base: CGFloat) -> CGFloat {
           let scaled = max(0.0, base) * scale
           return (scaled * 2.0).rounded() / 2.0
       }

       static func current(userDefaults: UserDefaults = .standard) -> SettingsCornerMetrics {
           guard let raw = userDefaults.object(forKey: defaultsKey) else {
               return SettingsCornerMetrics(overrideRadius: nil)
           }
           let parsed: Double?
           if let num = raw as? NSNumber {
               parsed = num.doubleValue
           } else if let str = raw as? String {
               parsed = Double(str.trimmingCharacters(in: .whitespacesAndNewlines))
           } else {
               parsed = nil
           }
           guard let val = parsed, val.isFinite else {
               return SettingsCornerMetrics(overrideRadius: nil)
           }
           return SettingsCornerMetrics(overrideRadius: CGFloat(val))
       }
   }
   ```
   * Behavior check:
     * Unset (`nil`): `scale == 1.0`, every `radius(base)` returns `base` unchanged.
     * `overrideRadius == 0`: `scale == 0.0`, every `radius(base)` returns `0` (crisp square chrome).
     * `overrideRadius == 6`: `scale == 0.5`, `10 → 5`, `8 → 4`, `6 → 3`, `4 → 2`.
     * `overrideRadius > 12` (e.g. `20`): clamped to `scale == 1.0` so small buttons/badges don't over-round.
     * Negative values: clamped to `0.0`.
2. **Live refresh on `SettingsModel` (`SettingsModel.swift`):**
   * Add `@Published var cornerMetrics: SettingsCornerMetrics` initialized via `SettingsCornerMetrics.current()`.
   * Inside `refreshSystemStatus()` (which already runs on `show()` and `windowDidBecomeKey(_:)`), update:
     ```swift
     let updatedCorners = SettingsCornerMetrics.current()
     if cornerMetrics != updatedCorners {
         cornerMetrics = updatedCorners
     }
     ```
3. **Apply to Settings UI chrome containers (leaving Touch Bar pill previews independent):**
   * **`SettingsView.swift`:**
     * Pass `cornerMetrics: model.cornerMetrics` to `SettingsTabBar` → `SettingsTabButton`.
     * Use `cornerMetrics.radius(8)` for the tab button background and `contentShape`.
   * **`SettingsAppearanceTab.swift`:**
     * Use `model.cornerMetrics.radius(8)` for the outer black OLED preview container's `.clipShape` and `.overlay` stroke (`lines 215–218`).
     * **Do NOT change** `previewPill(...)`'s `cornerRadius` (stays strictly bound to `theme.cornerRadius`).
   * **`SettingsLayoutTab.swift`:**
     * State sidebar pills (`Default` / `Native` / `Live` badges around line 140): replace `Capsule()` with `RoundedRectangle(cornerRadius: model.cornerMetrics.radius(8), style: .continuous)` (renders identically as a pill at `scale == 1.0`, scales smoothly down to square at `0`).
     * Outer OLED strip preview container clip & border (`lines 518–521`): use `model.cornerMetrics.radius(10)`.
     * **Do NOT change** items *inside* the OLED strip preview (`flexibleSpace`, `spacer`, widget pills, `bar` slider capsules — they preview the physical Touch Bar geometry and `theme.cornerRadius`).
     * Inspector widget type badge (`line 685`): use `model.cornerMetrics.radius(4)`.
     * Inspector Raw JSON `TextEditor` border (`line 800`): use `model.cornerMetrics.radius(6)`.
   * No new UI controls or status rows needed — silently respects the system override when present.

---

## Step 6 — Modular `app/Tests/` Extraction, Pass 5 Unit Tests & Documentation

### Problem
`scripts/test.sh` currently embeds ~470 lines of Swift inside a heredoc (`cat > /tmp/touchbar-canvas-tests.swift`), making tests hard to browse, edit, lint, or review in git diffs.

### Files
* **New:**
  * `app/Tests/TestSupport.swift`
  * `app/Tests/ConfigTests.swift`
  * `app/Tests/StateManagerTests.swift`
  * `app/Tests/TelemetryTests.swift`
  * `app/Tests/CatalogAndSystemTests.swift`
  * `app/Tests/Pass5Tests.swift`
  * `app/Tests/TestMain.swift`
* **Edit:**
  * `scripts/test.sh`
  * `app/Info.plist`
  * `SPEC.md`
  * `README.md`

### Spec
1. **Extract existing tests cleanly into `app/Tests/`:**
   * `TestSupport.swift`: `@MainActor enum TestRunner` (or free helpers) providing `check(_ cond: @autoclosure () -> Bool, _ msg: String)` (with file/line reporting on failure), `spinMainRunLoop(maxSeconds:until:)`, `withTempDir(_:)`, and `makeTestWidgetContext(root:)`.
   * `ConfigTests.swift`: migrates all existing default-config, semantic validation, hot-reload resilience, per-app native rule toggle, color parser, `ConfigStore.save(_:)` / debounced `applyAndScheduleSave` / `flushPendingSave` / `resetToDefault`, and `AppConfig` structural mutation tests.
   * `StateManagerTests.swift`: migrates all 5-layer priority stack, wildcard/appName matching, `untilAppChange`/`sticky` modes, and `toggleNative()` tests.
   * `TelemetryTests.swift`: migrates single/multi-segment decoding, staleness, `autoColor`, identical-bytes file rewrite, `FileWatcher` tests, **plus** new command-mode byte-diffing tests:
     * `applyCommandOutput` renders on first valid payload (`returns true`).
     * `applyCommandOutput` with identical bytes skips re-render (`returns false`) while advancing `lastPayloadReceivedAt` (verified by checking `isStale` remains `false` after threshold would otherwise have elapsed).
     * `applyCommandOutput` with changed bytes re-renders (`returns true`).
     * `applyCommandOutput` with identical bytes after staleness flips (e.g., payload with explicit stale `updatedAt` vs fresh) re-renders (`returns true`).
   * `CatalogAndSystemTests.swift`: migrates `WidgetCatalog` completeness/round-trip and `LaunchAtLogin`/`SystemDiagnostics` smoke tests.
   * `Pass5Tests.swift`: dedicated tests for Pass 5 behavior:
     * **`TouchBarHost.nextIdleDimDecision`:**
       * Active HID (`hidIdle = 10`, `touchIdle = 60`, `timeout = 60`) → `.reschedule(after: 50)`.
       * Active Touch Bar (`hidIdle = 90`, `touchIdle = 5`, `timeout = 60`) → `.reschedule(after: 55)`.
       * Both idle past timeout (`hidIdle = 65`, `touchIdle = 70`, `timeout = 60`) → `.dimNow`.
       * Within 0.5s boundary (`hidIdle = 59.6`, `touchIdle = 60`, `timeout = 60`) → `.dimNow`.
       * Minimum reschedule clamp (`hidIdle = 59.2`, `timeout = 60`) → `.reschedule(after: 1.0)` (never `< 1.0`).
     * **`ScreenshotOverlayMonitor.desiredPollSchedule`:**
       * `isOverlayVisible: true` → `interval == 0.04, tolerance == 0.01`.
       * `inProbe: true` (overlay hidden) → `interval == 0.08, tolerance == 0.02`.
       * Resident process + `isAccessibilityTrusted: true` (not visible, not in probe) → `interval == 0, tolerance == 0`.
       * Resident process + `isAccessibilityTrusted: false` (not visible, not in probe) → `interval == 2.0, tolerance == 0.5`.
       * No running process → `interval == 0, tolerance == 0`.
     * **`ClockWidget` format & alignment helpers:**
       * `formatIncludesSeconds("HH:mm") == false`, `formatIncludesSeconds("E MMM d, h:mm a") == false`.
       * `formatIncludesSeconds("HH:mm:ss") == true`, `formatIncludesSeconds("HH:mm:ss.SSS") == true`.
       * Quoted literal `'s'` is ignored: `formatIncludesSeconds("HH:mm 'sec'") == false`.
       * `nextFireInterval(now: ..., includesSeconds: false)` returns `~60.05 - sec` (e.g., at `:45.0` returns `~15.05`, always in `0.2...60.1`).
       * `nextFireInterval(now: ..., includesSeconds: true) == 1.0`.
     * **`SettingsCornerMetrics` (`NSConvolutionOverride1`):**
       * Use an isolated `UserDefaults(suiteName: "tbc.test.corners.\(UUID().uuidString)")!` (removed on defer) so host defaults are never touched.
       * Unset → `overrideRadius == nil`, `scale == 1.0`, `radius(10) == 10`, `radius(8) == 8`.
       * `0.0` → `scale == 0.0`, `radius(10) == 0`, `radius(4) == 0`.
       * `6.0` → `scale == 0.5`, `radius(10) == 5`, `radius(8) == 4`, `radius(6) == 3`, `radius(4) == 2`.
       * `24.0` → clamped `scale == 1.0`, `radius(8) == 8`.
       * `-3.0` → clamped `scale == 0.0`, `radius(8) == 0`.
       * String value `"6"` parses cleanly to `6.0`; non-numeric string `"auto"` safely falls back to `nil` (`scale == 1.0`).
   * `TestMain.swift`: `@main @MainActor struct TestMain` invoking each suite in order with concise status output (`[PASS] ConfigTests`, ..., `All TouchBar Canvas unit checks passed.`).
2. **Simplify `scripts/test.sh`:**
   * Remove the inline heredoc entirely.
   * Collect `app/Sources/*.swift` (excluding `main.swift`) + `app/Tests/*.swift`.
   * Compile with `swiftc -swift-version 6 -O -module-cache-path /tmp/swift-module-cache -target "${ARCH}-apple-macos15.0"` to `/tmp/touchbar-canvas-tests`, run with `TBC_ROOT="$ROOT"`, and clean up `$BIN` on `trap EXIT`.
   * Verify `scripts/build.sh` still compiles ONLY `app/Sources/*.swift` (never `app/Tests/*.swift`).
3. **Version & Documentation:**
   * Bump `CFBundleShortVersionString` in `app/Info.plist` to `1.2.1` and `CFBundleVersion` to `3`.
   * Update `SPEC.md`:
     * Add `app/Tests/` to Section 2's directory tree.
     * Add **Pass 5** to Section 8 (Shipped Implementation Status).
     * Update Section 9 roadmap to show Pass 5 shipped and Passes 6–7 remaining.
   * Update `README.md`:
     * Note Pass 5 power/efficiency improvements and the modular `app/Tests/` test runner where appropriate.

---

## Execution Order & Verification Checklist

Execute in order: **Step 1 → Step 2 → Step 3 → Step 4 → Step 5 → Step 6**.

### Automated Verification
- [ ] `./scripts/build.sh` compiles under `-swift-version 6` with **0 warnings and 0 errors**.
- [ ] `./scripts/test.sh` compiles `app/Sources/` + `app/Tests/` under `-swift-version 6` with **0 warnings and 0 errors**, and all unit test suites pass.
- [ ] No external dependencies added; `git status` shows no untracked build artifacts.

### Manual Hardware Smoke Test (Before Final Commit)
- [ ] Launch via `./scripts/run.sh` and work normally (typing/mousing) for longer than `idleDim.timeoutSeconds`: confirm the Touch Bar does **not** dim/flash while you are actively typing/mousing.
- [ ] Leave keyboard, mouse, and Touch Bar completely idle past `idleDim.timeoutSeconds`: confirm the bar dims smoothly, and touching the Touch Bar or moving the mouse wakes it cleanly with up-to-date brightness sliders.
- [ ] Take a screenshot (`Cmd+Shift+5` or `Cmd+Shift+4`): confirm the bar yields to the native screenshot Touch Bar and restores immediately on dismissal; confirm Activity Monitor shows near-zero idle CPU afterward even if `screencaptureui` remains running.
- [ ] Verify clock rolls over crisply on the minute boundary, and plugging/unplugging power updates the battery indicator immediately.
- [ ] Run `defaults write -g NSConvolutionOverride1 -float 0` (or `unround.sh 4`), focus **Settings…**, and confirm Settings UI chrome (tab buttons, preview frames, sidebar badges, inspector badges/border) adapts smoothly while the OLED preview pills stay bound to `theme.cornerRadius`; run `defaults delete -g NSConvolutionOverride1` (`reround.sh`), refocus Settings, and confirm default rounding restores.
- [ ] Quit TouchBar Canvas (`Quit` menu item or `pkill -x TouchBarCanvas`): confirm both the modal Touch Bar and the Control Strip tray icon disappear cleanly.
