// Headless menu-bar accessory that hosts the config-driven Touch Bar canvas.

import AppKit
import ApplicationServices

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let configStore = ConfigStore()
    private let actions = ActionRunner()
    private lazy var stateManager = StateManager(config: configStore.currentConfig)
    private lazy var host = TouchBarHost(configStore: configStore, stateManager: stateManager, actions: actions)
    private lazy var settingsController = SettingsWindowController(configStore: configStore, stateManager: stateManager)
    private var statusItem: NSStatusItem?
    private let statusMenu = NSMenu()
    private var signalSources: [DispatchSourceSignal] = []
    private var ipcServer: IPCServer?
    private var didStart = false
    private var didTeardown = false

    private static let openSettingsNotification = Notification.Name("io.github.schweem.touchbarcanvas.openSettings")

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !others.isEmpty {
                DistributedNotificationCenter.default().postNotificationName(
                    Self.openSettingsNotification,
                    object: nil,
                    userInfo: nil,
                    deliverImmediately: true
                )
                fputs("TouchBarCanvas is already running; opening Settings.\n", stderr)
                NSApp.terminate(nil)
                return
            }
        }

        installSignalHandlers()

        guard PrivateTB.available else {
            fputs("Private Touch Bar API (DFRFoundation) not available.\n", stderr)
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Touch Bar Not Available"
            alert.informativeText = "TouchBar Canvas requires a MacBook Pro with a Touch Bar (DFRFoundation API is not available on this Mac)."
            alert.addButton(withTitle: "Quit")
            alert.runModal()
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
            self.stateManager.updateConfig(newConfig, notify: false)
            self.host.applyConfig(newConfig)
            self.settingsController.notifyConfigChanged()
            self.updateStatusButton()
        }
        configStore.onErrorStateChange = { [weak self] _ in
            self?.settingsController.notifyConfigChanged()
            self?.updateStatusButton()
        }
        configStore.onWarningStateChange = { [weak self] _ in
            self?.settingsController.notifyConfigChanged()
            self?.updateStatusButton()
        }
        stateManager.onEffectiveStateChanged = { [weak self] stateId in
            self?.host.presentState(stateId)
            self?.settingsController.notifyActiveStateChanged(stateId)
            self?.updateStatusButton()
        }

        configStore.start()
        stateManager.updateConfig(configStore.currentConfig, notify: false)
        stateManager.start()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusMenu.delegate = self
        item.menu = statusMenu
        statusItem = item
        host.kbBrightnessService.onBlockedAttemptChanged = { [weak self] _ in
            self?.updateStatusButton()
        }
        host.start(with: configStore.currentConfig)
        let router = IPCRouter(
            configStore: configStore,
            stateManager: stateManager,
            host: host,
            onOpenSettings: { [weak self] tab in
                self?.settingsController.show(tab: tab)
            }
        )
        let server = IPCServer(socketPath: IPCConstants.defaultSocketPath(), router: router)
        if !server.start() {
            fputs("Warning: IPC server failed to bind at \(server.socketPath)\n", stderr)
        }
        ipcServer = server
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(openSettings),
            name: Self.openSettingsNotification,
            object: nil
        )
        didStart = true
        updateStatusButton()
    }

    func applicationWillTerminate(_ notification: Notification) {
        teardownAndFlush()
    }

    private func teardownAndFlush() {
        guard didStart, !didTeardown else { return }
        didTeardown = true
        DistributedNotificationCenter.default().removeObserver(self)
        ipcServer?.stop()
        ipcServer = nil
        configStore.flushPendingSave()
        stateManager.teardown()
        host.teardown()
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.20))
    }

    func menuWillOpen(_ menu: NSMenu) {
        stateManager.refreshGlobalMonitorsIfNeeded()
        populateMenu(menu)
    }

    private func updateStatusButton() {
        guard let statusItem else { return }
        let config = configStore.currentConfig
        let activeId = stateManager.effectiveStateId
        let activeName = config.state(for: activeId)?.name ?? activeId

        let hasIssue = configStore.lastError != nil || configStore.lastWarning != nil || host.kbBrightnessService.hasBlockedAttempt
        statusItem.button?.image = AppIcons.menuBarIcon(hasError: hasIssue)
        statusItem.button?.imagePosition = .imageOnly
        statusItem.button?.title = ""
        if configStore.lastError != nil || configStore.lastWarning != nil {
            statusItem.button?.toolTip = "TouchBar Canvas (Config Issue)"
        } else if host.kbBrightnessService.hasBlockedAttempt {
            statusItem.button?.toolTip = "TouchBar Canvas — Keyboard Backlight Blocked by Ambient Light"
        } else {
            statusItem.button?.toolTip = "TouchBar Canvas — \(activeName)"
        }
    }

    private func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let config = configStore.currentConfig
        let activeId = stateManager.effectiveStateId

        let headerItem = NSMenuItem()
        let headerView = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        let headerLabel = NSTextField(labelWithString: "TouchBar Canvas")
        headerLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        headerLabel.textColor = .labelColor
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        headerView.addSubview(headerLabel)
        NSLayoutConstraint.activate([
            headerLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 14),
            headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerView.trailingAnchor, constant: -14),
            headerLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
        ])
        headerItem.view = headerView
        menu.addItem(headerItem)
        menu.addItem(.separator())

        if let error = configStore.lastError {
            let errItem = NSMenuItem(title: "Config Error: \(error)", action: nil, keyEquivalent: "")
            errItem.isEnabled = false
            menu.addItem(errItem)
            menu.addItem(.separator())
        } else if let warning = configStore.lastWarning {
            let warnItem = NSMenuItem(title: "Config Warning: \(warning)", action: nil, keyEquivalent: "")
            warnItem.isEnabled = false
            menu.addItem(warnItem)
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

        if let app = stateManager.frontmostApp,
           config.states.contains(where: { $0.isNative }) {
            menu.addItem(.separator())
            let isNativeRule = config.hasExactNativeRule(for: app.bundleId)
            let nativeAppItem = NSMenuItem(
                title: "Use Native Touch Bar for \(app.name)",
                action: #selector(toggleNativeForFrontmostApp(_:)),
                keyEquivalent: ""
            )
            nativeAppItem.representedObject = app.bundleId
            nativeAppItem.target = self
            nativeAppItem.state = isNativeRule ? .on : .off
            menu.addItem(nativeAppItem)
        }

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let openItem = NSMenuItem(title: "Open Config File", action: #selector(openConfig), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let reloadItem = NSMenuItem(title: "Reload Config", action: #selector(reloadConfig), keyEquivalent: "")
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

        if host.kbBrightnessService.hasBlockedAttempt || host.kbBrightnessService.isBlockedByAmbientLight {
            menu.addItem(.separator())
            let infoItem = NSMenuItem(title: "Keyboard Backlight Blocked (Bright Ambient Light)", action: nil, keyEquivalent: "")
            infoItem.isEnabled = false
            menu.addItem(infoItem)
            let kbItem = NSMenuItem(title: "Open Keyboard Settings…", action: #selector(openKeyboardSettings), keyEquivalent: "")
            kbItem.target = self
            menu.addItem(kbItem)
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit (Restore Stock Touch Bar)", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func pickState(_ sender: NSMenuItem) {
        guard let stateId = sender.representedObject as? String else { return }
        stateManager.selectManual(stateId)
    }

    @objc private func clearManualOverride() {
        stateManager.clearManual()
    }

    @objc private func toggleNativeForFrontmostApp(_ sender: NSMenuItem) {
        guard let bundleId = sender.representedObject as? String else { return }
        configStore.toggleNativeAppRule(bundleId: bundleId)
        stateManager.clearManual()
    }

    @objc private func openSettings() {
        settingsController.show()
    }

    @objc private func openConfig() {
        NSWorkspace.shared.open(configStore.configURL)
    }

    @objc private func reloadConfig() {
        configStore.reload(force: true)
    }

    @objc private func togglePixelShift() {
        var updated = configStore.currentConfig
        var shift = updated.pixelShift ?? PixelShiftConfig(enabled: true, intervalSeconds: 90)
        shift.enabled = !host.pixelShifter.isEnabled
        updated.pixelShift = shift
        configStore.save(updated)
    }

    @objc private func openAccessibilitySettings() {
        SystemDiagnostics.openAccessibilitySettings()
    }

    @objc private func openKeyboardSettings() {
        host.kbBrightnessService.clearBlockedAttempt()
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.teardownAndFlush()
                    NSApp.terminate(nil)
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
