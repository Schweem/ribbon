// Built-in stock-parity Touch Bar widgets and registry registration.

import AppKit
import Carbon.HIToolbox

enum StockWidgets {
    @MainActor
    static func registerAll(in registry: WidgetRegistry) {
        registry.register("esc") { item, ctx in EscWidget(item: item, context: ctx) }
        registry.register("volume") { item, ctx in VolumeWidget(item: item, context: ctx) }
        registry.register("brightness") { item, ctx in
            BrightnessWidget(
                item: item,
                context: ctx,
                defaultAccent: .systemYellow,
                lowSymbol: "sun.min.fill",
                highSymbol: "sun.max.fill",
                subscribe: { id, handler in ctx.brightness.addSubscriber(id, handler: handler) },
                unsubscribe: { id in ctx.brightness.removeSubscriber(id) },
                setValue: { val in ctx.brightness.setBrightness(val) }
            )
        }
        registry.register("kbBrightness") { item, ctx in
            BrightnessWidget(
                item: item,
                context: ctx,
                defaultAccent: .systemOrange,
                lowSymbol: "light.min",
                highSymbol: "light.max",
                subscribe: { id, handler in ctx.kbBrightness.addSubscriber(id, handler: handler) },
                unsubscribe: { id in ctx.kbBrightness.removeSubscriber(id) },
                setValue: { val in ctx.kbBrightness.setBrightness(val) }
            )
        }
        registry.register("media") { item, ctx in MediaWidget(item: item, context: ctx) }
        registry.register("clock") { item, ctx in ClockWidget(item: item, context: ctx) }
        registry.register("battery") { item, ctx in BatteryWidget(item: item, context: ctx) }
        registry.register("button") { item, ctx in ButtonWidget(item: item, context: ctx) }
        registry.register("stateButton") { item, ctx in StateButtonWidget(item: item, context: ctx) }
        registry.register("label") { item, ctx in LabelWidget(item: item, context: ctx) }
        registry.register("spacer") { item, _ in SpacerWidget(item: item) }
        registry.register("telemetry") { item, ctx in TelemetryWidget(item: item, context: ctx) }
        registry.register("meter") { item, ctx in TelemetryWidget(item: item, context: ctx) }
    }
}

@MainActor
private final class EscWidget: TouchBarWidget {
    let view: NSView
    let handlesConfigGestures = true

    init(item: ItemConfig, context: WidgetContext) {
        let theme = context.theme
        let label = item.optionString("label") ?? "esc"
        let color = NSColor.fromConfig(item.color) ?? theme.foregroundColor
        let bg = NSColor.fromConfig(item.background) ?? theme.pillBackgroundColor
        let minW = item.optionDouble("minWidth").map { CGFloat($0) } ?? theme.minButtonWidth
        let pill = PillLabel(
            title: label,
            color: color,
            background: bg,
            iconSize: theme.iconSize,
            height: theme.pillHeight,
            cornerRadius: theme.cornerRadius,
            minWidth: minW
        )
        self.view = TouchTile(
            content: pill,
            onInteraction: { [weak host = context.host] in host?.noteUserInteraction() },
            onTap: {
                SystemKeyPoster.postKeystroke(keyCode: CGKeyCode(kVK_Escape))
            }
        )
    }
}

@MainActor
private final class VolumeWidget: TouchBarWidget {
    let view: NSView
    let handlesConfigGestures = true
    let managesOwnWidth: Bool

    private let context: WidgetContext
    private let subscriberId = UUID()
    private let foregroundColor: NSColor
    private let iconSize: CGFloat

    private let scrubPill: ScrubPillView?
    private let expandView: ExpandableScrubView?
    private let iconView: NSImageView?
    private let scrubBar: ScrubBarView?
    private let percentLabel: NSTextField?
    private var currentVolume: Float = 0.5
    private var settleWork: DispatchWorkItem?

