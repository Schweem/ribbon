// Optional OLED burn-in mitigation inspired by tiny-dfr's EnablePixelShift.
// Periodically computes a subtle orbit offset without recreating the Touch Bar.

import AppKit

@MainActor
final class PixelShifter {
    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            if !isEnabled {
                currentOffset = .zero
            }
            syncTimer()
            onOffsetChanged?(currentOffset)
        }
    }

    var onOffsetChanged: ((CGPoint) -> Void)?

    private let orbit: [CGPoint] = [
        CGPoint(x: 0, y: 0),
        CGPoint(x: 1, y: 0),
        CGPoint(x: 2, y: 1),
        CGPoint(x: 1, y: 1),
        CGPoint(x: 0, y: 1),
        CGPoint(x: -1, y: 1),
        CGPoint(x: -2, y: 0),
        CGPoint(x: -1, y: -1),
        CGPoint(x: 0, y: -1),
        CGPoint(x: 1, y: -1),
    ]

    private var step = 0
    private(set) var currentOffset: CGPoint = .zero
    private var timer: Timer?
    private var interval: TimeInterval
    private var isPaused = false

    init(enabled: Bool = true, interval: TimeInterval = 90) {
        self.isEnabled = enabled
        self.interval = max(10, interval)
        syncTimer()
    }

    func configure(enabled: Bool, interval: TimeInterval) {
        let clampedInterval = max(10, interval)
        let intervalChanged = abs(clampedInterval - self.interval) > 0.01
        self.interval = clampedInterval
        if intervalChanged, timer != nil {
            timer?.invalidate()
            timer = nil
        }
        self.isEnabled = enabled
        syncTimer()
    }

    func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        syncTimer()
    }

    private func syncTimer() {
        let shouldRun = isEnabled && !isPaused
        if shouldRun && timer == nil {
            let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.advance()
                }
            }
            t.tolerance = min(15.0, interval * 0.25)
            timer = t
        } else if !shouldRun, let existing = timer {
            existing.invalidate()
            timer = nil
        }
    }

    private func advance() {
        guard isEnabled else { return }
        step = (step + 1) % orbit.count
        currentOffset = orbit[step]
        onOffsetChanged?(currentOffset)
    }
}
