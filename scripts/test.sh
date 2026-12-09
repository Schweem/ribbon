#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ARCH="$(uname -m)"
BIN="/tmp/touchbar-canvas-tests"

cat > /tmp/touchbar-canvas-tests.swift << 'EOF'
import AppKit
import Foundation

@main
@MainActor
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

        // 1. Default config & validation
        assert(cfg.version == 1, "version == 1")
        assert(cfg.defaultState == "main", "defaultState == main")
        assert(cfg.states.count == 3, "3 default states")
        assert(cfg.state(for: "native")?.isNative == true, "native state exists")
        assert(ConfigStore.validateConfig(cfg) == nil, "default config has zero validation warnings")

        let invalidCfg = AppConfig(
            version: 1,
            defaultState: "missing",
            manualOverrideMode: nil,
            pixelShift: nil,
            idleDim: nil,
            theme: nil,
            triggers: nil,
            states: [
                StateConfig(id: "dup", name: "A"),
                StateConfig(id: "dup", name: "B", items: [
                    ItemConfig(type: "stateButton", options: ["target": .string("ghost")]),
                    ItemConfig(type: "button", onTap: ActionConfig(action: "keystroke", keyCode: -1)),
                ]),
            ]
        )
        let warning = ConfigStore.validateConfig(invalidCfg) ?? ""
        assert(warning.contains("duplicate state id 'dup'"), "flags duplicate state id")
        assert(warning.contains("defaultState 'missing'"), "flags missing defaultState")
        assert(warning.contains("unknown state 'ghost'"), "flags unknown stateButton target")
        assert(warning.contains("invalid keyCode -1"), "flags negative keyCode")

        // 2. Per-app native rule toggle
        let safari = "com.apple.Safari"
        assert(!cfg.hasExactNativeRule(for: safari), "Safari should not have native rule initially")
        let added = cfg.withToggledNativeRule(for: safari)!
        assert(added.hasExactNativeRule(for: safari), "Safari native rule added")
        let removed = added.withToggledNativeRule(for: safari)!
        assert(!removed.hasExactNativeRule(for: safari), "Safari native rule removed")

        // 3. Color parser
        assert(NSColor.fromConfig("#FF00AA") != nil, "hex6 color parses")
        assert(NSColor.fromConfig("#FF00AA80") != nil, "hex8 color parses")
        assert(NSColor.fromConfig("teal") != nil, "named color parses")
        assert(NSColor.fromConfig("invalid") == nil, "invalid color returns nil")

        // 4. Real TelemetryPayload decoding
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
        let payload = try JSONDecoder().decode(TelemetryPayload.self, from: sample)
        assert(payload.segments?.count == 1, "telemetry segments decoded")
        assert(payload.segments?.first?.progress == 0.83, "telemetry progress decoded")

        // 5. StateManager manual override & toggleNative
        let sm = StateManager(config: cfg)
        assert(sm.effectiveStateId == "main", "starts on defaultState")
        sm.selectManual("controls")
        assert(sm.effectiveStateId == "controls", "manual state applied")
        assert(sm.hasManualOverride, "hasManualOverride is true")
        sm.toggleNative()
        assert(sm.effectiveStateId == "native", "toggleNative switches to native")
        sm.toggleNative()
        assert(sm.effectiveStateId == "controls", "toggleNative restores previous custom state")
        sm.clearManual()
        assert(sm.effectiveStateId == "main", "clearManual returns to default")

        // 6. PixelShifter offset reset & configure
        let shifter = PixelShifter(enabled: true, interval: 90)
        shifter.configure(enabled: false, interval: 60)
        assert(!shifter.isEnabled, "shifter disabled")
        assert(shifter.currentOffset == .zero, "offset resets to zero when disabled")

        // 7. Stepped fallback accumulator (sub-step delta accumulates without firing)
        var acc: Float = 0
        SystemKeyPoster.postSteppedFallback(delta: 0.03, accumulator: &acc, upKey: 0, downKey: 1, step: 0.0625)
        assert(abs(acc - 0.03) < 0.0001, "sub-step delta accumulates")

        print("All TouchBar Canvas unit checks passed.")
    }
}
EOF

SOURCES=()
for f in "$ROOT"/app/Sources/*.swift; do
  [ "$(basename "$f")" = "main.swift" ] && continue
  SOURCES+=("$f")
done

swiftc -O -module-cache-path /tmp/swift-module-cache -target "${ARCH}-apple-macos15.0" \
  "${SOURCES[@]}" /tmp/touchbar-canvas-tests.swift -o "$BIN"

TBC_ROOT="$ROOT" "$BIN"
rm -f /tmp/touchbar-canvas-tests.swift "$BIN"