    init(item: ItemConfig, context: WidgetContext) {
        self.context = context
        let theme = context.theme
        self.foregroundColor = NSColor.fromConfig(item.color) ?? theme.foregroundColor
        self.iconSize = CGFloat(item.optionDouble("iconSize") ?? Double(theme.iconSize))

        let style = item.optionString("style") ?? ((item.optionBool("showBar") == true) ? "bar" : "expand")
        self.managesOwnWidth = (style == "expand" || style == "pill")
        let accent = NSColor.fromConfig(item.color) ?? .systemTeal
        let bg = NSColor.fromConfig(item.background) ?? theme.pillBackgroundColor

        weak var weakSelf: VolumeWidget?

        if style == "expand" {
            let collapsedW = CGFloat(item.width ?? item.optionDouble("width") ?? 50)
            let expandedW = CGFloat(item.optionDouble("expandedWidth") ?? 148)
            let ev = ExpandableScrubView(
                collapsedWidth: collapsedW,
                expandedWidth: expandedW,
                height: theme.pillHeight,
                cornerRadius: theme.cornerRadius,
                iconSize: iconSize,
                foregroundColor: foregroundColor,
                backgroundColor: bg,
                accentColor: accent
            )
            self.expandView = ev
            self.scrubPill = nil
            self.iconView = nil
            self.scrubBar = nil
            self.percentLabel = nil

            let tapMutesImmediately = item.optionString("tapAction") == "mute"
            let tile = TouchTile(
                content: ev,
                onInteraction: { [weak host = context.host] in host?.noteUserInteraction() },
                onTap: {
                    if let tap = item.onTap {
                        context.actions.run(tap)
                    } else if tapMutesImmediately {
                        context.volume.toggleMute()
                    } else if ev.isExpanded {
                        context.volume.toggleMute()
                        weakSelf?.expandTemporarily()
                    } else {
                        weakSelf?.expandTemporarily()
                    }
                },
                onLongPress: item.onLongPress.map { action in { context.actions.run(action) } },
                onPanDelta: { delta in
                    guard let self = weakSelf else { return }
                    let sensitivity = Float(max(expandedW - 40, 110))
                    let next = max(0, min(1, self.currentVolume + Float(delta) / sensitivity))
                    self.currentVolume = next
                    context.volume.setVolume(next)
                },
                onPanActive: { active in
                    weakSelf?.setScrubActive(active)
                }
            )
            self.view = tile
            weakSelf = self
        } else if style == "pill" {
            self.expandView = nil
            let pillWidth = CGFloat(item.width ?? item.optionDouble("width") ?? 58)
            let fillStyle: ScrubPillView.FillStyle = (item.optionString("fillStyle") == "line") ? .line : .fill
            let pill = ScrubPillView(
                width: pillWidth,
                height: theme.pillHeight,
                cornerRadius: theme.cornerRadius,
                iconSize: iconSize,
                foregroundColor: foregroundColor,
                backgroundColor: bg,
                accentColor: accent,
                fillStyle: fillStyle
            )
            self.scrubPill = pill
            self.iconView = nil
            self.scrubBar = nil
            self.percentLabel = nil

            let tile = TouchTile(
                content: pill,
                onInteraction: { [weak host = context.host] in host?.noteUserInteraction() },
                onTap: {
                    if let tap = item.onTap {
                        context.actions.run(tap)
                    } else {
                        context.volume.toggleMute()
                    }
                },
                onLongPress: item.onLongPress.map { action in { context.actions.run(action) } },
                onPanDelta: { delta in
                    guard let self = weakSelf else { return }
                    let sensitivity = Float(max(pillWidth, 110))
                    let next = max(0, min(1, self.currentVolume + Float(delta) / sensitivity))
                    self.currentVolume = next
                    context.volume.setVolume(next)
                },
                onPanActive: { active in
                    weakSelf?.setScrubActive(active)
                }
            )
            self.view = tile
            weakSelf = self
        } else {
            self.expandView = nil
            self.scrubPill = nil
            let showBar = item.optionBool("showBar") ?? true
            let showPercent = item.optionBool("showPercent") ?? false
            let barWidth = CGFloat(item.optionDouble("barWidth") ?? 72)

            let stack = NSStackView()
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = 6

            let iv = NSImageView()
            iv.imageScaling = .scaleProportionallyDown
            iv.contentTintColor = foregroundColor
            iv.setContentHuggingPriority(.required, for: .horizontal)
            self.iconView = iv
            stack.addArrangedSubview(iv)

            if showBar {
                let bar = ScrubBarView(barWidth: barWidth, fillColor: accent)
                self.scrubBar = bar
                stack.addArrangedSubview(bar)
            } else {
                self.scrubBar = nil
            }

            if showPercent {
                let label = NSTextField(labelWithString: "50%")
                label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                label.textColor = foregroundColor.withAlphaComponent(0.85)
                label.setContentHuggingPriority(.required, for: .horizontal)
                self.percentLabel = label
                stack.addArrangedSubview(label)
            } else {
                self.percentLabel = nil
            }

            let container = NSView()
            container.wantsLayer = true
            container.layer?.backgroundColor = bg.cgColor
            container.layer?.cornerRadius = theme.cornerRadius
            stack.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
                stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
                stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                container.heightAnchor.constraint(equalToConstant: theme.pillHeight),
            ])

