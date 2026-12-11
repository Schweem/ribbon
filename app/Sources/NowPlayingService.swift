// Multi-backend Now Playing metadata service: best-effort MediaRemote + lazy running-player osascript fallback.

import AppKit
import Darwin

struct NowPlayingInfo: Equatable, Sendable {
    let title: String
    let artist: String?
    let appName: String?
    let isPlaying: Bool

    var isEmpty: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

@MainActor
final class NowPlayingService {
    struct SupportedPlayer: Equatable, Sendable {
        let bundleId: String
        let appName: String
    }

    static let supportedPlayers: [SupportedPlayer] = [
        SupportedPlayer(bundleId: "com.spotify.client", appName: "Spotify"),
        SupportedPlayer(bundleId: "com.apple.Music", appName: "Music"),
        SupportedPlayer(bundleId: "com.apple.TV", appName: "TV"),
    ]

    private(set) var currentInfo: NowPlayingInfo?
    private(set) var isPaused = false
    private var subscribers: [UUID: (NowPlayingInfo?) -> Void] = [:]

    private var pollTimer: Timer?
    private var pollInterval: TimeInterval = 0
    private var hasEligiblePlayers = false
    private var refreshSoonWork: DispatchWorkItem?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var playerNotificationObservers: [NSObjectProtocol] = []
    private var mediaRemoteObservers: [NSObjectProtocol] = []
    private var mediaRemoteRegistered = false
    private var mediaRemoteInfo: NowPlayingInfo?

    private var deniedBundleIds: Set<String> = []
    private var isQueryInFlight = false
    private var activeProcess: Process?
    private var activeTimeoutWork: DispatchWorkItem?
    private var queryGeneration: Int = 0

    // MARK: - MediaRemote Runtime Bridge (best-effort for macOS 15.0-15.3)

    private typealias MRRegisterFn = @convention(c) (DispatchQueue) -> Void
    private typealias MRUnregisterFn = @convention(c) () -> Void
    private typealias MRGetInfoBlock = @convention(block) (CFDictionary?) -> Void
    private typealias MRGetInfoFn = @convention(c) (DispatchQueue, @escaping MRGetInfoBlock) -> Void

    private static let mediaRemoteHandle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",
        RTLD_LAZY
    )

    private static let mediaRemoteRegisterFn: MRRegisterFn? = {
        guard let handle = mediaRemoteHandle,
              let sym = dlsym(handle, "MRMediaRemoteRegisterForNowPlayingNotifications") else { return nil }
        return unsafeBitCast(sym, to: MRRegisterFn.self)
    }()

    private static let mediaRemoteUnregisterFn: MRUnregisterFn? = {
        guard let handle = mediaRemoteHandle,
              let sym = dlsym(handle, "MRMediaRemoteUnregisterForNowPlayingNotifications") else { return nil }
        return unsafeBitCast(sym, to: MRUnregisterFn.self)
    }()

    private static let mediaRemoteGetInfoFn: MRGetInfoFn? = {
        guard let handle = mediaRemoteHandle,
              let sym = dlsym(handle, "MRMediaRemoteGetNowPlayingInfo") else { return nil }
        return unsafeBitCast(sym, to: MRGetInfoFn.self)
    }()

    private static func mediaRemoteRegister() -> Bool {
        guard let fn = mediaRemoteRegisterFn else { return false }
        fn(DispatchQueue.main)
        return true
    }

    private static func mediaRemoteUnregister() {
        mediaRemoteUnregisterFn?()
    }

    private static func fetchMediaRemoteInfo(
        completion: @escaping @Sendable (NowPlayingInfo?) -> Void
    ) {
        guard let fn = mediaRemoteGetInfoFn else {
            completion(nil)
            return
        }
        invokeMediaRemoteGetInfo(fn, completion: completion)
    }

