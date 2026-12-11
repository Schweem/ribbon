// Local Unix domain socket IPC server and command router for TouchBar Canvas.
// Event-driven via DispatchSourceRead (zero idle CPU) with 0600 socket permissions.

import ApplicationServices
import Darwin
import Foundation

@MainActor
final class IPCRouter {
    private let configStore: ConfigStore
    private let stateManager: StateManager
    private let host: TouchBarHost
    private let onOpenSettings: ((SettingsTab?) -> Void)?

    init(
        configStore: ConfigStore,
        stateManager: StateManager,
        host: TouchBarHost,
        onOpenSettings: ((SettingsTab?) -> Void)? = nil
    ) {
        self.configStore = configStore
        self.stateManager = stateManager
        self.host = host
        self.onOpenSettings = onOpenSettings
    }

    func handle(_ request: IPCRequest) -> IPCResponse {
        switch request.cmd {
        case "ping":
            return .ok("pong")

        case "status":
            let config = configStore.currentConfig
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
            let frontmost = stateManager.frontmostApp.map {
                IPCFrontmostApp(bundleId: $0.bundleId, name: $0.name)
            }
            let status = IPCStatusData(
                version: version,
                effectiveState: stateManager.effectiveStateId,
                defaultState: config.defaultState,
                activeLayer: stateManager.activeLayerName,
                manualState: stateManager.manualStateId,
                appRuleState: stateManager.appRuleStateId,
                peekState: stateManager.peekStateId,
                systemOverlayState: stateManager.systemOverlayStateId,
                frontmostApp: frontmost,
                states: stateSummaries(),
                pixelShiftEnabled: host.pixelShifter.isEnabled,
                isDimmed: host.isDimmed,
                accessibilityTrusted: AXIsProcessTrusted(),
                configPath: configStore.configURL.path,
                lastError: configStore.lastError,
                lastWarning: configStore.lastWarning,
                pushedTelemetryKeys: host.ipcTelemetry.keys
            )
            return .ok(status: status)

        case "listStates":
            return .ok(states: stateSummaries())

        case "setState":
            guard let id = request.state?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
                return .fail("Missing 'state' parameter")
            }
            guard configStore.currentConfig.state(for: id) != nil else {
                return .fail("Unknown state '\(id)'")
            }
            stateManager.selectManual(id)
            return .ok("Switched to '\(id)'", effectiveState: stateManager.effectiveStateId)

        case "clearManual":
            stateManager.clearManual()
            return .ok("Cleared manual override", effectiveState: stateManager.effectiveStateId)

        case "toggleNative":
            guard configStore.currentConfig.states.contains(where: { $0.isNative }) else {
                return .fail("No native state configured")
            }
            stateManager.toggleNative()
            return .ok("Toggled native state", effectiveState: stateManager.effectiveStateId)

        case "reload":
            configStore.reload(force: true)
            if let err = configStore.lastError {
                return .fail(err)
            }
            return .ok("Reloaded config", effectiveState: stateManager.effectiveStateId)

        case "openSettings":
            let parsedTab: SettingsTab?
            if let rawTab = request.tab?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTab.isEmpty {
                guard let tab = SettingsTab(rawValue: rawTab.lowercased()) else {
                    return .fail("Unknown settings tab '\(rawTab)' (expected general, appearance, triggers, or layout)")
                }
                parsedTab = tab
            } else {
                parsedTab = nil
            }
            onOpenSettings?(parsedTab)
            return .ok("Opened Settings")

        case "pushTelemetry":
            guard let key = request.key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
                return .fail("Missing 'key' parameter")
            }
            guard let payload = request.payload else {
                return .fail("Missing 'payload' parameter")
            }
            host.ipcTelemetry.push(key: key, payload: payload)
            return .ok("Pushed telemetry to '\(key)'")

        case "clearTelemetry":
            guard let key = request.key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
                return .fail("Missing 'key' parameter")
            }
            host.ipcTelemetry.clear(key: key)
            return .ok("Cleared telemetry '\(key)'")

        default:
            return .fail("Unknown command '\(request.cmd)'")
        }
    }

    private func stateSummaries() -> [IPCStateSummary] {
        let activeId = stateManager.effectiveStateId
        return configStore.currentConfig.states.map { state in
            IPCStateSummary(
                id: state.id,
                name: state.name,
                isNative: state.isNative,
                isActive: state.id == activeId
            )
        }
    }
}

