// Companion `tbc` CLI for controlling TouchBar Canvas over its local Unix domain socket.
// Compiled alongside app/Sources/IPCProtocol.swift with zero AppKit or third-party dependencies.

import Darwin
import Foundation

private enum CLIError: Error {
    case usage(String)
    case runtime(String)
}

private struct IPCClient {
    let socketPath: String

    func send(_ request: IPCRequest) throws -> IPCResponse {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard !pathBytes.isEmpty, pathBytes.count <= maxPathLen else {
            throw CLIError.runtime("Invalid socket path: \(socketPath)")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, byte) in pathBytes.enumerated() {
                buf[i] = byte
            }
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw CLIError.runtime("Failed to create Unix socket: \(String(cString: strerror(errno)))")
        }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connectResult != 0 {
            let err = errno
            if err == ENOENT || err == ECONNREFUSED {
                throw CLIError.runtime(
                    "TouchBar Canvas is not running (could not connect to \(socketPath)). Launch TouchBarCanvas.app first."
                )
            }
            throw CLIError.runtime("Failed to connect to \(socketPath): \(String(cString: strerror(err)))")
        }

        let encoder = JSONEncoder()
        var payload = try encoder.encode(request)
        payload.append(0x0A) // '\n'

        let wroteAll: Bool = payload.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return false }
            var offset = 0
            while offset < payload.count {
                let n = Darwin.write(fd, base.advanced(by: offset), payload.count - offset)
                if n > 0 {
                    offset += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        guard wroteAll else {
            throw CLIError.runtime("Failed to write IPC request: \(String(cString: strerror(errno)))")
        }

        var responseData = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n > 0 {
                let slice = buf[0..<n]
                if let nl = slice.firstIndex(of: 0x0A) {
                    responseData.append(contentsOf: slice[0..<nl])
                    break
                }
                responseData.append(contentsOf: slice)
                if responseData.count > IPCConstants.maxRequestBytes * 4 {
                    throw CLIError.runtime("IPC response exceeded size limit")
                }
            } else if n == 0 {
                break
            } else {
                if errno == EINTR { continue }
                throw CLIError.runtime("Failed to read IPC response: \(String(cString: strerror(errno)))")
            }
        }

        guard !responseData.isEmpty else {
            throw CLIError.runtime("Empty response from TouchBar Canvas")
        }
        do {
            return try JSONDecoder().decode(IPCResponse.self, from: responseData)
        } catch {
            throw CLIError.runtime("Invalid response JSON: \(error.localizedDescription)")
        }
    }
}

private func printUsage() {
    let text = """
    tbc \(IPCConstants.cliVersion) — TouchBar Canvas CLI

    Usage:
      tbc [global options] <command> [args]

    Global Options:
      --socket <path>     Override Unix socket path (default: $TBC_SOCKET or /tmp/touchbar-canvas-<uid>.sock)
      --json              Output raw JSON (for scripting / jq)
      -h, --help          Show this help
      --version           Show CLI version

    Commands:
      ping                                    Verify TouchBar Canvas is running
      status                                  Show active state, layer, config path, and telemetry keys
      states                                  List configured states
      state <id|auto>                         Switch to state <id> or clear manual override with 'auto'
      toggle-native                           Toggle between native macOS Touch Bar and custom state
      reload                                  Reload config.json immediately
      settings [general|appearance|triggers|layout]
                                              Open Settings (optionally to a specific tab)
      push <key> [options]                    Push live TelemetryPayload to an IPC telemetry widget
        --json '<json>'                       Decode raw TelemetryPayload JSON string
        --stdin                               Read TelemetryPayload JSON from stdin (max 64 KiB)
        --symbol <sf>                         SF Symbol name
        --title <str>                         Tile title
        --label <str>                         Metric label
        --value <str>                         Metric value
        --progress <0..1>                     Meter fill progress (0.0 to 1.0)
        --detail <str>                        Secondary detail text
        --color <spec>                        Hex or named color (e.g. #00C7BE, teal, orange)
        --stale-after <sec>                   Staleness threshold in seconds
        --updated-at <unix>                   Explicit Unix timestamp in seconds
      clear <key>                             Clear pushed telemetry for <key> (restores placeholder)
    """
    print(text)
}

