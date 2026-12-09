// Appearance & OLED tab: live-debounced Theme sliders and OLED burn-in protection controls.

import SwiftUI

struct SettingsAppearanceTab: View {
    @ObservedObject var model: SettingsModel

    private var theme: ThemeConfig {
        model.config.resolvedTheme
    }

    private var pixelShift: PixelShiftConfig {
        model.config.pixelShift ?? PixelShiftConfig(enabled: true, intervalSeconds: 90)
    }

    private var idleDim: IdleDimConfig {
        model.config.resolvedIdleDim
    }

    var body: some View {
        Form {
            Section("Theme") {
                sliderRow(
                    title: "Pill Height",
                    value: theme.pillHeight ?? ThemeConfig.default.pillHeight ?? 28,
                    range: 20...30,
                    step: 1,
                    display: { "\(Int($0)) pt" }
                ) { val in
                    updateTheme { $0.pillHeight = val }
                }

                sliderRow(
                    title: "Corner Radius",
                    value: theme.cornerRadius ?? ThemeConfig.default.cornerRadius ?? 6,
                    range: 0...15,
                    step: 1,
                    display: { "\(Int($0)) pt" }
                ) { val in
                    updateTheme { $0.cornerRadius = val }
                }

                sliderRow(
                    title: "Foreground Opacity",
                    value: theme.foregroundAlpha ?? ThemeConfig.default.foregroundAlpha ?? 0.86,
                    range: 0.20...1.00,
                    step: 0.02,
                    display: { "\(Int(($0 * 100).rounded()))%" }
                ) { val in
                    updateTheme { $0.foregroundAlpha = val }
                }

                sliderRow(
                    title: "Pill Background Opacity",
                    value: theme.pillBackgroundAlpha ?? ThemeConfig.default.pillBackgroundAlpha ?? 0.13,
                    range: 0.00...0.50,
                    step: 0.01,
                    display: { "\(Int(($0 * 100).rounded()))%" }
                ) { val in
                    updateTheme { $0.pillBackgroundAlpha = val }
                }

                sliderRow(
                    title: "Icon Size",
                    value: theme.iconSize ?? ThemeConfig.default.iconSize ?? 16,
                    range: 10...22,
                    step: 1,
                    display: { "\(Int($0)) pt" }
                ) { val in
                    updateTheme { $0.iconSize = val }
                }

                sliderRow(
                    title: "Minimum Button Width",
                    value: theme.minButtonWidth ?? ThemeConfig.default.minButtonWidth ?? 46,
                    range: 24...120,
                    step: 2,
                    display: { "\(Int($0)) pt" }
                ) { val in
                    updateTheme { $0.minButtonWidth = val }
                }

                sliderRow(
                    title: "Item Spacing",
                    value: theme.itemSpacing ?? ThemeConfig.default.itemSpacing ?? 6,
                    range: 0...24,
                    step: 1,
                    display: { "\(Int($0)) pt" }
                ) { val in
                    updateTheme { $0.itemSpacing = val }
                }

                HStack {
                    Spacer()
                    Button("Reset Theme to Defaults") {
                        model.commitImmediate { $0.theme = .default }
                    }
                }
            }

            Section("OLED Protection") {
                Toggle(
                    "Pixel Shift",
                    isOn: Binding(
                        get: { pixelShift.enabled },
                        set: { enabled in
                            model.commitImmediate { cfg in
                                var shift = cfg.pixelShift ?? PixelShiftConfig(enabled: true, intervalSeconds: 90)
                                shift.enabled = enabled
                                cfg.pixelShift = shift
                            }
                        }
                    )
                )

                sliderRow(
                    title: "Shift Interval",
                    value: pixelShift.intervalSeconds,
                    range: 10...300,
                    step: 10,
                    display: { "\(Int($0)) s" }
                ) { val in
                    model.commitDebounced { cfg in
                        var shift = cfg.pixelShift ?? PixelShiftConfig(enabled: true, intervalSeconds: 90)
                        shift.intervalSeconds = val
                        cfg.pixelShift = shift
                    }
                }
                .disabled(!pixelShift.enabled)

                Toggle(
                    "Idle Dimming",
                    isOn: Binding(
                        get: { idleDim.enabled },
                        set: { enabled in
                            model.commitImmediate { cfg in
                                var dim = cfg.idleDim ?? .default
                                dim.enabled = enabled
                                cfg.idleDim = dim
                            }
                        }
                    )
                )

                sliderRow(
                    title: "Dim Timeout",
                    value: idleDim.timeoutSeconds,
                    range: 5...300,
                    step: 5,
                    display: { "\(Int($0)) s" }
                ) { val in
                    model.commitDebounced { cfg in
                        var dim = cfg.idleDim ?? .default
                        dim.timeoutSeconds = val
                        cfg.idleDim = dim
                    }
                }
                .disabled(!idleDim.enabled)

                sliderRow(
                    title: "Dimmed Opacity",
                    value: idleDim.dimAlpha,
                    range: 0.15...1.00,
                    step: 0.05,
                    display: { "\(Int(($0 * 100).rounded()))%" }
                ) { val in
                    model.commitDebounced { cfg in
                        var dim = cfg.idleDim ?? .default
                        dim.dimAlpha = val
                        cfg.idleDim = dim
                    }
                }
                .disabled(!idleDim.enabled)
            }
        }
        .formStyle(.grouped)
    }

    private func updateTheme(_ mutate: @escaping (inout ThemeConfig) -> Void) {
        model.commitDebounced { cfg in
            var t = cfg.theme ?? .default
            mutate(&t)
            cfg.theme = t
        }
    }

    private func sliderRow(
        title: String,
        value: Double,
        range: ClosedRange<Double>,
        step: Double,
        display: (Double) -> String,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        LabeledContent(title) {
            HStack(spacing: 10) {
                Slider(
                    value: Binding(
                        get: { min(max(value, range.lowerBound), range.upperBound) },
                        set: { onChange($0) }
                    ),
                    in: range,
                    step: step
                )
                .frame(width: 220)
                Text(display(value))
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .trailing)
            }
        }
    }
}
