# TouchBar Canvas — Pass 4 Handover Spec (In-App Settings, Launch at Login & Visual Layout Editor)

> **Purpose:** Self-contained implementation spec for a fresh agent session (Hydrogen) to complete **Pass 4**: build a native SwiftUI Settings & Visual Layout Editor window with Launch at Login (`SMAppService`), metadata-driven `WidgetCatalog`, generalized `ConfigStore` persistence with debounced live preview, and unit test coverage.
>
> **Roadmap Context:** Pass 4 is the first of a 4-pass sequence agreed for the next milestones:
> * **Pass 4 (this spec):** In-App Settings, Launch at Login & Visual Layout Editor
> * **Pass 5:** Power, Optimization & Hygiene (`timer.tolerance`, `ScreenshotOverlayMonitor` resident-polling optimization, `TelemetryWidget` command byte-diffing, idle-dim loop fix, tray teardown cleanup, `app/Tests/` extraction)
> * **Pass 6:** External IPC & CLI (`tbc`)
> * **Pass 7:** Rich Daily-Driver Widgets (Now Playing, Audio Output / Mic Mute, App Dock, Pomodoro, real telemetry providers) replacing the redundant sliders on the `controls` tab
>
> **Baseline:** Read [README.md](README.md) and [SPEC.md](SPEC.md) first. The repo sits cleanly at Phase 3 (`5266bfd`) with `./scripts/build.sh` and `./scripts/test.sh` compiling and passing with **0 warnings and 0 errors** under `-swift-version 6`.

---

## Global Invariants (Do Not Break)

1. **Zero external dependencies.** Keep `./scripts/build.sh` and `./scripts/test.sh` as single `swiftc -swift-version 6` invocations linking only Apple system frameworks (`AppKit`, `SwiftUI`, `Combine`, `ServiceManagement`, `UniformTypeIdentifiers`, etc.) + existing runtime `dlopen` bridges.
2. **True Swift 6 strict concurrency.** Both `./scripts/build.sh` and `./scripts/test.sh` MUST compile with `-swift-version 6` with **zero warnings and zero errors**.
3. **Keep `LSUIElement = true`.** The app stays a headless menu-bar accessory (no persistent Dock icon). The Settings window opens cleanly on demand and supports standard keyboard shortcuts (`Cmd+C/V/X/A/Z/W`).
4. **Backwards-compatible `version: 1` JSON schema.** Settings reads and writes the exact same `AppConfig` JSON schema. Never corrupt or silently drop unknown widget options or existing user customizations in `~/.config/touchbar-canvas/config.json`.
5. **Never break the live Touch Bar.** Validation warnings appear inline in Settings and in the menu bar without crashing or blanking the Touch Bar.
6. **Zero idle cost when closed.** Closing the Settings window flushes any pending debounced save and tears down the SwiftUI `NSHostingController` / `SettingsModel` so closed Settings retains no observers or views in the background.
7. **Keep `ConfigStore` framework-free (`Foundation`-only).** Put SwiftUI/Combine observable bridging in `SettingsModel`, not inside `ConfigStore`, so headless tests stay clean and fast.

---

## Step 1 — Generalized Config Persistence & Value Mutation Helpers

### Problem
Currently all properties on `AppConfig` and its nested structs in `Config.swift` are immutable `let` constants, and `ConfigStore` only knows how to save via `toggleNativeAppRule(bundleId:)`. Both the Pass 4 Settings UI and Pass 6 IPC need clean value-type mutations, a general atomic `save(_:)`, debounced live-preview saves for sliders, and safe structural state/item editing helpers.

### Files
* `app/Sources/Config.swift`
* `app/Sources/ConfigStore.swift`
* `app/Sources/TouchBarHost.swift` (clear `userPixelShiftOverride` when config changes `pixelShift.enabled`)