private func readStdinPayload() throws -> TelemetryPayload {
    let handle = FileHandle.standardInput
    var data = Data()
    while data.count <= IPCConstants.maxRequestBytes {
        let chunk = handle.readData(ofLength: 4096)
        if chunk.isEmpty { break }
        data.append(chunk)
    }
    if data.count > IPCConstants.maxRequestBytes {
        throw CLIError.usage("stdin payload exceeds 64 KiB limit")
    }
    guard !data.isEmpty else {
        throw CLIError.usage("stdin was empty")
    }
    do {
        return try JSONDecoder().decode(TelemetryPayload.self, from: data)
    } catch {
        throw CLIError.usage("Invalid TelemetryPayload JSON on stdin: \(error.localizedDescription)")
    }
}

private func parsePushCommand(args: [String], jsonOutput: inout Bool, socketPath: inout String) throws -> IPCRequest {
    guard let key = args.first, !key.hasPrefix("-") else {
        throw CLIError.usage("Usage: tbc push <key> [--json '<json>' | --stdin | --label ... --value ...]")
    }

    var rawJSON: String?
    var useStdin = false
    var symbol: String?
    var title: String?
    var label: String?
    var value: String?
    var progress: Double?
    var detail: String?
    var color: String?
    var staleAfter: Double?
    var updatedAt: Double?

    var i = 1
    while i < args.count {
        let arg = args[i]
        func requireValue(_ flag: String) throws -> String {
            guard i + 1 < args.count else {
                throw CLIError.usage("Missing value for \(flag)")
            }
            i += 1
            return args[i]
        }

        switch arg {
        case "--socket":
            socketPath = (try requireValue("--socket") as NSString).expandingTildeInPath
        case "--json":
            // In `tbc push`, `--json '<payload>'` supplies the TelemetryPayload JSON if followed by a non-flag argument.
            if i + 1 < args.count && !args[i + 1].hasPrefix("-") {
                rawJSON = try requireValue("--json")
            } else {
                jsonOutput = true
            }
        case "--stdin":
            useStdin = true
        case "--symbol":
            symbol = try requireValue("--symbol")
        case "--title":
            title = try requireValue("--title")
        case "--label":
            label = try requireValue("--label")
        case "--value":
            value = try requireValue("--value")
        case "--progress":
            let raw = try requireValue("--progress")
            guard let parsed = Double(raw), parsed.isFinite else {
                throw CLIError.usage("Invalid number for --progress: '\(raw)'")
            }
            progress = max(0.0, min(1.0, parsed))
        case "--detail":
            detail = try requireValue("--detail")
        case "--color":
            color = try requireValue("--color")
        case "--stale-after":
            let raw = try requireValue("--stale-after")
            guard let parsed = Double(raw), parsed.isFinite, parsed >= 0 else {
                throw CLIError.usage("Invalid number for --stale-after: '\(raw)'")
            }
            staleAfter = parsed
        case "--updated-at":
            let raw = try requireValue("--updated-at")
            guard let parsed = Double(raw), parsed.isFinite else {
                throw CLIError.usage("Invalid number for --updated-at: '\(raw)'")
            }
            updatedAt = parsed
        default:
            throw CLIError.usage("Unknown option for 'push': \(arg)")
        }
        i += 1
    }

    let payload: TelemetryPayload
    if let rawJSON {
        guard let data = rawJSON.data(using: .utf8) else {
            throw CLIError.usage("Invalid UTF-8 in --json payload")
        }
        do {
            payload = try JSONDecoder().decode(TelemetryPayload.self, from: data)
        } catch {
            throw CLIError.usage("Invalid TelemetryPayload JSON: \(error.localizedDescription)")
        }
    } else if useStdin {
        payload = try readStdinPayload()
    } else {
        let hasDisplayField = symbol != nil || title != nil || label != nil || value != nil || progress != nil || detail != nil
        guard hasDisplayField else {
            throw CLIError.usage("Provide --json '<json>', --stdin, or at least one display flag (--symbol, --title, --label, --value, --progress, --detail)")
        }
        payload = TelemetryPayload(
            symbol: symbol,
            title: title,
            label: label,
            value: value,
            progress: progress,
            detail: detail,
            color: color,
            updatedAt: updatedAt,
            staleAfterSeconds: staleAfter,
            segments: nil
        )
    }

    return IPCRequest(cmd: "pushTelemetry", key: key, payload: payload)
}

private func printPrettyJSON<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? encoder.encode(value), let str = String(data: data, encoding: .utf8) {
        print(str)
    }
}

