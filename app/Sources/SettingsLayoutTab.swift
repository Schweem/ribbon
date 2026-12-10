// States & Layout Visual Editor tab: state sidebar, OLED strip preview, metadata-driven widget inspector, and action editor.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

private extension View {
    @ViewBuilder
    func onValueChange<V: Equatable>(of value: V, perform action: @escaping (V) -> Void) -> some View {
        if #available(macOS 14.0, *) {
            onChange(of: value) { _, newValue in
                action(newValue)
            }
        } else {
            onChange(of: value, perform: action)
        }
    }
}

@MainActor
private final class LayoutTabUIState: ObservableObject {
    @Published var idDraft: String = ""
    @Published var idRenameError: String?
    @Published var showDeleteDefaultConfirm = false
}

struct SettingsLayoutTab: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var ui = LayoutTabUIState()

    var body: some View {
        HSplitView {
            stateSidebar
                .frame(minWidth: 195, idealWidth: 215, maxWidth: 260)

            stateEditor
                .frame(minWidth: 540, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            ui.idDraft = model.selectedStateId
            ui.idRenameError = nil
        }
        .onValueChange(of: model.selectedStateId) { newValue in
            ui.idDraft = newValue
            ui.idRenameError = nil
        }
    }

    // MARK: - Left Sidebar (States)

    private var stateSidebar: some View {
        VStack(spacing: 0) {
            List(model.config.states, id: \.id, selection: Binding<String?>(
                get: { model.selectedStateId },
                set: { newId in
                    if let newId {
                        model.selectedStateId = newId
                        model.selectedItemIndex = nil
                    }
                }
            )) { state in
                let isSelected = state.id == model.selectedStateId
                let isLive = state.id == model.activeStateId
                let isDefault = state.id == model.config.defaultState

                HStack(spacing: 8) {
                    Circle()
                        .fill(isLive ? Color.green : Color.clear)
                        .frame(width: 7, height: 7)
                        .help(isLive ? "Currently active on Touch Bar" : "")

                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.name)
                            .fontWeight(.medium)
                            .lineLimit(1)
                        Text(state.id)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(isSelected ? Color.primary.opacity(0.75) : Color.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if isDefault {
                        stateBadge("Default", tint: .blue, isSelected: isSelected)
                    } else if state.isNative {
                        stateBadge("Native", tint: .secondary, isSelected: isSelected)
                    }
                }
                .padding(.vertical, 3)
                .tag(state.id)
            }
            .listStyle(.sidebar)

            Divider()

            HStack(spacing: 10) {
                Button {
                    addNewState()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("Add State")

                Button {
                    duplicateSelectedState()
                } label: {
                    Image(systemName: "plus.square.on.square")
                }
                .buttonStyle(.borderless)
                .disabled(model.selectedState == nil)
                .help("Duplicate State")

                Spacer()

                Button(role: .destructive) {
                    if model.selectedStateId == model.config.defaultState {
                        ui.showDeleteDefaultConfirm = true
                    } else {
                        deleteSelectedState()
                    }
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .disabled(model.config.states.count <= 1 || model.selectedState == nil)
                .help("Delete State")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .confirmationDialog(
            "Delete Default State?",
            isPresented: $ui.showDeleteDefaultConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete State", role: .destructive) {
                deleteSelectedState()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deleting the default state will automatically reassign the default to another state.")
        }
    }

    private func stateBadge(_ text: String, tint: Color, isSelected: Bool) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: model.cornerMetrics.radius(8), style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.22) : tint.opacity(0.14))
            )
            .foregroundStyle(isSelected ? Color.white : tint)
    }

    // MARK: - Right Area (State Editor)

    @ViewBuilder
    private var stateEditor: some View {
        if let state = model.selectedState {
            VStack(spacing: 0) {
                stateHeaderBar(state: state)
                Divider()

                if state.isNative {
                    nativeStatePlaceholder(state: state)
                } else {
                    TouchBarStripPreview(model: model, state: state)
                    Divider()
                    stripToolbar(state: state)
                    Divider()
                    selectedItemInspector(state: state)
                }
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "rectangle.split.3x1")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("Select a state from the sidebar.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func stateHeaderBar(state: StateConfig) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Text("Name")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    TextField(
                        "State Name",
                        text: Binding(
                            get: { state.name },
                            set: { newName in
                                model.commitDebounced { cfg in
                                    guard let idx = cfg.states.firstIndex(where: { $0.id == state.id }) else { return }
                                    cfg.states[idx].name = newName
                                }
                            }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                }

                HStack(spacing: 6) {
                    Text("ID")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    TextField("state-id", text: $ui.idDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.callout, design: .monospaced))
                        .frame(width: 120)
                        .onSubmit { commitStateIdRename(from: state.id) }
                    if ui.idDraft != state.id {
                        Button("Apply") {
                            commitStateIdRename(from: state.id)
                        }
                        .controlSize(.small)
                    }
                }

                Spacer(minLength: 8)

                Button {
                    model.previewSelectedStateOnBar()
                } label: {
                    if model.activeStateId == state.id {
                        Label("Active on Bar", systemImage: "checkmark.circle.fill")
                    } else {
                        Label("Preview on Bar", systemImage: "play.rectangle")
                    }
                }
                .disabled(model.activeStateId == state.id)
            }

            HStack(spacing: 12) {
                Toggle(
                    "Native (macOS Stock Touch Bar)",
                    isOn: Binding(
                        get: { state.isNative },
                        set: { isNative in
                            model.commitImmediate { cfg in
                                guard let idx = cfg.states.firstIndex(where: { $0.id == state.id }) else { return }
                                cfg.states[idx].native = isNative
                                if !isNative && cfg.states[idx].items == nil {
                                    cfg.states[idx].items = []
                                }
                            }
                            if isNative {
                                model.selectedItemIndex = nil
                            }
                        }
                    )
                )
                .controlSize(.small)

                if let idRenameError = ui.idRenameError {
                    Text(idRenameError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.quaternary.opacity(0.2))
    }

    private func nativeStatePlaceholder(state: StateConfig) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "macwindow")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("Native (Stock) Touch Bar State")
                .font(.headline)
            Text("When this state is active, TouchBar Canvas dismisses its custom bar and hands control back to macOS stock Touch Bar and Control Strip.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button("Switch to Custom Layout") {
                model.commitImmediate { cfg in
                    guard let idx = cfg.states.firstIndex(where: { $0.id == state.id }) else { return }
                    cfg.states[idx].native = false
                    if cfg.states[idx].items == nil {
                        cfg.states[idx].items = []
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func stripToolbar(state: StateConfig) -> some View {
        let items = state.resolvedItems
        let selectedIdx = model.selectedItemIndex
        let canEdit = selectedIdx.map { items.indices.contains($0) } ?? false

        return HStack(spacing: 8) {
            Menu {
                ForEach(WidgetCatalog.grouped) { group in
                    Section(group.category.displayName) {
                        ForEach(group.descriptors) { descriptor in
                            Button {
                                insertWidget(descriptor.defaultItem, inState: state.id)
                            } label: {
                                Label(descriptor.displayName, systemImage: descriptor.symbol)
                            }
                        }
                    }
                }
            } label: {
                Label("Add Widget", systemImage: "plus")
            }
            .fixedSize()

            Divider()
                .frame(height: 16)

            Button {
                guard let idx = selectedIdx, idx > 0 else { return }
                model.commitImmediate { $0.moveItem(inState: state.id, from: idx, to: idx - 1) }
                model.selectedItemIndex = idx - 1
            } label: {
                Image(systemName: "arrow.left")
            }
            .disabled(!canEdit || (selectedIdx ?? 0) <= 0)
            .help("Move Left")

            Button {
                guard let idx = selectedIdx, idx < items.count - 1 else { return }
                model.commitImmediate { $0.moveItem(inState: state.id, from: idx, to: idx + 1) }
                model.selectedItemIndex = idx + 1
            } label: {
                Image(systemName: "arrow.right")
            }
            .disabled(!canEdit || (selectedIdx ?? items.count) >= items.count - 1)
            .help("Move Right")

            Button {
                guard let idx = selectedIdx, items.indices.contains(idx) else { return }
                let copy = items[idx]
                model.commitImmediate { $0.addItem(copy, toState: state.id, at: idx + 1) }
                model.selectedItemIndex = idx + 1
            } label: {
                Image(systemName: "plus.square.on.square")
            }
            .disabled(!canEdit)
            .help("Duplicate Selected Widget")

            Button(role: .destructive) {
                guard let idx = selectedIdx, items.indices.contains(idx) else { return }
                model.commitImmediate { $0.removeItem(inState: state.id, at: idx) }
                let newCount = items.count - 1
                if newCount <= 0 {
                    model.selectedItemIndex = nil
                } else {
                    model.selectedItemIndex = min(idx, newCount - 1)
                }
            } label: {
                Image(systemName: "trash")
            }
            .disabled(!canEdit)
            .help("Delete Selected Widget")

            Spacer()

            if let idx = selectedIdx, items.indices.contains(idx) {
                Text("Item \(idx + 1) of \(items.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                Text("\(items.count) item\(items.count == 1 ? "" : "s")")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func selectedItemInspector(state: StateConfig) -> some View {
        let items = state.resolvedItems
        if let idx = model.selectedItemIndex, items.indices.contains(idx) {
            WidgetItemInspector(
                model: model,
                stateId: state.id,
                itemIndex: idx,
                item: items[idx]
            )
            .id("\(state.id)-\(idx)")
        } else {
            VStack(spacing: 8) {
                Image(systemName: "hand.tap")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("Select a widget in the Touch Bar preview above, or click Add Widget.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - State Mutations

    private func addNewState() {
        let existingIds = Set(model.config.states.map(\.id))
        var candidate = "custom"
        var n = 2
        while existingIds.contains(candidate) {
            candidate = "custom-\(n)"
            n += 1
        }
        let newState = StateConfig(
            id: candidate,
            name: "Custom",
            native: false,
            items: [
                ItemConfig(type: "esc", options: ["label": .string("esc")]),
                ItemConfig(type: "flexibleSpace"),
                ItemConfig(type: "clock", options: ["format": .string("HH:mm")]),
            ]
        )
        model.commitImmediate { $0.addState(newState) }
        model.selectedStateId = candidate
        model.selectedItemIndex = nil
    }

    private func duplicateSelectedState() {
        var created: StateConfig?
        model.commitImmediate { cfg in
            created = cfg.duplicateState(id: model.selectedStateId)
        }
        if let created {
            model.selectedStateId = created.id
            model.selectedItemIndex = nil
        }
    }

    private func deleteSelectedState() {
        let targetId = model.selectedStateId
        model.commitImmediate { cfg in
            cfg.deleteState(id: targetId)
        }
        model.selectedStateId = model.config.state(for: model.config.defaultState)?.id
            ?? model.config.states.first?.id
            ?? ""
        model.selectedItemIndex = nil
    }

    private func commitStateIdRename(from oldId: String) {
        let trimmed = ui.idDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            ui.idRenameError = "State ID cannot be empty."
            return
        }
        if trimmed != oldId && model.config.states.contains(where: { $0.id == trimmed }) {
            ui.idRenameError = "State ID '\(trimmed)' already exists."
            return
        }
        ui.idRenameError = nil
        model.commitImmediate { cfg in
            _ = cfg.renameStateId(from: oldId, to: trimmed)
        }
        model.selectedStateId = trimmed
    }

    private func insertWidget(_ item: ItemConfig, inState stateId: String) {
        let items = model.selectedState?.resolvedItems ?? []
        let insertAt: Int
        if let selected = model.selectedItemIndex, items.indices.contains(selected) {
            insertAt = selected + 1
        } else {
            insertAt = items.count
        }
        model.commitImmediate { $0.addItem(item, toState: stateId, at: insertAt) }
        model.selectedItemIndex = insertAt
    }
}

// MARK: - OLED Visual Touch Bar Strip Preview

private struct TouchBarStripPreview: View {
    @ObservedObject var model: SettingsModel
    let state: StateConfig

    private var theme: ThemeConfig { model.config.resolvedTheme }

    var body: some View {
        let spacing = CGFloat(theme.itemSpacing ?? ThemeConfig.default.itemSpacing ?? 6)
        let items = state.resolvedItems

        GeometryReader { geo in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: spacing) {
                    if items.isEmpty {
                        Spacer(minLength: 0)
                        Text("Empty Layout — Click Add Widget below")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.45))
                        Spacer(minLength: 0)
                    } else {
                        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                            stripItemView(item: item, isSelected: model.selectedItemIndex == index)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    model.selectedItemIndex = index
                                }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .frame(minWidth: geo.size.width, minHeight: 48, alignment: .leading)
            }
        }
        .frame(height: 48)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: model.cornerMetrics.radius(10), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: model.cornerMetrics.radius(10), style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func stripItemView(item: ItemConfig, isSelected: Bool) -> some View {
        let cornerRadius = CGFloat(theme.cornerRadius ?? ThemeConfig.default.cornerRadius ?? 6)
        let pillHeight = CGFloat(theme.pillHeight ?? ThemeConfig.default.pillHeight ?? 28)
        let bgAlpha = theme.pillBackgroundAlpha ?? ThemeConfig.default.pillBackgroundAlpha ?? 0.13
        let fgAlpha = theme.foregroundAlpha ?? ThemeConfig.default.foregroundAlpha ?? 0.86

        if item.type == "flexibleSpace" {
            HStack(spacing: 4) {
                Image(systemName: "arrow.left.and.right")
                    .font(.system(size: 10))
                Text("Flex")
                    .font(.system(size: 10))
            }
            .foregroundStyle(isSelected ? Color.accentColor : Color.white.opacity(0.45))
            .frame(minWidth: 38, maxWidth: .infinity, minHeight: pillHeight, maxHeight: pillHeight)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : Color.white.opacity(0.24),
                        style: StrokeStyle(lineWidth: isSelected ? 1.5 : 1, dash: [3, 3])
                    )
            )
        } else if item.type == "spacer" {
            let rawW = item.width ?? item.optionDouble("width") ?? 12
            let w = CGFloat(max(16, min(72, rawW)))
            Text("\(Int(rawW))")
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: w, height: pillHeight)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(isSelected ? Color.accentColor : Color.white.opacity(0.18), lineWidth: isSelected ? 2 : 1)
                )
        } else {
            let fgColor = NSColor.fromConfig(item.color).map(Color.init(nsColor:)) ?? Color.white.opacity(fgAlpha)
            let bgColor = NSColor.fromConfig(item.background).map(Color.init(nsColor:)) ?? Color.white.opacity(bgAlpha)
            let explicitWidth = item.width.map { CGFloat(max(28, min(190, $0))) }

            stripItemContent(item: item, fgColor: fgColor)
                .padding(.horizontal, 10)
                .frame(
                    minWidth: explicitWidth ?? CGFloat(theme.minButtonWidth ?? 46),
                    maxWidth: explicitWidth,
                    minHeight: pillHeight,
                    maxHeight: pillHeight
                )
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(bgColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
                )
        }
    }

    @ViewBuilder
    private func stripItemContent(item: ItemConfig, fgColor: Color) -> some View {
        let iconSize = CGFloat(min(17, max(11, item.optionDouble("iconSize") ?? theme.iconSize ?? 14)))

        if item.type == "media" && (item.optionString("style") ?? "grouped") != "compact" {
            HStack(spacing: 12) {
                Image(systemName: "backward.fill")
                Image(systemName: "play.fill")
                Image(systemName: "forward.fill")
            }
            .font(.system(size: min(iconSize, 13), weight: .medium))
            .foregroundStyle(fgColor)
        } else if ["brightness", "kbBrightness", "volume"].contains(item.type),
                  item.optionString("style") == "bar" {
            HStack(spacing: 6) {
                if let symbol = WidgetCatalog.displaySymbol(for: item) {
                    Image(systemName: symbol)
                        .font(.system(size: min(iconSize, 13), weight: .medium))
                }
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.2))
                        .frame(width: 44, height: 4)
                    Capsule()
                        .fill(fgColor)
                        .frame(width: 28, height: 4)
                }
                if item.optionBool("showPercent") == true {
                    Text("65%")
                        .font(.system(size: 10, design: .monospaced))
                }
            }
            .foregroundStyle(fgColor)
        } else {
            let symbol = WidgetCatalog.displaySymbol(for: item)
            let title = WidgetCatalog.displayTitle(for: item)

            HStack(spacing: 5) {
                if let symbol, !symbol.isEmpty {
                    Image(systemName: symbol)
                        .font(.system(size: min(iconSize, 14), weight: .medium))
                }
                if !title.isEmpty {
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(fgColor)
        }
    }
}

// MARK: - Selected Item Inspector

@MainActor
private final class InspectorUIState: ObservableObject {
    @Published var rawJSONText: String = ""
    @Published var rawJSONError: String?
    @Published var showRawJSON = false
}

private struct WidgetItemInspector: View {
    @ObservedObject var model: SettingsModel
    let stateId: String
    let itemIndex: Int
    let item: ItemConfig

    @StateObject private var ui = InspectorUIState()

    private var descriptor: WidgetDescriptor? {
        WidgetCatalog.descriptor(for: item.type)
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: descriptor?.symbol ?? "square.dashed")
                        .font(.title2)
                        .foregroundStyle(.tint)
                        .frame(width: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(descriptor?.displayName ?? item.type)
                                .font(.headline)
                            Text(item.type)
                                .font(.system(.caption, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.quaternary)
                                .clipShape(RoundedRectangle(cornerRadius: model.cornerMetrics.radius(4)))
                        }
                        if let summary = descriptor?.summary {
                            Text(summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if descriptor?.supportsWidth == true || descriptor?.supportsColor == true || descriptor?.supportsBackground == true {
                Section("Layout & Style") {
                    if descriptor?.supportsWidth ?? true {
                        Toggle(
                            "Explicit Width",
                            isOn: Binding(
                                get: { item.width != nil },
                                set: { enabled in
                                    updateItemImmediate { $0.width = enabled ? ($0.width ?? 80) : nil }
                                }
                            )
                        )
                        if let width = item.width {
                            LabeledContent("Width (pt)") {
                                HStack(spacing: 8) {
                                    TextField(
                                        "80",
                                        value: Binding(
                                            get: { width },
                                            set: { newVal in
                                                updateItemDebounced { $0.width = max(1, newVal) }
                                            }
                                        ),
                                        format: .number
                                    )
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 80)

                                    Stepper(
                                        "",
                                        value: Binding(
                                            get: { width },
                                            set: { newVal in
                                                updateItemDebounced { $0.width = max(1, newVal) }
                                            }
                                        ),
                                        in: 4...400,
                                        step: 4
                                    )
                                    .labelsHidden()
                                }
                            }
                        }
                    }

                    if descriptor?.supportsColor ?? true {
                        ColorSpecField(
                            title: "Foreground Color",
                            value: item.color ?? "",
                            onChange: { newColor in
                                updateItemDebounced { $0.color = newColor.isEmpty ? nil : newColor }
                            }
                        )
                    }

                    if descriptor?.supportsBackground ?? true {
                        ColorSpecField(
                            title: "Background Color",
                            value: item.background ?? "",
                            onChange: { newBg in
                                updateItemDebounced { $0.background = newBg.isEmpty ? nil : newBg }
                            }
                        )
                    }
                }
            }

            if let options = descriptor?.options, !options.isEmpty {
                Section("Widget Options") {
                    ForEach(options) { spec in
                        optionControl(for: spec)
                    }
                }
            }

            if descriptor?.supportsGestures ?? false {
                Section("Gestures") {
                    ActionEditorView(
                        title: "On Tap",
                        action: item.onTap,
                        states: model.config.states,
                        onChange: { newAction in
                            updateItemImmediate { $0.onTap = newAction }
                        }
                    )

                    ActionEditorView(
                        title: "On Long Press",
                        action: item.onLongPress,
                        states: model.config.states,
                        onChange: { newAction in
                            updateItemImmediate { $0.onLongPress = newAction }
                        }
                    )
                }
            }

            Section {
                DisclosureGroup("Extra / Raw JSON Options", isExpanded: $ui.showRawJSON) {
                    VStack(alignment: .leading, spacing: 8) {
                        TextEditor(text: $ui.rawJSONText)
                            .font(.system(.caption, design: .monospaced))
                            .frame(minHeight: 90, maxHeight: 160)
                            .overlay(
                                RoundedRectangle(cornerRadius: model.cornerMetrics.radius(6))
                                    .stroke(.quaternary, lineWidth: 1)
                            )

                        if let rawJSONError = ui.rawJSONError {
                            Text(rawJSONError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        HStack {
                            Button("Apply JSON") {
                                applyRawJSON()
                            }
                            Button("Reset View") {
                                syncRawJSONFromItem()
                            }
                            Spacer()
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .formStyle(.grouped)
        .onValueChange(of: ui.showRawJSON) { isExpanded in
            if isExpanded {
                syncRawJSONFromItem()
            }
        }
        .onValueChange(of: item.options) { _ in
            if ui.showRawJSON {
                syncRawJSONFromItem()
            }
        }
    }

    @ViewBuilder
    private func optionControl(for spec: WidgetOptionSpec) -> some View {
        switch spec.kind {
        case .bool:
            let defaultBool = spec.defaultValue?.boolValue ?? false
            Toggle(
                spec.label,
                isOn: Binding(
                    get: { item.optionBool(spec.key) ?? defaultBool },
                    set: { val in
                        setOption(spec.key, value: .bool(val))
                    }
                )
            )
            .help(spec.help ?? "")

        case .string(let placeholder):
            let defaultStr = spec.defaultValue?.stringValue ?? ""
            LabeledContent(spec.label) {
                TextField(
                    placeholder,
                    text: Binding(
                        get: { item.optionString(spec.key) ?? defaultStr },
                        set: { val in
                            setOptionDebounced(spec.key, value: val.isEmpty ? nil : .string(val))
                        }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
            }
            .help(spec.help ?? "")

        case .symbol:
            let current = item.optionString(spec.key) ?? ""
            LabeledContent(spec.label) {
                HStack(spacing: 8) {
                    if !current.isEmpty {
                        Image(systemName: current)
                            .frame(width: 20)
                    }
                    TextField(
                        "e.g. star.fill",
                        text: Binding(
                            get: { current },
                            set: { val in
                                setOptionDebounced(spec.key, value: val.isEmpty ? nil : .string(val))
                            }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 200)
                }
            }

        case .number(let minVal, let maxVal, let step, let unit):
            let current = item.optionDouble(spec.key) ?? spec.defaultValue?.doubleValue ?? minVal
            LabeledContent(spec.label) {
                HStack(spacing: 8) {
                    TextField(
                        "",
                        value: Binding(
                            get: { current },
                            set: { val in
                                setOptionDebounced(spec.key, value: .number(min(max(val, minVal), maxVal)))
                            }
                        ),
                        format: .number
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 72)

                    Stepper(
                        "",
                        value: Binding(
                            get: { current },
                            set: { val in
                                setOptionDebounced(spec.key, value: .number(min(max(val, minVal), maxVal)))
                            }
                        ),
                        in: minVal...maxVal,
                        step: step
                    )
                    .labelsHidden()

                    if let unit {
                        Text(unit)
                            .foregroundStyle(.secondary)
                    }
                }
            }

        case .enumeration(let options):
            let defaultVal = spec.defaultValue?.stringValue ?? options.first?.value ?? ""
            let current = item.optionString(spec.key) ?? defaultVal
            Picker(
                spec.label,
                selection: Binding(
                    get: { current },
                    set: { val in
                        setOption(spec.key, value: val.isEmpty ? nil : .string(val))
                    }
                )
            ) {
                ForEach(options, id: \.value) { opt in
                    Text(opt.label).tag(opt.value)
                }
            }
            .help(spec.help ?? "")

        case .stateId:
            let current = item.optionString(spec.key) ?? ""
            Picker(
                spec.label,
                selection: Binding(
                    get: { current },
                    set: { val in
                        setOption(spec.key, value: val.isEmpty ? nil : .string(val))
                    }
                )
            ) {
                Text("None").tag("")
                ForEach(model.config.states, id: \.id) { state in
                    Text("\(state.name) (\(state.id))").tag(state.id)
                }
            }

        case .filePath:
            let current = item.optionString(spec.key) ?? ""
            LabeledContent(spec.label) {
                HStack(spacing: 6) {
                    TextField(
                        "/path/to/file.json",
                        text: Binding(
                            get: { current },
                            set: { val in
                                setOptionDebounced(spec.key, value: val.isEmpty ? nil : .string(val))
                            }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: 230)

                    Button("Browse…") {
                        let panel = NSOpenPanel()
                        panel.allowsMultipleSelection = false
                        panel.canChooseDirectories = false
                        if panel.runModal() == .OK, let url = panel.url {
                            setOption(spec.key, value: .string(url.path))
                        }
                    }
                }
            }
            .help(spec.help ?? "")
        }
    }

    private func setOption(_ key: String, value: JSONValue?) {
        updateItemImmediate { item in
            var opts = item.options ?? [:]
            opts[key] = value
            item.options = opts.isEmpty ? nil : opts
        }
    }

    private func setOptionDebounced(_ key: String, value: JSONValue?) {
        updateItemDebounced { item in
            var opts = item.options ?? [:]
            opts[key] = value
            item.options = opts.isEmpty ? nil : opts
        }
    }

    private func updateItemImmediate(_ mutate: @escaping (inout ItemConfig) -> Void) {
        model.commitImmediate { cfg in
            cfg.updateItem(inState: stateId, at: itemIndex, mutate)
        }
    }

    private func updateItemDebounced(_ mutate: @escaping (inout ItemConfig) -> Void) {
        model.commitDebounced { cfg in
            cfg.updateItem(inState: stateId, at: itemIndex, mutate)
        }
    }

    private func syncRawJSONFromItem() {
        ui.rawJSONError = nil
        let opts = item.options ?? [:]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(opts), let str = String(data: data, encoding: .utf8) {
            ui.rawJSONText = str
        } else {
            ui.rawJSONText = "{}"
        }
    }

    private func applyRawJSON() {
        let trimmed = ui.rawJSONText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "{}" {
            ui.rawJSONError = nil
            updateItemImmediate { $0.options = nil }
            return
        }
        guard let data = trimmed.data(using: .utf8) else {
            ui.rawJSONError = "Invalid UTF-8 text."
            return
        }
        do {
            let decoded = try JSONDecoder().decode([String: JSONValue].self, from: data)
            ui.rawJSONError = nil
            updateItemImmediate { $0.options = decoded.isEmpty ? nil : decoded }
        } catch {
            ui.rawJSONError = error.localizedDescription
        }
    }
}

// MARK: - Color Spec Field

private struct ColorSpecField: View {
    let title: String
    let value: String
    let onChange: (String) -> Void

    private static let presets: [(label: String, value: String)] = [
        ("Default", ""),
        ("Teal", "teal"),
        ("Green", "green"),
        ("Yellow", "yellow"),
        ("Orange", "orange"),
        ("Red", "red"),
        ("Blue", "blue"),
        ("Purple", "purple"),
        ("White", "white"),
        ("Clear", "clear"),
    ]

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                swatchView

                TextField(
                    "Default or #RRGGBB",
                    text: Binding(
                        get: { value },
                        set: { onChange($0) }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(.callout, design: .monospaced))
                .frame(width: 145)

                Menu("Presets") {
                    ForEach(Self.presets, id: \.value) { preset in
                        Button(preset.label) {
                            onChange(preset.value)
                        }
                    }
                }
                .fixedSize()
            }
        }
    }

    @ViewBuilder
    private var swatchView: some View {
        if let ns = NSColor.fromConfig(value) {
            Circle()
                .fill(Color(nsColor: ns))
                .frame(width: 14, height: 14)
                .overlay(Circle().stroke(.secondary.opacity(0.45), lineWidth: 1))
        } else {
            ZStack {
                Circle()
                    .fill(.quaternary)
                    .frame(width: 14, height: 14)
                Rectangle()
                    .fill(.secondary.opacity(0.6))
                    .frame(width: 12, height: 1)
                    .rotationEffect(.degrees(-45))
            }
            .overlay(Circle().stroke(.secondary.opacity(0.35), lineWidth: 1))
            .help("Theme Default")
        }
    }
}

// MARK: - Reusable Action Editor

private struct ActionEditorView: View {
    let title: String
    let action: ActionConfig?
    let states: [StateConfig]
    let onChange: (ActionConfig?) -> Void

    private static let actionTypes: [(value: String, label: String)] = [
        ("", "None"),
        ("switchState", "Switch State"),
        ("toggleNative", "Toggle Native Touch Bar"),
        ("keystroke", "Synthetic Keystroke"),
        ("mediaKey", "Media Key"),
        ("launchApp", "Launch App"),
        ("openURL", "Open URL"),
        ("shell", "Shell Command"),
        ("lockScreen", "Lock Screen"),
        ("reloadConfig", "Reload Config"),
    ]

    private static let mediaKeys: [(value: String, label: String)] = [
        ("play", "Play / Pause"),
        ("next", "Next Track"),
        ("prev", "Previous Track"),
        ("mute", "Mute"),
        ("volUp", "Volume Up"),
        ("volDown", "Volume Down"),
        ("brightUp", "Brightness Up"),
        ("brightDown", "Brightness Down"),
        ("kbBrightUp", "Keyboard Brightness Up"),
        ("kbBrightDown", "Keyboard Brightness Down"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(
                title,
                selection: Binding(
                    get: { action?.action ?? "" },
                    set: { newType in
                        if newType.isEmpty {
                            onChange(nil)
                        } else {
                            onChange(defaultAction(for: newType))
                        }
                    }
                )
            ) {
                ForEach(Self.actionTypes, id: \.value) { type in
                    Text(type.label).tag(type.value)
                }
            }

            if let action {
                actionDetails(for: action)
                    .padding(.leading, 16)
            }
        }
    }

    @ViewBuilder
    private func actionDetails(for action: ActionConfig) -> some View {
        switch action.action {
        case "switchState":
            Picker(
                "Target State",
                selection: Binding(
                    get: { action.state ?? states.first?.id ?? "" },
                    set: { newState in
                        var updated = action
                        updated.state = newState
                        onChange(updated)
                    }
                )
            ) {
                ForEach(states, id: \.id) { state in
                    Text("\(state.name) (\(state.id))").tag(state.id)
                }
            }

        case "keystroke":
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Key Code") {
                    TextField(
                        "53",
                        value: Binding(
                            get: { action.keyCode ?? 0 },
                            set: { val in
                                var updated = action
                                updated.keyCode = max(0, min(Int(UInt16.max), val))
                                onChange(updated)
                            }
                        ),
                        format: .number
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 80)
                }

                HStack(spacing: 12) {
                    Text("Modifiers:")
                        .foregroundStyle(.secondary)
                    modifierToggle("⌘ Cmd", key: "command", action: action)
                    modifierToggle("⇧ Shift", key: "shift", action: action)
                    modifierToggle("⌥ Opt", key: "option", action: action)
                    modifierToggle("⌃ Ctrl", key: "control", action: action)
                }
            }

        case "mediaKey":
            Picker(
                "Key",
                selection: Binding(
                    get: { action.key ?? "play" },
                    set: { val in
                        var updated = action
                        updated.key = val
                        onChange(updated)
                    }
                )
            ) {
                ForEach(Self.mediaKeys, id: \.value) { key in
                    Text(key.label).tag(key.value)
                }
            }

        case "launchApp":
            LabeledContent("App Path / Bundle ID") {
                HStack(spacing: 6) {
                    TextField(
                        "/System/Applications/Notes.app",
                        text: Binding(
                            get: { action.app ?? "" },
                            set: { val in
                                var updated = action
                                updated.app = val
                                onChange(updated)
                            }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 230)

                    Button("Choose App…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.applicationBundle]
                        panel.allowsMultipleSelection = false
                        panel.directoryURL = URL(fileURLWithPath: "/Applications")
                        if panel.runModal() == .OK, let url = panel.url {
                            var updated = action
                            updated.app = url.path
                            onChange(updated)
                        }
                    }
                }
            }

        case "openURL":
            LabeledContent("URL") {
                TextField(
                    "https://example.com",
                    text: Binding(
                        get: { action.url ?? "" },
                        set: { val in
                            var updated = action
                            updated.url = val
                            onChange(updated)
                        }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
            }

        case "shell":
            LabeledContent("Command") {
                TextField(
                    "open -a Terminal",
                    text: Binding(
                        get: { action.command ?? "" },
                        set: { val in
                            var updated = action
                            updated.command = val
                            onChange(updated)
                        }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(.callout, design: .monospaced))
                .frame(maxWidth: 260)
            }

        default:
            EmptyView()
        }
    }

    private func modifierToggle(_ label: String, key: String, action: ActionConfig) -> some View {
        let current = Set((action.modifiers ?? []).map { $0.lowercased() })
        return Toggle(
            label,
            isOn: Binding(
                get: { current.contains(key) },
                set: { enabled in
                    var mods = current
                    if enabled {
                        mods.insert(key)
                    } else {
                        mods.remove(key)
                    }
                    var updated = action
                    updated.modifiers = mods.isEmpty ? nil : Array(mods).sorted()
                    onChange(updated)
                }
            )
        )
        .toggleStyle(.checkbox)
    }

    private func defaultAction(for type: String) -> ActionConfig {
        switch type {
        case "switchState":
            return ActionConfig(action: type, state: states.first?.id)
        case "keystroke":
            return ActionConfig(action: type, keyCode: 53)
        case "mediaKey":
            return ActionConfig(action: type, key: "play")
        case "launchApp":
            return ActionConfig(action: type, app: "")
        case "openURL":
            return ActionConfig(action: type, url: "https://")
        case "shell":
            return ActionConfig(action: type, command: "")
        default:
            return ActionConfig(action: type)
        }
    }
}