            let tile = TouchTile(
                content: container,
                onInteraction: { [weak host = context.host] in host?.noteUserInteraction() },
                onTap: {
                    if let tap = item.onTap {
                        context.actions.run(tap)
                    } else {
                        context.volume.toggleMute()
                    }
                },
                onLongPress: item.onLongPress.map { action in { context.actions.run(action) } },
                onPanDelta: { delta in
                    guard let self = weakSelf else { return }
                    let width = self.scrubBar?.bounds.width ?? barWidth
                    let sensitivity = Float(max(width, 90))
                    let next = max(0, min(1, self.currentVolume + Float(delta) / sensitivity))
                    self.currentVolume = next
                    context.volume.setVolume(next)
                },
                onPanActive: { active in
                    weakSelf?.setScrubActive(active)
                }
            )
            self.view = tile
            weakSelf = self
        }
    }

    func mount() {
        context.volume.addSubscriber(subscriberId) { [weak self] state in
            self?.update(state)
        }
    }

    func unmount() {
        settleWork?.cancel()
        settleWork = nil
        context.volume.removeSubscriber(subscriberId)
    }

    private func expandTemporarily() {
        settleWork?.cancel()
        settleWork = nil
        expandView?.isExpanded = true
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.expandView?.isExpanded = false
            }
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    private func setScrubActive(_ active: Bool) {
        settleWork?.cancel()
        settleWork = nil
        if active {
            expandView?.isExpanded = true
            scrubPill?.isActive = true
            scrubBar?.isActive = true
        } else {
            let delayMs = expandView != nil ? 1000 : 600
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    self?.expandView?.isExpanded = false
                    self?.scrubPill?.isActive = false
                    self?.scrubBar?.isActive = false
                }
            }
            settleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: work)
        }
    }

    private func update(_ state: VolumeState) {
        currentVolume = state.volume
        let symbolName: String
        if state.isMuted || state.volume <= 0.01 {
            symbolName = "speaker.slash.fill"
        } else if state.volume < 0.34 {
            symbolName = "speaker.wave.1.fill"
        } else if state.volume < 0.67 {
            symbolName = "speaker.wave.2.fill"
        } else {
            symbolName = "speaker.wave.3.fill"
        }

        let tint = state.isMuted ? foregroundColor.withAlphaComponent(0.45) : foregroundColor
        let effective = state.isMuted ? 0 : CGFloat(state.volume)

        if let expandView {
            expandView.setSymbol(symbolName, tint: tint)
            expandView.value = effective
        }
        if let scrubPill {
            scrubPill.setSymbol(symbolName, tint: tint)
            scrubPill.value = effective
        }
        if let iconView {
            let config = NSImage.SymbolConfiguration(pointSize: iconSize, weight: .medium)
            iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Volume")?
                .withSymbolConfiguration(config)
            iconView.contentTintColor = tint
        }
        scrubBar?.value = effective
        percentLabel?.stringValue = "\(Int((effective * 100).rounded()))%"
    }
}

@MainActor
private final class BrightnessWidget: TouchBarWidget {
    let view: NSView
    let handlesConfigGestures = true
    let managesOwnWidth: Bool

    private let subscriberId = UUID()
    private let foregroundColor: NSColor
    private let iconSize: CGFloat
    private let lowSymbol: String
    private let highSymbol: String
    private let subscribe: (UUID, @escaping (Float) -> Void) -> Void
    private let unsubscribe: (UUID) -> Void

