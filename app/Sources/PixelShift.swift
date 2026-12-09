// Optional OLED burn-in mitigation inspired by tiny-dfr's EnablePixelShift.
// Periodically shifts wrapped views by a few points without recreating the Touch Bar.

import AppKit

@MainActor
final class PixelShiftContainer: NSView {
    private let content: NSView
    private var centerX: NSLayoutConstraint!
    private var centerY: NSLayoutConstraint!

    init(content: NSView) {
        self.content = content
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)

        centerX = content.centerXAnchor.constraint(equalTo: centerXAnchor)
        centerY = content.centerYAnchor.constraint(equalTo: centerYAnchor)

        NSLayoutConstraint.activate([
            centerX,
            centerY,
            widthAnchor.constraint(greaterThanOrEqualTo: content.widthAnchor, constant: 6),
            heightAnchor.constraint(equalToConstant: 30),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyOffset(_ offset: CGPoint) {
        centerX.constant = offset.x
        centerY.constant = offset.y
    }
}

@MainActor
final class PixelShifter {
    var isEnabled: Bool {
        didSet {
            if !isEnabled {
                currentOffset = .zero
                applyToAll()
            }
        }
    }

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
    private var containers: [WeakContainer] = []
    private var timer: Timer?
    private let interval: TimeInterval
    private var isPaused = false

    private final class WeakContainer {
        weak var view: PixelShiftContainer?
        init(_ view: PixelShiftContainer) { self.view = view }
    }

    init(enabled: Bool = true, interval: TimeInterval = 90) {
        self.isEnabled = enabled
        self.interval = max(10, interval)
        startTimer()
    }

    func setPaused(_ paused: Bool) {
        guard isPaused != paused else { return }
        isPaused = paused
        if paused {
            timer?.invalidate()
            timer = nil
        } else {
            startTimer()
        }
    }

    private func startTimer() {
        guard timer == nil, !isPaused else { return }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.advance()
            }
        }
    }

    func wrap(_ view: NSView) -> PixelShiftContainer {
        let container = PixelShiftContainer(content: view)
        container.applyOffset(currentOffset)
        containers.append(WeakContainer(container))
        prune()
        return container
    }

    func resetContainers() {
        containers.removeAll()
    }

    private func advance() {
        guard isEnabled else { return }
        step = (step + 1) % orbit.count
        currentOffset = orbit[step]
        applyToAll()
    }

    private func applyToAll() {
        prune()
        for entry in containers {
            entry.view?.applyOffset(currentOffset)
        }
    }

    private func prune() {
        containers.removeAll { $0.view == nil }
    }
}
