// Pass 7 rich daily-driver Touch Bar widgets: audioOutput, micMute, pomodoro, nowPlaying, and appDock.

import AppKit

/// Compact OLED pill with optional SF Symbol, single-line truncating label, and optional bottom progress underline.
@MainActor
final class CompactPillView: NSView {
    private let stack = NSStackView()
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let progressTrack = NSView()
    private let progressFill = NSView()
    private var progressWidthConstraint: NSLayoutConstraint?

    private let iconSize: CGFloat
    private let cornerRadius: CGFloat
    private var currentSymbol: String?
    private var showProgress: Bool = false
    private var progressValue: CGFloat = 0

    init(
        title: String = "",
        symbol: String? = nil,
        color: NSColor = NSColor(white: 1, alpha: 0.86),
        background: NSColor = NSColor(white: 1, alpha: 0.13),
        fontSize: CGFloat = 13,
        iconSize: CGFloat = 16,
        height: CGFloat = 28,
        cornerRadius: CGFloat = 6,
        minWidth: CGFloat? = nil,
        maxWidth: CGFloat? = nil,
        fixedIconWidth: CGFloat? = nil,
        labelCompressionResistance: NSLayoutConstraint.Priority = .init(600),
        monospacedDigits: Bool = true
    ) {
        self.iconSize = iconSize
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)

        wantsLayer = true
        layer?.backgroundColor = background.cgColor
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true

        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = color
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        if let fixedIconWidth, fixedIconWidth > 0 {
            iconView.widthAnchor.constraint(equalToConstant: fixedIconWidth).isActive = true
        }

        label.stringValue = title
        label.font = monospacedDigits
            ? .monospacedDigitSystemFont(ofSize: fontSize, weight: .medium)
            : .systemFont(ofSize: fontSize, weight: .medium)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        label.setContentCompressionResistancePriority(labelCompressionResistance, for: .horizontal)

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fill
        stack.spacing = 5
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(label)

        progressTrack.wantsLayer = true
        progressTrack.layer?.backgroundColor = NSColor(white: 1, alpha: 0.14).cgColor
        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.isHidden = true
        addSubview(progressTrack)

        progressFill.wantsLayer = true
        progressFill.layer?.backgroundColor = color.cgColor
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.addSubview(progressFill)

        setSymbol(symbol)
        label.isHidden = title.isEmpty

        let leading = stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 9)
        let trailing = stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -9)
        let hugWidth = widthAnchor.constraint(equalTo: stack.widthAnchor, constant: 18)
        hugWidth.priority = .init(450)

        var constraints: [NSLayoutConstraint] = [
            leading,
            trailing,
            hugWidth,
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: height),
            progressTrack.leadingAnchor.constraint(equalTo: leadingAnchor),
            progressTrack.trailingAnchor.constraint(equalTo: trailingAnchor),
            progressTrack.bottomAnchor.constraint(equalTo: bottomAnchor),
            progressTrack.heightAnchor.constraint(equalToConstant: 2),
            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
        ]

        if let minWidth, minWidth > 0 {
            constraints.append(widthAnchor.constraint(greaterThanOrEqualToConstant: minWidth))
        }
        if let maxWidth, maxWidth > 0 {
            constraints.append(widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth))
        }
        NSLayoutConstraint.activate(constraints)
        updateProgressConstraint()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setTitle(_ title: String) {
        if label.stringValue != title {
            label.stringValue = title
        }
        label.isHidden = title.isEmpty
    }

    func setSymbol(_ symbol: String?) {
        let normalized = (symbol?.isEmpty == false) ? symbol : nil
        guard normalized != currentSymbol else { return }
        currentSymbol = normalized
        if let normalized {
            let config = NSImage.SymbolConfiguration(pointSize: iconSize, weight: .medium)
            iconView.image = NSImage(systemSymbolName: normalized, accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
            iconView.isHidden = iconView.image == nil
        } else {
            iconView.image = nil
            iconView.isHidden = true
        }
    }

    func setColor(_ color: NSColor) {
        label.textColor = color
        iconView.contentTintColor = color
        progressFill.layer?.backgroundColor = color.cgColor
    }

    func setBackground(_ color: NSColor) {
        layer?.backgroundColor = color.cgColor
    }

    func setProgress(_ value: CGFloat?, visible: Bool, tint: NSColor? = nil) {
        let clamped = max(0, min(1, value ?? 0))
        showProgress = visible
        progressTrack.isHidden = !visible
        if let tint {
            progressFill.layer?.backgroundColor = tint.cgColor
        }
        if abs(progressValue - clamped) > 0.002 || progressWidthConstraint == nil {
            progressValue = clamped
            updateProgressConstraint()
        }
    }

    private func updateProgressConstraint() {
        progressWidthConstraint?.isActive = false
        let c = progressFill.widthAnchor.constraint(
            equalTo: progressTrack.widthAnchor,
            multiplier: max(0.0001, progressValue)
        )
        c.isActive = true
        progressWidthConstraint = c
        progressFill.isHidden = !showProgress || progressValue <= 0.002
    }
}