### Spec
1. **Mutable value semantics in `Config.swift`:**
   * Change stored properties on `AppConfig`, `StateConfig`, `ItemConfig`, `ActionConfig`, `PixelShiftConfig`, `IdleDimConfig`, `ThemeConfig`, `AppRuleConfig`, `ModifierPeekConfig`, and `TriggersConfig` from `let` to `var` while keeping all structs `Codable, Equatable, Sendable` and preserving all existing `init` signatures and default parameter values.
   * Keep `AppConfig.withToggledNativeRule(for:)` working identically.
   * Add pure, unit-testable structural mutation helpers on `AppConfig`:
     * `mutating func addState(_ state: StateConfig)`
     * `mutating func duplicateState(id: String) -> StateConfig?` (generates unique ID like `"\(id)-copy"`, `"\(id)-copy-2"` and `"\(name) Copy"`)
     * `@discardableResult mutating func deleteState(id: String) -> Bool`: refuses deletion if `states.count <= 1`; removes the state; if `defaultState == id`, reassigns `defaultState` to the first non-native state (or `states[0].id`).
     * `mutating func renameStateId(from oldId: String, to newId: String) -> Bool`: rejects empty or duplicate IDs; updates `state.id`, `defaultState`, `triggers.appRules`, `triggers.modifierPeeks`, `stateButton` `"target"` options, and `switchState` actions referencing `oldId`.
     * `mutating func addItem(_ item: ItemConfig, toState stateId: String, at index: Int? = nil)`
     * `mutating func removeItem(inState stateId: String, at index: Int)`
     * `mutating func moveItem(inState stateId: String, from sourceIndex: Int, to destinationIndex: Int)`
     * `mutating func updateItem(inState stateId: String, at index: Int, _ transform: (inout ItemConfig) -> Void)`
2. **Generalized persistence in `ConfigStore.swift`:**
   * Add `@discardableResult func save(_ updated: AppConfig) -> Bool`:
     * Cancels any pending debounced save work item.
     * Encodes `updated` with `JSONEncoder` (`.prettyPrinted`, `.sortedKeys`, `.withoutEscapingSlashes`).
     * Writes atomically to `configURL`.
     * Sets `lastRawData = data` (preventing `FileWatcher` from triggering a redundant reload), updates `currentConfig = updated`, clears `lastError`, updates `lastWarning = Self.validateConfig(updated)`, and invokes `onChange?(updated)`.
     * On write/encode error: logs to `stderr`, calls `setError(...)`, returns `false`.
   * Refactor `toggleNativeAppRule(bundleId:)` to simply call `save(updated)`.
   * Add debounced live-preview saving for continuous controls (e.g., Appearance sliders):
     * `func applyAndScheduleSave(_ updated: AppConfig, debounceMs: Int = 200)`: immediately updates `currentConfig = updated`, updates `lastWarning`, fires `onChange?(updated)` (so the Touch Bar updates live!), stores `pendingSaveConfig = updated`, and schedules a debounced `DispatchWorkItem` on `.main` to call `save(pending)` after `debounceMs`.
     * `func flushPendingSave()`: if `pendingSaveConfig` is non-nil, immediately cancels the debounce work item and calls `save(pending)`.
   * Add `@discardableResult func resetToDefault() -> Bool`: loads bundled `default-config.json` (falling back to `AppConfig.default`) and persists it via `save(_:)`.
3. **Pixel Shift override sync in `TouchBarHost.swift`:**
   * In `applyShiftConfig(_ cfg: AppConfig)`, if `cfg.pixelShift?.enabled` changed compared to the last applied config value, clear `userPixelShiftOverride = nil` so toggling Pixel Shift in Settings (or editing `config.json`) immediately takes effect even if the user had previously toggled the menu-bar override. Also consider having the menu bar's "OLED Pixel Shift" item persist via `configStore.save(...)` or keep runtime override cleanly synchronized.

---

## Step 2 — Metadata-Driven `WidgetCatalog`

### Problem
The Layout Editor needs to display a categorized widget palette and a clean, typed inspector for widget `options`—without hardcoding bespoke forms for every widget so Pass 7's future widgets slot in with minimal effort, and without ever clobbering unknown/custom option keys.

### Files
* **New:** `app/Sources/WidgetCatalog.swift`
* **Edit (optional small touch):** `app/Sources/WidgetCore.swift` (if exposing registered type list for testing)

