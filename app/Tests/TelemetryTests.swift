import AppKit
import Foundation

@MainActor
enum TelemetryTests {
    static func run() throws {
        try TestRunner.withTempDir { tempDir in
            let fm = FileManager.default

            // 1. Decoding single & multi-segment payloads
            let singleSample = """
            { "label": "Disk", "value": "120G", "progress": 0.45, "color": "teal" }
            """.data(using: .utf8)!
            let singlePayload = try JSONDecoder().decode(TelemetryPayload.self, from: singleSample)
            TestRunner.check(singlePayload.label == "Disk" && singlePayload.progress == 0.45, "single telemetry payload decoded")

            let multiSample = """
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
            let multiPayload = try JSONDecoder().decode(TelemetryPayload.self, from: multiSample)
            TestRunner.check(multiPayload.segments?.count == 1, "telemetry segments decoded")
            TestRunner.check(multiPayload.segments?.first?.progress == 0.83, "telemetry progress decoded")

            // 2. Staleness pure helper checks
            TestRunner.check(!TelemetryWidget.isStale(
                payload: multiPayload, isFileMode: true, fileMtime: 100, receivedAt: 100,
                staleAfterOption: 60, now: 1765309100
            ), "fresh via updatedAt")
            TestRunner.check(TelemetryWidget.isStale(
                payload: multiPayload, isFileMode: true, fileMtime: 1765309999, receivedAt: 1765309999,
                staleAfterOption: 60, now: 1765309901
            ), "stale via updatedAt overriding option and fileMtime")
            TestRunner.check(TelemetryWidget.isStale(
                payload: singlePayload, isFileMode: true, fileMtime: 1000, receivedAt: 1090,
                staleAfterOption: 60, now: 1070
            ), "stale via fileMtime fallback when updatedAt omitted")
            TestRunner.check(!TelemetryWidget.isStale(
                payload: singlePayload, isFileMode: true, fileMtime: 1000, receivedAt: 1000,
                staleAfterOption: nil, now: 999999
            ), "never stale when no threshold configured")

            // 3. Identical-bytes rewrite regression test on file-mode TelemetryWidget
            let telemetryURL = tempDir.appendingPathComponent("telemetry.json")
            let identicalBytes = """
            { "label": "AI", "value": "83%", "progress": 0.83 }
            """.data(using: .utf8)!
            try identicalBytes.write(to: telemetryURL, options: .atomic)
            let oldDate = Date().addingTimeInterval(-30)
            try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: telemetryURL.path)

            let ctx = TestRunner.makeTestWidgetContext(root: tempDir)
            let telemetryItem = ItemConfig(
                type: "telemetry",
                color: nil,
                options: [
                    "source": .string("file"),
                    "path": .string(telemetryURL.path),
                    "staleAfterSeconds": .number(5),
                    "autoColor": .string("remaining"),
                ]
            )
            let widget = TelemetryWidget(item: telemetryItem, context: ctx)
            widget.mount()
            TestRunner.check(widget.lastRenderedStale == true, "initially stale when file mtime is 30s old")

            let freshDate = Date()
            try identicalBytes.write(to: telemetryURL, options: .atomic)
            try fm.setAttributes([.modificationDate: freshDate], ofItemAtPath: telemetryURL.path)
            widget.readFile(at: telemetryURL, force: false)
            TestRunner.check(widget.lastRenderedStale == false, "identical-bytes rewrite clears stale state immediately")
            widget.unmount()

            // 4. autoColor thresholds & explicit color override
            TestRunner.check(TelemetryWidget.resolveAutoColor(progress: 0.75, mode: "remaining") == .systemGreen, "remaining >0.6 green")
            TestRunner.check(TelemetryWidget.resolveAutoColor(progress: 0.45, mode: "remaining") == .systemYellow, "remaining 0.3..0.6 yellow")
            TestRunner.check(TelemetryWidget.resolveAutoColor(progress: 0.20, mode: "remaining") == .systemOrange, "remaining 0.1..<0.3 orange")
            TestRunner.check(TelemetryWidget.resolveAutoColor(progress: 0.05, mode: "remaining") == .systemRed, "remaining <0.1 red")

            TestRunner.check(TelemetryWidget.resolveAutoColor(progress: 0.20, mode: "used") == .systemGreen, "used <0.4 green")
            TestRunner.check(TelemetryWidget.resolveAutoColor(progress: 0.55, mode: "used") == .systemYellow, "used 0.4..0.7 yellow")
            TestRunner.check(TelemetryWidget.resolveAutoColor(progress: 0.80, mode: "used") == .systemOrange, "used 0.7..0.9 orange")
            TestRunner.check(TelemetryWidget.resolveAutoColor(progress: 0.95, mode: "used") == .systemRed, "used >=0.9 red")

            let explicitColor = widget.resolveColor("#123456", progress: 0.05)
            TestRunner.check(explicitColor != nil && explicitColor != NSColor.systemRed, "explicit color overrides autoColor")

            // 5. Command-mode byte-diffing & staleness refresh
            let cmdItem = ItemConfig(
                type: "telemetry",
                options: [
                    "source": .string("command"),
                    "command": .string("echo '{}'"),
                    "staleAfterSeconds": .number(10),
                ]
            )
            let cmdWidget = TelemetryWidget(item: cmdItem, context: ctx)
            let bytesA = """
            { "label": "Disk", "value": "120G", "progress": 0.45 }
            """.data(using: .utf8)!
            let bytesB = """
            { "label": "Disk", "value": "118G", "progress": 0.46 }
            """.data(using: .utf8)!

            TestRunner.check(cmdWidget.applyCommandOutput(bytesA, now: 1000) == true, "first valid command output renders")
            TestRunner.check(cmdWidget.lastRenderedStale == false, "first command output is fresh")

            // Identical bytes at t=1008 skips re-render AND advances lastPayloadReceivedAt to 1008
            TestRunner.check(cmdWidget.applyCommandOutput(bytesA, now: 1008) == false, "identical command bytes skip re-render")
            TestRunner.check(cmdWidget.lastPayloadReceivedAt == 1008, "identical command bytes advance lastPayloadReceivedAt")
            if let payload = cmdWidget.lastPayload {
                // At t=1015, 1015 - 1000 = 15 > 10 (would be stale without refresh), but 1015 - 1008 = 7 <= 10 (still fresh)
                TestRunner.check(!cmdWidget.isStale(payload, now: 1015), "identical command bytes keep payload fresh past original threshold")
            } else {
                TestRunner.check(false, "lastPayload should be present")
            }

            // Changed bytes re-render
            TestRunner.check(cmdWidget.applyCommandOutput(bytesB, now: 1016) == true, "changed command bytes re-render")

            // Identical bytes with explicit updatedAt re-render when staleness flips
            let datedBytes = """
            { "label": "AI", "value": "50%", "updatedAt": 2000, "staleAfterSeconds": 10 }
            """.data(using: .utf8)!
            TestRunner.check(cmdWidget.applyCommandOutput(datedBytes, now: 2005) == true, "initial dated payload renders")
            TestRunner.check(cmdWidget.lastRenderedStale == false, "dated payload initially fresh")
            TestRunner.check(cmdWidget.applyCommandOutput(datedBytes, now: 2008) == false, "identical fresh dated payload skips re-render")
            TestRunner.check(cmdWidget.applyCommandOutput(datedBytes, now: 2015) == true, "identical dated payload re-renders when staleness flips")
            TestRunner.check(cmdWidget.lastRenderedStale == true, "dated payload marked stale after threshold")

            // 6. FileWatcher integration test (atomic replace + stop)
            let watchFile = tempDir.appendingPathComponent("watched.json")
            try "initial".data(using: .utf8)!.write(to: watchFile, options: .atomic)
            var watchHits = 0
            let watcher = FileWatcher(url: watchFile, debounceMs: 50) {
                watchHits += 1
            }
            watcher.start()
            TestRunner.check(watcher.isWatching, "FileWatcher is watching")

            let stagingFile = tempDir.appendingPathComponent("watched.tmp")
            try "updated-1".data(using: .utf8)!.write(to: stagingFile, options: .atomic)
            _ = try fm.replaceItemAt(watchFile, withItemAt: stagingFile)

            TestRunner.spinMainRunLoop(maxSeconds: 0.4) { watchHits > 0 }
            TestRunner.check(watchHits >= 1, "FileWatcher fires after atomic replace")

            let hitsBeforeStop = watchHits
            watcher.stop()
            TestRunner.check(!watcher.isWatching, "FileWatcher stops watching")
            try "updated-2".data(using: .utf8)!.write(to: watchFile, options: .atomic)
            TestRunner.spinMainRunLoop(maxSeconds: 0.15) { false }
            TestRunner.check(watchHits == hitsBeforeStop, "FileWatcher fires no callbacks after stop()")
        }
    }
}
