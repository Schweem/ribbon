// Headless menu-bar accessory that hosts the config-driven Touch Bar canvas.

import AppKit
import ApplicationServices

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let configStore = ConfigStore()
    private let actions = ActionRunner()
    private lazy var stateManager = StateManager(config: configStore.currentConfig)
    private lazy var host = TouchBarHost(configStore: configStore, stateManager: stateManager, actions: actions)
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard PrivateTB.available else {
            fputs("Private Touch Bar API (DFRFoundation) not available.\n", stderr)
            NSApp.terminate(nil)
            return
        }

        if !AXIsProcessTrusted() {
            fputs("Note: Accessibility permission not granted. Esc/keystroke actions and global modifier peek require Accessibility access in System Settings.\n", stderr)
        }

        actions.stateManager = stateManager
        actions.configStore = configStore

        configStore.onChange = { [weak self] newConfig in
            guard let self else { return }
            self.stateManager.updateConfig(newConfig)
            self.host.applyConfig(newConfig)
            self.rebuildMenu()
        }
        configStore.onErrorStateChange = { [weak self] _ in
            self?.rebuildMenu()
        }
        stateManager.onEffectiveStateChanged = { [weak self] stateId in
            self?.host.presentState(stateId)
            self?.rebuildMenu()
        }

        configStore.start()
        stateManager.updateConfig(configStore.currentConfig)
        stateManager.start()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        host.start(with: configStore.currentConfig)
        rebuildMenu()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stateManager.teardown()
        host.teardown()
    }

    func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu()
    }

    private func rebuildMenu() {
        guard let statusItem else { return }
        let config = configStore.currentConfig
        let activeId = stateManager.effectiveStateId
        let activeName = config.state(for: activeId)?.name ?? activeId

        if configStore.lastError != nil {
            statusItem.button?.title = "TB·⚠"
        } else {
            statusItem.button?.title = "TB·\(activeName)"
        }

        let menu = NSMenu()
        menu.delegate = self

        if let error = configStore.lastError {
            let errItem = NSMenuItem(title: "Config Error: \(error)", action: nil, keyEquivalent: "")
            errItem.isEnabled = false
            menu.addItem(errItem)
            menu.addItem(.separator())
        }

        for state in config.states {
            let isActive = state.id == activeId
            let autoHint = (isActive && stateManager.isDrivenByAppRule) ? " (auto)" : ""
            let item = NSMenuItem(title: "\(state.name)\(autoHint)", action: #selector(pickState(_:)), keyEquivalent: "")
            item.representedObject = state.id
            item.target = self
            item.state = isActive ? .on : .off
            menu.addItem(item)
        }

        if stateManager.hasManualOverride {
            let autoItem = NSMenuItem(title: "Auto (Clear Override)", action: #selector(clearManualOverride), keyEquivalent: "")
            autoItem.target = self
            menu.addItem(autoItem)
        }

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "Open Config File", action: #selector(openConfig), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let reloadItem = NSMenuItem(title: "Reload Config", action: #selector(reloadConfig), keyEquivalent: "r")
        reloadItem.target = self
        menu.addItem(reloadItem)

        menu.addItem(.separator())

        let shiftItem = NSMenuItem(title: "OLED Pixel Shift", action: #selector(togglePixelShift), keyEquivalent: "")
        shiftItem.target = self
        shiftItem.state = host.pixelShifter.isEnabled ? .on : .off
        menu.addItem(shiftItem)

        if !AXIsProcessTrusted() {
            menu.addItem(.separator())
            let axItem = NSMenuItem(title: "Grant Accessibility Permission…", action: #selector(openAccessibilitySettings), keyEquivalent: "")
            axItem.target = self
            menu.addItem(axItem)
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit (Restore Stock Touch Bar)", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func pickState(_ sender: NSMenuItem) {
        guard let stateId = sender.representedObject as? String else { return }
        stateManager.selectManual(stateId)
    }

    @objc private func clearManualOverride() {
        stateManager.clearManual()
    }

    @objc private func openConfig() {
        NSWorkspace.shared.open(configStore.configURL)
    }

    @objc private func reloadConfig() {
        configStore.reload(force: true)
    }

    @objc private func togglePixelShift() {
        host.pixelShifter.isEnabled.toggle()
        rebuildMenu()
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quitApp() {
        stateManager.teardown()
        host.teardown()
        NSApp.terminate(nil)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