### Spec
1. Define clean `Sendable` metadata types in `app/Sources/WidgetCatalog.swift`:
   * `enum WidgetCategory: String, CaseIterable, Identifiable, Sendable`:
     * `hardware` ("Hardware"), `media` ("Media"), `info` ("Info & Status"), `actions` ("Buttons & States"), `telemetry` ("Telemetry"), `layout` ("Layout")
   * `enum WidgetOptionKind: Equatable, Sendable`:
     * `.string(placeholder: String)`
     * `.symbol` (SF Symbol name)
     * `.bool`
     * `.number(min: Double, max: Double, step: Double, unit: String?)`
     * `.enumeration(options: [(value: String, label: String)])` (or simple `[String]` + display formatter)
     * `.stateId` (populated from `config.states`)
     * `.filePath` (path string + file picker button)
   * `struct WidgetOptionSpec: Equatable, Identifiable, Sendable`:
     * `var id: String { key }`
     * `let key: String`
     * `let label: String`
     * `let kind: WidgetOptionKind`
     * `let defaultValue: JSONValue?`
     * `let help: String?`
   * `struct WidgetDescriptor: Equatable, Identifiable, Sendable`:
     * `var id: String { type }`
     * `let type: String`
     * `let aliases: [String]` (e.g., `["meter"]` on `telemetry`)
     * `let displayName: String`
     * `let symbol: String` (SF Symbol for palette & strip preview)
     * `let category: WidgetCategory`
     * `let summary: String`
     * `let supportsWidth: Bool`
     * `let supportsColor: Bool`
     * `let supportsBackground: Bool`
     * `let supportsGestures: Bool`
     * `let defaultItem: ItemConfig`
     * `let options: [WidgetOptionSpec]`
2. Populate `enum WidgetCatalog` with descriptors for **every built-in item type** matching `StockWidgets.swift`, `TelemetryWidget.swift`, and `TouchBarHost.swift`:
   * `brightness` (`style`: `expand`/`pill`/`bar`, `expandedWidth`, `fillStyle`: `fill`/`line`, `showBar`, `showPercent`, `barWidth`, `tapAction`: `""`/`toggle`, `iconSize`)
   * `kbBrightness` (same options as `brightness`)
   * `volume` (`style`: `expand`/`pill`/`bar`, `expandedWidth`, `fillStyle`: `fill`/`line`, `showBar`, `showPercent`, `barWidth`, `tapAction`: `""`/`mute`, `iconSize`)
   * `media` (`style`: `grouped`/`full`/`compact`, `segmentWidth`, `iconSize`; `supportsGestures: false`)
   * `esc` (`label`, `minWidth`; `supportsGestures: false`)
   * `clock` (`format`, `fontSize`; `supportsGestures: true`)
   * `battery` (`onlyOnBattery`, `hideWhenFull`; `supportsGestures: true`)
   * `button` (`label`, `symbol`, `minWidth`, `iconSize`; `supportsGestures: true`)
   * `stateButton` (`label`, `symbol`, `target` as `.stateId`, `minWidth`, `iconSize`; `supportsGestures: true`)
   * `label` (`text`, `symbol`, `fontSize`; `supportsGestures: true`)
   * `telemetry` (alias `meter`; `source`: `file`/`command`, `path` as `.filePath`, `command`, `intervalSeconds`, `timeoutSeconds`, `staleAfterSeconds`, `placeholder`, `barWidth`, `autoColor`: `""`/`remaining`/`used`, `iconSize`; `supportsGestures: true`)
   * `spacer` (`width` numeric option; `supportsWidth: true`, `supportsColor: false`, `supportsBackground: false`, `supportsGestures: false`)
   * `flexibleSpace` (`supportsWidth: false`, `supportsColor: false`, `supportsBackground: false`, `supportsGestures: false`)
