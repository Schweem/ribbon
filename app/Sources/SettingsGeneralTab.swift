// General tab: Launch at Login, Default State, Manual Override Mode, System Status, and Config File actions.

import AppKit
import SwiftUI

@MainActor
private final class GeneralTabState: ObservableObject {
    @Published var showResetConfirm = false
}

struct SettingsGeneralTab: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var ui = GeneralTabState()

    var body: some View {
        Form {
            Section("Startup") {
                Toggle(
                    "Launch TouchBar Canvas at Login",
                    isOn: Binding(
                        get: { model.launchAtLoginStatus == .enabled },
                        set: { model.setLaunchAtLogin($0) }
                    )
                )

                LabeledContent("Status") {
                    HStack(spacing: 8) {
                        Text(model.launchAtLoginStatus.displayLabel)
                            .foregroundStyle(statusColor)
                        if model.launchAtLoginStatus == .requiresApproval || model.launchAtLoginError != nil {
                            Button("Open Login Items…") {
                                LaunchAtLogin.openLoginItemsSettings()
                            }
                        }
                    }
                }

                if let error = model.launchAtLoginError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if !LaunchAtLogin.isInstalledInApplications {
                    Text("Tip: Launch at Login works best when TouchBarCanvas.app is installed in /Applications via ./scripts/install.sh.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Behavior") {
                Picker(
                    "Default State",
                    selection: Binding(
                        get: { model.config.defaultState },
                        set: { newId in
                            model.commitImmediate { $0.defaultState = newId }
                        }
                    )
                ) {
                    ForEach(model.config.states, id: \.id) { state in
                        Text("\(state.name) (\(state.id))").tag(state.id)
                    }
                }

                Picker(
                    "Manual Override Mode",
                    selection: Binding(
                        get: { model.config.resolvedOverrideMode },
                        set: { newMode in
                            model.commitImmediate { $0.manualOverrideMode = newMode }
                        }
                    )
                ) {
                    Text("Until App Change").tag(ManualOverrideMode.untilAppChange)
                    Text("Sticky").tag(ManualOverrideMode.sticky)
                }

                Text(
                    model.config.resolvedOverrideMode == .sticky
                        ? "Sticky: manual state selection stays active across app switches until cleared."
                        : "Until App Change: manual state selection automatically yields when you switch to a different app."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section("System Status") {
                LabeledContent("Accessibility Permission") {
                    HStack(spacing: 8) {
                        if model.isAccessibilityTrusted {
                            Label("Granted", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Label("Not Granted", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Button("Open Accessibility Settings…") {
                                SystemDiagnostics.openAccessibilitySettings()
                            }
                        }
                    }
                }

                if !model.isAccessibilityTrusted {
                    Text("Accessibility access is needed for the Escape key, synthetic keystrokes, and global modifier peek.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Control Strip Mode") {
                    Text(model.controlStripMode ?? "Default (Not Set)")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(SystemDiagnostics.isControlStripVisible ? Color.primary : Color.orange)
                }

                if !SystemDiagnostics.isControlStripVisible {
                    Text("Control Strip is not set to appWithControlStrip or fullControlStrip. Run ./scripts/install.sh --configure-touchbar to configure it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Configuration File") {
                LabeledContent("Path") {
                    Text(model.configStore.configURL.path)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([model.configStore.configURL])
                    }
                    Button("Open in Editor") {
                        NSWorkspace.shared.open(model.configStore.configURL)
                    }
                    Button("Reload from Disk") {
                        model.configStore.reload(force: true)
                        model.syncFromStore()
                    }
                    Spacer()
                    Button("Reset to Defaults…", role: .destructive) {
                        ui.showResetConfirm = true
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Reset Configuration to Defaults?",
            isPresented: $ui.showResetConfirm,
            titleVisibility: .visible
        ) {
            Button("Reset to Defaults", role: .destructive) {
                model.resetConfigToDefault()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will overwrite your current config.json with the bundled default Touch Bar layout and rules.")
        }
    }

    private var statusColor: Color {
        switch model.launchAtLoginStatus {
        case .enabled: return .green
        case .notRegistered: return .secondary
        case .requiresApproval: return .orange
        case .notFound: return .red
        }
    }
}
