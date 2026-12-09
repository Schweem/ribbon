# TouchBar Canvas — Phase 3 Handover Spec (Hardening, Modularization & Tests)

> **Purpose:** Self-contained implementation spec for a fresh agent session (Hydrogen) to complete **Phase 3**: enforce true Swift 6 strict concurrency in build/test scripts, close the remaining edge-case bugs from the post-Pass 2 audit, extract `ScreenshotOverlayMonitor` out of `StateManager.swift`, clean up git tracking of `build/`, and expand unit test coverage.
>
> **Baseline:** Read [README.md](README.md) and [SPEC.md](SPEC.md) first. The repo sits cleanly at Pass 2 (`02ad966`) with `./scripts/build.sh` and `./scripts/test.sh` passing.

---

## Global Invariants (Do Not Break)

1. **Zero external dependencies.** Keep `./scripts/build.sh` and `./scripts/test.sh` as single `swiftc` invocations against system frameworks + runtime `dlopen` for private frameworks.
2. **True Swift 6 strict concurrency.** After Step 1, both `./scripts/build.sh` and `./scripts/test.sh` MUST compile with `-swift-version 6` with **zero warnings and zero errors**.
3. **Never break a live Touch Bar on bad input.** Config errors, bad telemetry JSON, missing files, or failing scripts degrade gracefully and never crash the bar.
4. **OLED-first aesthetics & lifecycle hygiene.** Preserve pixel shifting, idle dimming, `mount()`/`unmount()` resource cleanup, and clean `SIGTERM`/`SIGINT` teardown.
5. **Preserve user configs.** Never overwrite an existing `~/.config/touchbar-canvas/config.json`. Do not make breaking schema changes.

---

## Step 1 — Enforce True Swift 6 Concurrency Compilation

### Problem
`SPEC.md` and `README.md` document the codebase as Swift 6 concurrency clean, but `scripts/build.sh` and `scripts/test.sh` currently omit `-swift-version 6` (compiling in Swift 5 mode). Running `swiftc -swift-version 6 -typecheck` fails on `app/Sources/PrivateTB.swift:7` (`private static let dfr`) because `enum PrivateTB` is not `@MainActor`-isolated.

### Files
* `app/Sources/PrivateTB.swift`
* `scripts/build.sh`
* `scripts/test.sh`

### Spec
1. Annotate `enum PrivateTB` with `@MainActor` in `app/Sources/PrivateTB.swift` (all callers — `AppDelegate` and `TouchBarHost` — are already `@MainActor`).
2. Add `-swift-version 6` to the `swiftc` invocation in `scripts/build.sh`.
3. Add `-swift-version 6` to the `swiftc` invocation in `scripts/test.sh`.
4. Verify both `./scripts/build.sh` and `./scripts/test.sh` compile cleanly with **zero warnings and zero errors** under `-swift-version 6`.

---

## Step 2 — Targeted Edge-Case Bug Fixes

### 2.1 `StateManager.toggleNative()` Stuck When Entered via an `appRule`
* **File:** `app/Sources/StateManager.swift` (`toggleNative()`, lines 118–129)
* **Problem:** When the frontmost app matches an `appRule` targeting `native` (e.g., Xcode on startup) and `previousCustomStateId` is `nil`, tapping the Control Strip tray icon calls `stateManager.toggleNative()` → `clearManual()`. Because `appRuleStateId` is still `"native"`, `effectiveStateId` remains `"native"` and the user cannot escape back to TouchBar Canvas via the tray button.
* **Spec:**
  1. In `toggleNative()`, when currently on a `native` state:
     * If `previousCustomStateId` exists, resolves to a valid non-native state in `config`, and differs from `current.id`: call `selectManual(prev)`.
     * Otherwise, determine whether clearing manual override would still land on a native state (i.e., `appRuleStateId` resolves to a native state, or `config.defaultState` is native).
     * If clearing manual would stay native, call `selectManual(fallback)` where `fallback` is `config.defaultState` (if non-native) or the first state in `config.states` where `!$0.isNative`.
     * Otherwise call `clearManual()`.
  2. Guard against infinite/no-op behavior if a user's config defines *only* native states (do nothing cleanly).

