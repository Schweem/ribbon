// Monitors macOS screenshot capture overlays (com.apple.screencaptureui / com.apple.screenshot.launcher)
// via workspace lifecycle notifications, KVO on runningApplications, CGWindowList inspection,
// adaptive polling, and global mouse-up/hotkey rechecks.

import AppKit
import ApplicationServices
import Carbon.HIToolbox

@MainActor
final class ScreenshotOverlayMonitor {
    struct PollSchedule: Equatable, Sendable {
        let interval: TimeInterval
        let tolerance: TimeInterval
    }

    static let bundleIds: Set<String> = [
        "com.apple.screencaptureui",
        "com.apple.screenshot.launcher",
    ]

    static func desiredPollSchedule(
        isOverlayVisible: Bool,
        inProbe: Bool,
        hasRunningProcess: Bool,
        isAccessibilityTrusted: Bool
    ) -> PollSchedule {
        if isOverlayVisible {
            return PollSchedule(interval: 0.15, tolerance: 0.03)
        }
        if inProbe {
            return PollSchedule(interval: 0.08, tolerance: 0.02)
        }
        if hasRunningProcess && !isAccessibilityTrusted {
            return PollSchedule(interval: 2.0, tolerance: 0.5)
        }
        return PollSchedule(interval: 0, tolerance: 0)
    }

    private(set) var isOverlayVisible: Bool = false
    var onOverlayVisibilityChanged: ((Bool) -> Void)?

    private var wsObservers: [NSObjectProtocol] = []
    private var runningAppsObservation: NSKeyValueObservation?
    private var overlayMouseUpMonitor: Any?
    private var screenshotWatchTimer: Timer?
    private var screenshotWatchInterval: TimeInterval = 0
    private var screenshotProbeUntil: Date = .distantPast
    private var lastRunningScreenshotPIDs: Set<pid_t> = []
    private var isStarted = false

    func start() {
        guard !isStarted else { return }
        isStarted = true
        lastRunningScreenshotPIDs = Self.runningScreenshotPIDs()
        installWorkspaceObservers()
        syncOverlay(notify: false)
    }

    func teardown() {
        isStarted = false
        screenshotWatchTimer?.invalidate()
        screenshotWatchTimer = nil
        screenshotWatchInterval = 0
        screenshotProbeUntil = .distantPast
        lastRunningScreenshotPIDs.removeAll()

        runningAppsObservation?.invalidate()
        runningAppsObservation = nil

        removeOverlayMouseUpMonitor()

        for observer in wsObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        wsObservers.removeAll()
        isOverlayVisible = false
    }

    func reinstallMonitors() {
        if isOverlayVisible {
            removeOverlayMouseUpMonitor()
            installOverlayMouseUpMonitor()
        }
        updateScreenshotWatchTimer(hasRunningProcess: !Self.runningScreenshotPIDs().isEmpty)
    }

    func handleAppActivated(bundleId: String?) {
        guard isStarted else { return }
        let isScreenshotApp = bundleId.map { Self.bundleIds.contains($0) } ?? false
        if isScreenshotApp {
            triggerProbe(duration: 1.5)
        }
        guard isScreenshotApp || isOverlayVisible || !Self.runningScreenshotPIDs().isEmpty else { return }
        syncOverlay(notify: false)
    }

    func handleKeyDown(keyCode: Int, modifiers: NSEvent.ModifierFlags) {
        guard isStarted else { return }
        let mods = modifiers.intersection([.command, .shift, .option, .control])
        if mods == [.command, .shift],
           (keyCode == kVK_ANSI_5 || keyCode == kVK_ANSI_4 || keyCode == kVK_ANSI_3) {
            triggerProbe(duration: 1.5)
            syncOverlay(notify: true)
        } else if isOverlayVisible,
                  (keyCode == kVK_Escape || keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter) {
            triggerProbe(duration: 0.5)
            scheduleImmediateOverlayRechecks()
        }
    }

