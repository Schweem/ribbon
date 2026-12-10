import AppKit
import Foundation

@MainActor
enum ConfigTests {
    static func run(repoRoot: URL) throws {
        try TestRunner.withTempDir { tempDir in
            let defaultConfigURL = repoRoot.appendingPathComponent("config/default-config.json")
            let data = try Data(contentsOf: defaultConfigURL)
            let cfg = try JSONDecoder().decode(AppConfig.self, from: data)

            // 1. Default config & validation
            TestRunner.check(cfg.version == 1, "version == 1")
            TestRunner.check(cfg.defaultState == "main", "defaultState == main")
            TestRunner.check(cfg.states.count == 3, "3 default states")
            TestRunner.check(cfg.state(for: "native")?.isNative == true, "native state exists")
            TestRunner.check(ConfigStore.validateConfig(cfg) == nil, "default config has zero validation warnings")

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
            TestRunner.check(warning.contains("duplicate state id 'dup'"), "flags duplicate state id")
            TestRunner.check(warning.contains("defaultState 'missing'"), "flags missing defaultState")
            TestRunner.check(warning.contains("appRule references unknown state 'noSuchRuleState'"), "flags unknown appRule state")
            TestRunner.check(warning.contains("modifierPeek references unknown state 'noSuchPeekState'"), "flags unknown modifierPeek state")
            TestRunner.check(warning.contains("unknown modifier 'hyper'"), "flags unrecognized modifier name")
            TestRunner.check(warning.contains("unknown state 'ghost'"), "flags unknown stateButton target")
            TestRunner.check(warning.contains("targets unknown state 'phantom'"), "flags unknown switchState target")
            TestRunner.check(warning.contains("invalid keyCode -1"), "flags negative keyCode")
            TestRunner.check(warning.contains("invalid keyCode 70000"), "flags out-of-range keyCode")

            // 2. ConfigStore hot-reload resilience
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
            TestRunner.check(store.lastError == nil, "valid config loads with nil error")
            TestRunner.check(store.currentConfig.defaultState == "main", "currentConfig has main")

            try "{ invalid json".data(using: .utf8)!.write(to: configFile, options: .atomic)
            store.reload(force: true)
            TestRunner.check(store.lastError != nil, "malformed JSON sets lastError")
            TestRunner.check(store.currentConfig.defaultState == "main", "malformed JSON preserves previous valid config")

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
            TestRunner.check(store.lastError == nil, "valid JSON clears lastError")
            TestRunner.check(store.currentConfig.defaultState == "alt", "valid JSON updates currentConfig")

            // 3. Per-app native rule toggle
            let safari = "com.apple.Safari"
            TestRunner.check(!cfg.hasExactNativeRule(for: safari), "Safari should not have native rule initially")
            let added = cfg.withToggledNativeRule(for: safari)!
            TestRunner.check(added.hasExactNativeRule(for: safari), "Safari native rule added")
            let removed = added.withToggledNativeRule(for: safari)!
            TestRunner.check(!removed.hasExactNativeRule(for: safari), "Safari native rule removed")

            // 4. Color parser
            TestRunner.check(NSColor.fromConfig("#FF00AA") != nil, "hex6 color parses")
            TestRunner.check(NSColor.fromConfig("#FF00AA80") != nil, "hex8 color parses")
            TestRunner.check(NSColor.fromConfig("teal") != nil, "named color parses")
            TestRunner.check(NSColor.fromConfig("invalid") == nil, "invalid color returns nil")

            // 5. ConfigStore.save(_:), debounced live-preview save, flushPendingSave, and resetToDefault
            let saveFile = tempDir.appendingPathComponent("save-test.json")
            let saveStore = ConfigStore(configURL: saveFile)
            var saveChanges = 0
            saveStore.onChange = { _ in saveChanges += 1 }

            var initialSaveCfg = AppConfig.default
            initialSaveCfg.defaultState = "controls"
            let didSave = saveStore.save(initialSaveCfg)
            TestRunner.check(didSave, "save(_:) returns true")
            TestRunner.check(saveStore.lastError == nil, "save(_:) clears lastError")
            TestRunner.check(saveStore.currentConfig.defaultState == "controls", "save(_:) updates currentConfig")
            TestRunner.check(saveChanges == 1, "save(_:) fires onChange once")

            let changesBeforeReload = saveChanges
            saveStore.reload(force: false)
            TestRunner.check(saveChanges == changesBeforeReload, "reload(force: false) skips redundant onChange after save(_:)")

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
            TestRunner.check(saveStore.currentConfig.theme?.cornerRadius == 10, "applyAndScheduleSave updates currentConfig immediately")
            saveStore.flushPendingSave()
            let diskDataAfterFlush = try Data(contentsOf: saveFile)
            let decodedAfterFlush = try JSONDecoder().decode(AppConfig.self, from: diskDataAfterFlush)
            TestRunner.check(decodedAfterFlush.theme?.cornerRadius == 10, "flushPendingSave writes pending config immediately")

            TestRunner.check(saveStore.resetToDefault(), "resetToDefault returns true")
            TestRunner.check(saveStore.currentConfig.defaultState == "main", "resetToDefault restores main defaultState")

            // 6. AppConfig structural mutation helpers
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
            TestRunner.check(dup1?.id == "work-copy", "first duplicate gets -copy suffix")
            TestRunner.check(dup2?.id == "work-copy-2", "second duplicate gets -copy-2 suffix")
            TestRunner.check(dup1?.resolvedItems.count == 2, "duplicateState copies items")

            TestRunner.check(!mutCfg.renameStateId(from: "work", to: ""), "renameStateId rejects empty ID")
            TestRunner.check(!mutCfg.renameStateId(from: "work", to: "main"), "renameStateId rejects duplicate ID")
            TestRunner.check(mutCfg.renameStateId(from: "work", to: "focus"), "renameStateId succeeds for unique ID")
            TestRunner.check(mutCfg.state(for: "focus") != nil && mutCfg.state(for: "work") == nil, "state ID renamed")
            TestRunner.check(mutCfg.triggers?.appRules?.first?.state == "focus", "renameStateId updates appRules")
            TestRunner.check(mutCfg.triggers?.modifierPeeks?.first?.state == "focus", "renameStateId updates modifierPeeks")
            TestRunner.check(mutCfg.state(for: "main")?.resolvedItems[0].optionString("target") == "focus", "renameStateId updates stateButton target")
            TestRunner.check(mutCfg.state(for: "main")?.resolvedItems[1].onTap?.state == "focus", "renameStateId updates switchState action")

            mutCfg.addItem(ItemConfig(type: "battery"), toState: "focus", at: 1)
            TestRunner.check(mutCfg.state(for: "focus")?.resolvedItems.map(\.type) == ["esc", "battery", "clock"], "addItem inserts at index")
            mutCfg.moveItem(inState: "focus", from: 0, to: 2)
            TestRunner.check(mutCfg.state(for: "focus")?.resolvedItems.map(\.type) == ["battery", "clock", "esc"], "moveItem reorders items")
            mutCfg.updateItem(inState: "focus", at: 0) { $0.width = 72 }
            TestRunner.check(mutCfg.state(for: "focus")?.resolvedItems[0].width == 72, "updateItem mutates item")
            mutCfg.removeItem(inState: "focus", at: 1)
            TestRunner.check(mutCfg.state(for: "focus")?.resolvedItems.map(\.type) == ["battery", "esc"], "removeItem removes item")

            TestRunner.check(mutCfg.deleteState(id: "main"), "deleteState removes default state when others exist")
            TestRunner.check(mutCfg.defaultState == "focus", "deleteState reassigns defaultState to first remaining non-native state")
            TestRunner.check(mutCfg.deleteState(id: "work-copy"), "deleteState removes work-copy")
            TestRunner.check(mutCfg.deleteState(id: "work-copy-2"), "deleteState removes work-copy-2")
            TestRunner.check(!mutCfg.deleteState(id: "focus"), "deleteState refuses deleting last remaining state")
        }
    }
}