### 2.2 `TelemetryWidget` File-Mode Staleness on Identical Rewrites
* **File:** `app/Sources/TelemetryWidget.swift` (`readFile(at:force:)`, lines 213–243)
* **Problem:** When a file-mode telemetry script rewrites the exact same JSON bytes (e.g., quota unchanged at `83%` and `updatedAt` omitted so staleness relies on file `mtime`), `if !force, let lastRawBytes, lastRawBytes == data { return }` returns *before* updating `lastFileMtime`. As a result, a live-updated tile falsely goes stale after `staleAfterSeconds`, and even after a fresh rewrite it stays visually dimmed until the 30s `stalenessTimer` fires.
* **Spec:**
  1. In `readFile(at:force:)`, read the file's `.modificationDate` and update `lastFileMtime` **before** checking `if !force, let lastRawBytes, lastRawBytes == data`.
  2. In that identical-bytes early-return branch: if `let payload = lastPayload`, check `isStale(payload) != lastRenderedStale` and call `renderPayload(payload)` if staleness changed (e.g., transitioning back from stale to fresh immediately upon file rewrite).
  3. Extract small, clean `internal static` pure helpers on `TelemetryWidget` (or a `TelemetryLogic` helper) for staleness calculation (`isStale(payload:fileMtime:receivedAt:staleAfterOption:now:)`) and auto-color selection (`autoColorName(forProgress:mode:)` or `resolveAutoColor(progress:mode:)`) so `scripts/test.sh` can exercise them deterministically without waiting on wall-clock timers.

### 2.3 `ActionRunner.runShell` Stdio & `PATH` Hygiene
* **File:** `app/Sources/Actions.swift` (`runShell(_:)`, lines 117–128)
* **Problem:** Shell actions inherit TouchBar Canvas's stdout/stderr (so noisy user scripts pollute app logs) and rely solely on login shell startup for `/opt/homebrew/bin` & `/usr/local/bin` (inconsistent with `TelemetryWidget`).
* **Spec:**
  1. Set `process.standardOutput = FileHandle.nullDevice` and `process.standardError = FileHandle.nullDevice`.
  2. Prepend `/opt/homebrew/bin:/usr/local/bin` to `PATH` if not already present (preserving the rest of `ProcessInfo.processInfo.environment`), while keeping `/bin/zsh -lc <command>`.

---

## Step 3 — Extract `ScreenshotOverlayMonitor` from `StateManager.swift`

### Problem
`app/Sources/StateManager.swift` has grown to ~509 lines, with ~200 lines dedicated to watching macOS screenshot overlays (`com.apple.screencaptureui` / `com.apple.screenshot.launcher`) via KVO on `NSWorkspace.runningApplications`, `CGWindowListCopyWindowInfo`, adaptive timers, and mouse-up/hotkey rechecks. Mixing low-level WindowServer polling into the state priority machine makes `StateManager` harder to read, reason about, and unit test.

### Files
* **New:** `app/Sources/ScreenshotOverlayMonitor.swift`
* **Edit:** `app/Sources/StateManager.swift`

### Spec
1. Create `@MainActor final class ScreenshotOverlayMonitor` in `app/Sources/ScreenshotOverlayMonitor.swift` encapsulating:
   * `static let bundleIds: Set<String> = ["com.apple.screencaptureui", "com.apple.screenshot.launcher"]`
   * `private(set) var isOverlayVisible: Bool = false`
   * `var onOverlayVisibilityChanged: ((Bool) -> Void)?`
   * Lifecycle: `func start()`, `func teardown()`, `func reinstallMonitors()` (called by `StateManager.refreshGlobalMonitorsIfNeeded()` when Accessibility trust transitions to `true`).
   * External trigger hooks called by `StateManager`:
     * `func handleAppActivated(bundleId: String?)` (triggers probe if screenshot bundle ID, syncs)
     * `func handleKeyDown(keyCode: Int, modifiers: NSEvent.ModifierFlags)` (triggers probe on `Cmd+Shift+3/4/5`, immediate rechecks on `Esc`/`Return`/`KeypadEnter` while overlay is visible)
   * Internal ownership of: `wsObservers` for `didLaunchApplicationNotification` / `didTerminateApplicationNotification`, `runningAppsObservation` KVO, `overlayMouseUpMonitor`, `screenshotWatchTimer`, `screenshotWatchInterval`, `screenshotProbeUntil`, `runningScreenshotPIDs()`, `hasVisibleScreenshotOverlay(runningPIDs:)`, `scheduleImmediateOverlayRechecks()`.