// MARK: - AudioOutputWidget

@MainActor
final class AudioOutputWidget: TouchBarWidget {
    let view: NSView
    let handlesConfigGestures = true

    private let context: WidgetContext
    private let subscriberId = UUID()
    private let showName: Bool
    private let shortName: Bool
    private let excludeNames: [String]
    private let pill: CompactPillView

    init(item: ItemConfig, context: WidgetContext) {
        self.context = context
        let theme = context.theme
        self.showName = item.optionBool("showName") ?? true
        self.shortName = item.optionBool("shortName") ?? true
        self.excludeNames = AudioDeviceService.parseStringList(item.options?["exclude"])

        let color = NSColor.fromConfig(item.color) ?? theme.foregroundColor
        let bg = NSColor.fromConfig(item.background) ?? theme.pillBackgroundColor
        let iconSize = CGFloat(item.optionDouble("iconSize") ?? Double(theme.iconSize))
        let maxW = item.width == nil
            ? CGFloat(max(60, min(240, item.optionDouble("maxWidth") ?? 130)))
            : nil

        self.pill = CompactPillView(
            title: showName ? "Audio" : "",
            symbol: "speaker.wave.2.fill",
            color: color,
            background: bg,
            fontSize: 12.5,
            iconSize: iconSize,
            height: theme.pillHeight,
            cornerRadius: theme.cornerRadius,
            minWidth: item.width == nil ? (showName ? 72 : theme.minButtonWidth) : nil,
            maxWidth: maxW,
            fixedIconWidth: ceil(iconSize + 4),
            labelCompressionResistance: .init(650),
            monospacedDigits: false
        )

        let excludes = self.excludeNames
        self.view = TouchTile(
            content: pill,
            onInteraction: { [weak host = context.host] in host?.noteUserInteraction() },
            onTap: {
                if let tap = item.onTap {
                    context.actions.run(tap)
                } else {
                    context.audioDevices.cycleOutputDevice(excludeNames: excludes)
                }
            },
            onLongPress: {
                if let longPress = item.onLongPress {
                    context.actions.run(longPress)
                } else if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
        )
    }

    func mount() {
        context.audioDevices.addOutputSubscriber(subscriberId) { [weak self] state in
            self?.render(state)
        }
    }

    func unmount() {
        context.audioDevices.removeOutputSubscriber(subscriberId)
    }

    private func render(_ state: AudioOutputState) {
        guard let current = state.currentDevice else {
            pill.setSymbol("speaker.slash.fill")
            pill.setTitle(showName ? "No Output" : "")
            return
        }
        pill.setSymbol(AudioDeviceService.symbolName(for: current))
        if showName {
            let display = shortName ? AudioDeviceService.shortDeviceName(current.name) : current.name
            pill.setTitle(display)
        } else {
            pill.setTitle("")
        }
    }
}

// MARK: - MicMuteWidget

@MainActor
final class MicMuteWidget: TouchBarWidget {
    let view: NSView
    let handlesConfigGestures = true

