// Manages the persistent system-modal Touch Bar (Route B single-container host),
// Control Strip tray item, wake/sleep lifecycle, idle OLED dimming, and widget mounting.

import AppKit

@MainActor
private final class RootContainerView: NSView {
    var onTouchHit: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit != nil {
            onTouchHit?()
        }
        return hit
    }
}

enum IdleDimDecision: Equatable, Sendable {
    case dimNow
    case reschedule(after: TimeInterval)
}

@MainActor
final class TouchBarHost: NSObject, NSTouchBarDelegate {
    static let trayId = "com.local.touchbarcanvas.tray"
    private static let rootItemId = NSTouchBarItem.Identifier("com.local.touchbarcanvas.root")

    static func nextIdleDimDecision(
        timeout: TimeInterval,
        hidIdle: TimeInterval,
        touchIdle: TimeInterval
    ) -> IdleDimDecision {
        let clampedHid = max(0, hidIdle)
        let clampedTouch = max(0, touchIdle)
        let effectiveIdle = min(clampedHid, clampedTouch)
        if effectiveIdle + 0.5 >= timeout {
            return .dimNow
        }
        return .reschedule(after: max(1.0, timeout - effectiveIdle))
    }

    private let placement: Int = 1
    private var bar: NSTouchBar?
    private var trayItem: NSCustomTouchBarItem?

    private var config: AppConfig = .default
    private var activeWidgets: [any TouchBarWidget] = []

    private let rootContainer = RootContainerView(frame: .zero)
    private let contentStack = NSStackView()
    private var shiftCenterX: NSLayoutConstraint!
    private var shiftCenterY: NSLayoutConstraint!
    private var idleDimTimer: Timer?
    private var wakeDebounceWork: DispatchWorkItem?
    private var activityWakeMonitors: [Any] = []
    private var lastTouchBarInteractionAt: Date = Date()
    private(set) var isDimmed = false
    var rootContainerAlpha: CGFloat { rootContainer.alphaValue }
    private var userPixelShiftOverride: Bool?
    private var lastConfigPixelShiftEnabled: Bool?
    private weak var expandedOwner: AnyObject?
    private var collapseExpandedOwner: (() -> Void)?

    let pixelShifter = PixelShifter(enabled: true, interval: 90)
    let registry = WidgetRegistry()

    private let configStore: ConfigStore
    private let stateManager: StateManager
    private let actions: ActionRunner
    let volumeService = VolumeService()
    let audioDeviceService = AudioDeviceService()
    let pomodoroService = PomodoroService()
    let nowPlayingService = NowPlayingService()
    let brightnessService = BrightnessService()
    let kbBrightnessService = KeyboardBrightnessService()
    let ipcTelemetry = IPCTelemetryStore()

    private(set) var activeStateId: String = "main"

    var activeState: StateConfig? {
        config.state(for: activeStateId)
    }

    init(configStore: ConfigStore, stateManager: StateManager, actions: ActionRunner) {
        self.configStore = configStore
        self.stateManager = stateManager
        self.actions = actions
        super.init()
        setupRootContainer()
        StockWidgets.registerAll(in: registry)
    }

    func start(with initialConfig: AppConfig) {
        self.config = initialConfig
        self.activeStateId = stateManager.effectiveStateId
        applyShiftConfig(initialConfig)
        setupTrayItem()
        observeWorkspace()
        apply()
    }

    func applyConfig(_ newConfig: AppConfig) {
        let oldState = activeState
        let oldTheme = config.resolvedTheme
        let oldIdleDim = config.resolvedIdleDim
        let oldStateId = activeStateId

        self.config = newConfig
        applyShiftConfig(newConfig)
        let nextStateId = stateManager.effectiveStateId
        self.activeStateId = nextStateId
        let newState = activeState

        let layoutChanged =
            oldStateId != nextStateId ||
            oldState?.isNative != newState?.isNative ||
            oldState?.resolvedItems != newState?.resolvedItems ||
            oldTheme != newConfig.resolvedTheme

        if layoutChanged {
            apply()
        } else if oldIdleDim != newConfig.resolvedIdleDim {
            resetIdleDimTimer()
        }
    }

    func presentState(_ stateId: String) {
        guard stateId != activeStateId else { return }
        activeStateId = stateId
        apply()
    }

