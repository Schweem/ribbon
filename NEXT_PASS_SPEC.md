# TouchBar Canvas — Next Pass Spec (v1.1 Handover)

> **Purpose:** Self-contained implementation spec for a fresh agent session to take **TouchBar Canvas** from a solid v1 foundation to a rock-solid daily driver with a cohesive icon system and scriptable telemetry widgets.
>
> **Baseline:** Read [README.md](README.md) and [SPEC.md](SPEC.md) first. The existing app compiles via `./scripts/build.sh` with zero external dependencies under Swift 6 (`@MainActor` strict concurrency).

---

## Global Invariants (Do Not Break)

1. **Zero external dependencies.** Keep `./scripts/build.sh` as a single `swiftc` invocation against system frameworks + runtime `dlopen` for private frameworks.
2. **Swift 6 concurrency clean.** All AppKit/UI/state types remain `@MainActor`; timers, `DispatchSource`, and CoreAudio callbacks hop cleanly to `@MainActor`.
3. **Never break a live Touch Bar on bad input.** Config errors, bad telemetry JSON, or missing scripts degrade gracefully and never crash the bar.
4. **OLED-first aesthetics.** Pure black (`#000000`) background, restrained low-alpha pills, pixel shifting, and idle dimming remain first-class.
5. **Preserve user configs.** Never overwrite an existing `~/.config/touchbar-canvas/config.json`. All new config fields must be optional with sensible defaults.

---

## Step 1 — Dialed Daily Driver (Footgun Remediation & Ergonomics)

Goal: Eliminate every subtle UX, hardware, Auto Layout, lifecycle, and dev-workflow footgun found in the v1 audit before layering new features on top.

### 1.1 Fix One-Way Trap into `native` Mode
* **Files:** `app/Sources/TouchBarHost.swift`, `app/Sources/StateManager.swift`, `app/Sources/StockWidgets.swift`, `config/default-config.json`, `app/Sources/Config.swift`
* **Problem:**
  * In `default-config.json`, `"Stock"` (`stateButton` → `target: "native"`) only appears inside the Option-peek `controls` state. Because `peekStateId` outranks `manualStateId`, tapping `"Stock"` while holding Option gives no immediate feedback until Option is released.
  * Entering `native` sets `PrivateTB.setControlStripPresence(Self.trayId, false)`, hiding the Control Strip tray button too—leaving zero Touch Bar path back to `main`.
* **Spec:**
  1. In `TouchBarHost.apply()`, when entering a `native` state, dismiss `bar` as before, **but keep `PrivateTB.setControlStripPresence(Self.trayId, true)`** so the tray item remains tappable in the macOS Control Strip.
  2. Wire the Control Strip tray item's action to a new `TouchBarHost.handleTrayTap()` method: if currently in `native`, call `stateManager.toggleNative()` to return to the previous custom state; otherwise `reapply()`.
  3. In `StateManager.selectManual(_:)` and `toggleNative()`, clear any active `peekStateId` (and cancel `peekDebounceWork`) so tapping a state button inside a peeked state takes effect immediately.
  4. Update the `"Stock"` button in `controls` (`default-config.json` and `Config.swift`) to use `onTap: { "action": "toggleNative" }` (or have `StateButtonWidget` call `toggleNative()` when targeting a native state).

### 1.2 Auto-Unmute on Volume Scrub + Fallback Cleanup
* **Files:** `app/Sources/SystemServices.swift`
* **Problem:** `VolumeService.setVolume(_:)` sets `VirtualMainVolume` without clearing `kAudioDevicePropertyMute`, while `VolumeWidget.update(_:)` computes `effective = isMuted ? 0 : volume`. Scrubbing up while muted looks stuck at `0%` and produces no sound.
* **Spec:**
  1. When `setVolume(_ value: Float)` succeeds and `clamped > 0.01 && state.isMuted`, also write `UInt32(0)` to `kAudioDevicePropertyMute` (if settable) and set `state.isMuted = false` before `notifySubscribers()`.
  2. In the NX fallback branch (devices without `VirtualMainVolume`), track an explicit step accumulator (`fallbackDeltaAccumulator`) so a single NX step fires per `~0.0625` (1/16th) scrubbed rather than drifting from raw `clamped`.