    private let context: WidgetContext
    private let subscriberId = UUID()
    private let showLabel: Bool
    private let activeColor: NSColor
    private let mutedColor: NSColor
    private let normalBg: NSColor
    private let mutedBg: NSColor
    private let pill: CompactPillView

    init(item: ItemConfig, context: WidgetContext) {
        self.context = context
        let theme = context.theme
        self.showLabel = item.optionBool("showLabel") ?? false
        self.activeColor = NSColor.fromConfig(item.optionString("activeColor"))
            ?? NSColor.fromConfig(item.color)
            ?? theme.foregroundColor
        self.mutedColor = NSColor.fromConfig(item.optionString("mutedColor")) ?? .systemRed
        self.normalBg = NSColor.fromConfig(item.background) ?? theme.pillBackgroundColor
        self.mutedBg = mutedColor.withAlphaComponent(0.24)

        let iconSize = CGFloat(item.optionDouble("iconSize") ?? Double(theme.iconSize))
        let minW = CGFloat(item.optionDouble("minWidth") ?? Double(theme.minButtonWidth))

        self.pill = CompactPillView(
            title: showLabel ? "Mic" : "",
            symbol: "mic.fill",
            color: activeColor,
            background: normalBg,
            fontSize: 12.5,
            iconSize: iconSize,
            height: theme.pillHeight,
            cornerRadius: theme.cornerRadius,
            minWidth: minW,
            labelCompressionResistance: .required,
            monospacedDigits: false
        )

        self.view = TouchTile(
            content: pill,
            onInteraction: { [weak host = context.host] in host?.noteUserInteraction() },
            onTap: {
                if let tap = item.onTap {
                    context.actions.run(tap)
                } else {
                    context.audioDevices.toggleMicMute()
                }
            },
            onLongPress: {
                if let longPress = item.onLongPress {
                    context.actions.run(longPress)
                } else if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
        )
    }

    func mount() {
        context.audioDevices.addMicSubscriber(subscriberId) { [weak self] state in
            self?.render(state)
        }
    }

    func unmount() {
        context.audioDevices.removeMicSubscriber(subscriberId)
    }

    private func render(_ state: MicMuteState) {
        if !state.isSupported {
            pill.setSymbol("mic.slash")
            pill.setColor(activeColor.withAlphaComponent(0.45))
            pill.setBackground(normalBg)
            pill.setTitle(showLabel ? "No Mic" : "")
            return
        }

        if state.isMuted {
            pill.setSymbol("mic.slash.fill")
            pill.setColor(mutedColor)
            pill.setBackground(mutedBg)
            pill.setTitle(showLabel ? "Muted" : "")
        } else {
            pill.setSymbol("mic.fill")
            pill.setColor(activeColor)
            pill.setBackground(normalBg)
            pill.setTitle(showLabel ? "Mic" : "")
        }
    }
}

// MARK: - PomodoroWidget

@MainActor
final class PomodoroWidget: TouchBarWidget {
    let view: NSView
    let handlesConfigGestures = true

    private let context: WidgetContext
    private let subscriberId = UUID()
    private let config: PomodoroConfig
    private let playSound: Bool
    private let showProgressBar: Bool
    private let defaultColor: NSColor
    private let customWorkColor: NSColor?
    private let pill: CompactPillView

