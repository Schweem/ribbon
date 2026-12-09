// Priority-stack state resolution (systemOverlay > peek > manual > appRule > default) and
// TriggerEngine (frontmost app focus, system screenshot overlay watcher, and debounced modifier-peek monitor).

import AppKit
import ApplicationServices
import Carbon.HIToolbox

@MainActor
final class StateManager {
    private var config: AppConfig

    private(set) var systemOverlayStateId: String?
    private(set) var peekStateId: String?
    private(set) var manualStateId: String?
    private(set) var appRuleStateId: String?
    private(set) var effectiveStateId: String
    private var previousCustomStateId: String?

    var onEffectiveStateChanged: ((String) -> Void)?

    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalKeyDownMonitor: Any?
    private var overlayMouseUpMonitor: Any?
    private var peekDebounceWork: DispatchWorkItem?
    private var wsObservers: [NSObjectProtocol] = []
    private var runningAppsObservation: NSKeyValueObservation?
    private var screenshotWatchTimer: Timer?
    private var screenshotWatchInterval: TimeInterval = 0
    private var screenshotProbeUntil: Date = .distantPast
    private var wasAXTrusted = AXIsProcessTrusted()

    private(set) var frontmostApp: (bundleId: String, name: String)?

    var hasManualOverride: Bool {
        manualStateId != nil
    }

    var isDrivenByAppRule: Bool {
        systemOverlayStateId == nil && peekStateId == nil && manualStateId == nil && appRuleStateId != nil
    }

    init(config: AppConfig) {
        self.config = config
        self.effectiveStateId = config.defaultState
    }

    func start() {
        observeAppFocus()
        installModifierMonitors()
        evaluateFrontmostApp(NSWorkspace.shared.frontmostApplication, isAppChange: false)
        syncScreenshotOverlay(notify: false)
        recomputeEffectiveState(notify: false)
    }

    func teardown() {
        peekDebounceWork?.cancel()
        peekDebounceWork = nil
        screenshotWatchTimer?.invalidate()
        screenshotWatchTimer = nil
        screenshotWatchInterval = 0
        runningAppsObservation?.invalidate()
        runningAppsObservation = nil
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
        removeOverlayMouseUpMonitor()
        for observer in wsObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        wsObservers.removeAll()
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
        syncScreenshotOverlay(notify: false)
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
        let candidates = [systemOverlayStateId, peekStateId, manualStateId, appRuleStateId, config.defaultState]
        let next = candidates
            .compactMap { $0 }
            .first { config.state(for: $0) != nil } ?? config.defaultState

        let changed = (next != effectiveStateId)
        effectiveStateId = next
        if changed && notify {
            onEffectiveStateChanged?(next)
        }
    }

    // MARK: - App Focus & System Overlay Observer

    private static let screenshotBundleIds: Set<String> = [
        "com.apple.screencaptureui",
        "com.apple.screenshot.launcher",
    ]