    private nonisolated static func invokeMediaRemoteGetInfo(
        _ fn: MRGetInfoFn,
        completion: @escaping @Sendable (NowPlayingInfo?) -> Void
    ) {
        fn(DispatchQueue.main) { cfDict in
            guard let dict = cfDict as? [String: Any] else {
                completion(nil)
                return
            }
            let rawTitle = (dict["kMRMediaRemoteNowPlayingInfoTitle"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !rawTitle.isEmpty else {
                completion(nil)
                return
            }
            let rawArtist = (dict["kMRMediaRemoteNowPlayingInfoArtist"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = (rawArtist?.isEmpty == false) ? rawArtist : nil
            let playbackRate = (dict["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? NSNumber)?.doubleValue ?? 0
            let isPlaying = playbackRate > 0.01
            completion(NowPlayingInfo(title: rawTitle, artist: artist, appName: nil, isPlaying: isPlaying))
        }
    }

    // MARK: - Pure Helpers

    nonisolated static func formatDisplayText(
        _ info: NowPlayingInfo,
        showArtist: Bool,
        maxChars: Int = 36
    ) -> String {
        let title = info.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return "" }

        let artist = info.artist?.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined: String
        if showArtist, let artist, !artist.isEmpty {
            combined = "\(title) — \(artist)"
        } else {
            combined = title
        }

        let limit = max(1, maxChars)
        guard combined.count > limit else { return combined }
        if limit == 1 { return "…" }
        let prefix = String(combined.prefix(limit - 1))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(prefix)…"
    }

    nonisolated static func parseAppleScriptResponse(_ raw: String, appName: String) -> NowPlayingInfo? {
        let trimmed = raw.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return nil }

        let parts = trimmed.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return nil }

        let state = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isPlaying: Bool
        switch state {
        case "playing":
            isPlaying = true
        case "paused":
            isPlaying = false
        default:
            return nil
        }

        let title = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        let rawArtist = parts.count >= 3 ? parts[2].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let artist = rawArtist.isEmpty ? nil : rawArtist

        return NowPlayingInfo(
            title: title,
            artist: artist,
            appName: appName,
            isPlaying: isPlaying
        )
    }

    nonisolated static func isAutomationDeniedError(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        return lower.contains("-1743") || lower.contains("not authorized to send apple events")
    }

    // MARK: - Subscriptions & Lifecycle

    func addSubscriber(_ id: UUID, handler: @escaping (NowPlayingInfo?) -> Void) {
        let wasEmpty = subscribers.isEmpty
        subscribers[id] = handler
        handler(currentInfo)
        if wasEmpty {
            startObserving()
            if !isPaused {
                refreshNow()
            }
        }
    }

    func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
        if subscribers.isEmpty {
            stopAll()
        }
    }

    func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        if paused {
            stopPolling()
            cancelInFlightQuery()
        } else if !subscribers.isEmpty {
            refreshNow()
        }
    }

    func refreshSoon(delay: TimeInterval = 0.35) {
        guard !subscribers.isEmpty, !isPaused else { return }
        refreshSoonWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.refreshNow()
            }
        }
        refreshSoonWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func activateCurrentPlayer() {
        let running = NSWorkspace.shared.runningApplications
        if let appName = currentInfo?.appName,
           let match = running.first(where: { $0.localizedName == appName }) {
            match.activate()
            return
        }
        for player in Self.supportedPlayers {
            if let match = running.first(where: { $0.bundleIdentifier == player.bundleId }) {
                match.activate()
                return
            }
        }
    }

    func stopAll() {
        refreshSoonWork?.cancel()
        refreshSoonWork = nil
        stopPolling()
        cancelInFlightQuery()
        stopObserving()
    }

    // MARK: - Observers & Polling

    private func startObserving() {
        if workspaceObservers.isEmpty {
            let wsCenter = NSWorkspace.shared.notificationCenter
            let names: [Notification.Name] = [
                NSWorkspace.didLaunchApplicationNotification,
                NSWorkspace.didTerminateApplicationNotification,
            ]
            for name in names {
                let obs = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    let bundleId = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                    MainActor.assumeIsolated {
                        guard let self, let bundleId else { return }
                        if Self.supportedPlayers.contains(where: { $0.bundleId == bundleId }) {
                            self.refreshNow()
                        }
                    }
                }
                workspaceObservers.append(obs)
            }
        }

