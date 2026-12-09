// Priority-stack state resolution (peek > manual > appRule > default) and
// TriggerEngine (frontmost app focus observer + debounced modifier-peek monitor).

import AppKit
import ApplicationServices

@MainActor
final class StateManager {
    private var config: AppConfig

    private(set) var peekStateId: String?
    private(set) var manualStateId: String?
    private(set) var appRuleStateId: String?
    private(set) var effectiveStateId: String
    private var previousCustomStateId: String?

    var onEffectiveStateChanged: ((String) -> Void)?

    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalKeyDownMonitor: Any?
    private var peekDebounceWork: DispatchWorkItem?
    private var wsObserver: NSObjectProtocol?
    private var wasAXTrusted = AXIsProcessTrusted()

    private(set) var frontmostApp: (bundleId: String, name: String)?

    var hasManualOverride: Bool {
        manualStateId != nil
    }

    var isDrivenByAppRule: Bool {
        peekStateId == nil && manualStateId == nil && appRuleStateId != nil
    }

    init(config: AppConfig) {
        self.config = config
        self.effectiveStateId = config.defaultState
    }

    func start() {
        observeAppFocus()
        installModifierMonitors()
        evaluateFrontmostApp(NSWorkspace.shared.frontmostApplication, isAppChange: false)
        recomputeEffectiveState(notify: false)
    }