    init(item: ItemConfig, context: WidgetContext) {
        self.context = context
        let theme = context.theme

        let workMin = max(1, min(120, item.optionDouble("workMinutes") ?? 25))
        let shortMin = max(1, min(60, item.optionDouble("shortBreakMinutes") ?? 5))
        let longMin = max(1, min(60, item.optionDouble("longBreakMinutes") ?? 15))
        let sessions = max(1, min(12, Int((item.optionDouble("sessionsBeforeLongBreak") ?? 4).rounded())))
        self.config = PomodoroConfig(
            workSeconds: Int((workMin * 60).rounded()),
            shortBreakSeconds: Int((shortMin * 60).rounded()),
            longBreakSeconds: Int((longMin * 60).rounded()),
            sessionsBeforeLongBreak: sessions
        )
        self.playSound = item.optionBool("playSound") ?? true
        self.showProgressBar = item.optionBool("showProgressBar") ?? true
        self.defaultColor = theme.foregroundColor
        self.customWorkColor = NSColor.fromConfig(item.color)

        let bg = NSColor.fromConfig(item.background) ?? theme.pillBackgroundColor
        let iconSize = CGFloat(item.optionDouble("iconSize") ?? Double(theme.iconSize))

        self.pill = CompactPillView(
            title: String(format: "%02d:00", Int(workMin.rounded())),
            symbol: "timer",
            color: defaultColor,
            background: bg,
            fontSize: 13,
            iconSize: iconSize,
            height: theme.pillHeight,
            cornerRadius: theme.cornerRadius,
            minWidth: item.width == nil ? 86 : nil,
            fixedIconWidth: ceil(iconSize + 4),
            labelCompressionResistance: .required,
            monospacedDigits: true
        )

        self.view = TouchTile(
            content: pill,
            onInteraction: { [weak host = context.host] in host?.noteUserInteraction() },
            onTap: {
                if let tap = item.onTap {
                    context.actions.run(tap)
                } else {
                    context.pomodoro.startOrToggle()
                }
            },
            onLongPress: {
                if let longPress = item.onLongPress {
                    context.actions.run(longPress)
                } else {
                    context.pomodoro.reset()
                }
            }
        )
    }

    func mount() {
        context.pomodoro.configure(config, playSound: playSound)
        context.pomodoro.addSubscriber(subscriberId) { [weak self] snap in
            self?.render(snap)
        }
    }

    func unmount() {
        context.pomodoro.removeSubscriber(subscriberId)
    }

    private func render(_ snapshot: PomodoroSnapshot) {
        pill.setTitle(snapshot.formattedTime)

        switch snapshot.phase {
        case .idle:
            pill.setSymbol("timer")
            pill.setColor(defaultColor)
            pill.setProgress(0, visible: false)

        case .work:
            let tint = snapshot.isPaused ? NSColor.systemYellow : (customWorkColor ?? NSColor.systemOrange)
            pill.setSymbol(snapshot.isPaused ? "pause.fill" : "flame.fill")
            pill.setColor(tint)
            pill.setProgress(CGFloat(snapshot.progress), visible: showProgressBar, tint: tint)

        case .shortBreak, .longBreak:
            let tint = snapshot.isPaused ? NSColor.systemYellow : NSColor.systemGreen
            pill.setSymbol(snapshot.isPaused ? "pause.fill" : "cup.and.saucer.fill")
            pill.setColor(tint)
            pill.setProgress(CGFloat(snapshot.progress), visible: showProgressBar, tint: tint)
        }
    }
}

// MARK: - NowPlayingWidget

@MainActor
final class NowPlayingWidget: TouchBarWidget {
    let view: NSView
    let handlesConfigGestures = true

    private let context: WidgetContext
    private let subscriberId = UUID()
    private let showArtist: Bool
    private let hideWhenIdle: Bool
    private let placeholder: String
    private let activeColor: NSColor
    private let idleColor: NSColor
    private let maxChars: Int
    private let pill: CompactPillView

