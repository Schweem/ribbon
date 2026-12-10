import Darwin
import Foundation

@MainActor
enum IPCTests {
    static func run() throws {
        testIPCProtocol()
        try testIPCTelemetryStoreAndWidget()
        try testIPCRouter()
        try testIPCServerEndToEnd()
    }

    private static func testIPCProtocol() {
        let fallback = IPCConstants.defaultSocketPath(environment: [:])
        TestRunner.check(
            fallback == "/tmp/touchbar-canvas-\(getuid()).sock",
            "defaultSocketPath falls back to /tmp/touchbar-canvas-<uid>.sock"
        )

        let overridden = IPCConstants.defaultSocketPath(environment: ["TBC_SOCKET": "/tmp/custom-tbc.sock"])
        TestRunner.check(overridden == "/tmp/custom-tbc.sock", "defaultSocketPath respects TBC_SOCKET")

        let tildeOverridden = IPCConstants.defaultSocketPath(environment: ["TBC_SOCKET": "~/custom.sock"])
        TestRunner.check(!tildeOverridden.hasPrefix("~"), "defaultSocketPath expands tilde")

        let payload = TelemetryPayload(
            symbol: "sparkles",
            title: "AI",
            label: "5h",
            value: "82%",
            progress: 0.82,
            detail: "2h left",
            color: "teal",
            updatedAt: 1_700_000_000,
            staleAfterSeconds: 900,
            segments: [
                TelemetrySegment(label: "5h", value: "82%", progress: 0.82, detail: nil, color: "green"),
                TelemetrySegment(label: "7d", value: "64%", progress: 0.64, detail: nil, color: "yellow"),
            ]
        )
        let req = IPCRequest(cmd: "pushTelemetry", key: "claude", payload: payload)
        let reqData = try! JSONEncoder().encode(req)
        let decodedReq = try! JSONDecoder().decode(IPCRequest.self, from: reqData)
        TestRunner.check(decodedReq == req, "IPCRequest round-trips cleanly with nested TelemetryPayload")

        let resp = IPCResponse.ok("Pushed telemetry to 'claude'", effectiveState: "main")
        let respData = try! JSONEncoder().encode(resp)
        let decodedResp = try! JSONDecoder().decode(IPCResponse.self, from: respData)
        TestRunner.check(decodedResp == resp, "IPCResponse round-trips cleanly")
    }

    private static func testIPCTelemetryStoreAndWidget() throws {
        try TestRunner.withTempDir { root in
            let ctx = TestRunner.makeTestWidgetContext(root: root)
            let store = ctx.ipcTelemetry

            let t0 = Date().timeIntervalSince1970
            let initial = TelemetryPayload(label: "5h", value: "82%", progress: 0.82)
            store.push(key: "claude", payload: initial, now: t0)
            TestRunner.check(store.keys == ["claude"], "store tracks pushed keys")

            let item = ItemConfig(
                type: "telemetry",
                options: [
                    "source": .string("ipc"),
                    "key": .string("claude"),
                    "staleAfterSeconds": .number(60),
                    "placeholder": .string("Idle"),
                ]
            )
            let widget = TelemetryWidget(item: item, context: ctx)
            TestRunner.check(widget.lastPayload == nil, "unmounted widget has not yet consumed cached payload")

            // Mount immediately receives cached payload
            widget.mount()
            TestRunner.check(widget.lastPayload == initial, "mount() immediately applies cached IPC payload")
            TestRunner.check(widget.lastPayloadReceivedAt == t0, "mount() sets lastPayloadReceivedAt")
            TestRunner.check(widget.lastRenderedStale == false, "initial payload is fresh")

            // Identical-bytes push skips re-render while updating timestamp
            let sameEntry = IPCTelemetryStore.Entry(
                payload: initial,
                rawBytes: store.entry(for: "claude")!.rawBytes,
                receivedAt: t0 + 10
            )
            let rerenderedSame = widget.applyIPCEntry(sameEntry, now: t0 + 15)
            TestRunner.check(!rerenderedSame, "identical-bytes IPC push skips redundant re-render")
            TestRunner.check(widget.lastPayloadReceivedAt == t0 + 10, "identical-bytes IPC push updates receivedAt")

            // Changed-bytes push re-renders
            let updated = TelemetryPayload(label: "5h", value: "70%", progress: 0.70)
            store.push(key: "claude", payload: updated, now: t0 + 20)
            TestRunner.check(widget.lastPayload == updated, "changed-bytes IPC push updates mounted widget")
            TestRunner.check(widget.lastPayloadReceivedAt == t0 + 20, "changed-bytes IPC push updates receivedAt")

            // Direct applyIPCEntry with changed bytes returns true
            let third = TelemetryPayload(label: "5h", value: "65%", progress: 0.65)
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            let thirdEntry = IPCTelemetryStore.Entry(
                payload: third,
                rawBytes: try enc.encode(third),
                receivedAt: t0 + 30
            )
            TestRunner.check(widget.applyIPCEntry(thirdEntry, now: t0 + 30), "changed-bytes applyIPCEntry returns true")

            // clear(key:) resets to placeholder
            store.clear(key: "claude")
            TestRunner.check(store.keys.isEmpty, "clear(key:) removes key from store")
            TestRunner.check(widget.lastPayload == nil, "clear(key:) clears widget lastPayload")
            TestRunner.check(widget.lastRenderedStale == nil, "clear(key:) restores placeholder state")

            // unmount() unsubscribes cleanly
            widget.unmount()
            let afterUnmount = TelemetryPayload(label: "5h", value: "50%", progress: 0.50)
            store.push(key: "claude", payload: afterUnmount, now: t0 + 40)
            TestRunner.check(widget.lastPayload == nil, "unmounted widget does not receive subsequent pushes")
        }
    }

