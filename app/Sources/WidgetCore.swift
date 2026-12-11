// Core widget protocol, context, theme tokens, registry, and reusable Touch Bar UI primitives.

import AppKit
import QuartzCore

@MainActor
protocol TouchBarWidget: AnyObject {
    /// Root NSView rendered inside the Touch Bar host.
    var view: NSView { get }
    /// Whether this widget directly handles item.onTap / item.onLongPress internally.
    var handlesConfigGestures: Bool { get }
    /// Whether this widget manages its own width constraints (skips TouchBarHost's item.width constraint).
    var managesOwnWidth: Bool { get }
    /// Called after the Touch Bar is presented. Start timers/listeners here.
    func mount()
    /// Called before the Touch Bar is dismissed or rebuilt. Stop all timers/listeners here.
    func unmount()
}

extension TouchBarWidget {
    var handlesConfigGestures: Bool { false }
    var managesOwnWidth: Bool { false }
    func mount() {}
    func unmount() {}
}

@MainActor
struct ResolvedTheme {
    let pillHeight: CGFloat
    let cornerRadius: CGFloat
    let foregroundAlpha: CGFloat
    let pillBackgroundAlpha: CGFloat
    let iconSize: CGFloat
    let minButtonWidth: CGFloat
    let itemSpacing: CGFloat

    var foregroundColor: NSColor {
        NSColor(white: 1, alpha: foregroundAlpha)
    }

    var pillBackgroundColor: NSColor {
        NSColor(white: 1, alpha: pillBackgroundAlpha)
    }

    init(_ config: ThemeConfig) {
        self.pillHeight = CGFloat(max(20, min(30, config.pillHeight ?? 28)))
        self.cornerRadius = CGFloat(max(0, min(15, config.cornerRadius ?? 6)))
        self.foregroundAlpha = CGFloat(max(0.2, min(1.0, config.foregroundAlpha ?? 0.86)))
        self.pillBackgroundAlpha = CGFloat(max(0.0, min(0.5, config.pillBackgroundAlpha ?? 0.13)))
        self.iconSize = CGFloat(max(10, min(22, config.iconSize ?? 16)))
        self.minButtonWidth = CGFloat(max(24, min(120, config.minButtonWidth ?? 46)))
        self.itemSpacing = CGFloat(max(0, min(24, config.itemSpacing ?? 6)))
    }
}

@MainActor
struct WidgetContext {
    let host: TouchBarHost
    let stateManager: StateManager
    let configStore: ConfigStore
    let actions: ActionRunner
    let volume: VolumeService
    let audioDevices: AudioDeviceService
    let pomodoro: PomodoroService
    let nowPlaying: NowPlayingService
    let brightness: BrightnessService
    let kbBrightness: KeyboardBrightnessService
    let ipcTelemetry: IPCTelemetryStore
    let theme: ResolvedTheme
}

@MainActor
final class WidgetRegistry {
    typealias Factory = (ItemConfig, WidgetContext) -> any TouchBarWidget
    private var factories: [String: Factory] = [:]

    func register(_ type: String, factory: @escaping Factory) {
        factories[type] = factory
    }

    func make(for item: ItemConfig, context: WidgetContext) -> (any TouchBarWidget)? {
        factories[item.type]?(item, context)
    }

    func makeOrFallback(for item: ItemConfig, context: WidgetContext) -> any TouchBarWidget {
        if let widget = make(for: item, context: context) {
            return widget
        }
        return StaticWidget(view: PillLabel(
            title: "?\(item.type)",
            color: NSColor(white: 1, alpha: 0.45),
            background: NSColor(white: 1, alpha: 0.08),
            iconSize: context.theme.iconSize,
            height: context.theme.pillHeight,
            cornerRadius: context.theme.cornerRadius
        ))
    }

    static func wrapViewIfNeeded(for widget: any TouchBarWidget, item: ItemConfig, context: WidgetContext) -> NSView {
        guard !widget.handlesConfigGestures, (item.onTap != nil || item.onLongPress != nil) else {
            return widget.view
        }
        return TouchTile(
            content: widget.view,
            padding: 0,
            onInteraction: { [weak host = context.host] in host?.noteUserInteraction() },
            onTap: item.onTap.map { action in { context.actions.run(action) } },
            onLongPress: item.onLongPress.map { action in { context.actions.run(action) } }
        )
    }
}