private func printHumanStatus(_ s: IPCStatusData) {
    print("TouchBar Canvas \(s.version)")
    print("  Active state:   \(s.effectiveState) (layer: \(s.activeLayer))")
    print("  Default state:  \(s.defaultState)")
    if let manual = s.manualState {
        print("  Manual state:   \(manual)")
    }
    if let appRule = s.appRuleState {
        print("  App rule state: \(appRule)")
    }
    if let peek = s.peekState {
        print("  Peek state:     \(peek)")
    }
    if let overlay = s.systemOverlayState {
        print("  System overlay: \(overlay)")
    }
    if let app = s.frontmostApp {
        print("  Frontmost app:  \(app.name) (\(app.bundleId))")
    }
    print("  Pixel shift:    \(s.pixelShiftEnabled ? "enabled" : "disabled")")
    print("  Idle dimmed:    \(s.isDimmed ? "yes" : "no")")
    print("  Accessibility:  \(s.accessibilityTrusted ? "granted" : "not granted")")
    print("  Config path:    \(s.configPath)")
    if !s.pushedTelemetryKeys.isEmpty {
        print("  Telemetry keys: \(s.pushedTelemetryKeys.joined(separator: ", "))")
    }
    if let err = s.lastError {
        print("  Config error:   \(err)")
    }
    if let warn = s.lastWarning {
        print("  Config warning: \(warn)")
    }
}

private func printHumanStates(_ states: [IPCStateSummary]) {
    for st in states {
        let marker = st.isActive ? "*" : " "
        let nativeTag = st.isNative ? " (native)" : ""
        print("\(marker) \(st.id)\t\(st.name)\(nativeTag)")
    }
}

private func runCLI() throws {
    let rawArgs = Array(CommandLine.arguments.dropFirst())
    if rawArgs.isEmpty {
        printUsage()
        return
    }

    var socketPath = IPCConstants.defaultSocketPath()
    var jsonOutput = false
    var positional: [String] = []

    var i = 0
    while i < rawArgs.count {
        let arg = rawArgs[i]
        // Once we see "push", pass remaining args verbatim to push parser so `--json '<payload>'` isn't consumed as global `--json`.
        if positional.isEmpty && arg == "push" {
            positional.append(arg)
            positional.append(contentsOf: rawArgs[(i + 1)...])
            break
        }
        switch arg {
        case "-h", "--help":
            printUsage()
            return
        case "--version":
            print("tbc \(IPCConstants.cliVersion)")
            return
        case "--json":
            jsonOutput = true
        case "--socket":
            guard i + 1 < rawArgs.count else {
                throw CLIError.usage("Missing path after --socket")
            }
            i += 1
            socketPath = (rawArgs[i] as NSString).expandingTildeInPath
        default:
            positional.append(arg)
        }
        i += 1
    }

    guard let subcommand = positional.first else {
        printUsage()
        return
    }
    let rest = Array(positional.dropFirst())

    let request: IPCRequest
    switch subcommand {
    case "ping":
        request = IPCRequest(cmd: "ping")
    case "status":
        request = IPCRequest(cmd: "status")
    case "states":
        request = IPCRequest(cmd: "listStates")
    case "state":
        guard let target = rest.first, !target.isEmpty else {
            throw CLIError.usage("Usage: tbc state <id|auto>")
        }
        if target == "auto" {
            request = IPCRequest(cmd: "clearManual")
        } else {
            request = IPCRequest(cmd: "setState", state: target)
        }
    case "toggle-native":
        request = IPCRequest(cmd: "toggleNative")
    case "reload":
        request = IPCRequest(cmd: "reload")
    case "settings":
        request = IPCRequest(cmd: "openSettings", tab: rest.first)
    case "push":
        request = try parsePushCommand(args: rest, jsonOutput: &jsonOutput, socketPath: &socketPath)
    case "clear":
        guard let key = rest.first, !key.isEmpty else {
            throw CLIError.usage("Usage: tbc clear <key>")
        }
        request = IPCRequest(cmd: "clearTelemetry", key: key)
    default:
        throw CLIError.usage("Unknown command '\(subcommand)'. Run 'tbc --help' for usage.")
    }

    let client = IPCClient(socketPath: socketPath)
    let response = try client.send(request)

    if jsonOutput {
        printPrettyJSON(response)
        if !response.ok {
            exit(1)
        }
        return
    }

    guard response.ok else {
        let msg = response.error ?? "Command failed"
        fputs("Error: \(msg)\n", stderr)
        exit(1)
    }

    if let status = response.status {
        printHumanStatus(status)
    } else if let states = response.states {
        printHumanStates(states)
    } else if let message = response.message {
        print(message)
    }
}

do {
    try runCLI()
} catch CLIError.usage(let msg) {
    fputs("\(msg)\n", stderr)
    exit(2)
} catch CLIError.runtime(let msg) {
    fputs("\(msg)\n", stderr)
    exit(1)
} catch {
    fputs("Error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