    private static func testIPCRouter() throws {
        try TestRunner.withTempDir { root in
            let configURL = root.appendingPathComponent("router-config.json")
            let store = ConfigStore(configURL: configURL)
            store.start()

            let sm = StateManager(config: store.currentConfig)
            let actions = ActionRunner()
            let host = TouchBarHost(configStore: store, stateManager: sm, actions: actions)
            var openedTab: SettingsTab?
            var settingsOpenCount = 0

            let router = IPCRouter(
                configStore: store,
                stateManager: sm,
                host: host,
                onOpenSettings: { tab in
                    openedTab = tab
                    settingsOpenCount += 1
                }
            )

            // ping
            let ping = router.handle(IPCRequest(cmd: "ping"))
            TestRunner.check(ping.ok && ping.message == "pong", "ping returns ok + pong")

            // status
            let statusResp = router.handle(IPCRequest(cmd: "status"))
            TestRunner.check(statusResp.ok, "status returns ok")
            TestRunner.check(statusResp.status?.effectiveState == "main", "status reports effectiveState")
            TestRunner.check(statusResp.status?.activeLayer == "default", "status reports default activeLayer")
            TestRunner.check((statusResp.status?.states.count ?? 0) >= 3, "status reports configured states")

            // listStates
            let statesResp = router.handle(IPCRequest(cmd: "listStates"))
            TestRunner.check(statesResp.ok, "listStates returns ok")
            let activeStates = statesResp.states?.filter { $0.isActive } ?? []
            TestRunner.check(activeStates.count == 1 && activeStates.first?.id == "main", "listStates marks active state")

            // setState valid & invalid
            let badState = router.handle(IPCRequest(cmd: "setState", state: "nonexistent"))
            TestRunner.check(!badState.ok, "setState rejects unknown state")

            let setControls = router.handle(IPCRequest(cmd: "setState", state: "controls"))
            TestRunner.check(setControls.ok && setControls.effectiveState == "controls", "setState switches to controls")
            TestRunner.check(sm.effectiveStateId == "controls", "StateManager updated to controls")
            TestRunner.check(sm.activeLayerName == "manual", "activeLayerName is manual after setState")

            // clearManual
            let clearManual = router.handle(IPCRequest(cmd: "clearManual"))
            TestRunner.check(clearManual.ok && clearManual.effectiveState == "main", "clearManual restores default state")
            TestRunner.check(sm.activeLayerName == "default", "activeLayerName returns to default")

            // toggleNative
            let toNative = router.handle(IPCRequest(cmd: "toggleNative"))
            TestRunner.check(toNative.ok && toNative.effectiveState == "native", "toggleNative switches to native")
            let fromNative = router.handle(IPCRequest(cmd: "toggleNative"))
            TestRunner.check(fromNative.ok && fromNative.effectiveState == "main", "toggleNative restores previous custom state")

            // reload
            let reload = router.handle(IPCRequest(cmd: "reload"))
            TestRunner.check(reload.ok, "reload succeeds on valid temp config")

            // pushTelemetry / clearTelemetry
            let badPushKey = router.handle(IPCRequest(cmd: "pushTelemetry", key: "  ", payload: TelemetryPayload(label: "x")))
            TestRunner.check(!badPushKey.ok, "pushTelemetry rejects empty key")
            let badPushPayload = router.handle(IPCRequest(cmd: "pushTelemetry", key: "demo", payload: nil))
            TestRunner.check(!badPushPayload.ok, "pushTelemetry rejects missing payload")

            let goodPush = router.handle(IPCRequest(cmd: "pushTelemetry", key: "demo", payload: TelemetryPayload(label: "Demo", value: "75%")))
            TestRunner.check(goodPush.ok, "pushTelemetry succeeds")
            TestRunner.check(host.ipcTelemetry.keys == ["demo"], "host.ipcTelemetry.keys contains pushed key")

            let statusAfterPush = router.handle(IPCRequest(cmd: "status"))
            TestRunner.check(statusAfterPush.status?.pushedTelemetryKeys == ["demo"], "status reports pushedTelemetryKeys")

            let goodClear = router.handle(IPCRequest(cmd: "clearTelemetry", key: "demo"))
            TestRunner.check(goodClear.ok && host.ipcTelemetry.keys.isEmpty, "clearTelemetry removes key")

            // openSettings
            let openLayout = router.handle(IPCRequest(cmd: "openSettings", tab: "layout"))
            TestRunner.check(openLayout.ok && settingsOpenCount == 1 && openedTab == .layout, "openSettings passes parsed tab")
            let openBadTab = router.handle(IPCRequest(cmd: "openSettings", tab: "invalid"))
            TestRunner.check(!openBadTab.ok && settingsOpenCount == 1, "openSettings rejects unknown tab")

            // unknown cmd
            let unknown = router.handle(IPCRequest(cmd: "doesNotExist"))
            TestRunner.check(!unknown.ok, "unknown command returns ok == false")
        }
    }