    private let scrubPill: ScrubPillView?
    private let expandView: ExpandableScrubView?
    private let iconView: NSImageView?
    private let scrubBar: ScrubBarView?
    private let percentLabel: NSTextField?
    private var currentBrightness: Float = 0.5
    private var settleWork: DispatchWorkItem?

    init(
        item: ItemConfig,
        context: WidgetContext,
        defaultAccent: NSColor,
        lowSymbol: String,
        highSymbol: String,
        subscribe: @escaping (UUID, @escaping (Float) -> Void) -> Void,
        unsubscribe: @escaping (UUID) -> Void,
        setValue: @escaping (Float) -> Void
    ) {
        let theme = context.theme
        self.foregroundColor = NSColor.fromConfig(item.color) ?? theme.foregroundColor
        self.iconSize = CGFloat(item.optionDouble("iconSize") ?? Double(theme.iconSize))
        self.lowSymbol = lowSymbol
        self.highSymbol = highSymbol
        self.subscribe = subscribe
        self.unsubscribe = unsubscribe

        let style = item.optionString("style") ?? ((item.optionBool("showBar") == true) ? "bar" : "expand")
        self.managesOwnWidth = (style == "expand" || style == "pill")
        let accent = NSColor.fromConfig(item.color) ?? defaultAccent
        let bg = NSColor.fromConfig(item.background) ?? theme.pillBackgroundColor

        weak var weakSelf: BrightnessWidget?

        if style == "expand" {
            let collapsedW = CGFloat(item.width ?? item.optionDouble("width") ?? 50)
            let expandedW = CGFloat(item.optionDouble("expandedWidth") ?? 148)
            let ev = ExpandableScrubView(
                collapsedWidth: collapsedW,
                expandedWidth: expandedW,
                height: theme.pillHeight,
                cornerRadius: theme.cornerRadius,
                iconSize: iconSize,
                foregroundColor: foregroundColor,
                backgroundColor: bg,
                accentColor: accent
            )
            self.expandView = ev
            self.scrubPill = nil
            self.iconView = nil
            self.scrubBar = nil
            self.percentLabel = nil

            let tapToggles = item.optionString("tapAction") == "toggle"
            let tile = TouchTile(
                content: ev,
                onInteraction: { [weak host = context.host] in host?.noteUserInteraction() },
                onTap: {
                    if let tap = item.onTap {
                        context.actions.run(tap)
                    } else if tapToggles, let self = weakSelf {
                        let target: Float = self.currentBrightness >= 0.75 ? 0.5 : 1.0
                        setValue(target)
                    } else {
                        weakSelf?.expandTemporarily()
                    }
                },
                onLongPress: item.onLongPress.map { action in { context.actions.run(action) } },
                onPanDelta: { delta in
                    guard let self = weakSelf else { return }
                    let sensitivity = Float(max(expandedW - 40, 110))
                    let next = max(0, min(1, self.currentBrightness + Float(delta) / sensitivity))
                    self.currentBrightness = next
                    setValue(next)
                },
                onPanActive: { active in
                    weakSelf?.setScrubActive(active)
                }
            )
            self.view = tile
            weakSelf = self
        } else if style == "pill" {
            self.expandView = nil
            let pillWidth = CGFloat(item.width ?? item.optionDouble("width") ?? 58)
            let fillStyle: ScrubPillView.FillStyle = (item.optionString("fillStyle") == "line") ? .line : .fill
            let pill = ScrubPillView(
                width: pillWidth,
                height: theme.pillHeight,
                cornerRadius: theme.cornerRadius,
                iconSize: iconSize,
                foregroundColor: foregroundColor,
                backgroundColor: bg,
                accentColor: accent,
                fillStyle: fillStyle
            )
            self.scrubPill = pill
            self.iconView = nil
            self.scrubBar = nil
            self.percentLabel = nil

            let tile = TouchTile(
                content: pill,
                onInteraction: { [weak host = context.host] in host?.noteUserInteraction() },
                onTap: {
                    if let tap = item.onTap {
                        context.actions.run(tap)
                    } else if let self = weakSelf {
                        let target: Float = self.currentBrightness >= 0.75 ? 0.5 : 1.0
                        setValue(target)
                    }
                },
                onLongPress: item.onLongPress.map { action in { context.actions.run(action) } },
                onPanDelta: { delta in
                    guard let self = weakSelf else { return }
                    let sensitivity = Float(max(pillWidth, 110))
                    let next = max(0, min(1, self.currentBrightness + Float(delta) / sensitivity))
                    self.currentBrightness = next
                    setValue(next)
                },
                onPanActive: { active in
                    weakSelf?.setScrubActive(active)
                }
            )
            self.view = tile
            weakSelf = self
        } else {
            self.expandView = nil
            self.scrubPill = nil
            let showBar = item.optionBool("showBar") ?? true
            let showPercent = item.optionBool("showPercent") ?? false
            let barWidth = CGFloat(item.optionDouble("barWidth") ?? 72)

            let stack = NSStackView()
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = 6

            let iv = NSImageView()
            iv.imageScaling = .scaleProportionallyDown
            iv.contentTintColor = foregroundColor
            iv.setContentHuggingPriority(.required, for: .horizontal)
            self.iconView = iv
            stack.addArrangedSubview(iv)

            if showBar {
                let bar = ScrubBarView(barWidth: barWidth, fillColor: accent)
                self.scrubBar = bar
                stack.addArrangedSubview(bar)
            } else {
                self.scrubBar = nil
            }

            if showPercent {
                let label = NSTextField(labelWithString: "50%")
                label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                label.textColor = foregroundColor.withAlphaComponent(0.85)
                label.setContentHuggingPriority(.required, for: .horizontal)
                self.percentLabel = label
                stack.addArrangedSubview(label)
            } else {
                self.percentLabel = nil
            }

            let container = NSView()
            container.wantsLayer = true
            container.layer?.backgroundColor = bg.cgColor
            container.layer?.cornerRadius = theme.cornerRadius
            stack.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
                stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
                stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                container.heightAnchor.constraint(equalToConstant: theme.pillHeight),
            ])