2. Update `StateManager` to hold `private let screenshotMonitor = ScreenshotOverlayMonitor()` (optionally injectable or inert unless `start()` is called, so unit tests instantiating `StateManager(config:)` do NOT spawn timers, KVO, or global event monitors!).
3. Add a clean `internal func setSystemOverlayActive(_ active: Bool, notify: Bool = true)` (or internal `applySystemOverlayVisibility`) on `StateManager` wired to `screenshotMonitor.onOverlayVisibilityChanged`, plus internal test seams for simulating app focus (`handleAppFocus(bundleId:appName:isAppChange:notify:)`) and modifier flags (`handleModifierFlags(_:)` or direct peek state helper) so `scripts/test.sh` can verify the entire 5-layer priority stack deterministically without requiring Accessibility or real `NSRunningApplication` instances.
4. Preserve exact runtime screenshot-yield behavior:
   * Yield immediately when `Cmd+Shift+5` / `Cmd+Shift+4` / `Cmd+Shift+3` shows the screenshot overlay.
   * Restore immediately on Esc, Return, click capture, or overlay dismissal.
   * Keep adaptive timer intervals (`0.04s` active overlay, `0.08s` active probe, `0.40s` resident process, off when no screenshot process is running).

---

## Step 4 — Repository Hygiene (`.gitignore` & Untrack `build/`)

### Problem
`touchbar-canvas/build/TouchBarCanvas.app` is currently committed to git and there is no `.gitignore`, causing ~835 KB binary + code-signature churn on every commit.

### Files
* **New:** `.gitignore` (at `touchbar-canvas/.gitignore`)
* **Git index:** untrack `build/`

### Spec
1. Create `touchbar-canvas/.gitignore` containing:
   ```gitignore
   # Build outputs
   build/

   # macOS & editor noise
   .DS_Store
   *.swp
   *~
   ```
2. Untrack `build/` from git without deleting the local app bundle (or rebuild right after):
   ```bash
   git rm -r --cached build
   ```
3. Verify `git status` shows `.gitignore` added and `build/...` deleted from index only, and after running `./scripts/build.sh`, `build/TouchBarCanvas.app` remains untracked/ignored by git.

---

## Step 5 — Expand Unit Test Coverage (`scripts/test.sh`)

### Problem
`scripts/test.sh` currently runs 7 basic assertions and misses critical state-machine, telemetry, file-watcher, and config hot-reload paths.

### File
* `scripts/test.sh` (and minimal `internal` access / pure helpers in `StateManager.swift`, `TelemetryWidget.swift`, `ConfigStore.swift` as needed)

### Spec
Expand `scripts/test.sh` (running under `-swift-version 6` with zero warnings) to cover all of the following using isolated temp directories (cleaned up on exit):

1. **Config & Validation (`ConfigStore`):**
   * Default config decodes with 0 warnings; invalid config flags duplicate state IDs, missing `defaultState`, unknown `appRule.state`, unknown `modifierPeek.state`, unknown modifier name, unknown `stateButton` target, unknown `switchState` target, and negative/out-of-range `keyCode`.
   * Hot-reload resilience: load valid temp `config.json` via `ConfigStore(configURL:)`; overwrite with malformed JSON and call `reload(force: true)` → verify `lastError != nil` AND `currentConfig` still holds the previous valid config; overwrite with valid JSON and reload → verify `lastError == nil` and `currentConfig` updates.
