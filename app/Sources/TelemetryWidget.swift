// Scriptable telemetry widget: file-watched, command-polled, and IPC-pushed JSON status/gauge tiles.

import AppKit

@MainActor
private final class MiniMeterView: NSView {
    var value: CGFloat = 0 {
        didSet {
            let clamped = max(0, min(1, value))
            if value != clamped { value = clamped }
            needsDisplay = true
        }
    }
    var fillColor: NSColor = .systemGreen {
        didSet { needsDisplay = true }
    }
    private let meterWidth: CGFloat

    init(width: CGFloat) {
        self.meterWidth = width
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: meterWidth, height: 14)
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = bounds.insetBy(dx: 0, dy: (bounds.height - 4) / 2)
        NSColor(white: 1, alpha: 0.14).setFill()
        NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()

        guard value > 0.005 else { return }
        var fill = track
        fill.size.width = track.width * value
        fillColor.setFill()
        NSBezierPath(roundedRect: fill, xRadius: 2, yRadius: 2).fill()
    }
}

@MainActor
final class TelemetryWidget: TouchBarWidget {
    let view: NSView
    let handlesConfigGestures = true

    private enum SourceMode {
        case file(URL)
        case command(String, interval: TimeInterval, timeout: TimeInterval)
        case ipc(String)
        case none
    }

    private let context: WidgetContext
    private let mode: SourceMode
    private let staleAfterOption: Double?
    private let placeholder: String
    private let barWidth: CGFloat
    private let autoColorMode: String?
    private let customColor: NSColor?
    private let defaultColor: NSColor
    private let iconSize: CGFloat

    private let contentStack = NSStackView()
    private var isMounted = false

    // File-watch state
    private var fileWatcher: FileWatcher?
    private var lastRawBytes: Data?
    private(set) var lastFileMtime: TimeInterval?

    // Command-poll state
    private var pollTimer: Timer?
    private var stalenessTimer: Timer?
    private var activeProcess: Process?
    private var commandTimeoutWork: DispatchWorkItem?
    private var commandGeneration: Int = 0

    // IPC-push state
    private let ipcSubscriberId = UUID()

    // Payload state
    private(set) var lastPayload: TelemetryPayload?
    private(set) var lastPayloadReceivedAt: TimeInterval?
    private(set) var lastRenderedStale: Bool?