    init(item: ItemConfig, context: WidgetContext) {
        self.context = context
        let theme = context.theme
        self.showArtist = item.optionBool("showArtist") ?? true
        self.hideWhenIdle = item.optionBool("hideWhenIdle") ?? false
        self.placeholder = item.optionString("placeholder") ?? "Not Playing"
        self.activeColor = NSColor.fromConfig(item.color) ?? theme.foregroundColor
        self.idleColor = activeColor.withAlphaComponent(0.50)

        let resolvedMaxW = CGFloat(max(80, min(360, item.optionDouble("maxWidth") ?? 200)))
        self.maxChars = max(14, Int((resolvedMaxW - 36) / 6.2))

        let bg = NSColor.fromConfig(item.background) ?? theme.pillBackgroundColor
        let iconSize = CGFloat(item.optionDouble("iconSize") ?? Double(theme.iconSize))

        self.pill = CompactPillView(
            title: placeholder,
            symbol: "music.note",
            color: idleColor,
            background: bg,
            fontSize: 12.5,
            iconSize: iconSize,
            height: theme.pillHeight,
            cornerRadius: theme.cornerRadius,
            minWidth: 72,
            maxWidth: item.width == nil ? resolvedMaxW : nil,
            fixedIconWidth: ceil(iconSize + 2),
            labelCompressionResistance: .init(350),
            monospacedDigits: false
        )

        var swipeAcc: CGFloat = 0
        var didTrigger = false

        self.view = TouchTile(
            content: pill,
            onInteraction: { [weak host = context.host] in host?.noteUserInteraction() },
            onTap: {
                if let tap = item.onTap {
                    context.actions.run(tap)
                } else {
                    SystemKeyPoster.postMediaKey(SystemKeyPoster.nxPlay)
                    context.nowPlaying.refreshSoon()
                }
            },
            onLongPress: {
                if let longPress = item.onLongPress {
                    context.actions.run(longPress)
                } else {
                    context.nowPlaying.activateCurrentPlayer()
                }
            },
            onPanDelta: { delta in
                if abs(delta) < 0.01 || didTrigger { return }
                swipeAcc += delta
                if swipeAcc >= 28 {
                    didTrigger = true
                    SystemKeyPoster.postMediaKey(SystemKeyPoster.nxNext)
                    context.nowPlaying.refreshSoon()
                } else if swipeAcc <= -28 {
                    didTrigger = true
                    SystemKeyPoster.postMediaKey(SystemKeyPoster.nxPrev)
                    context.nowPlaying.refreshSoon()
                }
            },
            onPanActive: { active in
                if !active {
                    swipeAcc = 0
                    didTrigger = false
                }
            }
        )

        render(nil)
    }

    func mount() {
        context.nowPlaying.addSubscriber(subscriberId) { [weak self] info in
            self?.render(info)
        }
    }

    func unmount() {
        context.nowPlaying.removeSubscriber(subscriberId)
    }

    private func render(_ info: NowPlayingInfo?) {
        guard let info, !info.isEmpty else {
            if hideWhenIdle {
                view.isHidden = true
            } else {
                view.isHidden = false
                pill.setSymbol("music.note")
                pill.setTitle(placeholder)
                pill.setColor(idleColor)
            }
            return
        }

        view.isHidden = false
        pill.setSymbol(info.isPlaying ? "pause.fill" : "play.fill")
        pill.setTitle(NowPlayingService.formatDisplayText(info, showArtist: showArtist, maxChars: maxChars))
        pill.setColor(info.isPlaying ? activeColor : activeColor.withAlphaComponent(0.75))
    }
}

// MARK: - AppDockModel & AppDockWidget

enum AppDockMode: String, Equatable, Sendable {
    case running
    case pinned
    case pinnedAndRunning
}

struct AppDockEntry: Equatable, Sendable {
    let bundleId: String
    let name: String
    let isRunning: Bool
    let isActive: Bool
}

enum AppDockModel {
    nonisolated static func parseBundleList(_ raw: JSONValue?) -> [String] {
        AudioDeviceService.parseStringList(raw)
    }

