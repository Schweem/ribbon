# TouchBar Canvas — Pass 6 Handover Spec (External IPC & `tbc` CLI)

> **Purpose:** Self-contained implementation spec for a fresh agent session to complete **Pass 6**: add a zero-dependency local Unix domain socket IPC server (`IPCServer` + `IPCRouter`), an in-memory push telemetry channel (`IPCTelemetryStore` + `telemetry` widget `"source": "ipc"` mode), and the companion `tbc` CLI binary (`cli/main.swift`) for state switching, live widget pushes, status inspection, and tmux/Neovim/Raycast/agent integrations.
>
> **Roadmap Context:** Pass 6 is the third of the 4-pass post-v1.1 sequence:
> * **Pass 4 (shipped):** In-App Settings, Launch at Login & Visual Layout Editor
> * **Pass 5 (shipped):** Power, Optimization, Hygiene & Settings Compositor Corner Respect
> * **Pass 6 (this spec):** External IPC & CLI (`tbc`)
> * **Pass 7:** Rich Daily-Driver Widgets (Now Playing, Audio Output / Mic Mute, App Dock, Pomodoro, real telemetry providers) replacing the redundant sliders on the `controls` tab
>
> **Baseline:** Read [README.md](README.md) and [SPEC.md](SPEC.md) first. The repo sits cleanly at Pass 5 (`d2bcdef`, v1.2.1) with `./scripts/build.sh` and `./scripts/test.sh` compiling and passing with **0 warnings and 0 errors** under `-swift-version 6`.

---

## Global Invariants (Do Not Break)

1. **Zero external dependencies.** Keep `./scripts/build.sh` and `./scripts/test.sh` as direct `swiftc -swift-version 6` invocations linking only Apple system frameworks + POSIX `Darwin` sockets + existing runtime `dlopen` bridges. Do not introduce `Package.swift` or third-party dependencies.
2. **True Swift 6 strict concurrency.** The app (`TouchBarCanvas`), the CLI (`tbc`), and the test suite (`app/Tests/`) MUST all compile with `-swift-version 6` with **zero warnings and zero errors**.
3. **Backwards-compatible `version: 1` JSON schema.** Existing `config.json` files continue to load unchanged. Adding `"source": "ipc"` and `"key": "<channel>"` to `telemetry` widget `options` is purely additive.
4. **Zero idle CPU cost.** `IPCServer` MUST be purely event-driven (`DispatchSource.makeReadSource` on the listening socket) — zero timers, zero busy-wait loops.
5. **Local-user-only security.** Bind the Unix domain socket with `0600` permissions (`chmod(path, 0o600)`) so only the current macOS user can connect, enforce a strict 64 KiB per-request size limit, and unlink the socket cleanly on shutdown.
6. **Never break the live Touch Bar.** No regressions to Route B zero-flash state switching, Control Strip tray escape from `native`, HID-aware idle dim, OLED pixel shift, or Settings live previews.

---

## Step 1 — Shared IPC Protocol & Socket Path (`app/Sources/IPCProtocol.swift`)

### Goal
Define a clean, `Codable`, `Sendable` NDJSON protocol shared by both `TouchBarCanvas` (`app/Sources/`) and `tbc` (`cli/main.swift`).

### Files
* **New:** `app/Sources/IPCProtocol.swift`

