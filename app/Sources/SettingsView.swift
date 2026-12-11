// Root SwiftUI container for the Settings & Visual Layout Editor window.

import SwiftUI

struct SettingsRootView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(spacing: 0) {
            SettingsTabBar(selectedTab: $model.selectedTab, cornerMetrics: model.cornerMetrics)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)

            if let error = model.lastError {
                ConfigBannerView(
                    icon: "exclamationmark.octagon.fill",
                    title: "Config Error",
                    message: error,
                    tint: .red
                )
                .fixedSize(horizontal: false, vertical: true)
            } else if let warning = model.lastWarning {
                ConfigBannerView(
                    icon: "exclamationmark.triangle.fill",
                    title: "Config Warning",
                    message: warning,
                    tint: .orange
                )
                .fixedSize(horizontal: false, vertical: true)
            }

            Group {
                switch model.selectedTab {
                case .general:
                    SettingsGeneralTab(model: model)
                case .appearance:
                    SettingsAppearanceTab(model: model)
                case .triggers:
                    SettingsTriggersTab(model: model)
                case .layout:
                    SettingsLayoutTab(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .frame(minWidth: 840, minHeight: 580)
    }
}

private struct SettingsTabBar: View {
    @Binding var selectedTab: SettingsTab
    let cornerMetrics: SettingsCornerMetrics

    var body: some View {
        HStack(spacing: 6) {
            ForEach(SettingsTab.allCases) { tab in
                SettingsTabButton(
                    tab: tab,
                    isSelected: selectedTab == tab,
                    cornerRadius: cornerMetrics.radius(8)
                ) {
                    selectedTab = tab
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}

@MainActor
private final class TabHoverState: ObservableObject {
    @Published var isHovered = false
}

private struct SettingsTabButton: View {
    let tab: SettingsTab
    let isSelected: Bool
    let cornerRadius: CGFloat
    let action: () -> Void

    @StateObject private var hover = TabHoverState()

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 16, weight: isSelected ? .semibold : .regular))
                Text(tab.title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .fixedSize()
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary.opacity(0.8))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        isSelected
                            ? Color.accentColor.opacity(0.14)
                            : (hover.isHovered ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hover.isHovered != hovering {
                hover.isHovered = hovering
            }
        }
    }
}

private struct ConfigBannerView: View {
    let icon: String
    let title: String
    let message: String
    let tint: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            Text("\(title):")
                .fontWeight(.semibold)
            Text(message)
                .lineLimit(5)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(tint.opacity(0.14))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}
