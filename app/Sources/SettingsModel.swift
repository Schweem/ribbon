// Observable state bridge between ConfigStore/StateManager and the SwiftUI Settings views.

import Combine
import Foundation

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

    init(
        configStore: ConfigStore,
        stateManager: StateManager,
        host: TouchBarHost,
        initialTab: SettingsTab = .general
    ) {
        self.configStore = configStore
        self.stateManager = stateManager
        self.host = host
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
    }

    var selectedState: StateConfig? {
        config.state(for: selectedStateId)
    }

    func syncFromStore() {
        lastError = configStore.lastError
        lastWarning = configStore.lastWarning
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
        config = updated
        configStore.save(updated)
        lastError = configStore.lastError
        lastWarning = configStore.lastWarning
    }

    func commitDebounced(_ mutate: (inout AppConfig) -> Void) {
        var updated = config
        mutate(&updated)
        config = updated
        configStore.applyAndScheduleSave(updated)
        lastWarning = configStore.lastWarning
    }

    func refreshSystemStatus() {
        launchAtLoginStatus = LaunchAtLogin.status
        isAccessibilityTrusted = SystemDiagnostics.isAccessibilityTrusted
        controlStripMode = SystemDiagnostics.controlStripMode
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        switch LaunchAtLogin.setEnabled(enabled) {
        case .success(let status):
            launchAtLoginStatus = status
            launchAtLoginError = nil
        case .failure(let error):
            launchAtLoginStatus = LaunchAtLogin.status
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
}