            let tile = TouchTile(
                content: container,
                onInteraction: { [weak host = context.host] in host?.noteUserInteraction() },
                onTap: {
                    if let tap = item.onTap {
                        context.actions.run(tap)
                    } else if let self = weakSelf {
                        let target: Float = self.currentBrightness >= 0.75 ? 0.5 : 1.0
                        setValue(target)
                    }
                },
                onLongPress: item.onLongPress.map { action in { context.actions.run(action) } },
                onPanDelta: { delta in
                    guard let self = weakSelf else { return }
                    let width = self.scrubBar?.bounds.width ?? barWidth
                    let sensitivity = Float(max(width, 90))
                    let next = max(0, min(1, self.currentBrightness + Float(delta) / sensitivity))
                    self.currentBrightness = next
                    setValue(next)
                },
                onPanActive: { active in
                    weakSelf?.setScrubActive(active)
                }
            )
            self.view = tile
            weakSelf = self
        }
    }

    func mount() {
        subscribe(subscriberId) { [weak self] value in
            self?.update(value)
        }
    }

    func unmount() {
        settleWork?.cancel()
        settleWork = nil
        unsubscribe(subscriberId)
    }

    private func expandTemporarily() {
        settleWork?.cancel()
        settleWork = nil
        expandView?.isExpanded = true
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.expandView?.isExpanded = false
            }
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    private func setScrubActive(_ active: Bool) {
        settleWork?.cancel()
        settleWork = nil
        if active {
            expandView?.isExpanded = true
            scrubPill?.isActive = true
            scrubBar?.isActive = true
        } else {
            let delayMs = expandView != nil ? 1000 : 600
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    self?.expandView?.isExpanded = false
                    self?.scrubPill?.isActive = false
                    self?.scrubBar?.isActive = false
                }
            }
            settleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: work)
        }
    }

    private func update(_ value: Float) {
        currentBrightness = value
        let symbolName = value < 0.5 ? lowSymbol : highSymbol

        if let expandView {
            expandView.setSymbol(symbolName, tint: foregroundColor)
            expandView.value = CGFloat(value)
        }
        if let scrubPill {
            scrubPill.setSymbol(symbolName, tint: foregroundColor)
            scrubPill.value = CGFloat(value)
        }
        if let iconView {
            let config = NSImage.SymbolConfiguration(pointSize: iconSize, weight: .medium)
            iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Brightness")?
                .withSymbolConfiguration(config)
        }
        scrubBar?.value = CGFloat(value)
        percentLabel?.stringValue = "\(Int((value * 100).rounded()))%"
    }
}