    func teardown() {
        peekDebounceWork?.cancel()
        peekDebounceWork = nil
        if let globalFlagsMonitor {
            NSEvent.removeMonitor(globalFlagsMonitor)
            self.globalFlagsMonitor = nil
        }
        if let localFlagsMonitor {
            NSEvent.removeMonitor(localFlagsMonitor)
            self.localFlagsMonitor = nil
        }
        if let globalKeyDownMonitor {
            NSEvent.removeMonitor(globalKeyDownMonitor)
            self.globalKeyDownMonitor = nil
        }
        if let wsObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wsObserver)
            self.wsObserver = nil
        }
    }

    func updateConfig(_ newConfig: AppConfig, notify: Bool = true) {
        self.config = newConfig
        if let manualStateId, newConfig.state(for: manualStateId) == nil {
            self.manualStateId = nil
        }
        if let peekStateId, newConfig.state(for: peekStateId) == nil {
            self.peekStateId = nil
        }
        evaluateFrontmostApp(NSWorkspace.shared.frontmostApplication, isAppChange: false)
        recomputeEffectiveState(notify: notify)
    }

    func selectManual(_ stateId: String) {
        guard config.state(for: stateId) != nil else { return }
        let nonPeekId = [manualStateId, appRuleStateId, config.defaultState]
            .compactMap { $0 }
            .first { config.state(for: $0) != nil } ?? config.defaultState
        let baseId = (peekStateId != nil) ? nonPeekId : effectiveStateId
        if let current = config.state(for: baseId), !current.isNative {
            previousCustomStateId = current.id
        }
        clearPeekStateOnly()
        manualStateId = stateId
        recomputeEffectiveState(notify: true)
    }

    func clearManual() {
        let hadPeek = peekStateId != nil || peekDebounceWork != nil
        clearPeekStateOnly()
        guard manualStateId != nil || hadPeek else { return }
        manualStateId = nil
        recomputeEffectiveState(notify: true)
    }

    func toggleNative() {
        clearPeekStateOnly()
        if let current = config.state(for: effectiveStateId), current.isNative {
            if let prev = previousCustomStateId, config.state(for: prev) != nil, prev != current.id {
                selectManual(prev)
            } else {
                clearManual()
            }
        } else if let nativeState = config.states.first(where: { $0.isNative }) {
            selectManual(nativeState.id)
        }
    }

    private func clearPeekStateOnly() {
        peekDebounceWork?.cancel()
        peekDebounceWork = nil
        peekStateId = nil
    }

    private func recomputeEffectiveState(notify: Bool) {
        let candidates = [peekStateId, manualStateId, appRuleStateId, config.defaultState]
        let next = candidates
            .compactMap { $0 }
            .first { config.state(for: $0) != nil } ?? config.defaultState

        let changed = (next != effectiveStateId)
        effectiveStateId = next
        if changed && notify {
            onEffectiveStateChanged?(next)
        }
    }

    // MARK: - App Focus Observer

    private func observeAppFocus() {
        wsObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                self?.evaluateFrontmostApp(app, isAppChange: true)
                self?.recomputeEffectiveState(notify: true)
            }
        }
    }

    private func evaluateFrontmostApp(_ app: NSRunningApplication?, isAppChange: Bool) {
        let rules = config.triggers?.appRules ?? []
        let bundleId = app?.bundleIdentifier
        let appName = app?.localizedName

        if let bundleId, !bundleId.isEmpty, bundleId != Bundle.main.bundleIdentifier {
            frontmostApp = (bundleId: bundleId, name: appName ?? bundleId)
        }

        var matchedState: String?
        for rule in rules {
            if Self.matches(rule: rule, bundleId: bundleId, appName: appName),
               config.state(for: rule.state) != nil {
                matchedState = rule.state
                break
            }
        }

        appRuleStateId = matchedState

        if isAppChange,
           bundleId != Bundle.main.bundleIdentifier,
           config.resolvedOverrideMode == .untilAppChange,
           manualStateId != nil {
            manualStateId = nil
        }

        refreshGlobalMonitorsIfNeeded()
    }

    private static func matches(rule: AppRuleConfig, bundleId: String?, appName: String?) -> Bool {
        if let ruleBundle = rule.bundleId, !ruleBundle.isEmpty, let bundleId {
            if ruleBundle.hasSuffix("*") {
                let prefix = String(ruleBundle.dropLast())
                if bundleId.hasPrefix(prefix) { return true }
            } else if bundleId == ruleBundle {
                return true
            }
        }
        if let ruleName = rule.appName, !ruleName.isEmpty, let appName {
            if appName.caseInsensitiveCompare(ruleName) == .orderedSame {
                return true
            }
        }
        return false
    }

    // MARK: - Modifier Peek Monitor

    func refreshGlobalMonitorsIfNeeded() {
        let trusted = AXIsProcessTrusted()
        guard trusted != wasAXTrusted else { return }
        wasAXTrusted = trusted
        guard trusted else { return }

        if let globalFlagsMonitor {
            NSEvent.removeMonitor(globalFlagsMonitor)
            self.globalFlagsMonitor = nil
        }
        if let globalKeyDownMonitor {
            NSEvent.removeMonitor(globalKeyDownMonitor)
            self.globalKeyDownMonitor = nil
        }
        installGlobalMonitors()
    }

    private func installModifierMonitors() {
        installGlobalMonitors()

        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let flags = event.modifierFlags
            MainActor.assumeIsolated {
                self?.handleFlagsChanged(flags)
            }
            return event
        }
    }

    private func installGlobalMonitors() {
        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let flags = event.modifierFlags
            MainActor.assumeIsolated {
                self?.handleFlagsChanged(flags)
            }
        }

        // Cancel pending modifier peek if a chorded key is pressed during the debounce window.
        globalKeyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cancelPendingPeek()
            }
        }
    }

    private func cancelPendingPeek() {
        peekDebounceWork?.cancel()
        peekDebounceWork = nil
    }

    private func handleFlagsChanged(_ rawFlags: NSEvent.ModifierFlags) {
        let peeks = config.triggers?.modifierPeeks ?? []
        guard !peeks.isEmpty else {
            clearPeek()
            return
        }

        let relevantMask: NSEvent.ModifierFlags = [.option, .control, .command, .shift, .function]
        let active = rawFlags.intersection(relevantMask)

        if let match = peeks.first(where: { Self.modifierFlag(for: $0.modifier) == active }),
           config.state(for: match.state) != nil {
            schedulePeek(match.state)
        } else {
            clearPeek()
        }
    }

    private func schedulePeek(_ stateId: String) {
        guard peekStateId != stateId else { return }
        peekDebounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.peekStateId = stateId
                self.recomputeEffectiveState(notify: true)
            }
        }
        peekDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120), execute: work)
    }

    func clearPeek() {
        peekDebounceWork?.cancel()
        peekDebounceWork = nil
        guard peekStateId != nil else { return }
        peekStateId = nil
        recomputeEffectiveState(notify: true)
    }

    private static func modifierFlag(for name: String) -> NSEvent.ModifierFlags? {
        switch name.lowercased() {
        case "option", "alt": return .option
        case "control", "ctrl": return .control
        case "command", "cmd": return .command
        case "shift": return .shift
        case "fn", "function": return .function
        default: return nil
        }
    }
}