    func beginExclusiveExpand(owner: AnyObject, collapse: @escaping () -> Void) {
        if let current = expandedOwner, current !== owner {
            collapseExpandedOwner?()
        }
        expandedOwner = owner
        collapseExpandedOwner = collapse
    }

    func noteUserInteraction() {
        lastTouchBarInteractionAt = Date()
        removeActivityWakeMonitors()
        let needsUndim = isDimmed || rootContainer.alphaValue < 0.999
        if isDimmed {
            isDimmed = false
            brightnessService.setPaused(false)
            kbBrightnessService.setPaused(false)
            nowPlayingService.setPaused(false)
        }
        if needsUndim {
            setRootContainerAlpha(1.0, duration: 0.12)
        }
        resetIdleDimTimer()
    }

    func teardown() {
        wakeDebounceWork?.cancel()
        wakeDebounceWork = nil
        pixelShifter.setPaused(true)
        removeActivityWakeMonitors()
        idleDimTimer?.invalidate()
        idleDimTimer = nil
        isDimmed = false
        setRootContainerAlpha(1.0, duration: 0)
        brightnessService.setPaused(false)
        kbBrightnessService.setPaused(false)
        nowPlayingService.stopAll()
        pomodoroService.stop()
        unmountAll()
        if let bar {
            PrivateTB.dismiss(bar)
            self.bar = nil
        }
        if let trayItem {
            PrivateTB.setControlStripPresence(Self.trayId, false)
            PrivateTB.removeTrayItem(trayItem)
            self.trayItem = nil
        }
        clearContentStack()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc func reapply() {
        pixelShifter.setPaused(false)
        noteUserInteraction()
        if let bar {
            PrivateTB.dismiss(bar)
            self.bar = nil
        }
        apply()
    }

    func setUserPixelShiftEnabled(_ enabled: Bool) {
        userPixelShiftOverride = enabled
        pixelShifter.isEnabled = enabled
    }

    @objc func handleSleep() {
        wakeDebounceWork?.cancel()
        wakeDebounceWork = nil
        stateManager.clearPeek()
        pixelShifter.setPaused(true)
        removeActivityWakeMonitors()
        idleDimTimer?.invalidate()
        idleDimTimer = nil
        isDimmed = false
        setRootContainerAlpha(1.0, duration: 0)
        brightnessService.setPaused(false)
        kbBrightnessService.setPaused(false)
        nowPlayingService.setPaused(true)
        unmountAll()
    }

    @objc private func scheduleWakeReapply() {
        wakeDebounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.reapply()
            }
        }
        wakeDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
    }

    @objc private func handleTrayTap() {
        if activeState?.isNative == true {
            stateManager.toggleNative()
        } else {
            reapply()
        }
    }

    private func setupRootContainer() {
        rootContainer.wantsLayer = true
        rootContainer.translatesAutoresizingMaskIntoConstraints = false
        rootContainer.setContentHuggingPriority(.init(1), for: .horizontal)
        rootContainer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        rootContainer.onTouchHit = { [weak self] in
            self?.noteUserInteraction()
        }

        contentStack.orientation = .horizontal
        contentStack.alignment = .centerY
        contentStack.distribution = .fill
        contentStack.spacing = 6
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        rootContainer.addSubview(contentStack)

        shiftCenterX = contentStack.centerXAnchor.constraint(equalTo: rootContainer.centerXAnchor)
        shiftCenterY = contentStack.centerYAnchor.constraint(equalTo: rootContainer.centerYAnchor)

        let preferredRootWidth = rootContainer.widthAnchor.constraint(equalToConstant: 1200)
        preferredRootWidth.priority = .init(50)

        let fillStackWidth = contentStack.widthAnchor.constraint(equalTo: rootContainer.widthAnchor, constant: -6)
        fillStackWidth.priority = .init(100)

        NSLayoutConstraint.activate([
            preferredRootWidth,
            rootContainer.heightAnchor.constraint(equalToConstant: 30),
            shiftCenterX,
            shiftCenterY,
            fillStackWidth,
            rootContainer.widthAnchor.constraint(greaterThanOrEqualTo: contentStack.widthAnchor, constant: 6),
            contentStack.heightAnchor.constraint(equalToConstant: 30),
        ])

        // Sync root container shift offset with PixelShifter
        pixelShifter.onOffsetChanged = { [weak self] _ in
            self?.syncPixelShiftOffset()
        }
    }

    private func syncPixelShiftOffset() {
        let offset = pixelShifter.isEnabled ? pixelShifter.currentOffset : .zero
        if shiftCenterX.constant != offset.x {
            shiftCenterX.constant = offset.x
        }
        if shiftCenterY.constant != offset.y {
            shiftCenterY.constant = offset.y
        }
    }

    private func applyShiftConfig(_ cfg: AppConfig) {
        if let shift = cfg.pixelShift {
            if let prev = lastConfigPixelShiftEnabled, prev != shift.enabled {
                userPixelShiftOverride = nil
            }
            lastConfigPixelShiftEnabled = shift.enabled
            let effectiveEnabled = userPixelShiftOverride ?? shift.enabled
            pixelShifter.configure(enabled: effectiveEnabled, interval: shift.intervalSeconds)
        } else {
            lastConfigPixelShiftEnabled = nil
        }
        syncPixelShiftOffset()
    }

    private func apply() {
        unmountAll()
        clearContentStack()

        guard let state = activeState, !state.isNative else {
            idleDimTimer?.invalidate()
            idleDimTimer = nil
            removeActivityWakeMonitors()
            isDimmed = false
            brightnessService.setPaused(false)
            kbBrightnessService.setPaused(false)
            nowPlayingService.setPaused(false)
            setRootContainerAlpha(1.0, duration: 0)
            pixelShifter.setPaused(true)
            if let old = bar {
                PrivateTB.dismiss(old)
                bar = nil
            }
            PrivateTB.setControlStripPresence(Self.trayId, true)
            return
        }

        pixelShifter.setPaused(false)
        brightnessService.setPaused(false)
        kbBrightnessService.setPaused(false)
        nowPlayingService.setPaused(false)

        let theme = ResolvedTheme(config.resolvedTheme)
        contentStack.spacing = theme.itemSpacing

        let context = WidgetContext(
            host: self,
            stateManager: stateManager,
            configStore: configStore,
            actions: actions,
            volume: volumeService,
            audioDevices: audioDeviceService,
            pomodoro: pomodoroService,
            nowPlaying: nowPlayingService,
            brightness: brightnessService,
            kbBrightness: kbBrightnessService,
            ipcTelemetry: ipcTelemetry,
            theme: theme
        )

        var flexibleSpaces: [NSView] = []
        for item in state.resolvedItems {
            if item.type == "flexibleSpace" {
                let flex = NSView(frame: .zero)
                flex.translatesAutoresizingMaskIntoConstraints = false
                flex.setContentHuggingPriority(.init(1), for: .horizontal)
                flex.setContentCompressionResistancePriority(.init(1), for: .horizontal)
                flex.heightAnchor.constraint(equalToConstant: 1).isActive = true
                contentStack.addArrangedSubview(flex)
                flexibleSpaces.append(flex)
                continue
            }

            let widget = registry.makeOrFallback(for: item, context: context)
            activeWidgets.append(widget)

            let view = WidgetRegistry.wrapViewIfNeeded(for: widget, item: item, context: context)
            view.translatesAutoresizingMaskIntoConstraints = false
            view.setContentHuggingPriority(.required, for: .horizontal)
            if !widget.managesOwnWidth, let width = item.width, width > 0 {
                view.widthAnchor.constraint(equalToConstant: CGFloat(width)).isActive = true
            }
            contentStack.addArrangedSubview(view)
        }

        if flexibleSpaces.count > 1, let firstFlex = flexibleSpaces.first {
            for flex in flexibleSpaces.dropFirst() {
                let equalWidth = flex.widthAnchor.constraint(equalTo: firstFlex.widthAnchor)
                equalWidth.priority = .init(20)
                equalWidth.isActive = true
            }
        }

        for widget in activeWidgets {
            widget.mount()
        }
        rootContainer.layoutSubtreeIfNeeded()

        // Present once; custom <-> custom state switches reuse the live bar with zero flash.
        if bar == nil {
            let newBar = NSTouchBar()
            newBar.delegate = self
            newBar.defaultItemIdentifiers = [Self.rootItemId]
            bar = newBar

            PrivateTB.setControlStripPresence(Self.trayId, true)
            PrivateTB.present(newBar, placement: placement, trayId: Self.trayId)
        }

        noteUserInteraction()
    }

    private func clearContentStack() {
        for subview in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
    }

    private func unmountAll() {
        expandedOwner = nil
        collapseExpandedOwner = nil
        for widget in activeWidgets {
            widget.unmount()
        }
        activeWidgets.removeAll()
    }

    private func resetIdleDimTimer(delay: TimeInterval? = nil) {
        idleDimTimer?.invalidate()
        idleDimTimer = nil

        let dimConfig = config.resolvedIdleDim
        guard dimConfig.enabled, dimConfig.timeoutSeconds > 0, bar != nil else {
            removeActivityWakeMonitors()
            setRootContainerAlpha(1.0, duration: 0)
            isDimmed = false
            brightnessService.setPaused(false)
            kbBrightnessService.setPaused(false)
            nowPlayingService.setPaused(false)
            return
        }

        let wait = max(1.0, delay ?? dimConfig.timeoutSeconds)
        let timer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleIdleDimTimerFired(dimConfig: dimConfig)
            }
        }
        timer.tolerance = min(5.0, wait * 0.1)
        idleDimTimer = timer
    }

    private func handleIdleDimTimerFired(dimConfig: IdleDimConfig) {
        guard bar != nil else { return }
        let hidIdle = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState,
            eventType: CGEventType(rawValue: ~0)!
        )
        let touchIdle = Date().timeIntervalSince(lastTouchBarInteractionAt)
        switch Self.nextIdleDimDecision(
            timeout: dimConfig.timeoutSeconds,
            hidIdle: hidIdle,
            touchIdle: touchIdle
        ) {
        case .reschedule(let remaining):
            resetIdleDimTimer(delay: remaining)
        case .dimNow:
            applyIdleDim(dimAlpha: dimConfig.dimAlpha, animated: true)
        }
    }

    func applyIdleDim(dimAlpha: Double, animated: Bool = true) {
        isDimmed = true
        brightnessService.setPaused(true)
        kbBrightnessService.setPaused(true)
        nowPlayingService.setPaused(true)
        installActivityWakeMonitors()
        let targetAlpha = CGFloat(max(0.15, min(1.0, dimAlpha)))
        setRootContainerAlpha(targetAlpha, duration: animated ? 0.5 : 0)
    }

    private func setRootContainerAlpha(_ alpha: CGFloat, duration: TimeInterval) {
        let clamped = max(0.0, min(1.0, alpha))
        if duration <= 0 {
            rootContainer.layer?.removeAnimation(forKey: "opacity")
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                ctx.allowsImplicitAnimation = false
                rootContainer.animator().alphaValue = clamped
            }
            rootContainer.alphaValue = clamped
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                rootContainer.animator().alphaValue = clamped
            }
        }
    }

    private func installActivityWakeMonitors() {
        guard activityWakeMonitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            MainActor.assumeIsolated {
                self?.noteUserInteraction()
            }
        }) {
            activityWakeMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated {
                self?.noteUserInteraction()
            }
            return event
        }) {
            activityWakeMonitors.append(local)
        }
    }

    private func removeActivityWakeMonitors() {
        guard !activityWakeMonitors.isEmpty else { return }
        for monitor in activityWakeMonitors {
            NSEvent.removeMonitor(monitor)
        }
        activityWakeMonitors.removeAll()
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        guard identifier == Self.rootItemId else { return nil }
        let item = NSCustomTouchBarItem(identifier: identifier)
        item.view = rootContainer
        return item
    }

    private func setupTrayItem() {
        let item = NSCustomTouchBarItem(identifier: NSTouchBarItem.Identifier(Self.trayId))
        item.view = NSButton(image: AppIcons.touchBarTrayIcon(), target: self, action: #selector(handleTrayTap))
        trayItem = item
        PrivateTB.addTrayItem(item)
    }

    private func observeWorkspace() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(scheduleWakeReapply), name: NSWorkspace.didWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(scheduleWakeReapply), name: NSWorkspace.screensDidWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(scheduleWakeReapply), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        ws.addObserver(self, selector: #selector(handleSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(handleSleep), name: NSWorkspace.willSleepNotification, object: nil)
    }
}
