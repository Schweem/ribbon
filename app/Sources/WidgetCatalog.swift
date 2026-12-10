// Metadata-driven catalog of built-in Touch Bar widgets for the Visual Layout Editor & Inspector.

import Foundation

enum WidgetCategory: String, CaseIterable, Identifiable, Sendable {
    case hardware
    case media
    case info
    case actions
    case telemetry
    case layout

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .hardware: return "Hardware"
        case .media: return "Media"
        case .info: return "Info & Status"
        case .actions: return "Buttons & States"
        case .telemetry: return "Telemetry"
        case .layout: return "Layout"
        }
    }
}

struct WidgetEnumOption: Equatable, Hashable, Sendable {
    let value: String
    let label: String
}

enum WidgetOptionKind: Equatable, Sendable {
    case string(placeholder: String)
    case symbol
    case bool
    case number(min: Double, max: Double, step: Double, unit: String?)
    case enumeration(options: [WidgetEnumOption])
    case stateId
    case filePath
}

struct WidgetOptionSpec: Equatable, Identifiable, Sendable {
    var id: String { key }
    let key: String
    let label: String
    let kind: WidgetOptionKind
    let defaultValue: JSONValue?
    let help: String?

    init(
        key: String,
        label: String,
        kind: WidgetOptionKind,
        defaultValue: JSONValue? = nil,
        help: String? = nil
    ) {
        self.key = key
        self.label = label
        self.kind = kind
        self.defaultValue = defaultValue
        self.help = help
    }
}

struct WidgetDescriptor: Equatable, Identifiable, Sendable {
    var id: String { type }
    let type: String
    let aliases: [String]
    let displayName: String
    let symbol: String
    let category: WidgetCategory
    let summary: String
    let supportsWidth: Bool
    let supportsColor: Bool
    let supportsBackground: Bool
    let supportsGestures: Bool
    let defaultItem: ItemConfig
    let options: [WidgetOptionSpec]
}

struct WidgetCategoryGroup: Identifiable, Sendable {
    let category: WidgetCategory
    let descriptors: [WidgetDescriptor]
    var id: WidgetCategory { category }
}

enum WidgetCatalog {
    static let grouped: [WidgetCategoryGroup] = WidgetCategory.allCases.compactMap { category in
        let items = all.filter { $0.category == category }
        return items.isEmpty ? nil : WidgetCategoryGroup(category: category, descriptors: items)
    }
    private static let sliderStyleOptions: [WidgetEnumOption] = [
        WidgetEnumOption(value: "expand", label: "Expand"),
        WidgetEnumOption(value: "pill", label: "Scrub Pill"),
        WidgetEnumOption(value: "bar", label: "Slider Bar"),
    ]

    private static let fillStyleOptions: [WidgetEnumOption] = [
        WidgetEnumOption(value: "fill", label: "Fill"),
        WidgetEnumOption(value: "line", label: "Line"),
    ]

    private static func hardwareSliderOptions(tapActionLabel: String, tapActionValue: String) -> [WidgetOptionSpec] {
        [
            WidgetOptionSpec(
                key: "style",
                label: "Style",
                kind: .enumeration(options: sliderStyleOptions),
                defaultValue: .string("expand"),
                help: "Expand shows a compact icon that opens on tap; Pill scrubs inline; Bar shows a full slider."
            ),
            WidgetOptionSpec(
                key: "expandedWidth",
                label: "Expanded Width",
                kind: .number(min: 90, max: 260, step: 4, unit: "pt"),
                defaultValue: .number(148)
            ),
            WidgetOptionSpec(
                key: "fillStyle",
                label: "Pill Fill Style",
                kind: .enumeration(options: fillStyleOptions),
                defaultValue: .string("fill")
            ),
            WidgetOptionSpec(
                key: "showBar",
                label: "Show Bar",
                kind: .bool,
                defaultValue: .bool(true)
            ),
            WidgetOptionSpec(
                key: "showPercent",
                label: "Show Percentage",
                kind: .bool,
                defaultValue: .bool(false)
            ),
            WidgetOptionSpec(
                key: "barWidth",
                label: "Bar Width",
                kind: .number(min: 36, max: 200, step: 4, unit: "pt"),
                defaultValue: .number(72)
            ),
            WidgetOptionSpec(
                key: "tapAction",
                label: "Tap Action",
                kind: .enumeration(options: [
                    WidgetEnumOption(value: "", label: "Default (Expand / None)"),
                    WidgetEnumOption(value: tapActionValue, label: tapActionLabel),
                ]),
                defaultValue: .string("")
            ),
            WidgetOptionSpec(
                key: "iconSize",
                label: "Icon Size",
                kind: .number(min: 10, max: 24, step: 1, unit: "pt"),
                defaultValue: nil
            ),
        ]
    }