    private static func testIPCServerEndToEnd() throws {
        try TestRunner.withTempDir { root in
            let configURL = root.appendingPathComponent("server-config.json")
            let store = ConfigStore(configURL: configURL)
            store.start()

            let sm = StateManager(config: store.currentConfig)
            let actions = ActionRunner()
            let host = TouchBarHost(configStore: store, stateManager: sm, actions: actions)
            let router = IPCRouter(configStore: store, stateManager: sm, host: host)

            let shortID = String(UUID().uuidString.prefix(8))
            let sockPath = "/tmp/tbc-test-\(shortID).sock"
            TestRunner.check(sockPath.utf8.count < 100, "test socket path is well under 104-byte sun_path limit")

            let server = IPCServer(socketPath: sockPath, router: router)
            defer { server.stop() }
            TestRunner.check(server.start(), "IPCServer.start() succeeds")

            // Verify 0600 permissions
            var st = stat()
            TestRunner.check(stat(sockPath, &st) == 0, "socket file exists on disk")
            TestRunner.check((st.st_mode & 0o777) == 0o600, "socket permissions are 0600")

            // Helper to send raw line over AF_UNIX from background queue while spinning RunLoop.main
            @MainActor
            func sendRaw(_ raw: String) -> IPCResponse? {
                final class Box: @unchecked Sendable {
                    var done = false
                    var response: IPCResponse?
                }
                let box = Box()
                DispatchQueue.global(qos: .userInitiated).async {
                    box.response = Self.sendRawLineSync(socketPath: sockPath, line: raw)
                    box.done = true
                }
                TestRunner.spinMainRunLoop(maxSeconds: 2.0) { box.done }
                return box.response
            }

            // 1. ping
            let pingResp = sendRaw("{\"cmd\":\"ping\"}\n")
            TestRunner.check(pingResp?.ok == true && pingResp?.message == "pong", "e2e ping succeeds")

            // 2. setState
            let setResp = sendRaw("{\"cmd\":\"setState\",\"state\":\"controls\"}\n")
            TestRunner.check(setResp?.ok == true && setResp?.effectiveState == "controls", "e2e setState returns controls")
            TestRunner.check(sm.effectiveStateId == "controls", "e2e setState updates StateManager")

            // 3. malformed JSON returns error without crashing server
            let badResp = sendRaw("{bad\n")
            TestRunner.check(badResp?.ok == false && badResp?.error != nil, "e2e malformed JSON returns ok == false")

            // 4. server still alive after malformed request
            let pingAfterBad = sendRaw("{\"cmd\":\"ping\"}\n")
            TestRunner.check(pingAfterBad?.ok == true, "server remains healthy after malformed JSON")

            // 5. stop unlinks socket
            server.stop()
            TestRunner.check(!FileManager.default.fileExists(atPath: sockPath), "IPCServer.stop() unlinks socket file")
        }
    }

    private nonisolated static func sendRawLineSync(socketPath: String, line: String) -> IPCResponse? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, b) in bytes.enumerated() {
                buf[i] = b
            }
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else { return nil }

        let sendData = Data(line.utf8)
        _ = sendData.withUnsafeBytes { rawBuf in
            Darwin.write(fd, rawBuf.baseAddress!, sendData.count)
        }

        var received = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n > 0 {
                let slice = buf[0..<n]
                if let nl = slice.firstIndex(of: 0x0A) {
                    received.append(contentsOf: slice[0..<nl])
                    break
                }
                received.append(contentsOf: slice)
            } else {
                break
            }
        }
        return try? JSONDecoder().decode(IPCResponse.self, from: received)
    }
}