    init(item: ItemConfig, context: WidgetContext) {
        self.context = context
        let theme = context.theme
        self.defaultColor = theme.foregroundColor
        self.customColor = NSColor.fromConfig(item.color)
        self.iconSize = CGFloat(item.optionDouble("iconSize") ?? Double(theme.iconSize))
        self.staleAfterOption = item.optionDouble("staleAfterSeconds")
        self.placeholder = item.optionString("placeholder") ?? "—"
        self.barWidth = CGFloat(max(20, min(140, item.optionDouble("barWidth") ?? 44)))
        self.autoColorMode = item.optionString("autoColor")?.lowercased()

        let explicitSource = item.optionString("source")?.lowercased()
        if explicitSource == "ipc" || (explicitSource == nil && item.optionString("key") != nil) {
            let key = item.optionString("key")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.mode = key.isEmpty ? .none : .ipc(key)
        } else if explicitSource == "command" || (explicitSource == nil && item.optionString("command") != nil) {
            let cmd = item.optionString("command") ?? ""
            let interval = max(1.0, item.optionDouble("intervalSeconds") ?? 15.0)
            let timeout = max(0.5, min(10.0, item.optionDouble("timeoutSeconds") ?? 3.0))
            self.mode = cmd.isEmpty ? .none : .command(cmd, interval: interval, timeout: timeout)
        } else if let path = item.optionString("path"), !path.isEmpty {
            let expanded = (path as NSString).expandingTildeInPath
            self.mode = .file(URL(fileURLWithPath: expanded))
        } else {
            self.mode = .none
        }

        let bg = NSColor.fromConfig(item.background) ?? theme.pillBackgroundColor
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = bg.cgColor
        container.layer?.cornerRadius = theme.cornerRadius

        contentStack.orientation = .horizontal
        contentStack.alignment = .centerY
        contentStack.spacing = 6
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.setContentHuggingPriority(.required, for: .horizontal)
        contentStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        container.addSubview(contentStack)

        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            contentStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            contentStack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            container.heightAnchor.constraint(equalToConstant: theme.pillHeight),
        ])

        if item.onTap != nil || item.onLongPress != nil {
            self.view = TouchTile(
                content: container,
                onInteraction: { [weak host = context.host] in host?.noteUserInteraction() },
                onTap: item.onTap.map { action in { context.actions.run(action) } },
                onLongPress: item.onLongPress.map { action in { context.actions.run(action) } }
            )
        } else {
            self.view = container
        }

        renderPlaceholder()
    }

    func mount() {
        guard !isMounted else { return }
        isMounted = true

        switch mode {
        case .file(let url):
            readFile(at: url, force: true)
            let watcher = FileWatcher(url: url) { [weak self] in
                self?.readFile(at: url, force: false)
            }
            watcher.start()
            fileWatcher = watcher
            startStalenessTimer()
        case .command(let cmd, let interval, let timeout):
            runCommand(cmd, timeout: timeout)
            let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.runCommand(cmd, timeout: timeout)
                }
            }
            t.tolerance = min(2.0, interval * 0.15)
            pollTimer = t
            startStalenessTimer()
        case .ipc(let key):
            context.ipcTelemetry.addSubscriber(key: key, id: ipcSubscriberId) { [weak self] entry in
                self?.applyIPCEntry(entry)
            }
            startStalenessTimer()
        case .none:
            renderPlaceholder()
        }
    }

    func unmount() {
        guard isMounted else { return }
        isMounted = false
        commandGeneration += 1

        if case .ipc(let key) = mode {
            context.ipcTelemetry.removeSubscriber(key: key, id: ipcSubscriberId)
        }

        fileWatcher?.stop()
        fileWatcher = nil

        pollTimer?.invalidate()
        pollTimer = nil
        stalenessTimer?.invalidate()
        stalenessTimer = nil

        commandTimeoutWork?.cancel()
        commandTimeoutWork = nil
        if let proc = activeProcess, proc.isRunning {
            Self.terminateProcess(proc)
        }
        activeProcess = nil
    }

    // MARK: - File Reading

    func readFile(at url: URL, force: Bool) {
        guard isMounted else { return }
        guard let data = try? Data(contentsOf: url) else {
            if lastPayload == nil {
                renderPlaceholder()
            }
            return
        }

        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let mtime = attrs[.modificationDate] as? Date {
            lastFileMtime = mtime.timeIntervalSince1970
        }

        if !force, let lastRawBytes, lastRawBytes == data {
            if let payload = lastPayload, isStale(payload) != lastRenderedStale {
                renderPayload(payload)
            }
            return
        }

        do {
            let decoded = try JSONDecoder().decode(TelemetryPayload.self, from: data)
            lastRawBytes = data
            lastPayload = decoded
            lastPayloadReceivedAt = Date().timeIntervalSince1970
            renderPayload(decoded)
        } catch {
            // Keep last valid readout (or placeholder if none yet).
            if lastPayload == nil {
                renderPlaceholder()
            }
        }
    }

    // MARK: - Command Polling

    private func runCommand(_ command: String, timeout: TimeInterval) {
        guard isMounted else { return }
        if let existing = activeProcess, existing.isRunning {
            return
        }

        let gen = commandGeneration
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-c", command]
        var env = ProcessInfo.processInfo.environment
        let currentPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(currentPath)"
        proc.environment = env

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        activeProcess = proc

        do {
            try proc.run()
        } catch {
            activeProcess = nil
            if lastPayload == nil {
                renderPlaceholder()
            }
            return
        }

        commandTimeoutWork?.cancel()
        let timeoutWork = DispatchWorkItem { [weak proc] in
            if let proc, proc.isRunning {
                Self.terminateProcess(proc)
            }
        }
        commandTimeoutWork = timeoutWork
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timeoutWork)

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let maxBytes = 65_536
            let handle = pipe.fileHandleForReading
            var collected = Data()
            while collected.count < maxBytes {
                let chunk = handle.readData(ofLength: min(4096, maxBytes - collected.count))
                if chunk.isEmpty { break }
                collected.append(chunk)
            }
            try? handle.close()
            if proc.isRunning {
                Self.terminateProcess(proc)
            }
            proc.waitUntilExit()

            let exitCode = proc.terminationStatus
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isMounted, self.commandGeneration == gen else { return }
                    self.commandTimeoutWork?.cancel()
                    self.commandTimeoutWork = nil
                    self.activeProcess = nil
                    guard exitCode == 0, !collected.isEmpty else {
                        if self.lastPayload == nil {
                            self.renderPlaceholder()
                        }
                        return
                    }
                    self.applyCommandOutput(collected)
                }
            }
        }
    }

    @discardableResult
    func applyCommandOutput(_ data: Data, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        if let lastRawBytes, lastRawBytes == data, let payload = lastPayload {
            lastPayloadReceivedAt = now
            let stale = isStale(payload, now: now)
            if stale != lastRenderedStale {
                renderPayload(payload, now: now)
                return true
            }
            return false
        }

        if let decoded = try? JSONDecoder().decode(TelemetryPayload.self, from: data) {
            lastRawBytes = data
            lastPayload = decoded
            lastPayloadReceivedAt = now
            renderPayload(decoded, now: now)
            return true
        }

        if lastPayload == nil {
            renderPlaceholder()
        }
        return false
    }

    // MARK: - IPC Push

    @discardableResult
    func applyIPCEntry(_ entry: IPCTelemetryStore.Entry?, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        guard let entry else {
            lastRawBytes = nil
            lastPayload = nil
            lastPayloadReceivedAt = nil
            renderPlaceholder()
            return true
        }

        if let payload = lastPayload, payload == entry.payload {
            lastPayloadReceivedAt = entry.receivedAt
            let stale = isStale(payload, now: now)
            if stale != lastRenderedStale {
                renderPayload(payload, now: now)
                return true
            }
            return false
        }

        lastRawBytes = nil
        lastPayload = entry.payload
        lastPayloadReceivedAt = entry.receivedAt
        renderPayload(entry.payload, now: now)
        return true
    }

    private nonisolated static func terminateProcess(_ proc: Process) {
        let pid = proc.processIdentifier
        proc.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) {
            if proc.isRunning {
                kill(pid, SIGKILL)
            }
        }
    }

    // MARK: - Staleness

    private func startStalenessTimer() {
        stalenessTimer?.invalidate()
        stalenessTimer = nil
        let needsFileWatchRetry: Bool
        if case .file = mode {
            needsFileWatchRetry = true
        } else {
            needsFileWatchRetry = false
        }
        let hasStaleness = (staleAfterOption ?? 0) > 0 || (lastPayload?.staleAfterSeconds ?? 0) > 0
        guard hasStaleness || needsFileWatchRetry else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshStaleness()
            }
        }
        t.tolerance = 5.0
        stalenessTimer = t
    }

    private func refreshStaleness() {
        guard isMounted else { return }
        if case .file(let url) = mode, fileWatcher?.isWatching != true {
            fileWatcher?.start()
            if fileWatcher?.isWatching == true {
                readFile(at: url, force: true)
            }
        }
        guard let payload = lastPayload else { return }
        let stale = isStale(payload)
        if stale != lastRenderedStale {
            renderPayload(payload)
        }
    }

    func isStale(_ payload: TelemetryPayload, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        let isFileMode: Bool
        if case .file = mode {
            isFileMode = true
        } else {
            isFileMode = false
        }
        return Self.isStale(
            payload: payload,
            isFileMode: isFileMode,
            fileMtime: lastFileMtime,
            receivedAt: lastPayloadReceivedAt,
            staleAfterOption: staleAfterOption,
            now: now
        )
    }

    static func isStale(
        payload: TelemetryPayload,
        isFileMode: Bool,
        fileMtime: TimeInterval?,
        receivedAt: TimeInterval?,
        staleAfterOption: TimeInterval?,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> Bool {
        guard let threshold = payload.staleAfterSeconds ?? staleAfterOption, threshold > 0 else {
            return false
        }
        let timestamp: TimeInterval?
        if let updatedAt = payload.updatedAt {
            timestamp = updatedAt
        } else if isFileMode {
            timestamp = fileMtime
        } else {
            timestamp = receivedAt
        }
        guard let ts = timestamp else { return false }
        return (now - ts) > threshold
    }

    // MARK: - Rendering

    private func clearStack() {
        for sub in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
    }

    private func renderPlaceholder() {
        lastRenderedStale = nil
        clearStack()
        let label = makeTextLabel(placeholder, size: 12, weight: .medium, color: NSColor(white: 1, alpha: 0.42))
        contentStack.addArrangedSubview(label)
    }

    private func renderPayload(_ payload: TelemetryPayload, now: TimeInterval = Date().timeIntervalSince1970) {
        clearStack()
        let stale = isStale(payload, now: now)
        lastRenderedStale = stale
        let mutedColor = NSColor(white: 1, alpha: 0.42)

        if let symbol = payload.symbol, !symbol.isEmpty {
            let iv = NSImageView()
            iv.imageScaling = .scaleProportionallyDown
            let cfg = NSImage.SymbolConfiguration(pointSize: iconSize - 2, weight: .medium)
            iv.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(cfg)
            iv.contentTintColor = stale ? mutedColor : (resolveColor(payload.color, progress: payload.progress) ?? customColor ?? defaultColor)
            iv.setContentHuggingPriority(.required, for: .horizontal)
            if iv.image != nil {
                contentStack.addArrangedSubview(iv)
            }
        }

        if let title = payload.title, !title.isEmpty {
            let titleColor = stale ? mutedColor : (customColor ?? defaultColor)
            contentStack.addArrangedSubview(makeTextLabel(title, size: 12, weight: .semibold, color: titleColor))
        }

        if let segments = payload.segments, !segments.isEmpty {
            for (idx, seg) in segments.enumerated() {
                if idx > 0 {
                    let sep = NSView()
                    sep.wantsLayer = true
                    sep.layer?.backgroundColor = NSColor(white: 1, alpha: 0.14).cgColor
                    sep.translatesAutoresizingMaskIntoConstraints = false
                    NSLayoutConstraint.activate([
                        sep.widthAnchor.constraint(equalToConstant: 1),
                        sep.heightAnchor.constraint(equalToConstant: 14),
                    ])
                    contentStack.addArrangedSubview(sep)
                }
                appendSegmentViews(
                    label: seg.label,
                    value: seg.value,
                    progress: seg.progress,
                    detail: seg.detail,
                    colorSpec: seg.color,
                    stale: stale
                )
            }
        } else {
            appendSegmentViews(
                label: payload.label,
                value: payload.value,
                progress: payload.progress,
                detail: payload.detail,
                colorSpec: payload.color,
                stale: stale
            )
        }

        if contentStack.arrangedSubviews.isEmpty {
            renderPlaceholder()
        }
    }

    private func appendSegmentViews(
        label: String?,
        value: String?,
        progress: Double?,
        detail: String?,
        colorSpec: String?,
        stale: Bool
    ) {
        let mutedColor = NSColor(white: 1, alpha: 0.42)
        let resolved = stale ? mutedColor : (resolveColor(colorSpec, progress: progress) ?? customColor ?? defaultColor)

        if let label, !label.isEmpty {
            contentStack.addArrangedSubview(
                makeTextLabel(label, size: 11, weight: .medium, color: stale ? mutedColor : defaultColor.withAlphaComponent(0.70))
            )
        }

        if let progress {
            let meter = MiniMeterView(width: barWidth)
            meter.value = CGFloat(progress)
            meter.fillColor = resolved
            meter.setContentHuggingPriority(.required, for: .horizontal)
            contentStack.addArrangedSubview(meter)
        }

        if let value, !value.isEmpty {
            let display = stale ? "~\(value)" : value
            contentStack.addArrangedSubview(makeTextLabel(display, size: 12, weight: .semibold, color: resolved))
        }

        if let detail, !detail.isEmpty {
            contentStack.addArrangedSubview(
                makeTextLabel(detail, size: 11, weight: .regular, color: stale ? mutedColor : defaultColor.withAlphaComponent(0.55))
            )
        }
    }

    private func makeTextLabel(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let tf = NSTextField(labelWithString: text)
        tf.font = .monospacedDigitSystemFont(ofSize: size, weight: weight)
        tf.textColor = color
        tf.lineBreakMode = .byTruncatingTail
        tf.setContentHuggingPriority(.required, for: .horizontal)
        return tf
    }

    func resolveColor(_ spec: String?, progress: Double?) -> NSColor? {
        if let explicit = NSColor.fromConfig(spec) {
            return explicit
        }
        guard let progress else {
            return nil
        }
        return Self.resolveAutoColor(progress: progress, mode: autoColorMode)
    }

    static func resolveAutoColor(progress: Double, mode: String?) -> NSColor? {
        guard let mode else { return nil }
        let clamped = max(0, min(1, progress))
        switch mode {
        case "remaining":
            if clamped > 0.6 { return .systemGreen }
            if clamped >= 0.3 { return .systemYellow }
            if clamped >= 0.1 { return .systemOrange }
            return .systemRed
        case "used":
            if clamped < 0.4 { return .systemGreen }
            if clamped <= 0.7 { return .systemYellow }
            if clamped < 0.9 { return .systemOrange }
            return .systemRed
        default:
            return nil
        }
    }
}
