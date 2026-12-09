#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ARCH="$(uname -m)"
BIN="/tmp/touchbar-canvas-tests"

cat > /tmp/touchbar-canvas-tests.swift << 'EOF'
import AppKit
import Foundation

@main
@MainActor
struct TestMain {
    static func assert(_ cond: @autoclosure () -> Bool, _ msg: String) {
        if !cond() {
            fputs("FAIL: \(msg)\n", stderr)
            exit(1)
        }
    }

    static func spinMainRunLoop(maxSeconds: TimeInterval, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(maxSeconds)
        while !condition() && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
    }

    static func main() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("tbc-tests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TBC_ROOT"]!)
        let defaultConfigURL = root.appendingPathComponent("config/default-config.json")
        let data = try Data(contentsOf: defaultConfigURL)
        let cfg = try JSONDecoder().decode(AppConfig.self, from: data)

        // 1. Default config & validation
        assert(cfg.version == 1, "version == 1")
        assert(cfg.defaultState == "main", "defaultState == main")
        assert(cfg.states.count == 3, "3 default states")
        assert(cfg.state(for: "native")?.isNative == true, "native state exists")
        assert(ConfigStore.validateConfig(cfg) == nil, "default config has zero validation warnings")

        let invalidCfg = AppConfig(
            version: 1,
            defaultState: "missing",
            manualOverrideMode: nil,
            pixelShift: nil,
            idleDim: nil,
            theme: nil,
            triggers: TriggersConfig(
                appRules: [AppRuleConfig(bundleId: "com.example.App", appName: nil, state: "noSuchRuleState")],
                modifierPeeks: [
                    ModifierPeekConfig(modifier: "hyper", state: "noSuchPeekState")
                ]
            ),
            states: [
                StateConfig(id: "dup", name: "A"),
                StateConfig(id: "dup", name: "B", items: [
                    ItemConfig(type: "stateButton", options: ["target": .string("ghost")]),
                    ItemConfig(type: "button", onTap: ActionConfig(action: "keystroke", keyCode: -1)),
                    ItemConfig(type: "button", onTap: ActionConfig(action: "switchState", state: "phantom")),
                    ItemConfig(type: "button", onLongPress: ActionConfig(action: "keystroke", keyCode: 70000)),
                ]),
            ]
        )
        let warning = ConfigStore.validateConfig(invalidCfg) ?? ""
        assert(warning.contains("duplicate state id 'dup'"), "flags duplicate state id")
        assert(warning.contains("defaultState 'missing'"), "flags missing defaultState")
        assert(warning.contains("appRule references unknown state 'noSuchRuleState'"), "flags unknown appRule state")
        assert(warning.contains("modifierPeek references unknown state 'noSuchPeekState'"), "flags unknown modifierPeek state")
        assert(warning.contains("unknown modifier 'hyper'"), "flags unrecognized modifier name")
        assert(warning.contains("unknown state 'ghost'"), "flags unknown stateButton target")
        assert(warning.contains("targets unknown state 'phantom'"), "flags unknown switchState target")
        assert(warning.contains("invalid keyCode -1"), "flags negative keyCode")
        assert(warning.contains("invalid keyCode 70000"), "flags out-of-range keyCode")

        // ConfigStore hot-reload resilience
        let configFile = tempDir.appendingPathComponent("config.json")
        let validJSON1 = """
        {
          "version": 1,
          "defaultState": "main",
          "states": [
            { "id": "main", "name": "Main", "items": [] }
          ]
        }
        """.data(using: .utf8)!
        try validJSON1.write(to: configFile, options: .atomic)
        let store = ConfigStore(configURL: configFile)
        store.reload(force: true)
        assert(store.lastError == nil, "valid config loads with nil error")
        assert(store.currentConfig.defaultState == "main", "currentConfig has main")

        try "{ invalid json".data(using: .utf8)!.write(to: configFile, options: .atomic)
        store.reload(force: true)
        assert(store.lastError != nil, "malformed JSON sets lastError")
        assert(store.currentConfig.defaultState == "main", "malformed JSON preserves previous valid config")

        let validJSON2 = """
        {
          "version": 1,
          "defaultState": "alt",
          "states": [
            { "id": "alt", "name": "Alt", "items": [] }
          ]
        }
        """.data(using: .utf8)!
        try validJSON2.write(to: configFile, options: .atomic)
        store.reload(force: true)
        assert(store.lastError == nil, "valid JSON clears lastError")
        assert(store.currentConfig.defaultState == "alt", "valid JSON updates currentConfig")

        // 2. Per-app native rule toggle
        let safari = "com.apple.Safari"
        assert(!cfg.hasExactNativeRule(for: safari), "Safari should not have native rule initially")
        let added = cfg.withToggledNativeRule(for: safari)!
        assert(added.hasExactNativeRule(for: safari), "Safari native rule added")
        let removed = added.withToggledNativeRule(for: safari)!
        assert(!removed.hasExactNativeRule(for: safari), "Safari native rule removed")

        // 3. Color parser
        assert(NSColor.fromConfig("#FF00AA") != nil, "hex6 color parses")
        assert(NSColor.fromConfig("#FF00AA80") != nil, "hex8 color parses")
        assert(NSColor.fromConfig("teal") != nil, "named color parses")
        assert(NSColor.fromConfig("invalid") == nil, "invalid color returns nil")

        // 4. StateManager 5-layer priority stack & triggers
        let priorityCfg = AppConfig(
            version: 1,
            defaultState: "main",
            manualOverrideMode: .untilAppChange,
            pixelShift: nil,
            idleDim: nil,
            theme: nil,
            triggers: TriggersConfig(
                appRules: [
                    AppRuleConfig(bundleId: "com.apple.dt.Xcode", appName: nil, state: "native"),
                    AppRuleConfig(bundleId: "com.jetbrains.*", appName: nil, state: "ide"),
                    AppRuleConfig(bundleId: nil, appName: "Notes", state: "notesState"),
                ],
                modifierPeeks: [
                    ModifierPeekConfig(modifier: "option", state: "controls")
                ]
            ),
            states: [
                StateConfig(id: "main", name: "Main", items: []),
                StateConfig(id: "controls", name: "Controls", items: []),
                StateConfig(id: "ide", name: "IDE", items: []),
                StateConfig(id: "notesState", name: "Notes", items: []),
                StateConfig(id: "native", name: "Native", native: true),
            ]
        )

        let sm = StateManager(config: priorityCfg)
        assert(sm.effectiveStateId == "main", "starts on defaultState")

        // Exact, wildcard prefix, and case-insensitive appName matching
        sm.handleAppFocus(bundleId: "com.jetbrains.goland", appName: "GoLand", isAppChange: true)
        assert(sm.effectiveStateId == "ide", "wildcard bundleId matches com.jetbrains.*")
        sm.handleAppFocus(bundleId: "com.apple.Safari", appName: "Safari", isAppChange: true)
        assert(sm.effectiveStateId == "main", "non-matching bundleId falls back to defaultState")
        sm.handleAppFocus(bundleId: "com.apple.Notes", appName: "nOtEs", isAppChange: true)
        assert(sm.effectiveStateId == "notesState", "case-insensitive appName matches")

        // untilAppChange clears on other app change, does not clear on self
        sm.selectManual("controls")
        assert(sm.effectiveStateId == "controls", "manual override applied")
        let selfBid = Bundle.main.bundleIdentifier
        sm.handleAppFocus(bundleId: selfBid, appName: "Self", isAppChange: true)
        assert(sm.effectiveStateId == "controls", "manual override preserved when app is self")
        sm.handleAppFocus(bundleId: "com.apple.Safari", appName: "Safari", isAppChange: true)
        assert(sm.effectiveStateId == "main", "untilAppChange clears manual override on app switch")

        // sticky mode persists across app switches until clearManual()
        let stickyCfg = AppConfig(
            version: 1,
            defaultState: "main",
            manualOverrideMode: .sticky,
            pixelShift: nil,
            idleDim: nil,
            theme: nil,
            triggers: priorityCfg.triggers,
            states: priorityCfg.states
        )
        let stickySM = StateManager(config: stickyCfg)
        stickySM.selectManual("controls")
        stickySM.handleAppFocus(bundleId: "com.jetbrains.goland", appName: "GoLand", isAppChange: true)
        assert(stickySM.effectiveStateId == "controls", "sticky manual override persists across app switch")
        stickySM.clearManual()
        assert(stickySM.effectiveStateId == "ide", "clearManual reveals underlying appRule")

        // toggleNative() fix when entered via appRule with previousCustomStateId == nil
        let xcodeSM = StateManager(config: priorityCfg)
        xcodeSM.handleAppFocus(bundleId: "com.apple.dt.Xcode", appName: "Xcode", isAppChange: true)
        assert(xcodeSM.effectiveStateId == "native", "Xcode appRule enters native state")
        xcodeSM.toggleNative()
        assert(xcodeSM.effectiveStateId == "main", "toggleNative escapes appRule native state to main")
        xcodeSM.toggleNative()
        assert(xcodeSM.effectiveStateId == "native", "toggleNative returns to native state")

        // 5-layer priority: systemOverlay > peek > manual > appRule > default
        sm.handleAppFocus(bundleId: "com.jetbrains.goland", appName: "GoLand", isAppChange: true)
        assert(sm.effectiveStateId == "ide", "layer 4: appRule")
        sm.selectManual("main")
        assert(sm.effectiveStateId == "main", "layer 3: manual overrides appRule")
        sm.setPeekState("controls")
        assert(sm.effectiveStateId == "controls", "layer 2: peek overrides manual")
        sm.setSystemOverlayActive(true)
        assert(sm.effectiveStateId == "native", "layer 1: systemOverlay overrides peek & manual")
        sm.setSystemOverlayActive(false)
        assert(sm.effectiveStateId == "controls", "deactivating systemOverlay restores peek")
        sm.setPeekState(nil)
        assert(sm.effectiveStateId == "main", "clearing peek restores manual")
        sm.clearManual()
        assert(sm.effectiveStateId == "ide", "clearing manual restores appRule")

        // 5. TelemetryWidget decoding, staleness, autoColor & identical-bytes rewrite
        let singleSample = """
        { "label": "Disk", "value": "120G", "progress": 0.45, "color": "teal" }
        """.data(using: .utf8)!
        let singlePayload = try JSONDecoder().decode(TelemetryPayload.self, from: singleSample)
        assert(singlePayload.label == "Disk" && singlePayload.progress == 0.45, "single telemetry payload decoded")

        let multiSample = """
        {
          "symbol": "sparkles",
          "title": "Claude",
          "updatedAt": 1765309000,
          "staleAfterSeconds": 900,
          "segments": [
            { "label": "5h", "value": "83%", "progress": 0.83, "detail": "3h 20m", "color": "green" }
          ]
        }
        """.data(using: .utf8)!
        let multiPayload = try JSONDecoder().decode(TelemetryPayload.self, from: multiSample)
        assert(multiPayload.segments?.count == 1, "telemetry segments decoded")
        assert(multiPayload.segments?.first?.progress == 0.83, "telemetry progress decoded")

        // Staleness pure helper checks
        assert(!TelemetryWidget.isStale(
            payload: multiPayload, isFileMode: true, fileMtime: 100, receivedAt: 100,
            staleAfterOption: 60, now: 1765309100
        ), "fresh via updatedAt")
        assert(TelemetryWidget.isStale(
            payload: multiPayload, isFileMode: true, fileMtime: 1765309999, receivedAt: 1765309999,
            staleAfterOption: 60, now: 1765309901
        ), "stale via updatedAt overriding option and fileMtime")
        assert(TelemetryWidget.isStale(
            payload: singlePayload, isFileMode: true, fileMtime: 1000, receivedAt: 1090,
            staleAfterOption: 60, now: 1070
        ), "stale via fileMtime fallback when updatedAt omitted")
        assert(!TelemetryWidget.isStale(
            payload: singlePayload, isFileMode: true, fileMtime: 1000, receivedAt: 1000,
            staleAfterOption: nil, now: 999999
        ), "never stale when no threshold configured")

        // Identical-bytes rewrite regression test on file-mode TelemetryWidget
        let telemetryURL = tempDir.appendingPathComponent("telemetry.json")
        let identicalBytes = """
        { "label": "AI", "value": "83%", "progress": 0.83 }
        """.data(using: .utf8)!
        try identicalBytes.write(to: telemetryURL, options: .atomic)
        let oldDate = Date().addingTimeInterval(-30)
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: telemetryURL.path)

        let actions = ActionRunner()
        let host = TouchBarHost(configStore: store, stateManager: sm, actions: actions)
        let ctx = WidgetContext(
            host: host,
            stateManager: sm,
            configStore: store,
            actions: actions,
            volume: VolumeService(),
            brightness: BrightnessService(),
            kbBrightness: KeyboardBrightnessService(),
            theme: ResolvedTheme(.default)
        )
        let telemetryItem = ItemConfig(
            type: "telemetry",
            color: nil,
            options: [
                "source": .string("file"),
                "path": .string(telemetryURL.path),
                "staleAfterSeconds": .number(5),
                "autoColor": .string("remaining"),
            ]
        )
        let widget = TelemetryWidget(item: telemetryItem, context: ctx)
        widget.mount()
        assert(widget.lastRenderedStale == true, "initially stale when file mtime is 30s old")

        let freshDate = Date()
        try identicalBytes.write(to: telemetryURL, options: .atomic)
        try fm.setAttributes([.modificationDate: freshDate], ofItemAtPath: telemetryURL.path)
        widget.readFile(at: telemetryURL, force: false)
        assert(widget.lastRenderedStale == false, "identical-bytes rewrite clears stale state immediately")
        widget.unmount()

        // autoColor thresholds & explicit color override
        assert(TelemetryWidget.resolveAutoColor(progress: 0.75, mode: "remaining") == .systemGreen, "remaining >0.6 green")
        assert(TelemetryWidget.resolveAutoColor(progress: 0.45, mode: "remaining") == .systemYellow, "remaining 0.3..0.6 yellow")
        assert(TelemetryWidget.resolveAutoColor(progress: 0.20, mode: "remaining") == .systemOrange, "remaining 0.1..<0.3 orange")
        assert(TelemetryWidget.resolveAutoColor(progress: 0.05, mode: "remaining") == .systemRed, "remaining <0.1 red")

        assert(TelemetryWidget.resolveAutoColor(progress: 0.20, mode: "used") == .systemGreen, "used <0.4 green")
        assert(TelemetryWidget.resolveAutoColor(progress: 0.55, mode: "used") == .systemYellow, "used 0.4..0.7 yellow")
        assert(TelemetryWidget.resolveAutoColor(progress: 0.80, mode: "used") == .systemOrange, "used 0.7..0.9 orange")
        assert(TelemetryWidget.resolveAutoColor(progress: 0.95, mode: "used") == .systemRed, "used >=0.9 red")

        let explicitColor = widget.resolveColor("#123456", progress: 0.05)
        assert(explicitColor != nil && explicitColor != NSColor.systemRed, "explicit color overrides autoColor")

        // 6. FileWatcher integration test (atomic replace + stop)
        let watchFile = tempDir.appendingPathComponent("watched.json")
        try "initial".data(using: .utf8)!.write(to: watchFile, options: .atomic)
        var watchHits = 0
        let watcher = FileWatcher(url: watchFile, debounceMs: 50) {
            watchHits += 1
        }
        watcher.start()
        assert(watcher.isWatching, "FileWatcher is watching")

        let stagingFile = tempDir.appendingPathComponent("watched.tmp")
        try "updated-1".data(using: .utf8)!.write(to: stagingFile, options: .atomic)
        _ = try fm.replaceItemAt(watchFile, withItemAt: stagingFile)

        spinMainRunLoop(maxSeconds: 0.4) { watchHits > 0 }
        assert(watchHits >= 1, "FileWatcher fires after atomic replace")

        let hitsBeforeStop = watchHits
        watcher.stop()
        assert(!watcher.isWatching, "FileWatcher stops watching")
        try "updated-2".data(using: .utf8)!.write(to: watchFile, options: .atomic)
        spinMainRunLoop(maxSeconds: 0.15) { false }
        assert(watchHits == hitsBeforeStop, "FileWatcher fires no callbacks after stop()")

        // 7. PixelShifter offset reset & configure
        let shifter = PixelShifter(enabled: true, interval: 90)
        shifter.configure(enabled: false, interval: 60)
        assert(!shifter.isEnabled, "shifter disabled")
        assert(shifter.currentOffset == .zero, "offset resets to zero when disabled")

        // 8. Stepped fallback accumulator (sub-step delta accumulates without firing)
        var acc: Float = 0
        SystemKeyPoster.postSteppedFallback(delta: 0.03, accumulator: &acc, upKey: 0, downKey: 1, step: 0.0625)
        assert(abs(acc - 0.03) < 0.0001, "sub-step delta accumulates")

        // 9. ConfigStore.save(_:), debounced live-preview save, flushPendingSave, and resetToDefault
        let saveFile = tempDir.appendingPathComponent("save-test.json")
        let saveStore = ConfigStore(configURL: saveFile)
        var saveChanges = 0
        saveStore.onChange = { _ in saveChanges += 1 }

        var initialSaveCfg = AppConfig.default
        initialSaveCfg.defaultState = "controls"
        let didSave = saveStore.save(initialSaveCfg)
        assert(didSave, "save(_:) returns true")
        assert(saveStore.lastError == nil, "save(_:) clears lastError")
        assert(saveStore.currentConfig.defaultState == "controls", "save(_:) updates currentConfig")
        assert(saveChanges == 1, "save(_:) fires onChange once")

        let changesBeforeReload = saveChanges
        saveStore.reload(force: false)
        assert(saveChanges == changesBeforeReload, "reload(force: false) skips redundant onChange after save(_:)")

        var debouncedCfg = saveStore.currentConfig
        debouncedCfg.theme = ThemeConfig(
            pillHeight: 26,
            cornerRadius: 10,
            foregroundAlpha: 0.9,
            pillBackgroundAlpha: 0.2,
            iconSize: 15,
            minButtonWidth: 50,
            itemSpacing: 8
        )
        saveStore.applyAndScheduleSave(debouncedCfg, debounceMs: 500)
        assert(saveStore.currentConfig.theme?.cornerRadius == 10, "applyAndScheduleSave updates currentConfig immediately")
        saveStore.flushPendingSave()
        let diskDataAfterFlush = try Data(contentsOf: saveFile)
        let decodedAfterFlush = try JSONDecoder().decode(AppConfig.self, from: diskDataAfterFlush)
        assert(decodedAfterFlush.theme?.cornerRadius == 10, "flushPendingSave writes pending config immediately")

        assert(saveStore.resetToDefault(), "resetToDefault returns true")
        assert(saveStore.currentConfig.defaultState == "main", "resetToDefault restores main defaultState")

        // 10. AppConfig mutation helpers
        var mutCfg = AppConfig(
            version: 1,
            defaultState: "main",
            manualOverrideMode: .untilAppChange,
            pixelShift: nil,
            idleDim: nil,
            theme: nil,
            triggers: TriggersConfig(
                appRules: [AppRuleConfig(bundleId: "com.example.App", appName: nil, state: "work")],
                modifierPeeks: [ModifierPeekConfig(modifier: "option", state: "work")]
            ),
            states: [
                StateConfig(id: "main", name: "Main", items: [
                    ItemConfig(type: "stateButton", options: ["target": .string("work")]),
                    ItemConfig(type: "button", onTap: ActionConfig(action: "switchState", state: "work")),
                ]),
                StateConfig(id: "work", name: "Work", items: [
                    ItemConfig(type: "esc"),
                    ItemConfig(type: "clock"),
                ]),
            ]
        )

        let dup1 = mutCfg.duplicateState(id: "work")
        let dup2 = mutCfg.duplicateState(id: "work")
        assert(dup1?.id == "work-copy", "first duplicate gets -copy suffix")
        assert(dup2?.id == "work-copy-2", "second duplicate gets -copy-2 suffix")
        assert(dup1?.resolvedItems.count == 2, "duplicateState copies items")

        assert(!mutCfg.renameStateId(from: "work", to: ""), "renameStateId rejects empty ID")
        assert(!mutCfg.renameStateId(from: "work", to: "main"), "renameStateId rejects duplicate ID")
        assert(mutCfg.renameStateId(from: "work", to: "focus"), "renameStateId succeeds for unique ID")
        assert(mutCfg.state(for: "focus") != nil && mutCfg.state(for: "work") == nil, "state ID renamed")
        assert(mutCfg.triggers?.appRules?.first?.state == "focus", "renameStateId updates appRules")
        assert(mutCfg.triggers?.modifierPeeks?.first?.state == "focus", "renameStateId updates modifierPeeks")
        assert(mutCfg.state(for: "main")?.resolvedItems[0].optionString("target") == "focus", "renameStateId updates stateButton target")
        assert(mutCfg.state(for: "main")?.resolvedItems[1].onTap?.state == "focus", "renameStateId updates switchState action")

        mutCfg.addItem(ItemConfig(type: "battery"), toState: "focus", at: 1)
        assert(mutCfg.state(for: "focus")?.resolvedItems.map(\.type) == ["esc", "battery", "clock"], "addItem inserts at index")
        mutCfg.moveItem(inState: "focus", from: 0, to: 2)
        assert(mutCfg.state(for: "focus")?.resolvedItems.map(\.type) == ["battery", "clock", "esc"], "moveItem reorders items")
        mutCfg.updateItem(inState: "focus", at: 0) { $0.width = 72 }
        assert(mutCfg.state(for: "focus")?.resolvedItems[0].width == 72, "updateItem mutates item")
        mutCfg.removeItem(inState: "focus", at: 1)
        assert(mutCfg.state(for: "focus")?.resolvedItems.map(\.type) == ["battery", "esc"], "removeItem removes item")

        assert(mutCfg.deleteState(id: "main"), "deleteState removes default state when others exist")
        assert(mutCfg.defaultState == "focus", "deleteState reassigns defaultState to first remaining non-native state")
        assert(mutCfg.deleteState(id: "work-copy"), "deleteState removes work-copy")
        assert(mutCfg.deleteState(id: "work-copy-2"), "deleteState removes work-copy-2")
        assert(!mutCfg.deleteState(id: "focus"), "deleteState refuses deleting last remaining state")

        // 11. WidgetCatalog completeness & round-trip tests
        let registry = WidgetRegistry()
        StockWidgets.registerAll(in: registry)
        assert(WidgetCatalog.descriptor(for: "meter")?.type == "telemetry", "meter alias resolves to telemetry descriptor")

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for descriptor in WidgetCatalog.all {
            let encodedItem = try encoder.encode(descriptor.defaultItem)
            let decodedItem = try decoder.decode(ItemConfig.self, from: encodedItem)
            assert(decodedItem == descriptor.defaultItem, "defaultItem round-trips for \(descriptor.type)")

            if descriptor.type != "flexibleSpace" {
                let built = registry.make(for: descriptor.defaultItem, context: ctx)
                assert(built != nil, "WidgetRegistry builds non-fallback widget for \(descriptor.type)")
            }
        }

        // 12. LaunchAtLogin & SystemDiagnostics smoke test
        _ = LaunchAtLogin.status
        _ = SystemDiagnostics.controlStripMode
        _ = SystemDiagnostics.isAdHocSigned
        assert(SystemDiagnostics.isControlStripVisible(for: "appWithControlStrip"), "appWithControlStrip is visible")
        assert(SystemDiagnostics.isControlStripVisible(for: "fullControlStrip"), "fullControlStrip is visible")
        assert(!SystemDiagnostics.isControlStripVisible(for: "app"), "app mode hides control strip")
        assert(!WidgetCatalog.grouped.isEmpty, "WidgetCatalog.grouped is populated")

        print("All TouchBar Canvas unit checks passed.")
    }
}
EOF

SOURCES=()
for f in "$ROOT"/app/Sources/*.swift; do
  [ "$(basename "$f")" = "main.swift" ] && continue
  SOURCES+=("$f")
done

swiftc -swift-version 6 -O -module-cache-path /tmp/swift-module-cache -target "${ARCH}-apple-macos15.0" \
  "${SOURCES[@]}" /tmp/touchbar-canvas-tests.swift -o "$BIN"

TBC_ROOT="$ROOT" "$BIN"
rm -f /tmp/touchbar-canvas-tests.swift "$BIN"
