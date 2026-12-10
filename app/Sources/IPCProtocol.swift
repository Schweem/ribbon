// Shared NDJSON IPC protocol and telemetry payload types for TouchBarCanvas and the `tbc` CLI.
// Intentionally imports only Foundation/Darwin so `cli/main.swift` builds with zero AppKit dependency.

import Darwin
import Foundation

enum IPCConstants {
    static let maxRequestBytes = 65_536
    static let cliVersion = "1.4.0"

    static func defaultSocketPath(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let raw = environment["TBC_SOCKET"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return (raw as NSString).expandingTildeInPath
        }
        return "/tmp/touchbar-canvas-\(getuid()).sock"
    }
}

struct TelemetrySegment: Codable, Equatable, Sendable {
    let label: String?
    let value: String?
    let progress: Double?
    let detail: String?
    let color: String?

    init(
        label: String? = nil,
        value: String? = nil,
        progress: Double? = nil,
        detail: String? = nil,
        color: String? = nil
    ) {
        self.label = label
        self.value = value
        self.progress = progress
        self.detail = detail
        self.color = color
    }
}

struct TelemetryPayload: Codable, Equatable, Sendable {
    let symbol: String?
    let title: String?
    let label: String?
    let value: String?
    let progress: Double?
    let detail: String?
    let color: String?
    let updatedAt: Double?
    let staleAfterSeconds: Double?
    let segments: [TelemetrySegment]?

    init(
        symbol: String? = nil,
        title: String? = nil,
        label: String? = nil,
        value: String? = nil,
        progress: Double? = nil,
        detail: String? = nil,
        color: String? = nil,
        updatedAt: Double? = nil,
        staleAfterSeconds: Double? = nil,
        segments: [TelemetrySegment]? = nil
    ) {
        self.symbol = symbol
        self.title = title
        self.label = label
        self.value = value
        self.progress = progress
        self.detail = detail
        self.color = color
        self.updatedAt = updatedAt
        self.staleAfterSeconds = staleAfterSeconds
        self.segments = segments
    }
}

struct IPCRequest: Codable, Equatable, Sendable {
    let cmd: String
    let state: String?
    let tab: String?
    let key: String?
    let payload: TelemetryPayload?

    init(
        cmd: String,
        state: String? = nil,
        tab: String? = nil,
        key: String? = nil,
        payload: TelemetryPayload? = nil
    ) {
        self.cmd = cmd
        self.state = state
        self.tab = tab
        self.key = key
        self.payload = payload
    }
}

struct IPCStateSummary: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let isNative: Bool
    let isActive: Bool
}

struct IPCFrontmostApp: Codable, Equatable, Sendable {
    let bundleId: String
    let name: String
}

struct IPCStatusData: Codable, Equatable, Sendable {
    let version: String
    let effectiveState: String
    let defaultState: String
    let activeLayer: String
    let manualState: String?
    let appRuleState: String?
    let peekState: String?
    let systemOverlayState: String?
    let frontmostApp: IPCFrontmostApp?
    let states: [IPCStateSummary]
    let pixelShiftEnabled: Bool
    let isDimmed: Bool
    let accessibilityTrusted: Bool
    let configPath: String
    let lastError: String?
    let lastWarning: String?
    let pushedTelemetryKeys: [String]
}

struct IPCResponse: Codable, Equatable, Sendable {
    let ok: Bool
    let message: String?
    let error: String?
    let status: IPCStatusData?
    let states: [IPCStateSummary]?
    let effectiveState: String?

    init(
        ok: Bool,
        message: String? = nil,
        error: String? = nil,
        status: IPCStatusData? = nil,
        states: [IPCStateSummary]? = nil,
        effectiveState: String? = nil
    ) {
        self.ok = ok
        self.message = message
        self.error = error
        self.status = status
        self.states = states
        self.effectiveState = effectiveState
    }

    static func ok(
        _ message: String? = nil,
        effectiveState: String? = nil,
        status: IPCStatusData? = nil,
        states: [IPCStateSummary]? = nil
    ) -> IPCResponse {
        IPCResponse(
            ok: true,
            message: message,
            error: nil,
            status: status,
            states: states,
            effectiveState: effectiveState
        )
    }

    static func fail(_ error: String) -> IPCResponse {
        IPCResponse(
            ok: false,
            message: nil,
            error: error,
            status: nil,
            states: nil,
            effectiveState: nil
        )
    }
}