### 1.3 Built-In Display Brightness & Keyboard Backlight Guardrails
* **Files:** `app/Sources/SystemServices.swift`
* **Problem:**
  * `BrightnessService` targets `CGMainDisplayID()` and ignores the `Int32` status returned by `DisplayServicesSetBrightness`. When docked with an external monitor set as primary, the slider moves without changing brightness on the MacBook display.
  * `KeyboardBrightnessService.refresh()` clamps `-1` return values to `0`, hiding failure/unavailable states.
* **Spec:**
  1. Add a helper `BrightnessService.targetDisplayID() -> CGDirectDisplayID` that enumerates online displays (`CGGetOnlineDisplayList`) and prefers the first display where `CGDisplayIsBuiltin(id) != 0`, falling back to `CGMainDisplayID()`.
  2. In `BrightnessService.setBrightness(_:)`, check `setFn(displayID, clamped) == 0`. Only return early on `0`; otherwise fall through to the NX brightness key fallback.
  3. In `KeyboardBrightnessService.refresh()`, if the returned `Float` is `< 0` (e.g. `-1` when keyboard backlight isn't available), bail out instead of clamping to `0`.

### 1.4 Auto Layout Width Ownership & Scrub Sensitivity
* **Files:** `app/Sources/WidgetCore.swift`, `app/Sources/TouchBarHost.swift`, `app/Sources/StockWidgets.swift`
* **Problem:**
  * `TouchBarHost.apply()` adds `view.widthAnchor.constraint(equalToConstant: CGFloat(width)).isActive = true` for any item with `item.width`, conflicting with `ExpandableScrubView`'s animated `widthConstraint` when a user specifies `width` on an `expand` widget.
  * `bar`-style volume/brightness widgets compute pan sensitivity from `barWidth` (72 -> 90) even when stretched to `item.width: 170`.
  * `ScrubPillView.intrinsicContentSize` hardcodes height `28` instead of storing/returning `pillHeight`.
* **Spec:**
  1. Add `var managesOwnWidth: Bool { get }` to `TouchBarWidget` (default `false` in protocol extension).
  2. Return `true` in `SpacerWidget`, and in `VolumeWidget` / `BrightnessWidget` when `style == "expand"` or `style == "pill"`.
  3. In `TouchBarHost.apply()`, only apply `item.width` when `!widget.managesOwnWidth`.
  4. In `bar`-style `VolumeWidget` / `BrightnessWidget`, compute scrub sensitivity from `max(scrubBar?.bounds.width ?? barWidth, 90)` dynamically inside `onPanDelta`.
  5. Store `pillHeight` on `ScrubPillView` and use it in `intrinsicContentSize`.

### 1.5 `TouchTile` Gesture Disambiguation & Tactile Highlight
* **Files:** `app/Sources/WidgetCore.swift`
* **Problem:** `NSClickGestureRecognizer`, `NSPressGestureRecognizer`, and `NSPanGestureRecognizer` are attached simultaneously without `NSGestureRecognizerDelegate` rules (risk of accidental taps during pan/long-press), and there is zero visual feedback on touch-down.
* **Spec:**
  1. Conform `TouchTile` to `NSGestureRecognizerDelegate`:
     * Prevent `click` from firing when `pan` or `longPress` recognizes (`gestureRecognizer(_:shouldRequireFailureOf:)` or suppressing tap while a pan/long-press is active).
     * Allow `pan` to start promptly without waiting for `longPress` failure.
  2. Add subtle touch-down feedback (e.g., momentary subtle white overlay or alpha/brightness lift on `touchesBegan` / gesture `.began`, restored smoothly on `touchesEnded` / `touchesCancelled` / `.ended`). Keep it restrained and OLED-safe.

### 1.6 Lifecycle, Wake Monitors, Single-Instance, & Signal Handling
* **Files:** `app/Sources/TouchBarHost.swift`, `app/Sources/main.swift`
* **Problem:**
  * Entering `native` mode or sleep while dimmed cancels `idleDimTimer` without calling `removeActivityWakeMonitors()`, leaking global `.mouseMoved`/`.keyDown` monitors.
  * Double-launching `TouchBarCanvas.app` creates two competing processes fighting over `DFRFoundation`.
  * `pkill -x TouchBarCanvas` sends `SIGTERM`, which kills AppKit immediately without running `applicationWillTerminate` (`teardown()`).
* **Spec:**
  1. Call `removeActivityWakeMonitors()` and reset `isDimmed = false` + `rootContainer.alphaValue = 1.0` in `TouchBarHost.apply()` when entering `native` mode, and call `removeActivityWakeMonitors()` in `handleSleep()`.
  2. In `AppDelegate.applicationDidFinishLaunching`, check `NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")`—if another instance is already running, log a notice to `stderr` and terminate cleanly before touching `DFRFoundation`.
  3. Install `DispatchSource.makeSignalSource` for `SIGTERM` and `SIGINT` (with `signal(SIGTERM, SIG_IGN)` / `signal(SIGINT, SIG_IGN)`) that dispatches `NSApp.terminate(nil)` onto `@MainActor` so `pkill` and Ctrl+C always restore the stock Touch Bar cleanly.

### 1.7 `PixelShifter` Cleanup & Config Parity
* **Files:** `app/Sources/PixelShift.swift`, `app/Sources/TouchBarHost.swift`, `app/Sources/main.swift`
* **Problem:**
  * `pixelShift.intervalSeconds` in config is ignored (`interval` is a `let` constant `90`).
  * `TouchBarHost` runs a 5-second `shiftObserverTimer` polling `pixelShifter.currentOffset` forever (even during sleep or `native` mode).
  * `PixelShiftContainer` / `wrap(_:)` is unused Route A dead code.
  * Toggling `OLED Pixel Shift` in the menu bar takes up to 5 seconds to recenter and is overwritten on config reload.
* **Spec:**
  1. Remove unused `PixelShiftContainer`, `WeakContainer`, `wrap(_:)`, and `resetContainers()` from `PixelShift.swift`.
  2. Add `var onOffsetChanged: ((CGPoint) -> Void)?` and `func configure(enabled: Bool, interval: TimeInterval)` to `PixelShifter` (restarting the timer only when `interval` changes; firing `onOffsetChanged` immediately when toggled off or when orbiting).
  3. Remove `shiftObserverTimer` from `TouchBarHost`; bind `pixelShifter.onOffsetChanged` directly to `syncPixelShiftOffset()`.
  4. Pause `pixelShifter` when in `native` mode and resume when returning to a custom state.

### 1.8 Small Bug Fixes & Config Hygiene
* **Files:** `app/Sources/WidgetCore.swift`, `app/Sources/StockWidgets.swift`, `app/Sources/ConfigStore.swift`, `app/Sources/Config.swift`, `scripts/build.sh`
* **Spec:**
  1. **`PillLabel` dynamic `setTitle`:** Always build `PillLabel` using `stack` (even when initially icon-only, centering `stack` and applying `minWidth`) so calling `setTitle(_:)` later on an initially icon-only pill works reliably.
  2. **`BatteryWidget` hidden state when wrapped:** Handle `item.onTap`/`item.onLongPress` directly inside `BatteryWidget` (`handlesConfigGestures = true`) and toggle `view.isHidden` on the root `TouchTile` (or root view) so `contentStack.detachesHiddenViews` collapses it cleanly without leaving a blank gap.
  3. **`MediaWidget` compact swipe:** Reset `swipeAcc` and `didTrigger` inside `onPanActive(false)` instead of a `300ms` timer so lingering drags never double-fire.
  4. **Semantic config validation in `ConfigStore`:** After decoding `AppConfig`, validate:
     * `states` is non-empty and `defaultState` exists in `states`.
     * All `appRules[].state` and `modifierPeeks[].state` reference existing state IDs.
     * All `modifierPeeks[].modifier` names are recognized (`option`, `alt`, `control`, `ctrl`, `command`, `cmd`, `shift`, `fn`, `function`).
     * Surface warnings via `lastWarning: String?` (or `lastError`) so typos are visible in the menu bar instead of silently failing.
  5. **Single source of truth for default config:** Copy `config/default-config.json` into `TouchBarCanvas.app/Contents/Resources/default-config.json` in `scripts/build.sh`. In `ConfigStore.seedDefaultIfNeeded()`, copy that bundled JSON file verbatim (preserving human-friendly formatting instead of `.sortedKeys`), falling back to encoding `AppConfig.default` only if the bundled resource is missing.
  6. **Stable dev signing in `scripts/build.sh`:**
     * Support `TBC_SIGN_IDENTITY` env var. If unset, auto-detect a certificate named `"TouchBar Canvas Dev"` (or fallback to `-`) via `security find-identity -v -p codesigning`.
     * Document the 1-minute Keychain self-signed certificate creation command in `README.md` so Accessibility grants survive rebuilds during development.

### Step 1 Verification Checklist
- [ ] `./scripts/build.sh` compiles with **zero warnings / zero errors** under Swift 6.
- [ ] Option-peek → tap `"Stock"` → immediately enters `native` mode, Control Strip tray button stays visible, tapping tray button returns to `main`.
- [ ] Mute system audio, then scrub volume slider up → system auto-unmutes and bar tracks smoothly.
- [ ] Set `"width": 60` on an `expand` brightness or volume widget in config → expands smoothly without Auto Layout constraint errors.
- [ ] Docked / external monitor as primary: brightness slider still adjusts built-in MacBook display.
- [ ] `pkill -x TouchBarCanvas` cleanly restores stock Touch Bar; launching `.app` twice does not spawn a second instance.
- [ ] Editing `pixelShift.intervalSeconds` or toggling OLED Pixel Shift takes effect immediately.

---

## Step 2 — Icon & Brand Cohesion (3 Surfaces)

Goal: Replace placeholder `"TB"` / `"TB·Main"` strings with a crisp, native-feeling macOS icon family across all three surfaces where the app appears.

### 2.1 Align on Concept Before Finalizing `.icns`
Three proposed directions for **TouchBar Canvas** (confirm preference with the user before finalizing `.icns`, or generate 2–3 quick visual previews first):
* **A. "The Luminous Strip" (Hardware-native / Apple-esque):** Deep OLED-black macOS squircle with a recessed glass Touch Bar capsule across the center holding 3–4 minimal glowing modular pills (subtle teal slider + subtle white/amber accent capsules).
* **B. "Modular Rhythm" (Swiss / Teenage Engineering utilitarian):** Matte anodized dark graphite squircle with crisp geometric rounded pills of varied lengths along a horizontal baseline, with one signature accent pill signaling customization.
* **C. "Capacitive Scrub" (Kinetic / tactile):** Minimal dark strip with a luminous active slider pill in motion emphasizing direct-touch scrubbability.

### 2.2 Three Surfaces to Ship
1. **Menu Bar Template Icon (`app/Sources/AppIcons.swift` or bundled PDF):**
   * Crisp `18×18pt` monochrome vector glyph (`image.isTemplate = true`) drawn cleanly in CoreGraphics/AppKit (`NSImage(size:flipped:drawingHandler:)`): a rounded horizontal Touch Bar outline containing 3 asymmetrical inner capsules (`[ ▪  ━━━  ▪ ]`), so it reads unmistakably as "customizable Touch Bar" at 16–18pt in both Light and Dark Mode.
   * When `configStore.lastError != nil`, render a variant with a small warning badge/exclamation indicator (or tint).
   * Default menu bar appearance: template icon only (clean, uncluttered). Add a toggleable menu item `"Show State Name in Menu Bar"` (persisted via `UserDefaults`) for users who like seeing the active state name alongside the icon.
2. **Touch Bar Control Strip Tray Icon (`TouchBarHost.swift`):**
   * Replace `NSButton(title: "TB", ...)` with an `NSButton(image: AppIcons.touchBarTrayIcon(), target: self, action: #selector(handleTrayTap))` using a crisp OLED-optimized `20×20pt` template glyph matching the menu bar icon.
   * Visible in `native` mode as a one-tap button to return to TouchBar Canvas.
3. **macOS App Icon (`app/Resources/AppIcon.icns`):**
   * Generate a full `.iconset` (`16, 32, 64, 128, 256, 512, 1024` + `@2x`) and compile via `iconutil -c icns` into `app/Resources/AppIcon.icns`.
   * Add `<key>CFBundleIconFile</key><string>AppIcon</string>` to `app/Info.plist`.
   * Update `scripts/build.sh` to copy `app/Resources/*` into `$APP/Contents/Resources/`.

### Step 2 Verification Checklist
- [ ] Menu bar shows crisp template icon in both Light and Dark Mode, plus clear visual state on config error.
- [ ] Touch Bar Control Strip shows the matching glyph (not `"TB"`) when in `native` mode, and tapping it returns to custom mode.
- [ ] Finder, Spotlight, and System Settings → Accessibility display the compiled `AppIcon.icns`.

---

## Step 3 — Scriptable Telemetry Widget (`telemetry`)

Goal: Unlock the original `touchbar-layers` use case (live AI usage limits like Claude / Codex / Gemini, git branch / CI status, Pomodoro, VPN, custom meters) cleanly **without coupling the Swift binary to any external API, Node.js, Python, or provider-specific scraper**.

### 3.1 Widget Registration & Config Schema
Register a new built-in widget type `"telemetry"` (alias `"meter"` optional) in a new file `app/Sources/TelemetryWidget.swift` and register it in `StockWidgets.registerAll(in:)`.

Example `ItemConfig`:
```json
{
  "type": "telemetry",
  "id": "claude-quota",
  "options": {
    "source": "file",
    "path": "~/.cache/touchbar-canvas/claude.json",
    "staleAfterSeconds": 900,
    "placeholder": "Claude N/A",
    "barWidth": 44
  },
  "onTap": { "action": "launchApp", "app": "com.anthropic.claudefordesktop" },
  "onLongPress": { "action": "shell", "command": "~/.config/touchbar-canvas/scripts/refresh-claude.sh" }
}
```

Command-polling variant (for simple stateless scripts like git status / CPU / VPN):
```json
{
  "type": "telemetry",
  "id": "vpn-status",
  "options": {
    "source": "command",
    "command": "~/.config/touchbar-canvas/scripts/vpn-status.sh",
    "intervalSeconds": 15,
    "timeoutSeconds": 3
  }
}
```

### 3.2 Telemetry JSON Payload Contract
Any external script or daemon emits a single JSON document matching one of two shapes:

**Single-tile payload:**
```json
{
  "symbol": "sparkles",
  "label": "5h",
  "value": "83%",
  "progress": 0.83,
  "detail": "3h 20m",
  "color": "green",
  "updatedAt": 1765309000,
  "staleAfterSeconds": 900
}
```

**Multi-segment payload (e.g., provider icon + 5h window + 7d window in one cohesive tile):**
```json
{
  "symbol": "sparkles",
  "title": "Claude",
  "updatedAt": 1765309000,
  "staleAfterSeconds": 900,
  "segments": [
    { "label": "5h", "value": "83%", "progress": 0.83, "detail": "3h 20m", "color": "green" },
    { "label": "7d", "value": "41%", "progress": 0.41, "detail": "2d 14h", "color": "yellow" }
  ]
}
```

All fields are optional so simple scripts can emit as little as `{ "label": "main", "symbol": "arrow.triangle.branch" }` or `{ "value": "24:10", "color": "orange" }`.

### 3.3 Rendering, Staleness, & Resource Hygiene
1. **Staleness honesty (borrowed from `touchbar-layers`):**
   * Effective staleness threshold = payload `staleAfterSeconds` ?? option `staleAfterSeconds` (if neither set, never auto-stale).
   * Determine freshness from `updatedAt` (Unix epoch seconds) or, in `file` mode when `updatedAt` is omitted, the file's modification timestamp.
   * When stale: dim foreground/bar to muted gray and prefix value with `~` (e.g. `~83%`) so stale numbers never pretend to be live.
   * When file does not exist or has never produced valid JSON: render muted `placeholder` (default `"—"`). Never fake `100%`.
2. **Color thresholds (optional convenience):**
   * If `color` is explicitly provided (`"#RRGGBB"` or named color via `NSColor.fromConfig`), use it.
   * If `color` is omitted and `progress` is present (`0.0...1.0`), optionally support `autoColor: "remaining"` (`>0.6` green, `0.3–0.6` yellow, `0.1–0.3` orange, `<0.1` red) or `"used"` (inverted).
3. **`file` mode watching:**
   * Watch the parent directory with `DispatchSource.makeFileSystemObjectSource` (only while mounted!), debounced `150ms`, comparing raw bytes—identical atomic-save safety to `ConfigStore`.
   * Check staleness on a lightweight 30s timer while mounted so a tile transitions cleanly to stale even if no new writes occur.
4. **`command` mode safety:**
   * Only runs while mounted; cancels timer and terminates any in-flight `Process` on `unmount()`.
   * Hard timeout (default `3s`, capped at `10s`) and stdout cap (e.g., `64 KB`) so a hung or noisy script can never leak processes or stall memory.
   * Never blocks `@MainActor`.
5. **Visual layout:**
   * Compact horizontal pill matching `ResolvedTheme` (`pillHeight`, `cornerRadius`, `pillBackgroundColor`, `monospacedDigitSystemFont`), with optional thin rounded mini progress bar (`ScrubBarView` or dedicated 4px OLED-friendly meter bar).

### 3.4 Starter Examples (`examples/`)
Ship 2 tiny, dependency-free example scripts under `touchbar-canvas/examples/` (marked `chmod +x`) plus a snippet showing how to wire them into `config.json`:
1. `examples/mock-ai-usage.sh` — Writes a sample multi-segment JSON payload to `~/.cache/touchbar-canvas/ai-usage.json` to demonstrate live file-watched updates, colors, and staleness immediately.
2. `examples/disk-free.sh` — Emits free disk space JSON for `command` mode testing.

### Step 3 Verification Checklist
- [ ] `file` mode updates in-place with zero flicker when `~/.cache/touchbar-canvas/ai-usage.json` is atomically rewritten (`mv`).
- [ ] Missing file displays `placeholder`; malformed JSON keeps last valid readout (or placeholder) without crashing.
- [ ] Backdating `updatedAt` past `staleAfterSeconds` dims the tile and prefixes `~`.
- [ ] Switching away from a state with `telemetry` widgets cleanly stops file watchers, polling timers, and any in-flight subprocesses (`unmount()`).
- [ ] `onTap` and `onLongPress` work cleanly alongside `TouchTile` press feedback.

---

## Suggested Execution Order for the Next Session

1. **Step 1** first → build, test on physical Touch Bar, commit (`"Dial in daily-driver reliability and fix v1 footguns"`).
2. **Step 2** next → confirm icon direction with the user, generate/wire all 3 surfaces, verify in Light/Dark Mode + Control Strip + Finder, commit (`"Add unified icon system across menu bar, tray, and app bundle"`).
3. **Step 3** last → implement `TelemetryWidget` + starter examples, test both `file` and `command` modes + staleness + `unmount()`, update `README.md` / `SPEC.md`, commit (`"Add scriptable telemetry widget for live external meters"`).
