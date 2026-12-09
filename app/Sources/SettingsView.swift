// Root SwiftUI container for the Settings & Visual Layout Editor window.

import SwiftUI

struct SettingsRootView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(spacing: 0) {
            if let error = model.lastError {
                ConfigBannerView(
                    icon: "exclamationmark.octagon.fill",
                    title: "Config Error",
                    message: error,
                    tint: .red
                )
            } else if let warning = model.lastWarning {
                ConfigBannerView(
                    icon: "exclamationmark.triangle.fill",
                    title: "Config Warning",
                    message: warning,
                    tint: .orange
                )
            }

            TabView(selection: $model.selectedTab) {
                SettingsGeneralTab(model: model)
                    .tabItem {
                        Label(SettingsTab.general.title, systemImage: SettingsTab.general.symbol)
                    }
                    .tag(SettingsTab.general)

                SettingsAppearanceTab(model: model)
                    .tabItem {
                        Label(SettingsTab.appearance.title, systemImage: SettingsTab.appearance.symbol)
                    }
                    .tag(SettingsTab.appearance)

                SettingsTriggersTab(model: model)
                    .tabItem {
                        Label(SettingsTab.triggers.title, systemImage: SettingsTab.triggers.symbol)
                    }
                    .tag(SettingsTab.triggers)

                SettingsLayoutTab(model: model)
                    .tabItem {
                        Label(SettingsTab.layout.title, systemImage: SettingsTab.layout.symbol)
                    }
                    .tag(SettingsTab.layout)
            }
        }
        .frame(minWidth: 780, minHeight: 540)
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
                .lineLimit(2)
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