@MainActor
final class StaticWidget: TouchBarWidget {
    let view: NSView
    let handlesConfigGestures: Bool

    init(view: NSView, handlesConfigGestures: Bool = false) {
        self.view = view
        self.handlesConfigGestures = handlesConfigGestures
    }
}

@MainActor
private final class PassThroughOverlay: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Wraps any NSView with direct Touch Bar tap, long-press, and horizontal swipe/pan handling.
@MainActor
final class TouchTile: NSView, NSGestureRecognizerDelegate {
    private let onInteraction: (() -> Void)?
    private let onTap: (() -> Void)?
    private let onLongPress: (() -> Void)?
    private let onPanDelta: ((CGFloat) -> Void)?
    private let onPanActive: ((Bool) -> Void)?
    private var lastPanX: CGFloat = 0

    private let highlightOverlay = PassThroughOverlay()
    private var clickRecognizer: NSClickGestureRecognizer?
    private var longPressRecognizer: NSPressGestureRecognizer?
    private var panRecognizer: NSPanGestureRecognizer?

    init(
        content: NSView,
        padding: CGFloat = 0,
        onInteraction: (() -> Void)? = nil,
        onTap: (() -> Void)? = nil,
        onLongPress: (() -> Void)? = nil,
        onPanDelta: ((CGFloat) -> Void)? = nil,
        onPanActive: ((Bool) -> Void)? = nil
    ) {
        self.onInteraction = onInteraction
        self.onTap = onTap
        self.onLongPress = onLongPress
        self.onPanDelta = onPanDelta
        self.onPanActive = onPanActive
        super.init(frame: .zero)

        allowedTouchTypes = .direct

        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)

        highlightOverlay.wantsLayer = true
        highlightOverlay.layer?.backgroundColor = NSColor.white.cgColor
        highlightOverlay.layer?.cornerRadius = content.layer?.cornerRadius ?? 6
        highlightOverlay.alphaValue = 0
        highlightOverlay.translatesAutoresizingMaskIntoConstraints = false
        addSubview(highlightOverlay)

        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            highlightOverlay.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            highlightOverlay.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            highlightOverlay.topAnchor.constraint(equalTo: content.topAnchor),
            highlightOverlay.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            heightAnchor.constraint(equalToConstant: 30),
        ])

        if onTap != nil {
            let g = NSClickGestureRecognizer(target: self, action: #selector(handleTap))
            g.allowedTouchTypes = .direct
            g.delegate = self
            addGestureRecognizer(g)
            clickRecognizer = g
        }
        if onLongPress != nil {
            let g = NSPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            g.allowedTouchTypes = .direct
            g.minimumPressDuration = 0.5
            g.delegate = self
            addGestureRecognizer(g)
            longPressRecognizer = g
        }
        if onPanDelta != nil {
            let g = NSPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            g.allowedTouchTypes = .direct
            g.delegate = self
            addGestureRecognizer(g)
            panRecognizer = g
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func gestureRecognizer(
        _ gestureRecognizer: NSGestureRecognizer,
        shouldRequireFailureOf otherGestureRecognizer: NSGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === clickRecognizer &&
            (otherGestureRecognizer === panRecognizer || otherGestureRecognizer === longPressRecognizer) {
            return true
        }
        return false
    }

    override func touchesBegan(with event: NSEvent) {
        super.touchesBegan(with: event)
        setHighlighted(true)
    }

    override func touchesEnded(with event: NSEvent) {
        super.touchesEnded(with: event)
        setHighlighted(false)
    }

    override func touchesCancelled(with event: NSEvent) {
        super.touchesCancelled(with: event)
        setHighlighted(false)
    }

    private func setHighlighted(_ highlighted: Bool) {
        let targetAlpha: CGFloat = highlighted ? 0.12 : 0
        if highlighted {
            highlightOverlay.alphaValue = targetAlpha
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                highlightOverlay.animator().alphaValue = 0
            }
        }
    }

    @objc private func handleTap() {
        setHighlighted(false)
        onInteraction?()
        onTap?()
    }

    @objc private func handleLongPress(_ g: NSPressGestureRecognizer) {
        if g.state == .began {
            onInteraction?()
            onLongPress?()
        } else if g.state == .ended || g.state == .cancelled || g.state == .failed {
            setHighlighted(false)
        }
    }

    @objc private func handlePan(_ g: NSPanGestureRecognizer) {
        let coordView = superview ?? self
        let tx = g.translation(in: coordView).x
        switch g.state {
        case .began:
            onInteraction?()
            onPanActive?(true)
            lastPanX = tx
        case .changed:
            onInteraction?()
            let delta = tx - lastPanX
            lastPanX = tx
            onPanDelta?(delta)
        case .ended, .cancelled, .failed:
            lastPanX = 0
            setHighlighted(false)
            onPanActive?(false)
        default:
            lastPanX = 0
        }
    }
}