    nonisolated static func selectEntries(
        mode: AppDockMode,
        pinnedBundleIds: [String],
        runningApps: [AppDockEntry],
        mruOrder: [String],
        excludeBundleIds: Set<String>,
        maxApps: Int
    ) -> [AppDockEntry] {
        let cap = max(1, min(12, maxApps))

        var runningById: [String: AppDockEntry] = [:]
        var filteredRunning: [AppDockEntry] = []
        for entry in runningApps {
            guard !entry.bundleId.isEmpty,
                  !excludeBundleIds.contains(entry.bundleId),
                  runningById[entry.bundleId] == nil else {
                continue
            }
            runningById[entry.bundleId] = entry
            filteredRunning.append(entry)
        }

        var mruRank: [String: Int] = [:]
        for (idx, id) in mruOrder.enumerated() where mruRank[id] == nil {
            mruRank[id] = idx
        }

        let sortedRunning = filteredRunning.enumerated().sorted { lhs, rhs in
            let lRank = mruRank[lhs.element.bundleId] ?? Int.max
            let rRank = mruRank[rhs.element.bundleId] ?? Int.max
            if lRank != rRank {
                return lRank < rRank
            }
            return lhs.offset < rhs.offset
        }.map(\.element)

        var result: [AppDockEntry] = []
        var seen: Set<String> = []

        func appendPinned() {
            for rawId in pinnedBundleIds {
                let id = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty, !excludeBundleIds.contains(id), !seen.contains(id) else {
                    continue
                }
                seen.insert(id)
                if let running = runningById[id] {
                    result.append(running)
                } else {
                    let fallbackName = id.split(separator: ".").last.map(String.init) ?? id
                    result.append(AppDockEntry(
                        bundleId: id,
                        name: fallbackName,
                        isRunning: false,
                        isActive: false
                    ))
                }
                if result.count >= cap { break }
            }
        }

        func appendRunning() {
            for entry in sortedRunning {
                guard !seen.contains(entry.bundleId) else { continue }
                seen.insert(entry.bundleId)
                result.append(entry)
                if result.count >= cap { break }
            }
        }

        switch mode {
        case .running:
            appendRunning()
        case .pinned:
            appendPinned()
        case .pinnedAndRunning:
            appendPinned()
            if result.count < cap {
                appendRunning()
            }
        }

        return result
    }
}

@MainActor
final class AppDockWidget: TouchBarWidget {
    let view: NSView
    let handlesConfigGestures = true
    let managesOwnWidth = true

    private let context: WidgetContext
    private let mode: AppDockMode
    private let pinnedBundleIds: [String]
    private let pinnedAppURLs: [String: URL]
    private let excludeBundleIds: Set<String>
    private let maxApps: Int
    private let iconSize: CGFloat
    private let showRunningIndicator: Bool
    private let toggleHideOnActive: Bool
    private let baseBg: NSColor
    private let activeBg: NSColor
    private let indicatorColor: NSColor
    private let pillHeight: CGFloat
    private let cornerRadius: CGFloat

    private let stack = NSStackView()
    private var observers: [NSObjectProtocol] = []
    private var mruOrder: [String] = []
    private var lastRenderedEntries: [AppDockEntry] = []
    private var iconCache: [String: NSImage] = [:]

