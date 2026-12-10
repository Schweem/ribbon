import Foundation

@MainActor
enum StateManagerTests {
    static func run() {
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
        TestRunner.check(sm.effectiveStateId == "main", "starts on defaultState")

        // Exact, wildcard prefix, and case-insensitive appName matching
        sm.handleAppFocus(bundleId: "com.jetbrains.goland", appName: "GoLand", isAppChange: true)
        TestRunner.check(sm.effectiveStateId == "ide", "wildcard bundleId matches com.jetbrains.*")
        sm.handleAppFocus(bundleId: "com.apple.Safari", appName: "Safari", isAppChange: true)
        TestRunner.check(sm.effectiveStateId == "main", "non-matching bundleId falls back to defaultState")
        sm.handleAppFocus(bundleId: "com.apple.Notes", appName: "nOtEs", isAppChange: true)
        TestRunner.check(sm.effectiveStateId == "notesState", "case-insensitive appName matches")

        // untilAppChange clears on other app change, does not clear on self
        sm.selectManual("controls")
        TestRunner.check(sm.effectiveStateId == "controls", "manual override applied")
        let selfBid = Bundle.main.bundleIdentifier
        sm.handleAppFocus(bundleId: selfBid, appName: "Self", isAppChange: true)
        TestRunner.check(sm.effectiveStateId == "controls", "manual override preserved when app is self")
        sm.handleAppFocus(bundleId: "com.apple.Safari", appName: "Safari", isAppChange: true)
        TestRunner.check(sm.effectiveStateId == "main", "untilAppChange clears manual override on app switch")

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
        TestRunner.check(stickySM.effectiveStateId == "controls", "sticky manual override persists across app switch")
        stickySM.clearManual()
        TestRunner.check(stickySM.effectiveStateId == "ide", "clearManual reveals underlying appRule")

        // toggleNative() fix when entered via appRule with previousCustomStateId == nil
        let xcodeSM = StateManager(config: priorityCfg)
        xcodeSM.handleAppFocus(bundleId: "com.apple.dt.Xcode", appName: "Xcode", isAppChange: true)
        TestRunner.check(xcodeSM.effectiveStateId == "native", "Xcode appRule enters native state")
        xcodeSM.toggleNative()
        TestRunner.check(xcodeSM.effectiveStateId == "main", "toggleNative escapes appRule native state to main")
        xcodeSM.toggleNative()
        TestRunner.check(xcodeSM.effectiveStateId == "native", "toggleNative returns to native state")

        // 5-layer priority: systemOverlay > peek > manual > appRule > default
        sm.handleAppFocus(bundleId: "com.jetbrains.goland", appName: "GoLand", isAppChange: true)
        TestRunner.check(sm.effectiveStateId == "ide", "layer 4: appRule")
        sm.selectManual("main")
        TestRunner.check(sm.effectiveStateId == "main", "layer 3: manual overrides appRule")
        sm.setPeekState("controls")
        TestRunner.check(sm.effectiveStateId == "controls", "layer 2: peek overrides manual")
        sm.setSystemOverlayActive(true)
        TestRunner.check(sm.effectiveStateId == "native", "layer 1: systemOverlay overrides peek & manual")
        sm.setSystemOverlayActive(false)
        TestRunner.check(sm.effectiveStateId == "controls", "deactivating systemOverlay restores peek")
        sm.setPeekState(nil)
        TestRunner.check(sm.effectiveStateId == "main", "clearing peek restores manual")
        sm.clearManual()
        TestRunner.check(sm.effectiveStateId == "ide", "clearing manual restores appRule")
    }
}