3. Provide helpers:
   * `static let all: [WidgetDescriptor]`
   * `static func descriptor(for type: String) -> WidgetDescriptor?` (matches primary `type` or any entry in `aliases`)
   * `static func displayTitle(for item: ItemConfig) -> String` (concise label for the visual Touch Bar strip preview, e.g., button label, stateButton label/target, clock `"12:34"`, battery `"85%"`, telemetry placeholder/label, or descriptor `displayName`)
   * `static func displaySymbol(for item: ItemConfig) -> String?` (item's custom `symbol` option if set, else descriptor `symbol`)

---

## Step 3 — Launch at Login & System Diagnostics Helper

### Problem
Users have no in-app way to start TouchBar Canvas automatically at login or inspect Accessibility / Control Strip readiness in one place.

### Files
* **New:** `app/Sources/LaunchAtLogin.swift`

### Spec
1. Create `@MainActor enum LaunchAtLogin` wrapping `ServiceManagement.SMAppService.mainApp`:
   * `enum Status: Equatable, Sendable { case enabled, notRegistered, requiresApproval, notFound }`
   * `static var status: Status` — maps `SMAppService.mainApp.status` cleanly.
   * `static var isEnabled: Bool { status == .enabled }`
   * `static var isInstalledInApplications: Bool` — returns `true` if `Bundle.main.bundlePath` starts with `/Applications/` or `~/Applications/` (so the UI can show a helpful non-blocking note when running from a dev `build/` directory).
   * `static func setEnabled(_ enabled: Bool) -> Result<Status, Error>`:
     * Calls `try SMAppService.mainApp.register()` when `enabled == true` (skipping if already `.enabled`), or `try SMAppService.mainApp.unregister()` when `enabled == false` (skipping if already `.notRegistered`).
     * Returns `.success(status)` or `.failure(error)`.
   * `static func openLoginItemsSettings()` — calls `SMAppService.openSystemSettingsLoginItems()`.
2. Add a small `@MainActor enum SystemDiagnostics` helper (in the same file or alongside) providing:
   * `static var isAccessibilityTrusted: Bool { AXIsProcessTrusted() }`
   * `static var controlStripMode: String?` — reads `UserDefaults(suiteName: "com.apple.touchbar.agent")?.string(forKey: "PresentationModeGlobal")`
   * `static var isControlStripVisible: Bool` — true when mode is `"appWithControlStrip"` or `"fullControlStrip"`
   * `static func openAccessibilitySettings()` — opens `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`

---

## Step 4 — Settings Window Host, Menu Integration & Edit Shortcuts

### Problem
TouchBar Canvas is an `LSUIElement` accessory app (`app.setActivationPolicy(.accessory)`). Opening a SwiftUI `NSWindow` requires proper app activation, responder-chain Edit menu shortcuts (`Cmd+C/V/X/A/Z/W`) for text fields, and clean teardown on close so idle memory/CPU remain zero when closed.

### Files
* **New:** `app/Sources/SettingsModel.swift`
* **New:** `app/Sources/SettingsWindowController.swift`
* **Edit:** `app/Sources/main.swift`

### Spec
1. **`SettingsModel.swift` (`@MainActor final class SettingsModel: ObservableObject`):**
   * Holds weak/unowned references to `ConfigStore`, `StateManager`, `TouchBarHost`.
   * `@Published var config: AppConfig` (initialized from `configStore.currentConfig`).
   * `@Published var lastError: String?`, `@Published var lastWarning: String?`.
   * `@Published var launchAtLoginStatus: LaunchAtLogin.Status`, `@Published var launchAtLoginError: String?`.
   * `@Published var isAccessibilityTrusted: Bool`, `@Published var controlStripMode: String?`.
   * `@Published var selectedTab: SettingsTab = .general`.
   * `@Published var selectedStateId: String` (defaults to `config.defaultState`).
   * `@Published var selectedItemIndex: Int?`.
   * `@Published var activeStateId: String` (tracks `stateManager.effectiveStateId`).
   * Sync mechanism:
     * Provide `func syncFromStore()` called when `ConfigStore` changes externally (e.g., user edits `config.json` in an editor while Settings is open) so UI reflects external edits without infinite write loops (guard `if config != configStore.currentConfig`).
     * Provide `func syncActiveState(_ stateId: String)` so "Preview on Bar" / active indicator updates live.
     * Provide `func commitImmediate(_ mutate: (inout AppConfig) -> Void)` → mutates local copy & calls `configStore.save(updated)`.
     * Provide `func commitDebounced(_ mutate: (inout AppConfig) -> Void)` → mutates local copy & calls `configStore.applyAndScheduleSave(updated)`.
     * Provide `func refreshSystemStatus()` (refreshes `launchAtLoginStatus`, `isAccessibilityTrusted`, `controlStripMode`).
     * Provide `func setLaunchAtLogin(_ enabled: Bool)`.
     * Provide `func previewSelectedStateOnBar()` (calls `stateManager.selectManual(selectedStateId)`).
     * Provide `func resetConfigToDefault()`.
2. **`SettingsWindowController.swift` (`@MainActor final class SettingsWindowController: NSObject, NSWindowDelegate`):**
   * Owns optional `private var window: NSWindow?` and `private var model: SettingsModel?`.
   * `func show(tab: SettingsTab? = nil)`:
     * Ensures minimal `NSApp.mainMenu` exists with standard **Edit** (`Undo`, `Redo`, `Cut`, `Copy`, `Paste`, `Select All`) and **Window** (`Close` `Cmd+W`) menu items so keyboard shortcuts work cleanly inside SwiftUI text fields in an accessory app.
     * If `window` is already open: optionally switches `model?.selectedTab`, calls `model?.refreshSystemStatus()`, brings window forward (`NSApp.activate(ignoringOtherApps: true)` + `window.makeKeyAndOrderFront(nil)`).
     * Otherwise: creates `SettingsModel`, wraps `SettingsRootView(model: model)` in `NSHostingController`, creates `NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)`, sets `minSize = NSSize(width: 780, height: 540)`, `title = "TouchBar Canvas Settings"`, `isReleasedWhenClosed = false`, `setFrameAutosaveName("TouchBarCanvasSettings")`, `delegate = self`, centers if no saved frame, and shows + activates.
   * `func notifyConfigChanged()` and `func notifyActiveStateChanged(_ stateId: String)` — forwards to `model` only while open (no-op when closed).
   * `func windowDidBecomeKey(_:)` — calls `model?.refreshSystemStatus()` (picks up Accessibility or Login Items changes immediately when user returns from System Settings!).
   * `func windowWillClose(_:)`:
     * Calls `configStore.flushPendingSave()`.
     * Sets `window?.contentViewController = nil` and `model = nil` (releasing the entire SwiftUI view hierarchy when closed).
3. **`main.swift` integration:**
   * Hold `private lazy var settingsController = SettingsWindowController(configStore: configStore, stateManager: stateManager, host: host)`.
   * Forward `configStore.onChange`, `onErrorStateChange`, `onWarningStateChange`, and `stateManager.onEffectiveStateChanged` to `settingsController` when open.
   * Add **"Settings…"** menu item in `populateMenu(_:)` right above "Open Config File", wired to `@objc private func openSettings()`.
   * Call `configStore.flushPendingSave()` at the start of `teardownAndFlush()`.

---

## Step 5 — Modular SwiftUI Settings UI (4 Tabs)

Keep the UI modular across focused files so no single view file becomes unwieldy. Target clean, native macOS 15 SwiftUI aesthetics (`Form`, `.formStyle(.grouped)` for settings forms, `HSplitView` / structured layout for the States & Layout editor).

### Files
* **New:** `app/Sources/SettingsView.swift` (root container, tab navigation, live config error/warning banner)
* **New:** `app/Sources/SettingsGeneralTab.swift`
* **New:** `app/Sources/SettingsAppearanceTab.swift`
* **New:** `app/Sources/SettingsTriggersTab.swift`
* **New:** `app/Sources/SettingsLayoutTab.swift` (state list + OLED strip preview + item inspector + action editor)

### Spec

#### 5.1 Root Container (`SettingsView.swift`)
* `enum SettingsTab: String, CaseIterable, Identifiable`: `.general` ("General", `gearshape`), `.appearance` ("Appearance & OLED", `paintbrush`), `.triggers` ("Rules & Triggers", `bolt.badge.automatic`), `.layout` ("States & Layout", `rectangle.split.3x1`).
* Uses `TabView(selection: $model.selectedTab)` (or clean segmented/toolbar tabs) hosting the 4 tab views.
* Displays a compact top banner whenever `model.lastError != nil` (red) or `model.lastWarning != nil` (orange) with the exact message from `ConfigStore`.

#### 5.2 Tab 1 — General (`SettingsGeneralTab.swift`)
* **Startup:**
  * Toggle: **Launch TouchBar Canvas at Login** bound to `model.setLaunchAtLogin(...)`.
  * Status row showing current `SMAppService` status (`Enabled`, `Not Enabled`, `Requires Approval in System Settings`, `Unavailable`).
  * If `.requiresApproval` (or if an error occurred), show an **"Open Login Items…"** button calling `LaunchAtLogin.openLoginItemsSettings()`.
  * If `!LaunchAtLogin.isInstalledInApplications`, show a subtle info caption noting that Launch at Login works best when installed to `/Applications` via `./scripts/install.sh`.
* **Behavior:**
  * **Default State** picker listing all `model.config.states`.
  * **Manual Override Mode** picker: `Until App Change` (`.untilAppChange`) vs. `Sticky` (`.sticky`) with a brief caption explaining each.
* **System Status:**
  * **Accessibility Permission:** green checkmark ("Granted") or orange warning ("Not Granted — needed for Esc, keystrokes & modifier peek") + **"Open Accessibility Settings…"** button.
  * **Control Strip:** displays current `PresentationModeGlobal` value; if not `appWithControlStrip`/`fullControlStrip`, shows a brief note about running `./scripts/install.sh --configure-touchbar`.
* **Configuration File:**
  * Shows `configStore.configURL.path` (selectable/monospaced).
  * Buttons: **Reveal in Finder**, **Open in Editor**, **Reload from Disk**, and **Reset to Defaults…** (protected by a `.confirmationDialog` / `.alert`).

#### 5.3 Tab 2 — Appearance & OLED (`SettingsAppearanceTab.swift`)
All continuous sliders call `model.commitDebounced` so dragging updates the physical Touch Bar in real time while coalescing disk writes.
* **Theme Section** (edits `config.theme`, initializing from `ThemeConfig.default` if `nil`):
  * Pill Height (`20...30`, step `1`, pt)
  * Corner Radius (`0...15`, step `1`, pt)
  * Foreground Opacity (`0.20...1.00`, step `0.02`, shown as `%`)
  * Pill Background Opacity (`0.00...0.50`, step `0.01`, shown as `%`)
  * Icon Size (`10...22`, step `1`, pt)
  * Minimum Button Width (`24...120`, step `2`, pt)
  * Item Spacing (`0...24`, step `1`, pt)
  * **"Reset Theme to Defaults"** button.
* **OLED Protection Section:**
  * **Pixel Shift** toggle (`config.pixelShift.enabled`) + Interval slider/stepper (`10...300` seconds, step `10`).
  * **Idle Dimming** toggle (`config.idleDim.enabled`) + Timeout (`5...300` seconds, step `5`) + Dimmed Opacity (`0.15...1.00`, step `0.05`, shown as `%`).

#### 5.4 Tab 3 — Rules & Triggers (`SettingsTriggersTab.swift`)
* **App Focus Rules (`config.triggers.appRules`):**
  * Displays ordered list (top rule wins). Each row allows editing:
    * Match mode / fields: `bundleId` (e.g., `com.apple.dt.Xcode` or `com.jetbrains.*`) and/or `appName`.
    * Target state picker (`config.states`).
    * Up / Down reorder buttons and Delete button.
  * Footer add controls:
    * **"+ Add Running App"** `Menu` listing active `.regular` apps from `NSWorkspace.shared.runningApplications` (excluding self).
    * **"Choose App…"** button opening `NSOpenPanel` filtered to `.application` bundles (reads `Bundle(url:)?.bundleIdentifier` and display name).
    * **"+ Custom Rule"** button adding an editable blank rule row.
* **Modifier Peeks (`config.triggers.modifierPeeks`):**
  * List of rows with Modifier picker (`option`, `control`, `command`, `shift`, `fn`), Target state picker, and Delete button.
  * **"+ Add Modifier Peek"** button.

#### 5.5 Tab 4 — States & Layout Visual Editor (`SettingsLayoutTab.swift`)
Two-column workspace (`HSplitView` or fixed-width left sidebar + right editor):
* **Left Sidebar — States:**
  * List of `model.config.states` showing `state.name`, `state.id` subtitle, and compact pills for `Default` / `Native` / `Live` (if currently active on the Touch Bar).
  * Bottom bar: **+** (Add State), Duplicate, Delete (disabled when `states.count <= 1`, confirmation if deleting default state).
* **Right Area — Selected State Editor:**
  * **State Header Bar:**
    * Editable `Name` field, editable `ID` field (validates non-empty & unique; commits via `renameStateId(from:to:)`), `Native (Stock)` toggle, and **"Preview on Bar"** button (switches live Touch Bar to this state).
  * **If `state.isNative == true`:**
    * Clean placeholder explaining that native states hand control back to macOS stock Touch Bar + Control Strip, with a button/toggle to switch to a custom layout.
  * **If custom state (`!state.isNative`):**
    1. **OLED Visual Touch Bar Strip Preview:**
       * Pure-black (`Color.black`) rounded Touch Bar preview container (~44–52pt tall) showing all `state.resolvedItems` horizontally using live theme styling (`cornerRadius`, `pillBackgroundAlpha`, `itemSpacing`, resolved `color`/`background`, SF Symbols, labels, `flexibleSpace` rendered as a subtle dashed spring/spacer block, `spacer` as a subtle fixed gap block).
       * Clicking any item selects it (highlighted teal/accent outline).
       * Strip toolbar directly beneath/above the strip:
         * **"+ Add Widget"** popover/menu grouped by `WidgetCategory` from `WidgetCatalog` (inserts after selected item or at end, and selects the newly added item).
         * **Move Left (`←`)**, **Move Right (`→`)**, **Duplicate**, and **Delete** buttons for the selected item (plus optional SwiftUI drag-reorder if clean and reliable).
    2. **Selected Item Inspector** (scrollable `Form` below the strip; shows "Select a widget above or click + Add Widget" when none selected):
       * **Widget Header:** Icon, `descriptor.displayName`, `type` monospace badge, and `descriptor.summary`.
       * **Layout & Style** (respecting `descriptor.supportsWidth/Color/Background`):
         * Optional Width toggle + numeric field (clears `item.width = nil` when unchecked).
         * Foreground Color & Background Color controls: preset swatches (`Default`, `teal`, `green`, `yellow`, `orange`, `red`, `blue`, `purple`, `white`, `clear`) + custom `#RRGGBB` / `#RRGGBBAA` text field with live color dot preview.
       * **Widget Options (Metadata-Driven):**
         * Iterates `descriptor.options` and renders native SwiftUI controls for each `WidgetOptionKind` (`.bool` → `Toggle`, `.enumeration` → `Picker`, `.number` → `Stepper`/`TextField` with range, `.string` → `TextField`, `.symbol` → `TextField` + live `Image(systemName:)` preview, `.stateId` → `Picker` over `config.states`, `.filePath` → `TextField` + `Browse…` `NSOpenPanel`).
         * Setting an option back to empty/default cleanly updates `item.options` (without touching unrelated keys).
       * **Gestures (`onTap` & `onLongPress`)** (shown when `descriptor.supportsGestures`):
         * Reusable `ActionEditorView(title:action:states:onChange:)` supporting `"None"` + all 9 actions from `ActionRunner`:
           * `switchState` (state picker)
           * `toggleNative`
           * `keystroke` (`keyCode` numeric field + modifier toggles: Command, Shift, Option, Control)
           * `mediaKey` (picker: `play`, `next`, `prev`, `mute`, `volUp`, `volDown`, `brightUp`, `brightDown`, `kbBrightUp`, `kbBrightDown`)
           * `launchApp` (path/bundleId text field + **"Choose App…"** button)
           * `openURL` (URL text field)
           * `shell` (command text field)
           * `lockScreen`
           * `reloadConfig`
       * **Extra / Raw JSON Options (`DisclosureGroup`):**
         * Shows any option keys not covered by `descriptor.options` (or the full `item.options` dictionary as pretty-printed JSON with an "Apply JSON" button and inline parse error), ensuring full power-user escape hatch and zero data loss for custom/future widgets.

---

## Step 6 — Tests, Metadata & Documentation

### Files
* `scripts/test.sh`
* `app/Info.plist`
* `SPEC.md`
* `README.md`

### Spec
1. **Expand `scripts/test.sh`** (must continue compiling all `app/Sources/*.swift` except `main.swift` under `-swift-version 6` with **0 warnings and 0 errors**):
   * **`ConfigStore.save(_:)` & debounced save tests:**
     * `save(_:)` persists valid JSON atomically, updates `currentConfig`, clears `lastError`, and sets `lastRawData` such that an immediate `reload(force: false)` does not fire `onChange` again.
     * `applyAndScheduleSave` updates `currentConfig` immediately, and `flushPendingSave()` writes the pending config to disk immediately.
     * `resetToDefault()` restores valid default config on disk.
   * **`AppConfig` mutation helper tests:**
     * `duplicateState(id:)` creates a unique state ID and copies items.
     * `deleteState(id:)` refuses deleting the last remaining state, and reassigns `defaultState` cleanly when deleting the current default state.
     * `renameStateId(from:to:)` updates `defaultState`, `appRules`, `modifierPeeks`, `stateButton` targets, and `switchState` actions, and rejects duplicate/empty IDs.
     * `addItem`, `moveItem`, `updateItem`, and `removeItem` maintain expected ordering and bounds safety.
   * **`WidgetCatalog` completeness & round-trip tests:**
     * Every descriptor in `WidgetCatalog.all` (except `flexibleSpace`) builds a non-fallback widget via `WidgetRegistry` (`StockWidgets.registerAll(in:)`).
     * Every `descriptor.defaultItem` encodes and decodes losslessly through `JSONEncoder` / `JSONDecoder`.
     * `WidgetCatalog.descriptor(for: "meter")` resolves to the `telemetry` descriptor.
   * **`LaunchAtLogin` smoke test:**
     * Reading `LaunchAtLogin.status` and `SystemDiagnostics.controlStripMode` completes cleanly in headless test mode without crashing.
2. **Version & Docs:**
   * Bump `CFBundleShortVersionString` in `app/Info.plist` to `1.2.0` (keep `CFBundleVersion` incremented to `2`).
   * Update `SPEC.md`:
     * Add the new Pass 4 files to Section 2's directory tree.
     * Add Pass 4 to Section 8 (Shipped Implementation Status).
     * Keep Section 9's roadmap aligned with the Pass 5 → Pass 6 → Pass 7 sequence.
   * Update `README.md`:
     * Document **Settings…** (visual layout editor, theme/OLED controls, rules/triggers, Launch at Login) and keep the roadmap pointer clean.

---

## Execution Order & Verification Checklist

Execute in order: **Step 1 → Step 2 → Step 3 → Step 4 → Step 5 → Step 6**.

### Automated Verification
- [ ] `./scripts/build.sh` compiles under `-swift-version 6` with **0 warnings and 0 errors**.
- [ ] `./scripts/test.sh` compiles under `-swift-version 6` with **0 warnings and 0 errors** and all unit checks pass.
- [ ] No external dependencies added; `git status` shows no untracked build artifacts.

### Manual Hardware Smoke Test (Before Final Commit)
- [ ] Launch via `./scripts/run.sh`: Touch Bar renders normally, no Dock icon appears, menu bar includes **Settings…**.
- [ ] Open **Settings…** → verify window activates cleanly and `Cmd+C` / `Cmd+V` / `Cmd+A` / `Cmd+W` work in text fields.
- [ ] **General tab:** Verify Launch at Login status displays cleanly, Default State and Override Mode update `~/.config/touchbar-canvas/config.json`, Accessibility & Control Strip statuses are accurate.
- [ ] **Appearance & OLED tab:** Drag theme sliders (e.g., Corner Radius, Pill Background Opacity) → live Touch Bar updates smoothly without flashing; close Settings → changes persist on disk.
- [ ] **Rules & Triggers tab:** Add an app rule from Running Apps and a modifier peek → verify saved in `config.json` and active immediately.
- [ ] **States & Layout tab:** Create a new state, click **Preview on Bar**, add/reorder/edit a widget + `onTap` action in the visual strip & inspector → physical Touch Bar reflects changes live; delete the test state safely.
- [ ] Close Settings window and confirm memory/CPU settle to idle baseline; `pkill -x TouchBarCanvas` cleanly restores stock Touch Bar.
