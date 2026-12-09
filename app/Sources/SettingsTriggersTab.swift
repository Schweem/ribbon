// Rules & Triggers tab: ordered App Focus Rules and Modifier Peeks.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsTriggersTab: View {
    @ObservedObject var model: SettingsModel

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
                    ForEach(Array(appRules.enumerated()), id: \.offset) { index, rule in
                        appRuleRow(index: index, rule: rule)
                    }
                }

                HStack(spacing: 10) {
                    Menu("+ Add Running App") {
                        let apps = runningRegularApps()
                        if apps.isEmpty {
                            Text("No regular apps found")
                        } else {
                            ForEach(apps, id: \.processIdentifier) { app in
                                Button(app.localizedName ?? app.bundleIdentifier ?? "App") {
                                    addAppRule(
                                        bundleId: app.bundleIdentifier,
                                        appName: app.bundleIdentifier == nil ? app.localizedName : nil
                                    )
                                }
                            }
                        }
                    }

                    Button("Choose App…") {
                        chooseAppRule()
                    }

                    Button("+ Custom Rule") {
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
                    Button("+ Add Modifier Peek") {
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
    }

    private func appRuleRow(index: Int, rule: AppRuleConfig) -> some View {
        HStack(spacing: 8) {
            Text("#\(index + 1)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .trailing)

            TextField(
                "Bundle ID (e.g. com.apple.dt.Xcode)",
                text: Binding(
                    get: { rule.bundleId ?? "" },
                    set: { val in
                        updateAppRule(at: index) { $0.bundleId = val.isEmpty ? nil : val }
                    }
                )
            )
            .textFieldStyle(.roundedBorder)
            .font(.system(.body, design: .monospaced))

            TextField(
                "App Name (optional)",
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

    private func runningRegularApps() -> [NSRunningApplication] {
        let selfBundle = Bundle.main.bundleIdentifier
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != selfBundle }
            .sorted {
                ($0.localizedName ?? $0.bundleIdentifier ?? "")
                    .localizedCaseInsensitiveCompare($1.localizedName ?? $1.bundleIdentifier ?? "") == .orderedAscending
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
