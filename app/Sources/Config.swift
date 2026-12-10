// Typed Codable configuration schema, extensible JSONValue, color parsing, and default config.

import AppKit

enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var doubleValue: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    var intValue: Int? {
        if case .number(let n) = self { return Int(n) }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .number(let n): try container.encode(n)
        case .bool(let b): try container.encode(b)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        case .null: try container.encodeNil()
        }
    }
}

struct ActionConfig: Codable, Equatable, Sendable {
    var action: String
    var state: String?
    var keyCode: Int?
    var modifiers: [String]?
    var key: String?
    var app: String?
    var url: String?
    var command: String?

    init(
        action: String,
        state: String? = nil,
        keyCode: Int? = nil,
        modifiers: [String]? = nil,
        key: String? = nil,
        app: String? = nil,
        url: String? = nil,
        command: String? = nil
    ) {
        self.action = action
        self.state = state
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
        self.app = app
        self.url = url
        self.command = command
    }
}

struct ItemConfig: Codable, Equatable, Sendable {
    var type: String
    var id: String?
    var width: Double?
    var color: String?
    var background: String?
    var options: [String: JSONValue]?
    var onTap: ActionConfig?
    var onLongPress: ActionConfig?

    init(
        type: String,
        id: String? = nil,
        width: Double? = nil,
        color: String? = nil,
        background: String? = nil,
        options: [String: JSONValue]? = nil,
        onTap: ActionConfig? = nil,
        onLongPress: ActionConfig? = nil
    ) {
        self.type = type
        self.id = id
        self.width = width
        self.color = color
        self.background = background
        self.options = options
        self.onTap = onTap
        self.onLongPress = onLongPress
    }

    func optionString(_ key: String) -> String? { options?[key]?.stringValue }
    func optionBool(_ key: String) -> Bool? { options?[key]?.boolValue }
    func optionDouble(_ key: String) -> Double? { options?[key]?.doubleValue }
    func optionInt(_ key: String) -> Int? { options?[key]?.intValue }
}

struct StateConfig: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var native: Bool?
    var items: [ItemConfig]?

    var isNative: Bool { native ?? false }
    var resolvedItems: [ItemConfig] { items ?? [] }

    init(id: String, name: String, native: Bool? = nil, items: [ItemConfig]? = nil) {
        self.id = id
        self.name = name
        self.native = native
        self.items = items
    }
}

struct PixelShiftConfig: Codable, Equatable, Sendable {
    var enabled: Bool
    var intervalSeconds: Double
}

struct IdleDimConfig: Codable, Equatable, Sendable {
    var enabled: Bool
    var timeoutSeconds: Double
    var dimAlpha: Double

    static let `default` = IdleDimConfig(enabled: true, timeoutSeconds: 25, dimAlpha: 0.45)
}

struct ThemeConfig: Codable, Equatable, Sendable {
    var pillHeight: Double?
    var cornerRadius: Double?
    var foregroundAlpha: Double?
    var pillBackgroundAlpha: Double?
    var iconSize: Double?
    var minButtonWidth: Double?
    var itemSpacing: Double?

    static let `default` = ThemeConfig(
        pillHeight: 28,
        cornerRadius: 6,
        foregroundAlpha: 0.86,
        pillBackgroundAlpha: 0.13,
        iconSize: 16,
        minButtonWidth: 46,
        itemSpacing: 6
    )
}

struct AppRuleConfig: Codable, Equatable, Sendable {
    var bundleId: String?
    var appName: String?
    var state: String
}

struct ModifierPeekConfig: Codable, Equatable, Sendable {
    var modifier: String
    var state: String
}

struct TriggersConfig: Codable, Equatable, Sendable {
    var appRules: [AppRuleConfig]?
    var modifierPeeks: [ModifierPeekConfig]?
}

enum ManualOverrideMode: String, Codable, Equatable, Sendable {
    case untilAppChange
    case sticky
}

struct AppConfig: Codable, Equatable, Sendable {
    var version: Int
    var defaultState: String
    var manualOverrideMode: ManualOverrideMode?
    var pixelShift: PixelShiftConfig?
    var idleDim: IdleDimConfig?
    var theme: ThemeConfig?
    var triggers: TriggersConfig?
    var states: [StateConfig]

    var resolvedOverrideMode: ManualOverrideMode {
        manualOverrideMode ?? .untilAppChange
    }

    var resolvedIdleDim: IdleDimConfig {
        idleDim ?? .default
    }

    var resolvedTheme: ThemeConfig {
        theme ?? .default
    }

    func state(for id: String) -> StateConfig? {
        states.first { $0.id == id }
    }

    func hasExactNativeRule(for bundleId: String) -> Bool {
        guard let rules = triggers?.appRules else { return false }
        return rules.contains { rule in
            rule.bundleId == bundleId && state(for: rule.state)?.isNative == true
        }
    }

