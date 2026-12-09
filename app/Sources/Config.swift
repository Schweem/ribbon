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
    let action: String
    let state: String?
    let keyCode: Int?
    let modifiers: [String]?
    let key: String?
    let app: String?
    let url: String?
    let command: String?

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
    let type: String
    let id: String?
    let width: Double?
    let color: String?
    let background: String?
    let options: [String: JSONValue]?
    let onTap: ActionConfig?
    let onLongPress: ActionConfig?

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
    let id: String
    let name: String
    let native: Bool?
    let items: [ItemConfig]?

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
    let enabled: Bool
    let intervalSeconds: Double
}

struct IdleDimConfig: Codable, Equatable, Sendable {
    let enabled: Bool
    let timeoutSeconds: Double
    let dimAlpha: Double

    static let `default` = IdleDimConfig(enabled: true, timeoutSeconds: 25, dimAlpha: 0.45)
}

struct ThemeConfig: Codable, Equatable, Sendable {
    let pillHeight: Double?
    let cornerRadius: Double?
    let foregroundAlpha: Double?
    let pillBackgroundAlpha: Double?
    let iconSize: Double?
    let minButtonWidth: Double?
    let itemSpacing: Double?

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
    let bundleId: String?
    let appName: String?
    let state: String
}

struct ModifierPeekConfig: Codable, Equatable, Sendable {
    let modifier: String
    let state: String
}

struct TriggersConfig: Codable, Equatable, Sendable {
    let appRules: [AppRuleConfig]?
    let modifierPeeks: [ModifierPeekConfig]?
}

enum ManualOverrideMode: String, Codable, Equatable, Sendable {
    case untilAppChange
    case sticky
}

struct AppConfig: Codable, Equatable, Sendable {
    let version: Int
    let defaultState: String
    let manualOverrideMode: ManualOverrideMode?
    let pixelShift: PixelShiftConfig?
    let idleDim: IdleDimConfig?
    let theme: ThemeConfig?
    let triggers: TriggersConfig?
    let states: [StateConfig]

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
                name: "System Controls",
                items: [
                    ItemConfig(type: "brightness", width: 170, options: [
                        "style": .string("bar"),
                        "showPercent": .bool(true)
                    ]),
                    ItemConfig(type: "spacer", width: 10),
                    ItemConfig(type: "kbBrightness", width: 170, options: [
                        "style": .string("bar"),
                        "showPercent": .bool(true)
                    ]),
                    ItemConfig(type: "spacer", width: 10),
                    ItemConfig(type: "volume", width: 170, options: [
                        "style": .string("bar"),
                        "showPercent": .bool(true)
                    ]),
                    ItemConfig(type: "flexibleSpace"),
                    ItemConfig(
                        type: "button",
                        options: ["symbol": .string("lock.fill"), "minWidth": .number(54)],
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
