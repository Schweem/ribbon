// Rules & Triggers tab: ordered App Focus Rules and Modifier Peeks.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class TriggersTabState: ObservableObject {
    @Published var runningApps: [(pid: pid_t, name: String, bundleId: String?)] = []

    func refreshRunningApps() {
        let selfBundle = Bundle.main.bundleIdentifier
        runningApps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != selfBundle }
            .map { app in
                (
                    pid: app.processIdentifier,
                    name: app.localizedName ?? app.bundleIdentifier ?? "App",
                    bundleId: app.bundleIdentifier
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

struct SettingsTriggersTab: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var ui = TriggersTabState()

    private var appRules: [AppRuleConfig] {
        model.config.triggers?.appRules ?? []
    }

    private var modifierPeeks: [ModifierPeekConfig] {
        model.config.triggers?.modifierPeeks ?? []
    }

    private var fallbackStateId: String {
        model.config.state(for: "native")?.id
            ?? model.config.states.first?.id
            ?? model.config.defaultState
    }

    var body: some View {
        Form {
            Section {
                if appRules.isEmpty {
                    Text("No app focus rules configured. Add a rule to switch Touch Bar states automatically when an app is focused.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 8) {
                        Text("#")
                            .frame(width: 24, alignment: .trailing)
                        Text("Bundle ID")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("App Name")
                            .frame(width: 150, alignment: .leading)
                        Text("Target State")
                            .frame(width: 140, alignment: .leading)
                        Spacer()
                            .frame(width: 72)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    ForEach(Array(appRules.enumerated()), id: \.offset) { index, rule in
                        appRuleRow(index: index, rule: rule)
                    }
                }

                HStack(spacing: 10) {
                    Menu("Add Running App") {
                        if ui.runningApps.isEmpty {
                            Text("No regular apps found")
                        } else {
                            ForEach(ui.runningApps, id: \.pid) { app in
                                Button(app.name) {
                                    addAppRule(
                                        bundleId: app.bundleId,
                                        appName: app.bundleId == nil ? app.name : nil
                                    )
                                }
                            }
                        }
                        Divider()
                        Button("Refresh App List") {
                            ui.refreshRunningApps()
                        }
                    }
                    .fixedSize()

                    Button("Choose App…") {
                        chooseAppRule()
                    }

                    Button("Add Custom Rule") {
                        addAppRule(bundleId: "", appName: nil)
                    }

                    Spacer()
                }
                .padding(.top, 4)
            } header: {
                Text("App Focus Rules")
            } footer: {
                Text("Evaluated top-to-bottom; the first matching rule wins. Supports wildcard bundle IDs like com.jetbrains.*.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                if modifierPeeks.isEmpty {
                    Text("No modifier peeks configured. Hold a modifier key briefly to peek at another state.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(modifierPeeks.enumerated()), id: \.offset) { index, peek in
                        modifierPeekRow(index: index, peek: peek)
                    }
                }

                HStack {
                    Button("Add Modifier Peek") {
                        let target = model.config.states.first(where: { $0.id != model.config.defaultState })?.id
                            ?? model.config.defaultState
                        model.commitImmediate { cfg in
                            var triggers = cfg.triggers ?? TriggersConfig(appRules: nil, modifierPeeks: nil)
                            var peeks = triggers.modifierPeeks ?? []
                            peeks.append(ModifierPeekConfig(modifier: "option", state: target))
                            triggers.modifierPeeks = peeks
                            cfg.triggers = triggers
                        }
                    }
                    Spacer()
                }
                .padding(.top, 4)
            } header: {
                Text("Modifier Peeks")
            } footer: {
                Text("Requires Accessibility permission to detect modifier key holds globally.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            ui.refreshRunningApps()
        }
    }

    private func appRuleRow(index: Int, rule: AppRuleConfig) -> some View {
        HStack(spacing: 8) {
            Text("\(index + 1)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .trailing)

            TextField(
                "e.g. com.apple.dt.Xcode",
                text: Binding(
                    get: { rule.bundleId ?? "" },
                    set: { val in
                        updateAppRule(at: index) { $0.bundleId = val.isEmpty ? nil : val }
                    }
                )
            )
            .textFieldStyle(.roundedBorder)
            .font(.system(.callout, design: .monospaced))

            TextField(
                "Optional",
                text: Binding(
                    get: { rule.appName ?? "" },
                    set: { val in
                        updateAppRule(at: index) { $0.appName = val.isEmpty ? nil : val }
                    }
                )
            )
            .textFieldStyle(.roundedBorder)
            .frame(width: 150)

            Picker(
                "",
                selection: Binding(
                    get: { rule.state },
                    set: { val in
                        updateAppRule(at: index) { $0.state = val }
                    }
                )
            ) {
                ForEach(model.config.states, id: \.id) { state in
                    Text(state.name).tag(state.id)
                }
            }
            .labelsHidden()
            .frame(width: 140)

            HStack(spacing: 4) {
                Button {
                    moveAppRule(from: index, to: index - 1)
                } label: {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(.borderless)
                .disabled(index == 0)
                .help("Move Up")

                Button {
                    moveAppRule(from: index, to: index + 1)
                } label: {
                    Image(systemName: "arrow.down")
                }
                .buttonStyle(.borderless)
                .disabled(index >= appRules.count - 1)
                .help("Move Down")

                Button(role: .destructive) {
                    deleteAppRule(at: index)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete Rule")
            }
            .frame(width: 72, alignment: .trailing)
        }
    }

    private func modifierPeekRow(index: Int, peek: ModifierPeekConfig) -> some View {
        HStack(spacing: 10) {
            Picker(
                "Modifier",
                selection: Binding(
                    get: { peek.modifier.lowercased() },
                    set: { val in
                        updateModifierPeek(at: index) { $0.modifier = val }
                    }
                )
            ) {
                Text("Option (⌥)").tag("option")
                Text("Control (⌃)").tag("control")
                Text("Command (⌘)").tag("command")
                Text("Shift (⇧)").tag("shift")
                Text("Fn / Globe").tag("fn")
            }
            .labelsHidden()
            .frame(width: 160)

            Image(systemName: "arrow.right")
                .foregroundStyle(.secondary)

            Picker(
                "Target State",
                selection: Binding(
                    get: { peek.state },
                    set: { val in
                        updateModifierPeek(at: index) { $0.state = val }
                    }
                )
            ) {
                ForEach(model.config.states, id: \.id) { state in
                    Text(state.name).tag(state.id)
                }
            }
            .labelsHidden()
            .frame(width: 180)

            Spacer()

            Button(role: .destructive) {
                deleteModifierPeek(at: index)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete Modifier Peek")
        }
    }

    private func chooseAppRule() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let bundle = Bundle(url: url)
        let bundleId = bundle?.bundleIdentifier
        let appName = url.deletingPathExtension().lastPathComponent
        addAppRule(bundleId: bundleId, appName: bundleId == nil ? appName : nil)
    }

    private func addAppRule(bundleId: String?, appName: String?) {
        model.commitImmediate { cfg in
            var triggers = cfg.triggers ?? TriggersConfig(appRules: nil, modifierPeeks: nil)
            var rules = triggers.appRules ?? []
            rules.append(AppRuleConfig(bundleId: bundleId, appName: appName, state: fallbackStateId))
            triggers.appRules = rules
            cfg.triggers = triggers
        }
    }

    private func updateAppRule(at index: Int, _ mutate: @escaping (inout AppRuleConfig) -> Void) {
        model.commitDebounced { cfg in
            guard var rules = cfg.triggers?.appRules, rules.indices.contains(index) else { return }
            mutate(&rules[index])
            cfg.triggers?.appRules = rules
        }
    }

    private func moveAppRule(from source: Int, to destination: Int) {
        model.commitImmediate { cfg in
            guard var rules = cfg.triggers?.appRules,
                  rules.indices.contains(source),
                  rules.indices.contains(destination) else { return }
            let item = rules.remove(at: source)
            rules.insert(item, at: destination)
            cfg.triggers?.appRules = rules
        }
    }

    private func deleteAppRule(at index: Int) {
        model.commitImmediate { cfg in
            guard var rules = cfg.triggers?.appRules, rules.indices.contains(index) else { return }
            rules.remove(at: index)
            cfg.triggers?.appRules = rules
        }
    }

    private func updateModifierPeek(at index: Int, _ mutate: @escaping (inout ModifierPeekConfig) -> Void) {
        model.commitImmediate { cfg in
            guard var peeks = cfg.triggers?.modifierPeeks, peeks.indices.contains(index) else { return }
            mutate(&peeks[index])
            cfg.triggers?.modifierPeeks = peeks
        }
    }

    private func deleteModifierPeek(at index: Int) {
        model.commitImmediate { cfg in
            guard var peeks = cfg.triggers?.modifierPeeks, peeks.indices.contains(index) else { return }
            peeks.remove(at: index)
            cfg.triggers?.modifierPeeks = peeks
        }
    }
}
