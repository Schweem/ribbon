// Launch at Login (SMAppService) and System Diagnostics (Accessibility, Control Strip).

import AppKit
import ApplicationServices
import ServiceManagement

@MainActor
enum LaunchAtLogin {
    enum Status: Equatable, Sendable {
        case enabled
        case notRegistered
        case requiresApproval
        case notFound

        var displayLabel: String {
            switch self {
            case .enabled: return "Enabled"
            case .notRegistered: return "Not Enabled"
            case .requiresApproval: return "Requires Approval in System Settings"
            case .notFound: return "Unavailable"
            }
        }
    }

    static var status: Status {
        switch SMAppService.mainApp.status {
        case .enabled:
            return .enabled
        case .notRegistered:
            return .notRegistered
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .notFound
        @unknown default:
            return .notFound
        }
    }

    static var isEnabled: Bool {
        status == .enabled
    }

    static var isInstalledInApplications: Bool {
        let path = Bundle.main.bundlePath
        let userApps = (("~/Applications/" as NSString).expandingTildeInPath)
        return path.hasPrefix("/Applications/") || path.hasPrefix(userApps)
    }

    static func setEnabled(_ enabled: Bool) -> Result<Status, Error> {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status != .notRegistered {
                    try SMAppService.mainApp.unregister()
                }
            }
            return .success(status)
        } catch {
            return .failure(error)
        }
    }

    static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

@MainActor
enum SystemDiagnostics {
    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    static var controlStripMode: String? {
        UserDefaults(suiteName: "com.apple.touchbar.agent")?.string(forKey: "PresentationModeGlobal")
    }

    static var isControlStripVisible: Bool {
        guard let mode = controlStripMode else { return false }
        return mode == "appWithControlStrip" || mode == "fullControlStrip"
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
