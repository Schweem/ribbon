#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ARCH="$(uname -m)"
BIN="/tmp/touchbar-canvas-tests"

cat > /tmp/touchbar-canvas-tests.swift << 'EOF'
import AppKit
import Foundation

@main
struct TestMain {
    static func assert(_ cond: @autoclosure () -> Bool, _ msg: String) {
        if !cond() {
            fputs("FAIL: \(msg)\n", stderr)
            exit(1)
        }
    }

    static func main() throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TBC_ROOT"]!)
        let defaultConfigURL = root.appendingPathComponent("config/default-config.json")
        let data = try Data(contentsOf: defaultConfigURL)
        let cfg = try JSONDecoder().decode(AppConfig.self, from: data)

        assert(cfg.version == 1, "version == 1")
        assert(cfg.defaultState == "main", "defaultState == main")
        assert(cfg.states.count == 3, "3 default states")
        assert(cfg.state(for: "native")?.isNative == true, "native state exists")

        // Test per-app native rule toggle
        let safari = "com.apple.Safari"
        assert(!cfg.hasExactNativeRule(for: safari), "Safari should not have native rule initially")
        let added = cfg.withToggledNativeRule(for: safari)!
        assert(added.hasExactNativeRule(for: safari), "Safari native rule added")
        let removed = added.withToggledNativeRule(for: safari)!
        assert(!removed.hasExactNativeRule(for: safari), "Safari native rule removed")

        // Test color parser
        assert(NSColor.fromConfig("#FF00AA") != nil, "hex6 color parses")
        assert(NSColor.fromConfig("#FF00AA80") != nil, "hex8 color parses")
        assert(NSColor.fromConfig("teal") != nil, "named color parses")
        assert(NSColor.fromConfig("invalid") == nil, "invalid color returns nil")

        // Test TelemetryPayload decoding
        struct TestTelemetrySegment: Codable {
            let label: String?
            let value: String?
            let progress: Double?
            let detail: String?
            let color: String?
        }
        struct TestTelemetryPayload: Codable {
            let symbol: String?
            let title: String?
            let updatedAt: Double?
            let staleAfterSeconds: Double?
            let segments: [TestTelemetrySegment]?
        }

        let sample = """
        {
          "symbol": "sparkles",
          "title": "Claude",
          "updatedAt": 1765309000,
          "staleAfterSeconds": 900,
          "segments": [
            { "label": "5h", "value": "83%", "progress": 0.83, "detail": "3h 20m", "color": "green" }
          ]
        }
        """.data(using: .utf8)!
        let payload = try JSONDecoder().decode(TestTelemetryPayload.self, from: sample)
        assert(payload.segments?.count == 1, "telemetry segments decoded")

        print("All TouchBar Canvas unit checks passed.")
    }
}
EOF

swiftc -O -module-cache-path /tmp/swift-module-cache -target "${ARCH}-apple-macos15.0" \
  "$ROOT/app/Sources/Config.swift" /tmp/touchbar-canvas-tests.swift -o "$BIN"

TBC_ROOT="$ROOT" "$BIN"
rm -f /tmp/touchbar-canvas-tests.swift "$BIN"