@MainActor
private final class MediaWidget: TouchBarWidget {
    let view: NSView
    let handlesConfigGestures = true

    init(item: ItemConfig, context: WidgetContext) {
        let theme = context.theme
        let style = item.optionString("style") ?? "grouped"
        let color = NSColor.fromConfig(item.color) ?? theme.foregroundColor
        let bg = NSColor.fromConfig(item.background) ?? theme.pillBackgroundColor
        let iconSize = CGFloat(item.optionDouble("iconSize") ?? Double(theme.iconSize))
        let segWidth = CGFloat(item.optionDouble("segmentWidth") ?? Double(theme.minButtonWidth))
        let interact: () -> Void = { [weak host = context.host] in host?.noteUserInteraction() }

        switch style {
        case "grouped":
            let capsule = NSView()
            capsule.wantsLayer = true
            capsule.layer?.backgroundColor = bg.cgColor
            capsule.layer?.cornerRadius = theme.cornerRadius
            capsule.layer?.masksToBounds = true

            let stack = NSStackView()
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = 0
            stack.translatesAutoresizingMaskIntoConstraints = false
            capsule.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: capsule.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: capsule.trailingAnchor),
                stack.centerYAnchor.constraint(equalTo: capsule.centerYAnchor),
                capsule.heightAnchor.constraint(equalToConstant: theme.pillHeight),
            ])

            let buttons: [(String, Int32)] = [
                ("backward.fill", SystemKeyPoster.nxPrev),
                ("playpause.fill", SystemKeyPoster.nxPlay),
                ("forward.fill", SystemKeyPoster.nxNext),
            ]

            for (index, (symbol, key)) in buttons.enumerated() {
                if index > 0 {
                    let divider = NSView()
                    divider.wantsLayer = true
                    divider.layer?.backgroundColor = NSColor(white: 1, alpha: 0.10).cgColor
                    divider.translatesAutoresizingMaskIntoConstraints = false
                    NSLayoutConstraint.activate([
                        divider.widthAnchor.constraint(equalToConstant: 1),
                        divider.heightAnchor.constraint(equalToConstant: theme.pillHeight - 10),
                    ])
                    stack.addArrangedSubview(divider)
                }

                let inner = PillLabel(
                    symbol: symbol,
                    color: color,
                    background: .clear,
                    iconSize: iconSize,
                    height: theme.pillHeight,
                    cornerRadius: 0,
                    minWidth: segWidth
                )
                let tile = TouchTile(
                    content: inner,
                    onInteraction: interact,
                    onTap: { SystemKeyPoster.postMediaKey(key) }
                )
                stack.addArrangedSubview(tile)
            }
            self.view = capsule

        case "full":
            let stack = NSStackView()
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = 4

            let prev = TouchTile(
                content: PillLabel(symbol: "backward.fill", color: color, background: bg, iconSize: iconSize, height: theme.pillHeight, cornerRadius: theme.cornerRadius, minWidth: segWidth),
                onInteraction: interact,
                onTap: { SystemKeyPoster.postMediaKey(SystemKeyPoster.nxPrev) }
            )
            let play = TouchTile(
                content: PillLabel(symbol: "playpause.fill", color: color, background: bg, iconSize: iconSize, height: theme.pillHeight, cornerRadius: theme.cornerRadius, minWidth: segWidth),
                onInteraction: interact,
                onTap: { SystemKeyPoster.postMediaKey(SystemKeyPoster.nxPlay) }
            )
            let next = TouchTile(
                content: PillLabel(symbol: "forward.fill", color: color, background: bg, iconSize: iconSize, height: theme.pillHeight, cornerRadius: theme.cornerRadius, minWidth: segWidth),
                onInteraction: interact,
                onTap: { SystemKeyPoster.postMediaKey(SystemKeyPoster.nxNext) }
            )

            stack.addArrangedSubview(prev)
            stack.addArrangedSubview(play)
            stack.addArrangedSubview(next)
            self.view = stack

        default:
            let pill = PillLabel(symbol: "playpause.fill", color: color, background: bg, iconSize: iconSize, height: theme.pillHeight, cornerRadius: theme.cornerRadius, minWidth: segWidth)
            var swipeAcc: CGFloat = 0
            var didTrigger = false
            self.view = TouchTile(
                content: pill,
                onInteraction: interact,
                onTap: {
                    SystemKeyPoster.postMediaKey(SystemKeyPoster.nxPlay)
                },
                onPanDelta: { delta in
                    if abs(delta) < 0.01 { return }
                    if didTrigger { return }
                    swipeAcc += delta
                    if swipeAcc >= 24 {
                        didTrigger = true
                        SystemKeyPoster.postMediaKey(SystemKeyPoster.nxNext)
                    } else if swipeAcc <= -24 {
                        didTrigger = true
                        SystemKeyPoster.postMediaKey(SystemKeyPoster.nxPrev)
                    }
                },
                onPanActive: { active in
                    if !active {
                        swipeAcc = 0
                        didTrigger = false
                    }
                }
            )
        }
    }
}