    static let all: [WidgetDescriptor] = [
        WidgetDescriptor(
            type: "brightness",
            aliases: [],
            displayName: "Display Brightness",
            symbol: "sun.max.fill",
            category: .hardware,
            summary: "Adjust built-in display brightness by tapping or scrubbing.",
            supportsWidth: true,
            supportsColor: true,
            supportsBackground: true,
            supportsGestures: true,
            defaultItem: ItemConfig(type: "brightness", options: ["style": .string("expand")]),
            options: hardwareSliderOptions(tapActionLabel: "Toggle Brightness", tapActionValue: "toggle")
        ),
        WidgetDescriptor(
            type: "kbBrightness",
            aliases: [],
            displayName: "Keyboard Brightness",
            symbol: "light.max",
            category: .hardware,
            summary: "Adjust keyboard backlight intensity.",
            supportsWidth: true,
            supportsColor: true,
            supportsBackground: true,
            supportsGestures: true,
            defaultItem: ItemConfig(type: "kbBrightness", options: ["style": .string("expand")]),
            options: hardwareSliderOptions(tapActionLabel: "Toggle Backlight", tapActionValue: "toggle")
        ),
        WidgetDescriptor(
            type: "volume",
            aliases: [],
            displayName: "Volume",
            symbol: "speaker.wave.2.fill",
            category: .hardware,
            summary: "Adjust system audio output volume or mute.",
            supportsWidth: true,
            supportsColor: true,
            supportsBackground: true,
            supportsGestures: true,
            defaultItem: ItemConfig(type: "volume", options: ["style": .string("expand")]),
            options: hardwareSliderOptions(tapActionLabel: "Mute / Unmute", tapActionValue: "mute")
        ),
        WidgetDescriptor(
            type: "media",
            aliases: [],
            displayName: "Media Controls",
            symbol: "play.fill",
            category: .media,
            summary: "Previous, Play/Pause, and Next media transport buttons.",
            supportsWidth: true,
            supportsColor: true,
            supportsBackground: true,
            supportsGestures: false,
            defaultItem: ItemConfig(type: "media", options: ["style": .string("grouped")]),
            options: [
                WidgetOptionSpec(
                    key: "style",
                    label: "Style",
                    kind: .enumeration(options: [
                        WidgetEnumOption(value: "grouped", label: "Grouped Pill"),
                        WidgetEnumOption(value: "full", label: "Full (3 Separate)"),
                        WidgetEnumOption(value: "compact", label: "Compact (Play/Pause)"),
                    ]),
                    defaultValue: .string("grouped")
                ),
                WidgetOptionSpec(
                    key: "segmentWidth",
                    label: "Segment Width",
                    kind: .number(min: 24, max: 100, step: 2, unit: "pt"),
                    defaultValue: nil
                ),
                WidgetOptionSpec(
                    key: "iconSize",
                    label: "Icon Size",
                    kind: .number(min: 10, max: 24, step: 1, unit: "pt"),
                    defaultValue: nil
                ),
            ]
        ),
        WidgetDescriptor(
            type: "esc",
            aliases: [],
            displayName: "Escape Key",
            symbol: "escape",
            category: .actions,
            summary: "Synthetic Escape key press (requires Accessibility permission).",
            supportsWidth: true,
            supportsColor: true,
            supportsBackground: true,
            supportsGestures: false,
            defaultItem: ItemConfig(type: "esc", options: ["label": .string("esc")]),
            options: [
                WidgetOptionSpec(
                    key: "label",
                    label: "Label",
                    kind: .string(placeholder: "esc"),
                    defaultValue: .string("esc")
                ),
                WidgetOptionSpec(
                    key: "minWidth",
                    label: "Minimum Width",
                    kind: .number(min: 24, max: 120, step: 2, unit: "pt"),
                    defaultValue: nil
                ),
            ]
        ),
        WidgetDescriptor(
            type: "clock",
            aliases: [],
            displayName: "Clock",
            symbol: "clock.fill",
            category: .info,
            summary: "Live formatted time/date display.",
            supportsWidth: true,
            supportsColor: true,
            supportsBackground: true,
            supportsGestures: true,
            defaultItem: ItemConfig(type: "clock", options: ["format": .string("HH:mm")]),
            options: [
                WidgetOptionSpec(
                    key: "format",
                    label: "Date Format",
                    kind: .string(placeholder: "HH:mm"),
                    defaultValue: .string("HH:mm"),
                    help: "ICU date format string, e.g. HH:mm, h:mm a, EEE HH:mm."
                ),
                WidgetOptionSpec(
                    key: "fontSize",
                    label: "Font Size",
                    kind: .number(min: 10, max: 24, step: 1, unit: "pt"),
                    defaultValue: .number(17)
                ),
            ]
        ),
        WidgetDescriptor(
            type: "battery",
            aliases: [],
            displayName: "Battery",
            symbol: "battery.75percent",
            category: .info,
            summary: "Battery percentage and charging state.",
            supportsWidth: true,
            supportsColor: true,
            supportsBackground: true,
            supportsGestures: true,
            defaultItem: ItemConfig(type: "battery", options: ["onlyOnBattery": .bool(false)]),
            options: [
                WidgetOptionSpec(
                    key: "onlyOnBattery",
                    label: "Only Show on Battery",
                    kind: .bool,
                    defaultValue: .bool(false)
                ),
                WidgetOptionSpec(
                    key: "hideWhenFull",
                    label: "Hide When Full",
                    kind: .bool,
                    defaultValue: .bool(false)
                ),
            ]
        ),
        WidgetDescriptor(
            type: "button",
            aliases: [],
            displayName: "Action Button",
            symbol: "capsule.fill",
            category: .actions,
            summary: "Customizable pill button with tap and long-press actions.",
            supportsWidth: true,
            supportsColor: true,
            supportsBackground: true,
            supportsGestures: true,
            defaultItem: ItemConfig(
                type: "button",
                options: ["label": .string("Button"), "symbol": .string("star.fill")]
            ),
            options: [
                WidgetOptionSpec(
                    key: "label",
                    label: "Label",
                    kind: .string(placeholder: "Optional text"),
                    defaultValue: nil
                ),
                WidgetOptionSpec(
                    key: "symbol",
                    label: "SF Symbol",
                    kind: .symbol,
                    defaultValue: nil
                ),
                WidgetOptionSpec(
                    key: "minWidth",
                    label: "Minimum Width",
                    kind: .number(min: 24, max: 160, step: 2, unit: "pt"),
                    defaultValue: nil
                ),
                WidgetOptionSpec(
                    key: "iconSize",
                    label: "Icon Size",
                    kind: .number(min: 10, max: 24, step: 1, unit: "pt"),
                    defaultValue: nil
                ),
            ]
        ),
        WidgetDescriptor(
            type: "stateButton",
            aliases: [],
            displayName: "State Switch Button",
            symbol: "arrow.triangle.2.circlepath",
            category: .actions,
            summary: "Button that switches directly to a target Touch Bar state.",
            supportsWidth: true,
            supportsColor: true,
            supportsBackground: true,
            supportsGestures: true,
            defaultItem: ItemConfig(
                type: "stateButton",
                options: ["label": .string("Controls"), "target": .string("controls")]
            ),
            options: [
                WidgetOptionSpec(
                    key: "label",
                    label: "Label",
                    kind: .string(placeholder: "State name"),
                    defaultValue: nil
                ),
                WidgetOptionSpec(
                    key: "symbol",
                    label: "SF Symbol",
                    kind: .symbol,
                    defaultValue: nil
                ),
                WidgetOptionSpec(
                    key: "target",
                    label: "Target State",
                    kind: .stateId,
                    defaultValue: nil
                ),
                WidgetOptionSpec(
                    key: "minWidth",
                    label: "Minimum Width",
                    kind: .number(min: 24, max: 160, step: 2, unit: "pt"),
                    defaultValue: nil
                ),
                WidgetOptionSpec(
                    key: "iconSize",
                    label: "Icon Size",
                    kind: .number(min: 10, max: 24, step: 1, unit: "pt"),
                    defaultValue: nil
                ),
            ]
        ),
        WidgetDescriptor(
            type: "label",
            aliases: [],
            displayName: "Text Label",
            symbol: "textformat",
            category: .info,
            summary: "Static text and/or SF Symbol label.",
            supportsWidth: true,
            supportsColor: true,
            supportsBackground: true,
            supportsGestures: true,
            defaultItem: ItemConfig(type: "label", options: ["text": .string("Label")]),
            options: [
                WidgetOptionSpec(
                    key: "text",
                    label: "Text",
                    kind: .string(placeholder: "Label text"),
                    defaultValue: nil
                ),
                WidgetOptionSpec(
                    key: "symbol",
                    label: "SF Symbol",
                    kind: .symbol,
                    defaultValue: nil
                ),
                WidgetOptionSpec(
                    key: "fontSize",
                    label: "Font Size",
                    kind: .number(min: 10, max: 24, step: 1, unit: "pt"),
                    defaultValue: .number(13)
                ),
            ]
        ),
        WidgetDescriptor(
            type: "telemetry",
            aliases: ["meter"],
            displayName: "Telemetry Meter",
            symbol: "gauge.with.needle.fill",
            category: .telemetry,
            summary: "Displays live JSON metrics from a watched file or shell command.",
            supportsWidth: true,
            supportsColor: true,
            supportsBackground: true,
            supportsGestures: true,
            defaultItem: ItemConfig(
                type: "telemetry",
                options: [
                    "source": .string("file"),
                    "placeholder": .string("—"),
                    "barWidth": .number(44),
                ]
            ),
            options: [
                WidgetOptionSpec(
                    key: "source",
                    label: "Source",
                    kind: .enumeration(options: [
                        WidgetEnumOption(value: "file", label: "Watched JSON File"),
                        WidgetEnumOption(value: "command", label: "Shell Command"),
                        WidgetEnumOption(value: "ipc", label: "IPC Push (tbc)"),
                    ]),
                    defaultValue: .string("file")
                ),
                WidgetOptionSpec(
                    key: "key",
                    label: "IPC Key",
                    kind: .string(placeholder: "claude"),
                    defaultValue: nil,
                    help: "Channel key for tbc push <key> when source is 'ipc'."
                ),
                WidgetOptionSpec(
                    key: "path",
                    label: "File Path",
                    kind: .filePath,
                    defaultValue: nil,
                    help: "Path to a JSON file emitting TelemetryPayload."
                ),
                WidgetOptionSpec(
                    key: "command",
                    label: "Command",
                    kind: .string(placeholder: "/path/to/script.sh"),
                    defaultValue: nil,
                    help: "Executed via /bin/sh -c when Source is Shell Command."
                ),
                WidgetOptionSpec(
                    key: "intervalSeconds",
                    label: "Poll Interval",
                    kind: .number(min: 1, max: 300, step: 1, unit: "s"),
                    defaultValue: .number(15)
                ),
                WidgetOptionSpec(
                    key: "timeoutSeconds",
                    label: "Command Timeout",
                    kind: .number(min: 0.5, max: 10, step: 0.5, unit: "s"),
                    defaultValue: .number(3)
                ),
                WidgetOptionSpec(
                    key: "staleAfterSeconds",
                    label: "Stale After",
                    kind: .number(min: 5, max: 3600, step: 5, unit: "s"),
                    defaultValue: nil
                ),
                WidgetOptionSpec(
                    key: "placeholder",
                    label: "Placeholder",
                    kind: .string(placeholder: "—"),
                    defaultValue: .string("—")
                ),
                WidgetOptionSpec(
                    key: "barWidth",
                    label: "Bar Width",
                    kind: .number(min: 20, max: 140, step: 2, unit: "pt"),
                    defaultValue: .number(44)
                ),
                WidgetOptionSpec(
                    key: "autoColor",
                    label: "Auto Color",
                    kind: .enumeration(options: [
                        WidgetEnumOption(value: "", label: "None (Use Payload/Item Color)"),
                        WidgetEnumOption(value: "remaining", label: "Remaining (Green High -> Red Low)"),
                        WidgetEnumOption(value: "used", label: "Used (Green Low -> Red High)"),
                    ]),
                    defaultValue: .string("")
                ),
                WidgetOptionSpec(
                    key: "iconSize",
                    label: "Icon Size",
                    kind: .number(min: 10, max: 24, step: 1, unit: "pt"),
                    defaultValue: nil
                ),
            ]
        ),
        WidgetDescriptor(
            type: "spacer",
            aliases: [],
            displayName: "Fixed Spacer",
            symbol: "arrow.left.and.right",
            category: .layout,
            summary: "Fixed-width horizontal gap between items.",
            supportsWidth: true,
            supportsColor: false,
            supportsBackground: false,
            supportsGestures: false,
            defaultItem: ItemConfig(type: "spacer", width: 12),
            options: [
                WidgetOptionSpec(
                    key: "width",
                    label: "Option Width (Fallback)",
                    kind: .number(min: 2, max: 200, step: 2, unit: "pt"),
                    defaultValue: .number(12)
                ),
            ]
        ),
        WidgetDescriptor(
            type: "flexibleSpace",
            aliases: [],
            displayName: "Flexible Space",
            symbol: "arrow.left.and.right.square",
            category: .layout,
            summary: "Expanding spring that pushes adjacent items apart.",
            supportsWidth: false,
            supportsColor: false,
            supportsBackground: false,
            supportsGestures: false,
            defaultItem: ItemConfig(type: "flexibleSpace"),
            options: []
        ),
    ]

