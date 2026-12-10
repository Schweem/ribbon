// Observable state bridge between ConfigStore/StateManager and the SwiftUI Settings views.

import Combine
import CoreGraphics
import Foundation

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

enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general
    case appearance
    case triggers
    case layout

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance & OLED"
        case .triggers: return "Rules & Triggers"
        case .layout: return "States & Layout"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintbrush"
        case .triggers: return "bolt.badge.automatic"
        case .layout: return "rectangle.split.3x1"
        }
    }
}

@MainActor
final class SettingsModel: ObservableObject {
    let configStore: ConfigStore
    let stateManager: StateManager
    let host: TouchBarHost
    let isAdHocSigned: Bool
    let isInstalledInApplications: Bool

    @Published var config: AppConfig
    @Published var lastError: String?
    @Published var lastWarning: String?
    @Published var launchAtLoginStatus: LaunchAtLogin.Status
    @Published var launchAtLoginError: String?
    @Published var isAccessibilityTrusted: Bool
    @Published var controlStripMode: String?
    @Published var selectedTab: SettingsTab
    @Published var selectedStateId: String
    @Published var selectedItemIndex: Int?
    @Published var activeStateId: String
    @Published var cornerMetrics: SettingsCornerMetrics

    private var isApplyingLocalEdit = false
    private var axNotificationObserver: NSObjectProtocol?
    private var axRefreshWork: DispatchWorkItem?

    init(
        configStore: ConfigStore,
        stateManager: StateManager,
        host: TouchBarHost,
        initialTab: SettingsTab = .general
    ) {
        self.configStore = configStore
        self.stateManager = stateManager
        self.host = host
        self.isAdHocSigned = SystemDiagnostics.isAdHocSigned
        self.isInstalledInApplications = LaunchAtLogin.isInstalledInApplications
        let current = configStore.currentConfig
        self.config = current
        self.lastError = configStore.lastError
        self.lastWarning = configStore.lastWarning
        self.launchAtLoginStatus = LaunchAtLogin.status
        self.launchAtLoginError = nil
        self.isAccessibilityTrusted = SystemDiagnostics.isAccessibilityTrusted
        self.controlStripMode = SystemDiagnostics.controlStripMode
        self.selectedTab = initialTab
        self.selectedStateId = current.state(for: current.defaultState)?.id ?? current.states.first?.id ?? ""
        self.selectedItemIndex = nil
        self.activeStateId = stateManager.effectiveStateId
        self.cornerMetrics = SettingsCornerMetrics.current()
    }

    var selectedState: StateConfig? {
        config.state(for: selectedStateId)
    }

    var isControlStripVisible: Bool {
        SystemDiagnostics.isControlStripVisible(for: controlStripMode)
    }

    func startObserving() {
        guard axNotificationObserver == nil else { return }
        axNotificationObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleAccessibilityRefresh()
            }
        }
    }

    func stopObserving() {
        axRefreshWork?.cancel()
        axRefreshWork = nil
        if let observer = axNotificationObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            axNotificationObserver = nil
        }
    }

    func syncFromStore() {
        guard !isApplyingLocalEdit else { return }
        if lastError != configStore.lastError {
            lastError = configStore.lastError
        }
        if lastWarning != configStore.lastWarning {
            lastWarning = configStore.lastWarning
        }
        let storeConfig = configStore.currentConfig
        if config != storeConfig {
            config = storeConfig
        }
        if config.state(for: selectedStateId) == nil {
            selectedStateId = config.state(for: config.defaultState)?.id ?? config.states.first?.id ?? ""
            selectedItemIndex = nil
        } else if let idx = selectedItemIndex,
                  let state = selectedState,
                  !state.resolvedItems.indices.contains(idx) {
            selectedItemIndex = nil
        }
    }

    func syncActiveState(_ stateId: String) {
        if activeStateId != stateId {
            activeStateId = stateId
        }
    }

    func commitImmediate(_ mutate: (inout AppConfig) -> Void) {
        var updated = config
        mutate(&updated)
        guard updated != config else { return }
        isApplyingLocalEdit = true
        config = updated
        configStore.save(updated)
        isApplyingLocalEdit = false
        if lastError != configStore.lastError {
            lastError = configStore.lastError
        }
        if lastWarning != configStore.lastWarning {
            lastWarning = configStore.lastWarning
        }
    }

    func commitDebounced(_ mutate: (inout AppConfig) -> Void) {
        var updated = config
        mutate(&updated)
        guard updated != config else { return }
        isApplyingLocalEdit = true
        config = updated
        configStore.applyAndScheduleSave(updated)
        isApplyingLocalEdit = false
        if lastWarning != configStore.lastWarning {
            lastWarning = configStore.lastWarning
        }
    }

    func refreshSystemStatus() {
        let login = LaunchAtLogin.status
        if launchAtLoginStatus != login {
            launchAtLoginStatus = login
        }
        let trusted = SystemDiagnostics.isAccessibilityTrusted
        if isAccessibilityTrusted != trusted {
            isAccessibilityTrusted = trusted
        }
        if trusted {
            stateManager.refreshGlobalMonitorsIfNeeded()
        }
        let strip = SystemDiagnostics.controlStripMode
        if controlStripMode != strip {
            controlStripMode = strip
        }
        let updatedCorners = SettingsCornerMetrics.current()
        if cornerMetrics != updatedCorners {
            cornerMetrics = updatedCorners
        }
    }

    func requestAccessibilityPermission() {
        _ = SystemDiagnostics.requestAccessibilityPrompt()
        refreshSystemStatus()
        scheduleAccessibilityRefresh()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        switch LaunchAtLogin.setEnabled(enabled) {
        case .success(let status):
            if launchAtLoginStatus != status {
                launchAtLoginStatus = status
            }
            if launchAtLoginError != nil {
                launchAtLoginError = nil
            }
        case .failure(let error):
            let status = LaunchAtLogin.status
            if launchAtLoginStatus != status {
                launchAtLoginStatus = status
            }
            launchAtLoginError = error.localizedDescription
        }
    }

    func previewSelectedStateOnBar() {
        guard config.state(for: selectedStateId) != nil else { return }
        stateManager.selectManual(selectedStateId)
    }

    func resetConfigToDefault() {
        configStore.resetToDefault()
        syncFromStore()
    }

    private func scheduleAccessibilityRefresh() {
        axRefreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.refreshSystemStatus()
            }
        }
        axRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: work)
    }
}