    init(item: ItemConfig, context: WidgetContext) {
        self.context = context
        let theme = context.theme

        let modeStr = item.optionString("mode") ?? "running"
        self.mode = AppDockMode(rawValue: modeStr) ?? .running

        let rawPinned = AppDockModel.parseBundleList(item.options?["apps"])
        var resolvedPinned: [String] = []
        var resolvedURLs: [String: URL] = [:]
        for entry in rawPinned {
            let expanded = (entry as NSString).expandingTildeInPath
            if expanded.hasPrefix("/") || expanded.hasSuffix(".app") {
                let url = URL(fileURLWithPath: expanded)
                if let bundleId = Bundle(url: url)?.bundleIdentifier {
                    resolvedPinned.append(bundleId)
                    resolvedURLs[bundleId] = url
                } else {
                    resolvedPinned.append(expanded)
                    resolvedURLs[expanded] = url
                }
            } else {
                resolvedPinned.append(entry)
            }
        }
        self.pinnedBundleIds = resolvedPinned
        self.pinnedAppURLs = resolvedURLs

        self.excludeBundleIds = Set(AppDockModel.parseBundleList(item.options?["excludeBundleIds"]))
        self.maxApps = max(1, min(12, Int((item.optionDouble("maxApps") ?? 6).rounded())))
        self.iconSize = CGFloat(max(14, min(24, item.optionDouble("iconSize") ?? 18)))
        self.showRunningIndicator = item.optionBool("showRunningIndicator") ?? true
        self.toggleHideOnActive = item.optionBool("toggleHideOnActive") ?? false

        self.baseBg = NSColor.fromConfig(item.background) ?? theme.pillBackgroundColor
        self.activeBg = NSColor(white: 1, alpha: min(0.5, theme.pillBackgroundAlpha + 0.16))
        self.indicatorColor = NSColor.fromConfig(item.color) ?? theme.foregroundColor
        self.pillHeight = theme.pillHeight
        self.cornerRadius = theme.cornerRadius

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fill
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setContentHuggingPriority(.required, for: .horizontal)
        stack.setContentCompressionResistancePriority(.required, for: .horizontal)

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            container.heightAnchor.constraint(equalToConstant: 30),
        ])
        self.view = container

        if let frontId = NSWorkspace.shared.frontmostApplication?.bundleIdentifier {
            mruOrder = [frontId]
        }
        rebuildIfNeeded(force: true)
    }

    func mount() {
        if let frontId = NSWorkspace.shared.frontmostApplication?.bundleIdentifier {
            recordActivation(frontId)
        }
        rebuildIfNeeded(force: true)

        guard observers.isEmpty else { return }
        let wsCenter = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
        ]