/// Native-proportioned pill button/badge for the Touch Bar.
@MainActor
final class PillLabel: NSView {
    private let stack = NSStackView()
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let iconSize: CGFloat
    private var currentSymbol: String?

    init(
        title: String = "",
        symbol: String? = nil,
        color: NSColor = NSColor(white: 1, alpha: 0.86),
        background: NSColor = NSColor(white: 1, alpha: 0.13),
        fontSize: CGFloat = 13,
        iconSize: CGFloat = 16,
        height: CGFloat = 28,
        cornerRadius: CGFloat = 6,
        minWidth: CGFloat? = nil
    ) {
        self.iconSize = iconSize
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = background.cgColor
        layer?.cornerRadius = cornerRadius

        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = color
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        label.stringValue = title
        label.font = .monospacedDigitSystemFont(ofSize: fontSize, weight: .medium)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fill
        stack.spacing = 5
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setContentHuggingPriority(.required, for: .horizontal)
        stack.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(stack)

        if let symbol, !symbol.isEmpty {
            stack.addArrangedSubview(iconView)
        }
        if !title.isEmpty {
            stack.addArrangedSubview(label)
        }

        setSymbol(symbol)
        label.isHidden = title.isEmpty

        let hugWidth = widthAnchor.constraint(equalTo: stack.widthAnchor, constant: 20)
        hugWidth.priority = .init(200)

        var constraints = [
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            hugWidth,
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: height),
        ]
        if let minWidth, minWidth > 0 {
            constraints.append(widthAnchor.constraint(greaterThanOrEqualToConstant: minWidth))
        }
        NSLayoutConstraint.activate(constraints)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setTitle(_ title: String) {
        if label.stringValue != title {
            label.stringValue = title
        }
        label.isHidden = title.isEmpty
        if !title.isEmpty && label.superview == nil {
            stack.addArrangedSubview(label)
        }
    }

    func setSymbol(_ symbol: String?) {
        let normalized = (symbol?.isEmpty == false) ? symbol : nil
        guard normalized != currentSymbol else { return }
        currentSymbol = normalized
        if let normalized {
            let config = NSImage.SymbolConfiguration(pointSize: iconSize, weight: .medium)
            iconView.image = NSImage(systemSymbolName: normalized, accessibilityDescription: nil)?.withSymbolConfiguration(config)
            iconView.isHidden = iconView.image == nil
            if iconView.image != nil && iconView.superview == nil {
                stack.insertArrangedSubview(iconView, at: 0)
            }
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }
    }

    func setColor(_ color: NSColor) {
        label.textColor = color
        iconView.contentTintColor = color
    }

    func setBackground(_ color: NSColor) {
        layer?.backgroundColor = color.cgColor
    }
}

/// Stock-proportioned scrub pill: calm keycap with subtle level gauge, live % on drag.
@MainActor
final class ScrubPillView: NSView {
    enum FillStyle {
        case fill
        case line
    }