2. **`StateManager` 5-Layer Priority Stack & Triggers:**
   * Exact `bundleId` match, trailing-`*` prefix wildcard match (e.g., `com.jetbrains.*` matches `com.jetbrains.goland` and does not match `com.apple.Safari`), and case-insensitive `appName` match.
   * `manualOverrideMode == .untilAppChange`: manual override clears on app switch (and does NOT clear when frontmost app is self).
   * `manualOverrideMode == .sticky`: manual override persists across app switches until `clearManual()`.
   * **`toggleNative()` fix verification:** starting in an app-rule `native` state (e.g., `com.apple.dt.Xcode`) with `previousCustomStateId == nil`, calling `toggleNative()` escapes to `main` (non-native), and calling `toggleNative()` again returns to `native`.
   * Priority ordering: `systemOverlay > peek > manual > appRule > default` (activating system overlay overrides peek/manual; deactivating system overlay restores the underlying state cleanly).
3. **`TelemetryWidget` Staleness, AutoColor & File Mode:**
   * Payload decoding (single-tile and multi-segment).
   * Staleness logic: fresh vs stale via `updatedAt`, fallback to `fileMtime` when `updatedAt` is omitted, payload `staleAfterSeconds` overriding option `staleAfterSeconds`, and never stale when no threshold is configured.
   * Identical-bytes rewrite regression test: verify file-mode `TelemetryWidget` with omitted `updatedAt` clears stale state when the file's modification time is refreshed with identical JSON bytes.
   * `autoColor` thresholds for both `"remaining"` (`>0.6` green, `0.3...0.6` yellow, `0.1..<0.3` orange, `<0.1` red) and `"used"` (inverted), plus explicit `color` overriding `autoColor`.
4. **`FileWatcher` Integration Test:**
   * Create a temp directory and file, start `FileWatcher(url:debounceMs: 50)`, atomically replace the file (`write` temp + `rename` / `FileManager.replaceItemAt`), spin `RunLoop.main` briefly (e.g. up to 400ms), and assert the callback fires.
   * Call `watcher.stop()`, mutate the file again, spin briefly, and assert no further callbacks fire.
5. **Existing Checks Retained:**
   * Per-app native rule toggle (`withToggledNativeRule`), `NSColor.fromConfig`, `PixelShifter` configure/offset reset, and `SystemKeyPoster.postSteppedFallback` accumulator.

---

## Step 6 — Update Docs to Reflect Phase 3 Completion

After Steps 1–5 are verified:
1. Update `SPEC.md`:
   * Add `ScreenshotOverlayMonitor.swift` to the directory tree & Section 7.
   * Mark Phase 3 items complete under Section 8.
2. Keep `README.md` accurate if any script/test/build behavior note changed (e.g., Swift 6 strict concurrency enforced).

---

## Execution Order & Verification Checklist

Execute in order: **Step 1 → Step 2 → Step 3 → Step 4 → Step 5 → Step 6**.

### Automated Verification
- [ ] `./scripts/build.sh` compiles under `-swift-version 6` with **0 warnings and 0 errors**.
- [ ] `./scripts/test.sh` compiles under `-swift-version 6` with **0 warnings and 0 errors** and all test groups pass.
- [ ] `git status` confirms `build/` is ignored via `.gitignore` and no longer tracked in git.

### Manual Hardware Smoke Test (Before Final Commit)
- [ ] Launch via `./scripts/run.sh`: bar renders normally, menu bar icon & Control Strip tray icon appear.
- [ ] Focus Xcode (or any app with a `native` rule) with no prior manual switch → tap the Control Strip tray icon → TouchBar Canvas immediately returns to `main`.
- [ ] Trigger `Cmd+Shift+5` (screenshot overlay) → Touch Bar yields cleanly to native screenshot controls → press `Esc` → TouchBar Canvas restores immediately.
- [ ] Run `./examples/mock-ai-usage.sh` against a configured `telemetry` tile (with `updatedAt` omitted and short `staleAfterSeconds`) → let it go stale → re-run with identical content → tile immediately refreshes out of stale state.
- [ ] `pkill -x TouchBarCanvas` cleanly restores stock Touch Bar.
