import CoreGraphics
import Foundation

@MainActor
enum Pass5Tests {
    static func run() {
        // 1. TouchBarHost.nextIdleDimDecision
        TestRunner.check(
            TouchBarHost.nextIdleDimDecision(timeout: 60, hidIdle: 10, touchIdle: 60) == .reschedule(after: 50),
            "active HID reschedules for remaining timeout"
        )
        TestRunner.check(
            TouchBarHost.nextIdleDimDecision(timeout: 60, hidIdle: 90, touchIdle: 5) == .reschedule(after: 55),
            "active Touch Bar reschedules for remaining timeout"
        )
        TestRunner.check(
            TouchBarHost.nextIdleDimDecision(timeout: 60, hidIdle: 65, touchIdle: 70) == .dimNow,
            "both idle past timeout dims now"
        )
        TestRunner.check(
            TouchBarHost.nextIdleDimDecision(timeout: 60, hidIdle: 59.6, touchIdle: 60) == .dimNow,
            "within 0.5s boundary dims now"
        )
        TestRunner.check(
            TouchBarHost.nextIdleDimDecision(timeout: 60, hidIdle: 59.2, touchIdle: 60) == .reschedule(after: 1.0),
            "minimum reschedule clamp is 1.0s"
        )

        // 2. ScreenshotOverlayMonitor.desiredPollSchedule
        TestRunner.check(
            ScreenshotOverlayMonitor.desiredPollSchedule(
                isOverlayVisible: true, inProbe: false, hasRunningProcess: true, isAccessibilityTrusted: true
            ) == ScreenshotOverlayMonitor.PollSchedule(interval: 0.04, tolerance: 0.01),
            "visible overlay uses 0.04s / 0.01s"
        )
        TestRunner.check(
            ScreenshotOverlayMonitor.desiredPollSchedule(
                isOverlayVisible: false, inProbe: true, hasRunningProcess: true, isAccessibilityTrusted: true
            ) == ScreenshotOverlayMonitor.PollSchedule(interval: 0.08, tolerance: 0.02),
            "active probe uses 0.08s / 0.02s"
        )
        TestRunner.check(
            ScreenshotOverlayMonitor.desiredPollSchedule(
                isOverlayVisible: false, inProbe: false, hasRunningProcess: true, isAccessibilityTrusted: true
            ) == ScreenshotOverlayMonitor.PollSchedule(interval: 0, tolerance: 0),
            "resident process with Accessibility granted uses zero polling"
        )
        TestRunner.check(
            ScreenshotOverlayMonitor.desiredPollSchedule(
                isOverlayVisible: false, inProbe: false, hasRunningProcess: true, isAccessibilityTrusted: false
            ) == ScreenshotOverlayMonitor.PollSchedule(interval: 2.0, tolerance: 0.5),
            "resident process without Accessibility uses 2.0s / 0.5s fallback"
        )
        TestRunner.check(
            ScreenshotOverlayMonitor.desiredPollSchedule(
                isOverlayVisible: false, inProbe: false, hasRunningProcess: false, isAccessibilityTrusted: false
            ) == ScreenshotOverlayMonitor.PollSchedule(interval: 0, tolerance: 0),
            "no running process uses zero polling"
        )

        // 3. ClockWidget format & alignment helpers
        TestRunner.check(!ClockWidget.formatIncludesSeconds("HH:mm"), "HH:mm has no seconds")
        TestRunner.check(!ClockWidget.formatIncludesSeconds("E MMM d, h:mm a"), "E MMM d, h:mm a has no seconds")
        TestRunner.check(ClockWidget.formatIncludesSeconds("HH:mm:ss"), "HH:mm:ss includes seconds")
        TestRunner.check(ClockWidget.formatIncludesSeconds("HH:mm:ss.SSS"), "HH:mm:ss.SSS includes seconds")
        TestRunner.check(!ClockWidget.formatIncludesSeconds("HH:mm 'sec'"), "quoted literal 'sec' is ignored")

        let baseMinute = Date(timeIntervalSinceReferenceDate: 1200.0) // exact minute boundary
        let at45 = baseMinute.addingTimeInterval(45.0)
        let intervalAt45 = ClockWidget.nextFireInterval(now: at45, includesSeconds: false)
        TestRunner.check(abs(intervalAt45 - 15.05) < 0.01, "at :45.0 returns ~15.05s")
        TestRunner.check(intervalAt45 >= 0.2 && intervalAt45 <= 60.1, "interval within 0.2...60.1")

        let at0 = ClockWidget.nextFireInterval(now: baseMinute, includesSeconds: false)
        TestRunner.check(at0 >= 0.2 && at0 <= 60.1, "at :00.0 within 0.2...60.1")

        let withSeconds = ClockWidget.nextFireInterval(now: at45, includesSeconds: true)
        TestRunner.check(withSeconds == 1.0, "includesSeconds == true returns 1.0")

        // 4. SettingsCornerMetrics (NSConvolutionOverride1)
        final class IsolatedUserDefaults: UserDefaults {
            private var storage: [String: Any] = [:]
            override func object(forKey defaultName: String) -> Any? { storage[defaultName] }
            override func set(_ value: Any?, forKey defaultName: String) { storage[defaultName] = value }
            override func set(_ value: Double, forKey defaultName: String) { storage[defaultName] = value }
        }
        let defaults = IsolatedUserDefaults()

        let unset = SettingsCornerMetrics.current(userDefaults: defaults)
        TestRunner.check(unset.overrideRadius == nil, "unset overrideRadius is nil")
        TestRunner.check(unset.scale == 1.0, "unset scale is 1.0")
        TestRunner.check(unset.radius(10) == 10 && unset.radius(8) == 8, "unset preserves base radii")

        defaults.set(0.0, forKey: SettingsCornerMetrics.defaultsKey)
        let zero = SettingsCornerMetrics.current(userDefaults: defaults)
        TestRunner.check(zero.scale == 0.0, "0.0 override gives scale 0.0")
        TestRunner.check(zero.radius(10) == 0 && zero.radius(4) == 0, "0.0 override gives square corners")

        defaults.set(6.0, forKey: SettingsCornerMetrics.defaultsKey)
        let half = SettingsCornerMetrics.current(userDefaults: defaults)
        TestRunner.check(half.scale == 0.5, "6.0 override gives scale 0.5")
        TestRunner.check(
            half.radius(10) == 5 && half.radius(8) == 4 && half.radius(6) == 3 && half.radius(4) == 2,
            "6.0 override halves radii cleanly"
        )

        defaults.set(24.0, forKey: SettingsCornerMetrics.defaultsKey)
        let large = SettingsCornerMetrics.current(userDefaults: defaults)
        TestRunner.check(large.scale == 1.0 && large.radius(8) == 8, "24.0 override clamps scale to 1.0")

        defaults.set(-3.0, forKey: SettingsCornerMetrics.defaultsKey)
        let negative = SettingsCornerMetrics.current(userDefaults: defaults)
        TestRunner.check(negative.scale == 0.0 && negative.radius(8) == 0, "-3.0 override clamps scale to 0.0")

        defaults.set("6", forKey: SettingsCornerMetrics.defaultsKey)
        let stringNum = SettingsCornerMetrics.current(userDefaults: defaults)
        TestRunner.check(stringNum.overrideRadius == 6.0 && stringNum.scale == 0.5, "string '6' parses to 6.0")

        defaults.set("auto", forKey: SettingsCornerMetrics.defaultsKey)
        let invalidString = SettingsCornerMetrics.current(userDefaults: defaults)
        TestRunner.check(invalidString.overrideRadius == nil && invalidString.scale == 1.0, "non-numeric string falls back to nil")

        // 5. TouchBarHost idle dim / sleep / wake opacity restoration
        do {
            try TestRunner.withTempDir { root in
                let configURL = root.appendingPathComponent("dim-sleep-config.json")
                let store = ConfigStore(configURL: configURL)
                let sm = StateManager(config: .default)
                let actions = ActionRunner()
                let host = TouchBarHost(configStore: store, stateManager: sm, actions: actions)

                host.applyIdleDim(dimAlpha: 0.45, animated: false)
                TestRunner.check(host.isDimmed, "applyIdleDim marks host as dimmed")
                TestRunner.check(abs(host.rootContainerAlpha - 0.45) < 0.01, "applyIdleDim lowers rootContainerAlpha")

                host.handleSleep()
                TestRunner.check(!host.isDimmed, "handleSleep clears isDimmed")
                TestRunner.check(abs(host.rootContainerAlpha - 1.0) < 0.01, "handleSleep restores rootContainerAlpha to 1.0")

                host.applyIdleDim(dimAlpha: 0.45, animated: false)
                TestRunner.check(host.isDimmed && abs(host.rootContainerAlpha - 0.45) < 0.01, "re-dimming lowers rootContainerAlpha")

                host.noteUserInteraction()
                TestRunner.check(!host.isDimmed, "noteUserInteraction clears isDimmed")
                TestRunner.check(abs(host.rootContainerAlpha - 1.0) < 0.01, "noteUserInteraction restores rootContainerAlpha to 1.0")

                host.applyIdleDim(dimAlpha: 0.45, animated: false)
                host.teardown()
                TestRunner.check(!host.isDimmed && abs(host.rootContainerAlpha - 1.0) < 0.01, "teardown restores rootContainerAlpha to 1.0")
            }
        } catch {
            TestRunner.check(false, "TouchBarHost dim/sleep test failed with error: \(error)")
        }
    }
}
