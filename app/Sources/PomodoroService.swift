// Stateful Pomodoro focus timer state machine and lifecycle-safe service.

import AppKit

struct PomodoroConfig: Equatable, Sendable {
    var workSeconds: Int
    var shortBreakSeconds: Int
    var longBreakSeconds: Int
    var sessionsBeforeLongBreak: Int

    init(
        workSeconds: Int = 25 * 60,
        shortBreakSeconds: Int = 5 * 60,
        longBreakSeconds: Int = 15 * 60,
        sessionsBeforeLongBreak: Int = 4
    ) {
        self.workSeconds = max(1, workSeconds)
        self.shortBreakSeconds = max(1, shortBreakSeconds)
        self.longBreakSeconds = max(1, longBreakSeconds)
        self.sessionsBeforeLongBreak = max(1, sessionsBeforeLongBreak)
    }
}

enum PomodoroPhase: String, Equatable, Sendable {
    case idle
    case work
    case shortBreak
    case longBreak
}

struct PomodoroSnapshot: Equatable, Sendable {
    let phase: PomodoroPhase
    let remainingSeconds: Int
    let totalSeconds: Int
    let isPaused: Bool
    let completedWorkSessions: Int

    var progress: Double {
        guard phase != .idle, totalSeconds > 0 else { return 0 }
        let elapsed = Double(totalSeconds - remainingSeconds)
        return max(0, min(1, elapsed / Double(totalSeconds)))
    }

    var formattedTime: String {
        let clamped = max(0, remainingSeconds)
        let minutes = clamped / 60
        let seconds = clamped % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

struct PomodoroEngine: Equatable, Sendable {
    private(set) var config: PomodoroConfig
    private(set) var phase: PomodoroPhase = .idle
    private(set) var remainingSeconds: Int
    private(set) var totalSeconds: Int
    private(set) var isPaused: Bool = false
    private(set) var completedWorkSessions: Int = 0

    var isTicking: Bool {
        phase != .idle && !isPaused
    }

    var snapshot: PomodoroSnapshot {
        PomodoroSnapshot(
            phase: phase,
            remainingSeconds: remainingSeconds,
            totalSeconds: totalSeconds,
            isPaused: isPaused,
            completedWorkSessions: completedWorkSessions
        )
    }

    init(config: PomodoroConfig = PomodoroConfig()) {
        self.config = config
        self.remainingSeconds = config.workSeconds
        self.totalSeconds = config.workSeconds
    }

    mutating func updateConfig(_ newConfig: PomodoroConfig) {
        let sanitized = PomodoroConfig(
            workSeconds: newConfig.workSeconds,
            shortBreakSeconds: newConfig.shortBreakSeconds,
            longBreakSeconds: newConfig.longBreakSeconds,
            sessionsBeforeLongBreak: newConfig.sessionsBeforeLongBreak
        )
        config = sanitized
        if phase == .idle {
            remainingSeconds = sanitized.workSeconds
            totalSeconds = sanitized.workSeconds
        }
    }

    mutating func startOrToggle() {
        switch phase {
        case .idle:
            phase = .work
            remainingSeconds = config.workSeconds
            totalSeconds = config.workSeconds
            isPaused = false
        case .work, .shortBreak, .longBreak:
            isPaused.toggle()
        }
    }

    mutating func reset() {
        phase = .idle
        remainingSeconds = config.workSeconds
        totalSeconds = config.workSeconds
        isPaused = false
        completedWorkSessions = 0
    }

    mutating func skipPhase() {
        switch phase {
        case .idle:
            phase = .work
            remainingSeconds = config.workSeconds
            totalSeconds = config.workSeconds
            isPaused = false
        case .work:
            completedWorkSessions += 1
            let next: PomodoroPhase = (completedWorkSessions % config.sessionsBeforeLongBreak == 0)
                ? .longBreak
                : .shortBreak
            phase = next
            let dur = duration(for: next)
            remainingSeconds = dur
            totalSeconds = dur
            isPaused = false
        case .shortBreak, .longBreak:
            phase = .work
            remainingSeconds = config.workSeconds
            totalSeconds = config.workSeconds
            isPaused = false
        }
    }

    @discardableResult
    mutating func tick(elapsedSeconds: Int = 1) -> PomodoroPhase? {
        guard isTicking, elapsedSeconds > 0 else { return nil }
        remainingSeconds = max(0, remainingSeconds - elapsedSeconds)
        guard remainingSeconds <= 0 else { return nil }

        let completed = phase
        switch completed {
        case .work:
            completedWorkSessions += 1
            let next: PomodoroPhase = (completedWorkSessions % config.sessionsBeforeLongBreak == 0)
                ? .longBreak
                : .shortBreak
            phase = next
            let dur = duration(for: next)
            remainingSeconds = dur
            totalSeconds = dur
            isPaused = true
        case .shortBreak, .longBreak:
            phase = .work
            remainingSeconds = config.workSeconds
            totalSeconds = config.workSeconds
            isPaused = true
        case .idle:
            break
        }
        return completed
    }

    private func duration(for phase: PomodoroPhase) -> Int {
        switch phase {
        case .idle, .work: return config.workSeconds
        case .shortBreak: return config.shortBreakSeconds
        case .longBreak: return config.longBreakSeconds
        }
    }
}

@MainActor
final class PomodoroService {
    private var engine = PomodoroEngine()
    private var playSound = true
    private var subscribers: [UUID: (PomodoroSnapshot) -> Void] = [:]
    private var timer: Timer?

    var snapshot: PomodoroSnapshot { engine.snapshot }
    var isTimerRunning: Bool { timer != nil }

    func addSubscriber(_ id: UUID, handler: @escaping (PomodoroSnapshot) -> Void) {
        subscribers[id] = handler
        handler(engine.snapshot)
    }

    func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    func configure(_ config: PomodoroConfig, playSound: Bool) {
        self.playSound = playSound
        let before = engine.snapshot
        engine.updateConfig(config)
        if engine.snapshot != before {
            notifySubscribers()
        }
    }

    func startOrToggle() {
        engine.startOrToggle()
        syncTimer()
        notifySubscribers()
    }

    func reset() {
        engine.reset()
        syncTimer()
        notifySubscribers()
    }

    func skipPhase() {
        engine.skipPhase()
        syncTimer()
        notifySubscribers()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func syncTimer() {
        if engine.isTicking {
            guard timer == nil else { return }
            let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleTick()
                }
            }
            t.tolerance = 0.15
            timer = t
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    private func handleTick() {
        let completedPhase = engine.tick(elapsedSeconds: 1)
        syncTimer()
        if completedPhase != nil && playSound {
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
        notifySubscribers()
    }

    private func notifySubscribers() {
        let snap = engine.snapshot
        for handler in subscribers.values {
            handler(snap)
        }
    }
}
