// NSWindowController-style host for the SwiftUI Settings & Visual Layout Editor window.
// Handles responder-chain Edit/Window shortcuts in an LSUIElement accessory app and tears down
// the SwiftUI hierarchy on close so idle memory/CPU remain zero.

import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let configStore: ConfigStore
    private let stateManager: StateManager

    private var window: NSWindow?
    private var model: SettingsModel?

    init(configStore: ConfigStore, stateManager: StateManager) {
        self.configStore = configStore
        self.stateManager = stateManager
        super.init()
    }

    func show(tab: SettingsTab? = nil) {
        ensureMainMenu()

        if let window, let model {
            if let tab {
                model.selectedTab = tab
            }
            model.refreshSystemStatus()
            model.syncFromStore()
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let newModel = SettingsModel(
            configStore: configStore,
            stateManager: stateManager,
            initialTab: tab ?? .general
        )
        newModel.startObserving()
        self.model = newModel

        let defaultSize = NSSize(width: 940, height: 640)
        let minSize = NSSize(width: 840, height: 580)
        let rootView = SettingsRootView(model: newModel)
        let hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = []
        hostingController.preferredContentSize = defaultSize

        let newWindow = NSWindow(
            contentRect: NSRect(origin: .zero, size: defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = "TouchBar Canvas Settings"
        newWindow.isReleasedWhenClosed = false
        newWindow.hidesOnDeactivate = false
        newWindow.contentViewController = hostingController
        newWindow.contentMinSize = minSize
        newWindow.delegate = self

        if !newWindow.setFrameUsingName("TouchBarCanvasSettings") {
            newWindow.setContentSize(defaultSize)
            newWindow.center()
        } else {
            let contentSize = newWindow.contentRect(forFrameRect: newWindow.frame).size
            if contentSize.width < minSize.width || contentSize.height < minSize.height {
                newWindow.setContentSize(NSSize(
                    width: max(contentSize.width, minSize.width),
                    height: max(contentSize.height, minSize.height)
                ))
            }
        }
        newWindow.setFrameAutosaveName("TouchBarCanvasSettings")

        self.window = newWindow
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        newWindow.makeKeyAndOrderFront(nil)
    }

    func notifyConfigChanged() {
        model?.syncFromStore()
    }

    func notifyActiveStateChanged(_ stateId: String) {
        model?.syncActiveState(stateId)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model?.refreshSystemStatus()
    }

    func windowWillClose(_ notification: Notification) {
        configStore.flushPendingSave()
        model?.stopObserving()
        window?.contentViewController = nil
        window = nil
        model = nil
        NSApp.setActivationPolicy(.accessory)
    }

    private func ensureMainMenu() {
        if NSApp.mainMenu != nil {
            return
        }

        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit TouchBar Canvas", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }
}