### Spec
1. **Socket path resolution (`IPCConstants`):**
   * `static let maxRequestBytes = 65_536`
   * `static func defaultSocketPath(environment: [String: String] = ProcessInfo.processInfo.environment) -> String`:
     * If `environment["TBC_SOCKET"]` is non-empty, expand tilde and return it.
     * Otherwise return `"/tmp/touchbar-canvas-\(getuid()).sock"` (short, well below macOS's 104-byte `sun_path` limit, and never pollutes `~/.config/touchbar-canvas` dotfile repos).
2. **Request model (`IPCRequest: Codable, Equatable, Sendable`):**
   * `let cmd: String`
   * Optional command fields (all `nil` when unused):
     * `let state: String?` (for `setState`)
     * `let tab: String?` (for `openSettings`: `"general" | "appearance" | "triggers" | "layout"`)
     * `let key: String?` (for `pushTelemetry`, `clearTelemetry`)
     * `let payload: TelemetryPayload?` (for `pushTelemetry`)
   * Supported `cmd` values:
     * `"ping"`
     * `"status"`
     * `"listStates"`
     * `"setState"`
     * `"clearManual"`
     * `"toggleNative"`
     * `"reload"`
     * `"openSettings"`
     * `"pushTelemetry"`
     * `"clearTelemetry"`
3. **Response models (`Codable, Equatable, Sendable`):**
   * `IPCStateSummary`:
     * `let id: String`
     * `let name: String`
     * `let isNative: Bool`
     * `let isActive: Bool`
   * `IPCFrontmostApp`:
     * `let bundleId: String`
     * `let name: String`
   * `IPCStatusData`:
     * `let version: String`
     * `let effectiveState: String`
     * `let defaultState: String`
     * `let activeLayer: String` (`"systemOverlay" | "peek" | "manual" | "appRule" | "default"`)
     * `let manualState: String?`
     * `let appRuleState: String?`
     * `let peekState: String?`
     * `let systemOverlayState: String?`
     * `let frontmostApp: IPCFrontmostApp?`
     * `let states: [IPCStateSummary]`
     * `let pixelShiftEnabled: Bool`
     * `let isDimmed: Bool`
     * `let accessibilityTrusted: Bool`
     * `let configPath: String`
     * `let lastError: String?`
     * `let lastWarning: String?`
     * `let pushedTelemetryKeys: [String]`
   * `IPCResponse`:
     * `let ok: Bool`
     * `let message: String?` (short human-friendly confirmation, e.g. `"pong"`, `"Switched to 'controls'"`, `"Pushed telemetry to 'claude'"`)
     * `let error: String?`
     * `let status: IPCStatusData?`
     * `let states: [IPCStateSummary]?`
     * `let effectiveState: String?`
   * Convenience static constructors:
     * `IPCResponse.ok(_ message: String? = nil, effectiveState: String? = nil, status: IPCStatusData? = nil, states: [IPCStateSummary]? = nil)`
     * `IPCResponse.fail(_ error: String)`
4. **Ensure `TelemetryPayload` & `TelemetrySegment` are accessible to `cli/main.swift`:**
   * Move `TelemetrySegment` and `TelemetryPayload` definitions into `IPCProtocol.swift` (or keep them in a standalone `Sendable` section of `IPCProtocol.swift` with `Equatable` conformance added) so `cli/main.swift` can compile by including only `app/Sources/IPCProtocol.swift` + `cli/main.swift` — keeping `tbc` fast to build with zero AppKit dependency!

---

## Step 2 — In-Memory Push Telemetry Store & `TelemetryWidget` IPC Mode

### Goal
Allow external scripts, tmux hooks, Neovim plugins, and AI coding agents to push live JSON status/gauge updates directly into mounted `telemetry` widgets over IPC with zero disk writes and zero polling.

### Files
* **New:** `app/Sources/IPCTelemetryStore.swift`
* **Edit:**
  * `app/Sources/WidgetCore.swift`
  * `app/Sources/TouchBarHost.swift`
  * `app/Sources/TelemetryWidget.swift`
  * `app/Sources/WidgetCatalog.swift`

### Spec
1. **`IPCTelemetryStore` (`app/Sources/IPCTelemetryStore.swift`):**
   * `@MainActor final class IPCTelemetryStore`:
     * `struct Entry: Equatable, Sendable { let payload: TelemetryPayload; let rawBytes: Data; let receivedAt: TimeInterval }`
     * `private var entries: [String: Entry] = [:]`
     * `private var subscribers: [String: [UUID: (Entry?) -> Void]] = [:]`
     * `var keys: [String] { entries.keys.sorted() }`
     * `func entry(for key: String) -> Entry?`
     * `func push(key: String, payload: TelemetryPayload, now: TimeInterval = Date().timeIntervalSince1970)`:
       * Encode `payload` deterministically (`JSONEncoder` with `.sortedKeys`) to `rawBytes`.
       * Update `entries[key] = Entry(payload: payload, rawBytes: rawBytes, receivedAt: now)`.
       * Notify all subscribers registered for `key` with the new `Entry`.
     * `func clear(key: String)`:
       * Remove `entries[key]`.
       * Notify all subscribers registered for `key` with `nil`.
     * `func addSubscriber(key: String, id: UUID, handler: @escaping (Entry?) -> Void)`:
       * Store `handler` under `subscribers[key]?[id]`.
       * Immediately invoke `handler(entries[key])` so newly mounted widgets (e.g. after switching states) render the latest pushed value with zero flicker.
     * `func removeSubscriber(key: String, id: UUID)`:
       * Remove `id` from `subscribers[key]`; prune empty inner dictionary.
2. **Wire `IPCTelemetryStore` through `TouchBarHost` and `WidgetContext`:**
   * Add `let ipcTelemetry = IPCTelemetryStore()` on `TouchBarHost`.
   * Add `let ipcTelemetry: IPCTelemetryStore` to `WidgetContext` in `WidgetCore.swift` (and update `TouchBarHost.apply()` + `TestSupport.makeTestWidgetContext(root:)`).
   * Expose `private(set) var isDimmed = false` on `TouchBarHost` so `IPCStatusData` can report `isDimmed` cleanly.
3. **Add `.ipc(key: String)` mode to `TelemetryWidget` (`app/Sources/TelemetryWidget.swift`):**
   * Extend `SourceMode` with `case ipc(String)`.
   * Add `private let ipcSubscriberId = UUID()`.
   * In `init(item:context:)`:
     * If `explicitSource == "ipc"` (or `explicitSource == nil && item.optionString("key") != nil`):
       * Read `key = item.optionString("key")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""`.
       * Set `mode = key.isEmpty ? .none : .ipc(key)`.
   * In `mount()`:
     * For `.ipc(let key)`:
       * Subscribe to `context.ipcTelemetry.addSubscriber(key: key, id: ipcSubscriberId) { [weak self] entry in self?.applyIPCEntry(entry) }`.
       * Call `startStalenessTimer()` (only checks staleness every 30s with 5s tolerance).
   * In `unmount()`:
     * If `case .ipc(let key) = mode`: call `context.ipcTelemetry.removeSubscriber(key: key, id: ipcSubscriberId)`.
   * Add internal `@discardableResult func applyIPCEntry(_ entry: IPCTelemetryStore.Entry?, now: TimeInterval = Date().timeIntervalSince1970) -> Bool`:
     * If `entry == nil`: clear `lastRawBytes`, `lastPayload`, `lastPayloadReceivedAt`, call `renderPlaceholder()`, return `true`.
     * If `let lastRawBytes, lastRawBytes == entry.rawBytes, let payload = lastPayload`:
       * Update `lastPayloadReceivedAt = entry.receivedAt`.
       * Check `let stale = isStale(payload, now: now)`. If `stale != lastRenderedStale`, call `renderPayload(payload, now: now)` and return `true`.
       * Otherwise return `false` (skip redundant view rebuild!).
     * Otherwise store `lastRawBytes = entry.rawBytes`, `lastPayload = entry.payload`, `lastPayloadReceivedAt = entry.receivedAt`, call `renderPayload(entry.payload, now: now)`, return `true`.
   * Note: `isStale` in `.ipc` mode uses `payload.updatedAt ?? lastPayloadReceivedAt` (same non-file branch it already has!).
4. **Update `WidgetCatalog.swift`:**
   * Add `"ipc"` (`"IPC Push (tbc)"`) to `telemetry`'s `"source"` enum option choices.
   * Add `"key"` (`"IPC Key"`, `.string`, placeholder `"claude"`, help `"Channel key for tbc push <key> when source is 'ipc'"`) to `telemetry`'s options list.

---

## Step 3 — `IPCRouter` & Event-Driven Unix Socket `IPCServer`

### Goal
Expose all runtime controls over a local Unix domain socket with clean Swift 6 concurrency and full testability.

### Files
* **New:** `app/Sources/IPCServer.swift`
* **Edit:**
  * `app/Sources/StateManager.swift`
  * `app/Sources/main.swift`

### Spec
1. **Expose active layer helper on `StateManager` (`StateManager.swift`):**
   * Add computed property:
     ```swift
     var activeLayerName: String {
         if systemOverlayStateId != nil { return "systemOverlay" }
         if peekStateId != nil { return "peek" }
         if manualStateId != nil { return "manual" }
         if appRuleStateId != nil { return "appRule" }
         return "default"
     }
     ```
2. **`IPCRouter` (`app/Sources/IPCServer.swift`):**
   * `@MainActor final class IPCRouter`:
     * Initialized with `(configStore: ConfigStore, stateManager: StateManager, host: TouchBarHost, onOpenSettings: ((SettingsTab?) -> Void)? = nil)`.
     * `func handle(_ request: IPCRequest) -> IPCResponse`:
       * `"ping"` → `.ok("pong")`
       * `"status"` → builds `IPCStatusData` from `configStore`, `stateManager`, `host`, `host.ipcTelemetry.keys`, `Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"`, `AXIsProcessTrusted()`. Returns `.ok(status: data)`.
       * `"listStates"` → maps `configStore.currentConfig.states` to `[IPCStateSummary]` with `isActive: state.id == stateManager.effectiveStateId`. Returns `.ok(states: list)`.
       * `"setState"` → validates non-empty `request.state` and `configStore.currentConfig.state(for: id) != nil` (returning `.fail("Unknown state '\(id)'")` if missing); calls `stateManager.selectManual(id)`; returns `.ok("Switched to '\(id)'", effectiveState: stateManager.effectiveStateId)`.
       * `"clearManual"` → calls `stateManager.clearManual()`; returns `.ok("Cleared manual override", effectiveState: stateManager.effectiveStateId)`.
       * `"toggleNative"` → verifies a native state exists (else `.fail("No native state configured")`); calls `stateManager.toggleNative()`; returns `.ok("Toggled native state", effectiveState: stateManager.effectiveStateId)`.
       * `"reload"` → calls `configStore.reload(force: true)`; if `let err = configStore.lastError` returns `.fail(err)`, else `.ok("Reloaded config", effectiveState: stateManager.effectiveStateId)`.
       * `"openSettings"` → parses optional `request.tab` via `SettingsTab(rawValue:)` (rejecting unknown tab names with `.fail(...)`), invokes `onOpenSettings?(parsedTab)`, returns `.ok("Opened Settings")`.
       * `"pushTelemetry"` → validates non-empty trimmed `key` and non-nil `payload`; calls `host.ipcTelemetry.push(key: key, payload: payload)`; returns `.ok("Pushed telemetry to '\(key)'")`.
       * `"clearTelemetry"` → validates non-empty trimmed `key`; calls `host.ipcTelemetry.clear(key: key)`; returns `.ok("Cleared telemetry '\(key)'")`.
       * Any other `cmd` → `.fail("Unknown command '\(request.cmd)'")`.
3. **`IPCServer` (`app/Sources/IPCServer.swift`):**
   * `@MainActor final class IPCServer`:
     * Properties: `let socketPath: String`, `private let router: IPCRouter`, `private var listenFD: Int32 = -1`, `private var acceptSource: DispatchSourceRead?`, `private let ioQueue = DispatchQueue(label: "com.local.touchbarcanvas.ipc", qos: .userInitiated)`.
     * `func start() -> Bool`:
       * Guard `listenFD == -1`.
       * Ensure parent directory exists.
       * Remove stale socket file if present (`unlink(socketPath)`).
       * Create `socket(AF_UNIX, SOCK_STREAM, 0)`, set `SO_NOSIGPIPE` = 1 and `O_NONBLOCK`.
       * Populate `sockaddr_un` (validate UTF-8 byte count fits in `sun_path` minus NUL terminator; fail cleanly if too long).
       * `bind(...)`, `chmod(socketPath, 0o600)`, `listen(fd, 16)`.
       * Create `DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)` whose event handler drains `accept(fd, nil, nil)` in a loop until `EAGAIN`/`EWOULDBLOCK`, handling each accepted client fd on `ioQueue` (with `SO_NOSIGPIPE`, 1.0s `SO_RCVTIMEO`/`SO_SNDTIMEO`).
       * For each client connection:
         * Read bytes up to `\n` or EOF, capped at `IPCConstants.maxRequestBytes`. If oversized, write `.fail("Request exceeds 64 KiB limit")` and close.
         * Decode `IPCRequest` via `JSONDecoder`. On decode error, write `.fail("Invalid JSON request: ...")` and close.
         * Hop synchronously or asynchronously onto `@MainActor` (`DispatchQueue.main.async { MainActor.assumeIsolated { ... } }`) to call `router.handle(req)`, then write JSON-encoded `IPCResponse` + `"\n"` and `close(clientFD)` back on `ioQueue`.
         * Note: keep the client handling helper `nonisolated static` so Swift 6 strict concurrency has zero warnings!
     * `func stop()`:
       * Cancel `acceptSource` (`acceptSource?.cancel(); acceptSource = nil`), close `listenFD` in cancel handler (or synchronously if no source), reset `listenFD = -1`, and `unlink(socketPath)`.
4. **Wire into `AppDelegate` (`app/Sources/main.swift`):**
   * Add `private var ipcServer: IPCServer?`.
   * In `applicationDidFinishLaunching` (after `host.start(...)`):
     ```swift
     let router = IPCRouter(
         configStore: configStore,
         stateManager: stateManager,
         host: host,
         onOpenSettings: { [weak self] tab in
             self?.settingsController.show(tab: tab)
         }
     )
     let server = IPCServer(socketPath: IPCConstants.defaultSocketPath(), router: router)
     if !server.start() {
         fputs("Warning: IPC server failed to bind at \(server.socketPath)\n", stderr)
     }
     ipcServer = server
     ```
   * Note: verify `SettingsWindowController.show(tab: SettingsTab? = nil)` — if `show()` currently takes no arguments, add optional `tab: SettingsTab? = nil` parameter that sets `model.selectedTab = tab` when non-nil!
   * In `teardownAndFlush()`: call `ipcServer?.stop(); ipcServer = nil` before `host.teardown()`.

---

## Step 4 — Companion `tbc` CLI (`cli/main.swift`) & Build/Install Integration

### Goal
Ship a fast, zero-dependency `tbc` command-line tool built alongside `TouchBarCanvas.app` for terminal, tmux, Neovim, Raycast, and shell-script workflows.

### Files
* **New:**
  * `cli/main.swift`
  * `examples/tbc-integrations.md`
* **Edit:**
  * `scripts/build.sh`
  * `scripts/install.sh`

### Spec
1. **CLI Argument Parsing & Commands (`cli/main.swift`):**
   * Global options (accepted before or after subcommand where unambiguous):
     * `--socket <path>` (overrides `TBC_SOCKET` / default socket)
     * `--json` (raw JSON output for scripting / `jq`)
     * `-h`, `--help`
     * `--version`
   * Subcommands:
     * `tbc ping` → sends `ping`, prints `pong` (or JSON with `--json`).
     * `tbc status [--json]` → sends `status`, prints a concise human-readable summary (active state + layer, default state, frontmost app, pixel shift, dimmed, accessibility, config path, pushed telemetry keys, any error/warning) or pretty JSON with `--json`.
     * `tbc states [--json]` → sends `listStates`, prints each state with `*` marking active state and `(native)` tag when native.
     * `tbc state <id>` → if `<id> == "auto"`, sends `clearManual`; otherwise sends `setState` for `<id>`.
     * `tbc toggle-native` → sends `toggleNative`.
     * `tbc reload` → sends `reload`.
     * `tbc settings [general|appearance|triggers|layout]` → sends `openSettings`.
     * `tbc push <key> [options]` → builds a `TelemetryPayload` from either:
       * `--json '<json>'`: decodes raw JSON string as `TelemetryPayload`
       * `--stdin`: reads `TelemetryPayload` JSON from `stdin` (capped at 64 KiB)
       * Flag mode: `--symbol <sf>`, `--title <str>`, `--label <str>`, `--value <str>`, `--progress <0..1>`, `--detail <str>`, `--color <spec>`, `--stale-after <sec>`, `--updated-at <unix>` (validates at least one display field or `--json`/`--stdin` is provided).
       * Sends `pushTelemetry` with `key` and `payload`.
     * `tbc clear <key>` → sends `clearTelemetry`.
   * **Unix Socket Client (`IPCClient` inside `cli/main.swift`):**
     * Connects to `socketPath` (`AF_UNIX`, `SOCK_STREAM`, 2.0s `SO_RCVTIMEO`/`SO_SNDTIMEO`, `SO_NOSIGPIPE`).
     * If connect fails (`ENOENT` / `ECONNREFUSED`), prints actionable stderr message: `"TouchBar Canvas is not running (could not connect to \(socketPath)). Launch TouchBarCanvas.app first."` and exits `1`.
     * Writes JSON-encoded `IPCRequest` + `"\n"`, reads response line up to `\n`/EOF, decodes `IPCResponse`.
     * Exits `0` if `response.ok`, prints `response.error` to `stderr` and exits `1` otherwise.
2. **Build & Install Integration:**
   * **`scripts/build.sh`:**
     * After compiling `TouchBarCanvas`, compile `tbc` in a second `swiftc -swift-version 6 -O` invocation using ONLY `app/Sources/IPCProtocol.swift` and `cli/main.swift` → output to `$APP/Contents/MacOS/tbc`.
     * `codesign` signs the bundle (including `tbc` inside `Contents/MacOS/`).
   * **`scripts/install.sh`:**
     * Add `--install-cli` flag (and in interactive mode, offer or print the one-line symlink command) to symlink `$DEST_APP/Contents/MacOS/tbc` into `/usr/local/bin/tbc` (or `$HOME/.local/bin/tbc` if `/usr/local/bin` is not writable).
3. **Integration Examples (`examples/tbc-integrations.md`):**
   * Short, copy-pasteable recipes for:
     * **tmux** (`set-hook` pushing active session/window or switching to a `tmux` state)
     * **Neovim** (`FocusGained` / mode / LSP diagnostics push via `tbc push nvim ...`)
     * **AI coding agent / script** (`tbc push claude --symbol sparkles --label 5h --value 82% --progress 0.82`)
     * **Raycast Script Command** (toggle native / switch state / reload)

---

## Step 5 — Unit Tests, Version Bump (`1.3.0`) & Documentation

### Files
* **New:** `app/Tests/IPCTests.swift`
* **Edit:**
  * `app/Tests/TestSupport.swift`
  * `app/Tests/TestMain.swift`
  * `scripts/test.sh`
  * `app/Info.plist`
  * `SPEC.md`
  * `README.md`

### Spec
1. **New `app/Tests/IPCTests.swift`:**
   * **`IPCProtocol` tests:**
     * `IPCConstants.defaultSocketPath(environment:)` respects `TBC_SOCKET` override and falls back to `/tmp/touchbar-canvas-<uid>.sock`.
     * `IPCRequest` & `IPCResponse` JSON encode/decode round-trip (including `pushTelemetry` with nested `TelemetryPayload` & `segments`).
   * **`IPCTelemetryStore` & `TelemetryWidget` `.ipc` mode tests:**
     * Push before mount: newly mounted `.ipc` widget immediately receives cached payload on `mount()`.
     * Identical-bytes push skips re-render (`applyIPCEntry` returns `false`) while updating `lastPayloadReceivedAt`.
     * Changed-bytes push re-renders (`returns true`).
     * `clear(key:)` notifies mounted widget and resets `lastRenderedStale == nil` (placeholder).
     * `unmount()` unsubscribes cleanly (subsequent pushes do not update unmounted widget).
   * **`IPCRouter` tests:**
     * `ping` → `ok == true`, `message == "pong"`.
     * `status` → reports `effectiveState`, `activeLayer`, `states`, `pushedTelemetryKeys`.
     * `listStates` → marks active state accurately.
     * `setState` (valid) → switches `stateManager.effectiveStateId`; `setState` (unknown) → `ok == false`.
     * `clearManual` → clears manual override and restores underlying layer.
     * `toggleNative` → toggles to/from `native`.
     * `reload` → reloads config from temp file.
     * `pushTelemetry` / `clearTelemetry` → updates `host.ipcTelemetry.keys` and rejects empty key or missing payload.
     * `openSettings` → invokes callback with parsed `SettingsTab`, rejects unknown tab name.
     * Unknown `cmd` → returns `ok == false`.
   * **End-to-end Unix Domain Socket test (`IPCServer`):**
     * Bind `IPCServer` to a temp socket inside `TestRunner.withTempDir` (verify socket path `< 100` bytes, e.g. `/tmp/tbc-test-<short>.sock`).
     * Verify file mode is `0600`.
     * Connect via POSIX `AF_UNIX` client on a background queue while spinning `RunLoop.main` via `TestRunner.spinMainRunLoop`, send `{"cmd":"ping"}\n`, verify `{"ok":true,"message":"pong"}` response.
     * Send `{"cmd":"setState","state":"controls"}\n`, verify state switched.
     * Send malformed JSON `{bad\n`, verify `ok == false` error response without crashing server.
     * Call `server.stop()` and verify socket file is unlinked.
2. **Compile-check `cli/main.swift` in `scripts/test.sh`:**
   * Also compile `app/Sources/IPCProtocol.swift` + `cli/main.swift` under `-swift-version 6` into `/tmp/tbc-test-cli`, run `--help` and `--version` smoke checks, and clean it up in `trap EXIT`.
3. **Version & Documentation:**
   * Bump `CFBundleShortVersionString` in `app/Info.plist` to `1.3.0` and `CFBundleVersion` to `4`.
   * Update `SPEC.md`:
     * Add `IPCProtocol.swift`, `IPCTelemetryStore.swift`, `IPCServer.swift`, `cli/main.swift`, `app/Tests/IPCTests.swift`, and `examples/tbc-integrations.md` to Section 2.
     * Document the IPC protocol, `"source": "ipc"` telemetry mode, and `tbc` CLI.
     * Add **Pass 6** to Section 8 and update Section 9 roadmap to show Pass 7 remaining.
   * Update `README.md`:
     * Add a concise **CLI & External IPC (`tbc`)** section with usage examples.

---

## Execution Order & Verification Checklist

Execute in order: **Step 1 → Step 2 → Step 3 → Step 4 → Step 5**.

### Automated Verification
- [ ] `./scripts/build.sh` compiles both `TouchBarCanvas` and `tbc` under `-swift-version 6` with **0 warnings and 0 errors**.
- [ ] `./scripts/test.sh` compiles `app/Sources/` + `app/Tests/` and `cli/main.swift` under `-swift-version 6` with **0 warnings and 0 errors**, and all unit test suites (including `IPCTests`) pass.
- [ ] No external dependencies added; `git status` shows no untracked build artifacts.

### Manual Hardware Smoke Test (Before Final Commit)
- [ ] Launch via `./scripts/run.sh` and run `build/TouchBarCanvas.app/Contents/MacOS/tbc ping` and `tbc status`: confirm instant response and accurate live state.
- [ ] Run `tbc state controls`, `tbc state auto`, and `tbc toggle-native`: confirm Touch Bar switches cleanly with zero flash and returns to stock/custom as expected.
- [ ] Add a `telemetry` widget with `"source": "ipc", "key": "demo"`, run `tbc push demo --symbol sparkles --label Demo --value 75% --progress 0.75`, confirm instant Touch Bar update; run `tbc clear demo` and confirm placeholder restores.
- [ ] Run `tbc settings layout`: confirm Settings opens directly to the **States & Layout** tab.
- [ ] Quit TouchBar Canvas and confirm `/tmp/touchbar-canvas-$(id -u).sock` is removed cleanly and `tbc ping` reports the clear "not running" error.