    private func observeAppFocus() {
        let nc = NSWorkspace.shared.notificationCenter
        let activateObs = nc.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let self else { return }
                if let bid = app?.bundleIdentifier, Self.screenshotBundleIds.contains(bid) {
                    self.triggerScreenshotProbe(duration: 1.5)
                }
                self.evaluateFrontmostApp(app, isAppChange: true)
                self.syncScreenshotOverlay(notify: false)
                self.recomputeEffectiveState(notify: true)
            }
        }
        wsObservers.append(activateObs)

        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundleId = app?.bundleIdentifier
                MainActor.assumeIsolated {
                    guard let self, let bundleId, Self.screenshotBundleIds.contains(bundleId) else { return }
                    if name == NSWorkspace.didLaunchApplicationNotification {
                        self.triggerScreenshotProbe(duration: 1.5)
                    }
                    self.syncScreenshotOverlay(notify: true)
                }
            }
            wsObservers.append(obs)
        }

        // KVO on runningApplications catches Mach-spawned LSUIElement agents like screencaptureui.
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if !Self.runningScreenshotPIDs().isEmpty {
                        self.triggerScreenshotProbe(duration: 1.5)
                    }
                    self.syncScreenshotOverlay(notify: true)
                }
            }
        }
    }

    private func triggerScreenshotProbe(duration: TimeInterval) {
        let deadline = Date().addingTimeInterval(duration)
        if deadline > screenshotProbeUntil {
            screenshotProbeUntil = deadline
        }
        updateScreenshotWatchTimer(hasRunningProcess: !Self.runningScreenshotPIDs().isEmpty)
    }

    private func syncScreenshotOverlay(notify: Bool) {
        let runningPIDs = Self.runningScreenshotPIDs()
        let overlayVisible = Self.hasVisibleScreenshotOverlay(runningPIDs: runningPIDs)
        let targetState = overlayVisible ? resolveScreenshotYieldStateId() : nil

        if systemOverlayStateId != targetState {
            systemOverlayStateId = targetState
            if targetState != nil {
                installOverlayMouseUpMonitor()
            } else {
                removeOverlayMouseUpMonitor()
            }
            if notify {
                recomputeEffectiveState(notify: true)
            }
        }
        updateScreenshotWatchTimer(hasRunningProcess: !runningPIDs.isEmpty)
    }

    private func installOverlayMouseUpMonitor() {
        guard overlayMouseUpMonitor == nil else { return }
        overlayMouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleImmediateOverlayRechecks()
            }
        }
    }

    private func removeOverlayMouseUpMonitor() {
        if let monitor = overlayMouseUpMonitor {
            NSEvent.removeMonitor(monitor)
            overlayMouseUpMonitor = nil
        }
    }

    private func scheduleImmediateOverlayRechecks() {
        syncScreenshotOverlay(notify: true)
        for delayMs in [20, 50] {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.systemOverlayStateId != nil else { return }
                    self.syncScreenshotOverlay(notify: true)
                }
            }
        }
    }

    private func updateScreenshotWatchTimer(hasRunningProcess: Bool) {
        let inProbe = Date() < screenshotProbeUntil
        let desiredInterval: TimeInterval
        if systemOverlayStateId != nil {
            desiredInterval = 0.04
        } else if inProbe {
            desiredInterval = 0.08
        } else if hasRunningProcess {
            desiredInterval = 0.40
        } else {
            desiredInterval = 0
        }

        if desiredInterval == 0 {
            screenshotWatchTimer?.invalidate()
            screenshotWatchTimer = nil
            screenshotWatchInterval = 0
            return
        }

        if screenshotWatchTimer == nil || abs(screenshotWatchInterval - desiredInterval) > 0.01 {
            screenshotWatchTimer?.invalidate()
            screenshotWatchInterval = desiredInterval
            screenshotWatchTimer = Timer.scheduledTimer(withTimeInterval: desiredInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.syncScreenshotOverlay(notify: true)
                }
            }
        }
    }

    private func resolveScreenshotYieldStateId() -> String? {
        for rule in config.triggers?.appRules ?? [] {
            if let bid = rule.bundleId, Self.screenshotBundleIds.contains(bid),
               config.state(for: rule.state) != nil {
                return rule.state
            }
        }
        return config.states.first(where: { $0.isNative })?.id
    }

    private static func runningScreenshotPIDs() -> Set<pid_t> {
        var pids = Set<pid_t>()
        for bid in screenshotBundleIds {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bid) where !app.isTerminated {
                pids.insert(app.processIdentifier)
            }
        }
        return pids
    }

    private static func hasVisibleScreenshotOverlay(runningPIDs: Set<pid_t>) -> Bool {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }
        for info in list {
            let ownerName = (info[kCGWindowOwnerName as String] as? String)?.lowercased()
            let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber).map { pid_t($0.int32Value) }
            let isScreenshotOwner =
                ownerName == "screencaptureui" ||
                ownerName == "screencapture" ||
                ownerName == "screenshot" ||
                (ownerPID.map { runningPIDs.contains($0) } ?? false)
            guard isScreenshotOwner else { continue }

            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer >= 100 else { continue }

            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha >= 0.5 else { continue }
            if let onscreen = info[kCGWindowIsOnscreen as String] as? Bool, !onscreen {
                continue
            }
            if let bounds = info[kCGWindowBounds as String] as? [String: Any],
               let w = (bounds["Width"] as? NSNumber)?.doubleValue,
               let h = (bounds["Height"] as? NSNumber)?.doubleValue,
               (w >= 340 || h >= 300) {
                return true
            }
        }
        return false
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
        removeOverlayMouseUpMonitor()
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

        // Cancel pending modifier peek on keyDown, and wake the screenshot overlay probe on Cmd+Shift+3/4/5 or Esc/Return.
        globalKeyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = Int(event.keyCode)
            let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
            MainActor.assumeIsolated {
                guard let self else { return }
                self.cancelPendingPeek()
                if mods == [.command, .shift],
                   (keyCode == kVK_ANSI_5 || keyCode == kVK_ANSI_4 || keyCode == kVK_ANSI_3) {
                    self.triggerScreenshotProbe(duration: 1.5)
                    self.syncScreenshotOverlay(notify: true)
                } else if self.systemOverlayStateId != nil,
                          (keyCode == kVK_Escape || keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter) {
                    self.triggerScreenshotProbe(duration: 0.5)
                    self.scheduleImmediateOverlayRechecks()
                }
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