    static func descriptor(for type: String) -> WidgetDescriptor? {
        all.first { $0.type == type || $0.aliases.contains(type) }
    }

    static func displayTitle(for item: ItemConfig) -> String {
        switch item.type {
        case "esc":
            return item.optionString("label").flatMap { $0.isEmpty ? nil : $0 } ?? "esc"
        case "clock":
            return "12:34"
        case "battery":
            return "85%"
        case "button":
            if let label = item.optionString("label"), !label.isEmpty {
                return label
            }
            if item.optionString("symbol") != nil {
                return ""
            }
            return "Button"
        case "stateButton":
            if let label = item.optionString("label"), !label.isEmpty {
                return label
            }
            if let target = item.optionString("target"), !target.isEmpty {
                return target
            }
            return "State"
        case "label":
            if let text = item.optionString("text"), !text.isEmpty {
                return text
            }
            if item.optionString("symbol") != nil {
                return ""
            }
            return "Label"
        case "telemetry", "meter":
            if let placeholder = item.optionString("placeholder"), !placeholder.isEmpty {
                return placeholder
            }
            return "Meter"
        case "spacer":
            let w = Int(item.width ?? item.optionDouble("width") ?? 12)
            return "\(w)pt"
        case "flexibleSpace":
            return "Flex"
        case "brightness", "kbBrightness", "volume":
            if item.optionString("style") == "bar" {
                return descriptor(for: item.type)?.displayName ?? item.type
            }
            return ""
        case "media":
            return ""
        default:
            return descriptor(for: item.type)?.displayName ?? item.type
        }
    }

    static func displaySymbol(for item: ItemConfig) -> String? {
        if let custom = item.optionString("symbol"), !custom.isEmpty {
            return custom
        }
        return descriptor(for: item.type)?.symbol
    }
}
