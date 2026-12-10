import AppKit
import Foundation

@MainActor
enum CatalogAndSystemTests {
    static func run() throws {
        try TestRunner.withTempDir { tempDir in
            // 1. PixelShifter offset reset & configure
            let shifter = PixelShifter(enabled: true, interval: 90)
            shifter.configure(enabled: false, interval: 60)
            TestRunner.check(!shifter.isEnabled, "shifter disabled")
            TestRunner.check(shifter.currentOffset == .zero, "offset resets to zero when disabled")

            // 2. Stepped fallback accumulator (sub-step delta accumulates without firing)
            var acc: Float = 0
            SystemKeyPoster.postSteppedFallback(delta: 0.03, accumulator: &acc, upKey: 0, downKey: 1, step: 0.0625)
            TestRunner.check(abs(acc - 0.03) < 0.0001, "sub-step delta accumulates")

            // 3. WidgetCatalog completeness & round-trip tests
            let ctx = TestRunner.makeTestWidgetContext(root: tempDir)
            let registry = WidgetRegistry()
            StockWidgets.registerAll(in: registry)
            TestRunner.check(WidgetCatalog.descriptor(for: "meter")?.type == "telemetry", "meter alias resolves to telemetry descriptor")

            let encoder = JSONEncoder()
            let decoder = JSONDecoder()
            for descriptor in WidgetCatalog.all {
                let encodedItem = try encoder.encode(descriptor.defaultItem)
                let decodedItem = try decoder.decode(ItemConfig.self, from: encodedItem)
                TestRunner.check(decodedItem == descriptor.defaultItem, "defaultItem round-trips for \(descriptor.type)")

                if descriptor.type != "flexibleSpace" {
                    let built = registry.make(for: descriptor.defaultItem, context: ctx)
                    TestRunner.check(built != nil, "WidgetRegistry builds non-fallback widget for \(descriptor.type)")
                }
            }

            // 4. LaunchAtLogin & SystemDiagnostics smoke test
            _ = LaunchAtLogin.status
            _ = SystemDiagnostics.controlStripMode
            _ = SystemDiagnostics.isAdHocSigned
            TestRunner.check(SystemDiagnostics.isControlStripVisible(for: "appWithControlStrip"), "appWithControlStrip is visible")
            TestRunner.check(SystemDiagnostics.isControlStripVisible(for: "fullControlStrip"), "fullControlStrip is visible")
            TestRunner.check(!SystemDiagnostics.isControlStripVisible(for: "app"), "app mode hides control strip")
            TestRunner.check(!WidgetCatalog.grouped.isEmpty, "WidgetCatalog.grouped is populated")
        }
    }
}