    private func installWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundleId = app?.bundleIdentifier
                MainActor.assumeIsolated {
                    guard let self, self.isStarted, let bundleId, Self.bundleIds.contains(bundleId) else { return }
                    if name == NSWorkspace.didLaunchApplicationNotification {
                        self.triggerProbe(duration: 1.5)
                    }
                    self.syncOverlay(notify: true)
                }
            }
            wsObservers.append(obs)
        }

        // KVO on runningApplications catches Mach-spawned LSUIElement agents like screencaptureui.
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isStarted else { return }
                    let currentPIDs = Self.runningScreenshotPIDs()
                    let changed = currentPIDs != self.lastRunningScreenshotPIDs
                    self.lastRunningScreenshotPIDs = currentPIDs
                    guard changed || self.isOverlayVisible else { return }
                    if !currentPIDs.isEmpty {
                        self.triggerProbe(duration: 1.5)
                    }
                    self.syncOverlay(notify: true)
                }
            }
        }
    }

    private func triggerProbe(duration: TimeInterval) {
        let deadline = Date().addingTimeInterval(duration)
        if deadline > screenshotProbeUntil {
            screenshotProbeUntil = deadline
        }
        updateScreenshotWatchTimer(hasRunningProcess: !Self.runningScreenshotPIDs().isEmpty)
    }

    private func syncOverlay(notify: Bool) {
        guard isStarted else { return }
        let runningPIDs = Self.runningScreenshotPIDs()
        lastRunningScreenshotPIDs = runningPIDs
        let overlayVisible = Self.hasVisibleScreenshotOverlay(runningPIDs: runningPIDs)

        if isOverlayVisible != overlayVisible {
            isOverlayVisible = overlayVisible
            if overlayVisible {
                installOverlayMouseUpMonitor()
            } else {
                removeOverlayMouseUpMonitor()
                let cooldownDeadline = Date().addingTimeInterval(0.75)
                if cooldownDeadline > screenshotProbeUntil {
                    screenshotProbeUntil = cooldownDeadline
                }
            }
            if notify {
                onOverlayVisibilityChanged?(overlayVisible)
            }
        }
        updateScreenshotWatchTimer(hasRunningProcess: !runningPIDs.isEmpty)
    }

    private func installOverlayMouseUpMonitor() {
        guard overlayMouseUpMonitor == nil else { return }
        overlayMouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleImmediateOverlayRechecks()
            }
        }
    }

    private func removeOverlayMouseUpMonitor() {
        if let monitor = overlayMouseUpMonitor {
            NSEvent.removeMonitor(monitor)
            overlayMouseUpMonitor = nil
        }
    }

    private func scheduleImmediateOverlayRechecks() {
        syncOverlay(notify: true)
        for delayMs in [20, 50] {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isStarted, self.isOverlayVisible else { return }
                    self.syncOverlay(notify: true)
                }
            }
        }
    }

    private func updateScreenshotWatchTimer(hasRunningProcess: Bool) {
        guard isStarted else { return }
        let schedule = Self.desiredPollSchedule(
            isOverlayVisible: isOverlayVisible,
            inProbe: Date() < screenshotProbeUntil,
            hasRunningProcess: hasRunningProcess,
            isAccessibilityTrusted: AXIsProcessTrusted()
        )

        if schedule.interval <= 0 {
            screenshotWatchTimer?.invalidate()
            screenshotWatchTimer = nil
            screenshotWatchInterval = 0
            return
        }

        if screenshotWatchTimer == nil || abs(screenshotWatchInterval - schedule.interval) > 0.01 {
            screenshotWatchTimer?.invalidate()
            screenshotWatchInterval = schedule.interval
            let t = Timer.scheduledTimer(withTimeInterval: schedule.interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.syncOverlay(notify: true)
                }
            }
            t.tolerance = schedule.tolerance
            screenshotWatchTimer = t
        }
    }

    private static func runningScreenshotPIDs() -> Set<pid_t> {
        var pids = Set<pid_t>()
        for bid in bundleIds {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bid) where !app.isTerminated {
                pids.insert(app.processIdentifier)
            }
        }
        return pids
    }

    private static func hasVisibleScreenshotOverlay(runningPIDs: Set<pid_t>) -> Bool {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }
        for info in list {
            let ownerName = (info[kCGWindowOwnerName as String] as? String)?.lowercased()
            let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber).map { pid_t($0.int32Value) }
            let isScreenshotOwner =
                ownerName == "screencaptureui" ||
                ownerName == "screencapture" ||
                ownerName == "screenshot" ||
                (ownerPID.map { runningPIDs.contains($0) } ?? false)
            guard isScreenshotOwner else { continue }

            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer >= 100 else { continue }

            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha >= 0.5 else { continue }
            if let onscreen = info[kCGWindowIsOnscreen as String] as? Bool, !onscreen {
                continue
            }
            if let bounds = info[kCGWindowBounds as String] as? [String: Any],
               let w = (bounds["Width"] as? NSNumber)?.doubleValue,
               let h = (bounds["Height"] as? NSNumber)?.doubleValue,
               (w >= 340 || h >= 300) {
                return true
            }
        }
        return false
    }
}