@MainActor
private final class ClockWidget: TouchBarWidget {
    let view: NSView
    private let label = NSTextField(labelWithString: "")
    private let formatter = DateFormatter()
    private var timer: Timer?

    init(item: ItemConfig, context: WidgetContext) {
        let format = item.optionString("format") ?? "HH:mm"
        let fontSize = CGFloat(item.optionDouble("fontSize") ?? 17)
        let color = NSColor.fromConfig(item.color) ?? context.theme.foregroundColor

        formatter.dateFormat = format
        label.font = .monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold)
        label.textColor = color
        label.setContentHuggingPriority(.required, for: .horizontal)
        self.view = label
        update()
    }

    func mount() {
        update()
        timer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.update()
            }
        }
    }

    func unmount() {
        timer?.invalidate()
        timer = nil
    }

    private func update() {
        let str = formatter.string(from: Date())
        if label.stringValue != str {
            label.stringValue = str
        }
    }
}

@MainActor
private final class BatteryWidget: TouchBarWidget {
    let view: NSView
    let handlesConfigGestures = true
    private let pill: PillLabel
    private let onlyOnBattery: Bool
    private let hideWhenFull: Bool
    private let defaultColor: NSColor
    private let customColor: NSColor?
    private var timer: Timer?

    init(item: ItemConfig, context: WidgetContext) {
        let theme = context.theme
        self.onlyOnBattery = item.optionBool("onlyOnBattery") ?? false
        self.hideWhenFull = item.optionBool("hideWhenFull") ?? false
        self.defaultColor = theme.foregroundColor
        self.customColor = NSColor.fromConfig(item.color)

        let bg = NSColor.fromConfig(item.background) ?? .clear
        self.pill = PillLabel(
            title: "—%",
            symbol: "battery.100",
            color: customColor ?? defaultColor,
            background: bg,
            fontSize: 13,
            iconSize: 14,
            height: theme.pillHeight,
            cornerRadius: theme.cornerRadius
        )
        if item.onTap != nil || item.onLongPress != nil {
            self.view = TouchTile(
                content: pill,
                onInteraction: { [weak host = context.host] in host?.noteUserInteraction() },
                onTap: item.onTap.map { action in { context.actions.run(action) } },
                onLongPress: item.onLongPress.map { action in { context.actions.run(action) } }
            )
        } else {
            self.view = pill
        }
        update()
    }

    func mount() {
        update()
        timer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.update()
            }
        }
    }

    func unmount() {
        timer?.invalidate()
        timer = nil
    }

    private func update() {
        guard let state = BatteryService.current() else {
            view.isHidden = true
            return
        }

        if onlyOnBattery && state.isPluggedIn {
            view.isHidden = true
            return
        }
        if hideWhenFull && state.isPluggedIn && state.percentage >= 99 {
            view.isHidden = true
            return
        }

        view.isHidden = false
        pill.setTitle("\(state.percentage)%")

        let symbol: String
        if state.isCharging {
            symbol = "battery.100.bolt"
        } else if state.percentage <= 10 {
            symbol = "battery.0"
        } else if state.percentage <= 30 {
            symbol = "battery.25"
        } else if state.percentage <= 60 {
            symbol = "battery.50"
        } else if state.percentage <= 85 {
            symbol = "battery.75"
        } else {
            symbol = "battery.100"
        }
        pill.setSymbol(symbol)

        if let customColor {
            pill.setColor(customColor)
        } else if state.isCharging {
            pill.setColor(.systemGreen.withAlphaComponent(0.9))
        } else if state.percentage < 10 {
            pill.setColor(.systemRed)
        } else if state.percentage < 20 {
            pill.setColor(.systemOrange)
        } else {
            pill.setColor(defaultColor)
        }
    }
}