        for name in names {
            let obs = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundleId = app?.bundleIdentifier
                let isActivate = (note.name == NSWorkspace.didActivateApplicationNotification)
                let isTerminate = (note.name == NSWorkspace.didTerminateApplicationNotification)
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if isActivate, let bundleId {
                        self.recordActivation(bundleId)
                    } else if isTerminate, let bundleId {
                        self.mruOrder.removeAll { $0 == bundleId }
                    }
                    self.rebuildIfNeeded(force: false)
                }
            }
            observers.append(obs)
        }
    }

    func unmount() {
        guard !observers.isEmpty else { return }
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in observers {
            wsCenter.removeObserver(obs)
        }
        observers.removeAll()
    }

    private func recordActivation(_ bundleId: String) {
        mruOrder.removeAll { $0 == bundleId }
        mruOrder.insert(bundleId, at: 0)
    }

    private func rebuildIfNeeded(force: Bool) {
        let wsApps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        var runningByBundleId: [String: NSRunningApplication] = [:]
        var runningEntries: [AppDockEntry] = []

        for app in wsApps {
            guard let bundleId = app.bundleIdentifier, !bundleId.isEmpty else { continue }
            if runningByBundleId[bundleId] == nil {
                runningByBundleId[bundleId] = app
            }
            runningEntries.append(AppDockEntry(
                bundleId: bundleId,
                name: app.localizedName ?? bundleId,
                isRunning: true,
                isActive: app.isActive
            ))
        }

        let entries = AppDockModel.selectEntries(
            mode: mode,
            pinnedBundleIds: pinnedBundleIds,
            runningApps: runningEntries,
            mruOrder: mruOrder,
            excludeBundleIds: excludeBundleIds,
            maxApps: maxApps
        )

        guard force || entries != lastRenderedEntries else { return }
        lastRenderedEntries = entries

        for sub in stack.arrangedSubviews {
            stack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }

        if entries.isEmpty {
            let emptyPill = CompactPillView(
                title: "Apps",
                symbol: "square.grid.2x2",
                color: indicatorColor.withAlphaComponent(0.5),
                background: baseBg,
                fontSize: 11.5,
                iconSize: 13,
                height: pillHeight,
                cornerRadius: cornerRadius,
                monospacedDigits: false
            )
            stack.addArrangedSubview(emptyPill)
            return
        }

        let tileWidth = max(32, iconSize + 16)
        for entry in entries {
            let icon = iconForEntry(entry, runningApp: runningByBundleId[entry.bundleId])
            let tileView = makeAppTile(entry: entry, icon: icon, width: tileWidth)
            stack.addArrangedSubview(tileView)
        }
    }

    private func iconForEntry(_ entry: AppDockEntry, runningApp: NSRunningApplication?) -> NSImage? {
        if let cached = iconCache[entry.bundleId] {
            return cached
        }
        if let liveIcon = runningApp?.icon {
            iconCache[entry.bundleId] = liveIcon
            return liveIcon
        }
        if let url = pinnedAppURLs[entry.bundleId]
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.bundleId) {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            iconCache[entry.bundleId] = icon
            return icon
        }
        return NSImage(systemSymbolName: "app.fill", accessibilityDescription: entry.name)
    }

    private func makeAppTile(entry: AppDockEntry, icon: NSImage?, width: CGFloat) -> NSView {
        let pill = NSView()
        pill.wantsLayer = true
        pill.layer?.backgroundColor = (entry.isActive ? activeBg : baseBg).cgColor
        pill.layer?.cornerRadius = cornerRadius
        pill.translatesAutoresizingMaskIntoConstraints = false

        let imageView = NSImageView()
        imageView.image = icon
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.alphaValue = entry.isRunning ? 1.0 : 0.65
        pill.addSubview(imageView)

        let showDot = showRunningIndicator && entry.isRunning && (mode != .running || entry.isActive)
        let iconCenterYOffset: CGFloat = showDot ? 1.5 : 0

        var constraints: [NSLayoutConstraint] = [
            pill.widthAnchor.constraint(equalToConstant: width),
            pill.heightAnchor.constraint(equalToConstant: pillHeight),
            imageView.widthAnchor.constraint(equalToConstant: iconSize),
            imageView.heightAnchor.constraint(equalToConstant: iconSize),
            imageView.centerXAnchor.constraint(equalTo: pill.centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: pill.centerYAnchor, constant: iconCenterYOffset),
        ]

        if showDot {
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.backgroundColor = (entry.isActive ? indicatorColor : indicatorColor.withAlphaComponent(0.55)).cgColor
            dot.layer?.cornerRadius = 1.5
            dot.translatesAutoresizingMaskIntoConstraints = false
            pill.addSubview(dot)
            constraints.append(contentsOf: [
                dot.widthAnchor.constraint(equalToConstant: 3),
                dot.heightAnchor.constraint(equalToConstant: 3),
                dot.centerXAnchor.constraint(equalTo: pill.centerXAnchor),
                dot.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -2),
            ])
        }

        NSLayoutConstraint.activate(constraints)

        let bundleId = entry.bundleId
        return TouchTile(
            content: pill,
            onInteraction: { [weak host = context.host] in host?.noteUserInteraction() },
            onTap: { [weak self] in
                self?.handleTap(bundleId: bundleId)
            }
        )
    }

    private func handleTap(bundleId: String) {
        let running = NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier == bundleId && $0.activationPolicy == .regular
        } ?? NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier == bundleId
        }

        if let running {
            if running.isActive && toggleHideOnActive {
                running.hide()
            } else {
                running.activate()
            }
            return
        }

        if let url = pinnedAppURLs[bundleId]
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            ActionRunner.openApplicationCleanly(at: url)
        }
    }
}