@MainActor
final class IPCServer {
    let socketPath: String
    private let router: IPCRouter
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private let ioQueue = DispatchQueue(label: "io.github.schweem.touchbarcanvas.ipc", qos: .userInitiated)
    private let clientQueue = DispatchQueue(label: "io.github.schweem.touchbarcanvas.ipc.client", qos: .userInitiated, attributes: .concurrent)

    init(socketPath: String, router: IPCRouter) {
        self.socketPath = socketPath
        self.router = router
    }

    @discardableResult
    func start() -> Bool {
        guard listenFD == -1 else { return true }

        let parentURL = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
        Darwin.unlink(socketPath)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard !pathBytes.isEmpty, pathBytes.count <= maxPathLen else {
            return false
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, byte) in pathBytes.enumerated() {
                buf[i] = byte
            }
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }

        var noSigPipe: Int32 = 1
        Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            return false
        }

        _ = Darwin.chmod(socketPath, 0o600)

        guard Darwin.listen(fd, 16) == 0 else {
            Darwin.close(fd)
            Darwin.unlink(socketPath)
            return false
        }

        let source = Self.makeAcceptSource(listenFD: fd, ioQueue: ioQueue, clientQueue: clientQueue, router: router)
        source.resume()

        listenFD = fd
        acceptSource = source
        return true
    }

    private nonisolated static func makeAcceptSource(
        listenFD fd: Int32,
        ioQueue: DispatchQueue,
        clientQueue: DispatchQueue,
        router: IPCRouter
    ) -> DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler {
            Self.drainAccepts(listenFD: fd, clientQueue: clientQueue, router: router)
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        return source
    }

    func stop() {
        if let source = acceptSource {
            acceptSource = nil
            source.cancel()
        } else if listenFD >= 0 {
            Darwin.close(listenFD)
        }
        listenFD = -1
        Darwin.unlink(socketPath)
    }

    private nonisolated static func drainAccepts(
        listenFD: Int32,
        clientQueue: DispatchQueue,
        router: IPCRouter
    ) {
        while true {
            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                    break
                }
                break
            }
            clientQueue.async {
                handleClient(fd: clientFD, clientQueue: clientQueue, router: router)
            }
        }
    }

    private nonisolated static func handleClient(
        fd clientFD: Int32,
        clientQueue: DispatchQueue,
        router: IPCRouter
    ) {
        var noSigPipe: Int32 = 1
        Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        // Ensure accepted socket is blocking so SO_RCVTIMEO / SO_SNDTIMEO govern I/O.
        let flags = Darwin.fcntl(clientFD, F_GETFL, 0)
        if flags >= 0 && (flags & O_NONBLOCK) != 0 {
            _ = Darwin.fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK)
        }

        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        Darwin.setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        Darwin.setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var collected = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        var exceededLimit = false

        while true {
            let count = Darwin.read(clientFD, &buffer, buffer.count)
            if count > 0 {
                let slice = buffer[0..<count]
                if let newlineIndex = slice.firstIndex(of: 0x0A) {
                    collected.append(contentsOf: slice[0..<newlineIndex])
                    if collected.count > IPCConstants.maxRequestBytes {
                        exceededLimit = true
                    }
                    break
                }
                collected.append(contentsOf: slice)
                if collected.count > IPCConstants.maxRequestBytes {
                    exceededLimit = true
                    break
                }
            } else if count == 0 {
                break
            } else {
                if errno == EINTR { continue }
                break
            }
        }

        if exceededLimit {
            writeResponse(.fail("Request exceeds 64 KiB limit"), to: clientFD)
            Darwin.close(clientFD)
            return
        }

        let trimmed = String(data: collected, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty, let requestData = trimmed.data(using: .utf8) else {
            writeResponse(.fail("Empty request"), to: clientFD)
            Darwin.close(clientFD)
            return
        }

        let request: IPCRequest
        do {
            request = try JSONDecoder().decode(IPCRequest.self, from: requestData)
        } catch {
            writeResponse(.fail("Invalid JSON request: \(error.localizedDescription)"), to: clientFD)
            Darwin.close(clientFD)
            return
        }

        DispatchQueue.main.async {
            let response = MainActor.assumeIsolated {
                router.handle(request)
            }
            clientQueue.async {
                Self.writeResponse(response, to: clientFD)
                Darwin.close(clientFD)
            }
        }
    }

    private nonisolated static func writeResponse(_ response: IPCResponse, to fd: Int32) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard var data = try? encoder.encode(response) else { return }
        data.append(0x0A) // '\n'

        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                let written = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }
}