    func withToggledNativeRule(for bundleId: String) -> AppConfig? {
        guard let nativeState = states.first(where: { $0.isNative }) else { return nil }
        var rules = triggers?.appRules ?? []
        if hasExactNativeRule(for: bundleId) {
            rules.removeAll { rule in
                rule.bundleId == bundleId && state(for: rule.state)?.isNative == true
            }
        } else {
            rules.insert(AppRuleConfig(bundleId: bundleId, appName: nil, state: nativeState.id), at: 0)
        }
        let updatedTriggers = TriggersConfig(
            appRules: rules,
            modifierPeeks: triggers?.modifierPeeks
        )
        return AppConfig(
            version: version,
            defaultState: defaultState,
            manualOverrideMode: manualOverrideMode,
            pixelShift: pixelShift,
            idleDim: idleDim,
            theme: theme,
            triggers: updatedTriggers,
            states: states
        )
    }

    mutating func addState(_ state: StateConfig) {
        states.append(state)
    }

    @discardableResult
    mutating func duplicateState(id: String) -> StateConfig? {
        guard let sourceIndex = states.firstIndex(where: { $0.id == id }) else { return nil }
        let source = states[sourceIndex]
        let existingIds = Set(states.map(\.id))

        var candidateId = "\(id)-copy"
        var suffix = 2
        while existingIds.contains(candidateId) {
            candidateId = "\(id)-copy-\(suffix)"
            suffix += 1
        }

        let copy = StateConfig(
            id: candidateId,
            name: "\(source.name) Copy",
            native: source.native,
            items: source.items
        )
        states.insert(copy, at: sourceIndex + 1)
        return copy
    }

    @discardableResult
    mutating func deleteState(id: String) -> Bool {
        guard states.count > 1,
              let index = states.firstIndex(where: { $0.id == id }) else {
            return false
        }
        states.remove(at: index)
        if defaultState == id {
            defaultState = states.first(where: { !$0.isNative })?.id ?? states[0].id
        }
        return true
    }

    @discardableResult
    mutating func renameStateId(from oldId: String, to newId: String) -> Bool {
        let trimmed = newId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = states.firstIndex(where: { $0.id == oldId }) else {
            return false
        }
        if trimmed == oldId {
            return true
        }
        guard !states.contains(where: { $0.id == trimmed }) else {
            return false
        }

        states[index].id = trimmed
        if defaultState == oldId {
            defaultState = trimmed
        }

        if var appRules = triggers?.appRules {
            for i in appRules.indices where appRules[i].state == oldId {
                appRules[i].state = trimmed
            }
            triggers?.appRules = appRules
        }

        if var peeks = triggers?.modifierPeeks {
            for i in peeks.indices where peeks[i].state == oldId {
                peeks[i].state = trimmed
            }
            triggers?.modifierPeeks = peeks
        }

        for sIdx in states.indices {
            guard var items = states[sIdx].items else { continue }
            for iIdx in items.indices {
                if items[iIdx].type == "stateButton",
                   items[iIdx].optionString("target") == oldId {
                    var opts = items[iIdx].options ?? [:]
                    opts["target"] = .string(trimmed)
                    items[iIdx].options = opts
                }
                if items[iIdx].onTap?.action == "switchState",
                   items[iIdx].onTap?.state == oldId {
                    items[iIdx].onTap?.state = trimmed
                }
                if items[iIdx].onLongPress?.action == "switchState",
                   items[iIdx].onLongPress?.state == oldId {
                    items[iIdx].onLongPress?.state = trimmed
                }
            }
            states[sIdx].items = items
        }

        return true
    }

    mutating func addItem(_ item: ItemConfig, toState stateId: String, at index: Int? = nil) {
        guard let sIdx = states.firstIndex(where: { $0.id == stateId }) else { return }
        var items = states[sIdx].items ?? []
        if let index {
            let clamped = max(0, min(index, items.count))
            items.insert(item, at: clamped)
        } else {
            items.append(item)
        }
        states[sIdx].items = items
    }

    mutating func removeItem(inState stateId: String, at index: Int) {
        guard let sIdx = states.firstIndex(where: { $0.id == stateId }),
              var items = states[sIdx].items,
              items.indices.contains(index) else {
            return
        }
        items.remove(at: index)
        states[sIdx].items = items
    }

    mutating func moveItem(inState stateId: String, from sourceIndex: Int, to destinationIndex: Int) {
        guard let sIdx = states.firstIndex(where: { $0.id == stateId }),
              var items = states[sIdx].items,
              items.indices.contains(sourceIndex) else {
            return
        }
        let item = items.remove(at: sourceIndex)
        let clamped = max(0, min(destinationIndex, items.count))
        items.insert(item, at: clamped)
        states[sIdx].items = items
    }