        if playerNotificationObservers.isEmpty {
            let dnc = DistributedNotificationCenter.default()
            let names: [Notification.Name] = [
                Notification.Name("com.spotify.client.PlaybackStateChanged"),
                Notification.Name("com.apple.Music.playerInfo"),
                Notification.Name("com.apple.TV.playerInfo"),
            ]
            for name in names {
                let obs = dnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.refreshSoon(delay: 0.15)
                    }
                }
                playerNotificationObservers.append(obs)
            }
        }

        if !mediaRemoteRegistered && Self.mediaRemoteRegister() {
            mediaRemoteRegistered = true
            let center = NotificationCenter.default
            let names = [
                Notification.Name("kMRMediaRemoteNowPlayingInfoDidChangeNotification"),
                Notification.Name("kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification"),
            ]
            for name in names {
                let obs = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.probeMediaRemote()
                    }
                }
                mediaRemoteObservers.append(obs)
            }
        }
    }

    private func stopObserving() {
        if !workspaceObservers.isEmpty {
            let wsCenter = NSWorkspace.shared.notificationCenter
            for obs in workspaceObservers {
                wsCenter.removeObserver(obs)
            }
            workspaceObservers.removeAll()
        }
        if !playerNotificationObservers.isEmpty {
            let dnc = DistributedNotificationCenter.default()
            for obs in playerNotificationObservers {
                dnc.removeObserver(obs)
            }
            playerNotificationObservers.removeAll()
        }
        if !mediaRemoteObservers.isEmpty {
            for obs in mediaRemoteObservers {
                NotificationCenter.default.removeObserver(obs)
            }
            mediaRemoteObservers.removeAll()
        }
        if mediaRemoteRegistered {
            Self.mediaRemoteUnregister()
            mediaRemoteRegistered = false
        }
        mediaRemoteInfo = nil
    }

    private func syncPolling(hasEligiblePlayers: Bool) {
        guard !subscribers.isEmpty, !isPaused else {
            stopPolling()
            return
        }
        // When MediaRemote delivers live notifications or no supported player is open, avoid polling.
        if (mediaRemoteInfo != nil && !(mediaRemoteInfo?.isEmpty ?? true)) || !hasEligiblePlayers {
            stopPolling()
            return
        }
        let desiredInterval: TimeInterval = (currentInfo?.isPlaying == true) ? 6.0 : 20.0
        if pollTimer != nil, abs(pollInterval - desiredInterval) < 0.1 {
            return
        }
        stopPolling()
        pollInterval = desiredInterval
        let t = Timer.scheduledTimer(withTimeInterval: desiredInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshNow()
            }
        }
        t.tolerance = min(3.0, desiredInterval * 0.2)
        pollTimer = t
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
        pollInterval = 0
    }

    private func refreshNow() {
        guard !subscribers.isEmpty, !isPaused else { return }
        probeMediaRemote()

        // If MediaRemote already delivered live metadata (macOS 15.0-15.3), skip subprocess spawning.
        if let mr = mediaRemoteInfo, !mr.isEmpty {
            publish(mr)
            syncPolling(hasEligiblePlayers: false)
            return
        }

        let runningIds = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let eligiblePlayers = Self.supportedPlayers.filter {
            runningIds.contains($0.bundleId) && !deniedBundleIds.contains($0.bundleId)
        }

        hasEligiblePlayers = !eligiblePlayers.isEmpty
        syncPolling(hasEligiblePlayers: hasEligiblePlayers)

        guard !eligiblePlayers.isEmpty else {
            publish(nil)
            return
        }

        guard !isQueryInFlight else { return }
        isQueryInFlight = true
        let gen = queryGeneration
        queryNextPlayer(eligiblePlayers, index: 0, fallbackPaused: nil, generation: gen)
    }

    private func probeMediaRemote() {
        Self.fetchMediaRemoteInfo { [weak self] info in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.subscribers.isEmpty else { return }
                    self.mediaRemoteInfo = info
                    if let info, !info.isEmpty {
                        self.publish(info)
                        self.syncPolling(hasEligiblePlayers: false)
                    }
                }
            }
        }
    }

    private func queryNextPlayer(
        _ players: [SupportedPlayer],
        index: Int,
        fallbackPaused: NowPlayingInfo?,
        generation: Int
    ) {
        guard generation == queryGeneration, !subscribers.isEmpty, !isPaused else {
            isQueryInFlight = false
            return
        }

        guard index < players.count else {
            isQueryInFlight = false
            if let mr = mediaRemoteInfo, !mr.isEmpty {
                publish(mr)
            } else {
                publish(fallbackPaused)
            }
            return
        }

        let player = players[index]
        let script = Self.appleScript(for: player)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe
        activeProcess = proc

        do {
            try proc.run()
        } catch {
            activeProcess = nil
            queryNextPlayer(players, index: index + 1, fallbackPaused: fallbackPaused, generation: generation)
            return
        }

        activeTimeoutWork?.cancel()
        let timeoutWork = Self.makeTimeoutWork(for: proc)
        activeTimeoutWork = timeoutWork
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0, execute: timeoutWork)

        Self.collectProcessOutput(
            proc: proc,
            stdoutPipe: stdoutPipe,
            stderrPipe: stderrPipe
        ) { [weak self] exitCode, stdout, stderr in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.queryGeneration == generation else { return }
                    self.activeTimeoutWork?.cancel()
                    self.activeTimeoutWork = nil
                    self.activeProcess = nil

                    if Self.isAutomationDeniedError(stderr) {
                        self.deniedBundleIds.insert(player.bundleId)
                        self.queryNextPlayer(
                            players,
                            index: index + 1,
                            fallbackPaused: fallbackPaused,
                            generation: generation
                        )
                        return
                    }

                    if exitCode == 0,
                       let parsed = Self.parseAppleScriptResponse(stdout, appName: player.appName) {
                        if parsed.isPlaying {
                            self.isQueryInFlight = false
                            self.publish(parsed)
                            return
                        }
                        self.queryNextPlayer(
                            players,
                            index: index + 1,
                            fallbackPaused: fallbackPaused ?? parsed,
                            generation: generation
                        )
                        return
                    }

                    self.queryNextPlayer(
                        players,
                        index: index + 1,
                        fallbackPaused: fallbackPaused,
                        generation: generation
                    )
                }
            }
        }
    }

    private func cancelInFlightQuery() {
        queryGeneration += 1
        isQueryInFlight = false
        activeTimeoutWork?.cancel()
        activeTimeoutWork = nil
        if let proc = activeProcess, proc.isRunning {
            Self.terminateProcess(proc)
        }
        activeProcess = nil
    }

    private func publish(_ info: NowPlayingInfo?) {
        let normalized = (info?.isEmpty == true) ? nil : info
        guard normalized != currentInfo else { return }
        currentInfo = normalized
        syncPolling(hasEligiblePlayers: hasEligiblePlayers)
        for handler in subscribers.values {
            handler(normalized)
        }
    }

    // MARK: - Subprocess Helpers (nonisolated for Swift 6 concurrency safety)

    private nonisolated static func appleScript(for player: SupportedPlayer) -> String {
        let includeArtist = player.bundleId == "com.spotify.client" || player.bundleId == "com.apple.Music"
        let artistExpr = includeArtist ? "artist of current track" : "\"\""
        return """
        tell application id "\(player.bundleId)"
            set s to player state as string
            if s is "playing" or s is "paused" then
                set t to name of current track
                set a to \(artistExpr)
                return s & (ASCII character 31) & t & (ASCII character 31) & a
            end if
        end tell
        """
    }

    private nonisolated static func makeTimeoutWork(for proc: Process) -> DispatchWorkItem {
        DispatchWorkItem { [weak proc] in
            if let proc, proc.isRunning {
                terminateProcess(proc)
            }
        }
    }

    private nonisolated static func collectProcessOutput(
        proc: Process,
        stdoutPipe: Pipe,
        stderrPipe: Pipe,
        completion: @escaping @Sendable (Int32, String, String) -> Void
    ) {
        final class OutputBox: @unchecked Sendable {
            var stdout = Data()
            var stderr = Data()
        }
        DispatchQueue.global(qos: .utility).async {
            let maxBytes = 16_384
            let box = OutputBox()
            let group = DispatchGroup()
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                box.stderr = readBounded(from: stderrPipe.fileHandleForReading, maxBytes: maxBytes)
                group.leave()
            }
            box.stdout = readBounded(from: stdoutPipe.fileHandleForReading, maxBytes: maxBytes)
            group.wait()
            if proc.isRunning {
                terminateProcess(proc)
            }
            proc.waitUntilExit()
            let stdout = String(data: box.stdout, encoding: .utf8) ?? ""
            let stderr = String(data: box.stderr, encoding: .utf8) ?? ""
            completion(proc.terminationStatus, stdout, stderr)
        }
    }

    private nonisolated static func readBounded(from handle: FileHandle, maxBytes: Int) -> Data {
        var collected = Data()
        while collected.count < maxBytes {
            let chunk = handle.readData(ofLength: min(4096, maxBytes - collected.count))
            if chunk.isEmpty { break }
            collected.append(chunk)
        }
        try? handle.close()
        return collected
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
}