    var value: CGFloat = 0.5 {
        didSet {
            let clamped = max(0, min(1, value))
            if value != clamped { value = clamped }
            updateValueLabel()
            needsDisplay = true
        }
    }

    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            updateActiveAppearance()
            needsDisplay = true
        }
    }

    private let accentColor: NSColor
    private let baseBackground: NSColor
    private let cornerRadius: CGFloat
    private let fillStyle: FillStyle
    private let iconSize: CGFloat
    private let pillWidth: CGFloat
    private let pillHeight: CGFloat

    private let stack = NSStackView()
    private let iconView = NSImageView()
    private let valueLabel = NSTextField(labelWithString: "")
    private var currentSymbol: String?

    init(
        width: CGFloat = 56,
        height: CGFloat = 28,
        cornerRadius: CGFloat = 6,
        iconSize: CGFloat = 16,
        foregroundColor: NSColor = NSColor(white: 1, alpha: 0.86),
        backgroundColor: NSColor = NSColor(white: 1, alpha: 0.13),
        accentColor: NSColor = .systemTeal,
        fillStyle: FillStyle = .fill
    ) {
        self.pillWidth = width
        self.pillHeight = height
        self.cornerRadius = cornerRadius
        self.iconSize = iconSize
        self.baseBackground = backgroundColor
        self.accentColor = accentColor
        self.fillStyle = fillStyle
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = foregroundColor
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        valueLabel.textColor = foregroundColor
        valueLabel.isHidden = true
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)

        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(valueLabel)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthAnchor.constraint(greaterThanOrEqualToConstant: width),
            heightAnchor.constraint(equalToConstant: height),
        ])
        setContentHuggingPriority(.init(800), for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: pillWidth, height: pillHeight)
    }

    func setSymbol(_ symbol: String, tint: NSColor) {
        if currentSymbol != symbol {
            currentSymbol = symbol
            let config = NSImage.SymbolConfiguration(pointSize: iconSize, weight: .medium)
            iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
        }
        iconView.contentTintColor = tint
    }

    private func updateActiveAppearance() {
        valueLabel.isHidden = !isActive
        updateValueLabel()
    }

    private func updateValueLabel() {
        guard isActive else { return }
        valueLabel.stringValue = "\(Int((value * 100).rounded()))%"
    }

    override func draw(_ dirtyRect: NSRect) {
        let bgPath = NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)
        baseBackground.setFill()
        bgPath.fill()

        guard value > 0.005 else { return }

        switch fillStyle {
        case .fill:
            var fillRect = bounds
            fillRect.size.width = bounds.width * value
            let fillColor = isActive
                ? accentColor.withAlphaComponent(0.30)
                : NSColor(white: 1, alpha: 0.12)
            fillColor.setFill()
            NSGraphicsContext.saveGraphicsState()
            bgPath.addClip()
            NSBezierPath(rect: fillRect).fill()
            NSGraphicsContext.restoreGraphicsState()

        case .line:
            let lineRect = NSRect(x: 0, y: 0, width: bounds.width * value, height: 2.5)
            let lineColor = isActive
                ? accentColor.withAlphaComponent(0.95)
                : NSColor(white: 1, alpha: 0.45)
            lineColor.setFill()
            NSGraphicsContext.saveGraphicsState()
            bgPath.addClip()
            NSBezierPath(rect: lineRect).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

/// Stock-proportioned button that expands into an inline slider bar when pressed/scrubbed.
@MainActor
final class ExpandableScrubView: NSView {
    var value: CGFloat {
        get { scrubBar.value }
        set {
            scrubBar.value = newValue
            percentLabel.stringValue = "\(Int((scrubBar.value * 100).rounded()))%"
        }
    }

    var isExpanded = false {
        didSet {
            guard isExpanded != oldValue else { return }
            updateExpandedState()
        }
    }

    private let collapsedWidth: CGFloat
    private let expandedWidth: CGFloat
    private let collapsedIconInset: CGFloat
    private let expandedIconInset: CGFloat
    private var widthConstraint: NSLayoutConstraint!
    private var iconLeadingConstraint: NSLayoutConstraint!

    private let iconView = NSImageView()
    private let scrubBar: ScrubBarView
    private let percentLabel = NSTextField(labelWithString: "50%")
    private let iconSize: CGFloat
    private var currentSymbol: String?

    init(
        collapsedWidth: CGFloat = 50,
        expandedWidth: CGFloat = 132,
        height: CGFloat = 28,
        cornerRadius: CGFloat = 6,
        iconSize: CGFloat = 16,
        foregroundColor: NSColor = NSColor(white: 1, alpha: 0.86),
        backgroundColor: NSColor = NSColor(white: 1, alpha: 0.13),
        accentColor: NSColor = .systemTeal
    ) {
        self.collapsedWidth = collapsedWidth
        self.expandedWidth = max(collapsedWidth, expandedWidth)
        self.iconSize = iconSize

        let iconSlotWidth = ceil(iconSize + 4)
        self.collapsedIconInset = max(6, (collapsedWidth - iconSlotWidth) / 2)
        self.expandedIconInset = min(10, self.collapsedIconInset)

        let percentWidth: CGFloat = 32
        let barW = max(44, self.expandedWidth - self.expandedIconInset - iconSlotWidth - 6 - 6 - percentWidth - 8)
        self.scrubBar = ScrubBarView(barWidth: barW, fillColor: accentColor)
        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = backgroundColor.cgColor
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true

        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = foregroundColor
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(iconView)

        scrubBar.translatesAutoresizingMaskIntoConstraints = false
        scrubBar.isActive = true
        scrubBar.alphaValue = 0
        addSubview(scrubBar)

        percentLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        percentLabel.textColor = foregroundColor.withAlphaComponent(0.85)
        percentLabel.alignment = .right
        percentLabel.translatesAutoresizingMaskIntoConstraints = false
        percentLabel.alphaValue = 0
        percentLabel.setContentHuggingPriority(.required, for: .horizontal)
        percentLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(percentLabel)

        widthConstraint = widthAnchor.constraint(equalToConstant: collapsedWidth)
        iconLeadingConstraint = iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: collapsedIconInset)

        NSLayoutConstraint.activate([
            widthConstraint,
            heightAnchor.constraint(equalToConstant: height),
            iconLeadingConstraint,
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: iconSlotWidth),
            scrubBar.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            scrubBar.centerYAnchor.constraint(equalTo: centerYAnchor),
            scrubBar.widthAnchor.constraint(equalToConstant: barW),
            scrubBar.heightAnchor.constraint(equalToConstant: height),
            percentLabel.leadingAnchor.constraint(equalTo: scrubBar.trailingAnchor, constant: 6),
            percentLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            percentLabel.widthAnchor.constraint(equalToConstant: percentWidth),
        ])
        setContentHuggingPriority(.init(800), for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setSymbol(_ symbol: String, tint: NSColor) {
        if currentSymbol != symbol {
            currentSymbol = symbol
            let config = NSImage.SymbolConfiguration(pointSize: iconSize, weight: .medium)
            iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
        }
        iconView.contentTintColor = tint
    }

    private func updateExpandedState() {
        let targetWidth = isExpanded ? expandedWidth : collapsedWidth
        let targetInset = isExpanded ? expandedIconInset : collapsedIconInset
        let targetAlpha: CGFloat = isExpanded ? 1.0 : 0.0
        let layoutRoot = superview?.superview ?? superview ?? self

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = isExpanded ? 0.18 : 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: isExpanded ? .easeOut : .easeInEaseOut)
            ctx.allowsImplicitAnimation = true
            widthConstraint.animator().constant = targetWidth
            iconLeadingConstraint.animator().constant = targetInset
            scrubBar.animator().alphaValue = targetAlpha
            percentLabel.animator().alphaValue = targetAlpha
            layoutRoot.layoutSubtreeIfNeeded()
        }
    }
}

/// Custom-drawn CoreGraphics slider bar.
@MainActor
final class ScrubBarView: NSView {
    var value: CGFloat = 0.5 {
        didSet {
            let clamped = max(0, min(1, value))
            if value != clamped { value = clamped }
            needsDisplay = true
        }
    }
    var isActive = false { didSet { needsDisplay = true } }
    var fillColor: NSColor = .systemTeal { didSet { needsDisplay = true } }
    var barWidth: CGFloat

    init(barWidth: CGFloat = 72, fillColor: NSColor = .systemTeal) {
        self.barWidth = barWidth
        self.fillColor = fillColor
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: barWidth, height: 28) }

    override func draw(_ dirtyRect: NSRect) {
        let track = bounds.insetBy(dx: 0, dy: (bounds.height - 6) / 2)
        NSColor(white: 1, alpha: 0.14).setFill()
        NSBezierPath(roundedRect: track, xRadius: 3, yRadius: 3).fill()

        var fill = track
        fill.size.width = track.width * value
        if fill.width > 0 {
            let barColor = isActive ? fillColor : NSColor(white: 1, alpha: 0.50)
            barColor.setFill()
            NSBezierPath(roundedRect: fill, xRadius: 3, yRadius: 3).fill()
        }
    }
}