    mutating func updateItem(inState stateId: String, at index: Int, _ transform: (inout ItemConfig) -> Void) {
        guard let sIdx = states.firstIndex(where: { $0.id == stateId }),
              var items = states[sIdx].items,
              items.indices.contains(index) else {
            return
        }
        transform(&items[index])
        states[sIdx].items = items
    }

    static let `default` = AppConfig(
        version: 1,
        defaultState: "main",
        manualOverrideMode: .untilAppChange,
        pixelShift: PixelShiftConfig(enabled: true, intervalSeconds: 90),
        idleDim: .default,
        theme: .default,
        triggers: TriggersConfig(
            appRules: [
                AppRuleConfig(bundleId: "com.apple.dt.Xcode", appName: nil, state: "native"),
                AppRuleConfig(bundleId: "com.apple.screenshot.launcher", appName: nil, state: "native"),
                AppRuleConfig(bundleId: "com.apple.screencaptureui", appName: nil, state: "native"),
            ],
            modifierPeeks: [
                ModifierPeekConfig(modifier: "option", state: "controls")
            ]
        ),
        states: [
            StateConfig(
                id: "main",
                name: "Main",
                native: false,
                items: [
                    ItemConfig(type: "brightness", options: ["style": .string("expand")]),
                    ItemConfig(
                        type: "button",
                        options: ["symbol": .string("rectangle.3.group")],
                        onTap: ActionConfig(action: "launchApp", app: "/System/Applications/Mission Control.app")
                    ),
                    ItemConfig(
                        type: "button",
                        options: ["symbol": .string("square.grid.2x2")],
                        onTap: ActionConfig(action: "launchApp", app: "/System/Applications/Apps.app")
                    ),
                    ItemConfig(type: "kbBrightness", options: ["style": .string("expand")]),
                    ItemConfig(type: "flexibleSpace"),
                    ItemConfig(type: "media", options: ["style": .string("grouped")]),
                    ItemConfig(type: "flexibleSpace"),
                    ItemConfig(type: "volume", options: ["style": .string("expand")]),
                    ItemConfig(type: "battery", options: ["onlyOnBattery": .bool(false)]),
                    ItemConfig(type: "clock", options: ["format": .string("HH:mm")]),
                ]
            ),
            StateConfig(
                id: "controls",
                name: "Quick Tools",
                items: [
                    ItemConfig(type: "audioOutput", options: [
                        "shortName": .bool(true),
                        "maxWidth": .number(130)
                    ]),
                    ItemConfig(type: "micMute", options: [
                        "showLabel": .bool(false)
                    ]),
                    ItemConfig(type: "pomodoro", options: [
                        "workMinutes": .number(25),
                        "shortBreakMinutes": .number(5)
                    ]),
                    ItemConfig(type: "flexibleSpace"),
                    ItemConfig(type: "nowPlaying", options: [
                        "showArtist": .bool(true),
                        "maxWidth": .number(200)
                    ]),
                    ItemConfig(type: "flexibleSpace"),
                    ItemConfig(
                        type: "button",
                        options: ["symbol": .string("lock.fill"), "minWidth": .number(48)],
                        onTap: ActionConfig(action: "lockScreen")
                    ),
                    ItemConfig(
                        type: "stateButton",
                        options: [
                            "label": .string("Stock"),
                            "target": .string("native")
                        ],
                        onTap: ActionConfig(action: "toggleNative")
                    ),
                ]
            ),
            StateConfig(
                id: "native",
                name: "Native (Stock)",
                native: true,
                items: nil
            ),
        ]
    )
}

extension NSColor {
    static func fromConfig(_ spec: String?) -> NSColor? {
        guard let raw = spec?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }

        if raw.hasPrefix("#") {
            let hex = String(raw.dropFirst())
            guard hex.count == 6 || hex.count == 8, let value = UInt64(hex, radix: 16) else {
                return nil
            }
            if hex.count == 6 {
                let r = CGFloat((value >> 16) & 0xFF) / 255.0
                let g = CGFloat((value >> 8) & 0xFF) / 255.0
                let b = CGFloat(value & 0xFF) / 255.0
                return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
            } else {
                let r = CGFloat((value >> 24) & 0xFF) / 255.0
                let g = CGFloat((value >> 16) & 0xFF) / 255.0
                let b = CGFloat((value >> 8) & 0xFF) / 255.0
                let a = CGFloat(value & 0xFF) / 255.0
                return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
            }
        }

        switch raw.lowercased() {
        case "teal": return .systemTeal
        case "red": return .systemRed
        case "green": return .systemGreen
        case "blue": return .systemBlue
        case "orange": return .systemOrange
        case "yellow": return .systemYellow
        case "pink": return .systemPink
        case "purple": return .systemPurple
        case "indigo": return .systemIndigo
        case "mint": return .systemMint
        case "cyan": return .systemCyan
        case "white": return .white
        case "black": return .black
        case "gray", "grey": return .systemGray
        case "clear": return .clear
        default: return nil
        }
    }
}