@MainActor
private final class ButtonWidget: TouchBarWidget {
    let view: NSView

    init(item: ItemConfig, context: WidgetContext) {
        let theme = context.theme
        let title = item.optionString("label") ?? ""
        let symbol = item.optionString("symbol")
        let color = NSColor.fromConfig(item.color) ?? theme.foregroundColor
        let bg = NSColor.fromConfig(item.background) ?? theme.pillBackgroundColor
        let iconSize = CGFloat(item.optionDouble("iconSize") ?? Double(theme.iconSize))
        let minW = item.optionDouble("minWidth").map { CGFloat($0) }
            ?? (title.isEmpty ? theme.minButtonWidth : nil)

        self.view = PillLabel(
            title: title,
            symbol: symbol,
            color: color,
            background: bg,
            iconSize: iconSize,
            height: theme.pillHeight,
            cornerRadius: theme.cornerRadius,
            minWidth: minW
        )
    }
}

@MainActor
private final class StateButtonWidget: TouchBarWidget {
    let view: NSView
    let handlesConfigGestures = true

    init(item: ItemConfig, context: WidgetContext) {
        let theme = context.theme
        let label = item.optionString("label") ?? (item.optionString("target") ?? "State")
        let symbol = item.optionString("symbol")
        let target = item.optionString("target") ?? ""

        let isActive = context.stateManager.effectiveStateId == target
        let activeColor = NSColor.fromConfig(item.color) ?? .systemTeal
        let color = isActive ? activeColor : theme.foregroundColor
        let bg = NSColor.fromConfig(item.background)
            ?? (isActive ? NSColor(white: 1, alpha: 0.2) : theme.pillBackgroundColor)
        let iconSize = CGFloat(item.optionDouble("iconSize") ?? Double(theme.iconSize))
        let minW = item.optionDouble("minWidth").map { CGFloat($0) }
            ?? (label.isEmpty ? theme.minButtonWidth : nil)

        let pill = PillLabel(
            title: label,
            symbol: symbol,
            color: color,
            background: bg,
            iconSize: iconSize,
            height: theme.pillHeight,
            cornerRadius: theme.cornerRadius,
            minWidth: minW
        )
        self.view = TouchTile(
            content: pill,
            onInteraction: { [weak host = context.host] in host?.noteUserInteraction() },
            onTap: {
                if let tap = item.onTap {
                    context.actions.run(tap)
                } else if !target.isEmpty {
                    if context.configStore.currentConfig.state(for: target)?.isNative == true {
                        context.stateManager.toggleNative()
                    } else {
                        context.stateManager.selectManual(target)
                    }
                }
            },
            onLongPress: item.onLongPress.map { action in { context.actions.run(action) } }
        )
    }
}

@MainActor
private final class LabelWidget: TouchBarWidget {
    let view: NSView

    init(item: ItemConfig, context: WidgetContext) {
        let theme = context.theme
        let text = item.optionString("text") ?? ""
        let symbol = item.optionString("symbol")
        let fontSize = CGFloat(item.optionDouble("fontSize") ?? 13)
        let color = NSColor.fromConfig(item.color) ?? theme.foregroundColor
        let bg = NSColor.fromConfig(item.background) ?? .clear
        self.view = PillLabel(
            title: text,
            symbol: symbol,
            color: color,
            background: bg,
            fontSize: fontSize,
            iconSize: theme.iconSize,
            height: theme.pillHeight,
            cornerRadius: theme.cornerRadius
        )
    }
}

@MainActor
private final class SpacerWidget: TouchBarWidget {
    let view: NSView
    let managesOwnWidth = true

    init(item: ItemConfig) {
        let width = CGFloat(item.width ?? item.optionDouble("width") ?? 12)
        let spacer = NSView(frame: .zero)
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.widthAnchor.constraint(equalToConstant: width).isActive = true
        spacer.heightAnchor.constraint(equalToConstant: 1).isActive = true
        self.view = spacer
    }
}
