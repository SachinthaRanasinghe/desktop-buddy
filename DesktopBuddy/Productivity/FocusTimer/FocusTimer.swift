import Foundation
import Observation

enum FocusPhase: String, Codable, Sendable {
    case focus
    case shortBreak

    var title: String { self == .focus ? "Focus" : "Break" }
}

enum TimerStatus: Equatable, Sendable {
    case idle, running, paused
}

enum FocusTimerEvent: Equatable, Sendable {
    case focusStarted
    case focusCompleted(FocusSession)
    /// The user reset during focus. Carries the partial session if it lasted at least a minute.
    case focusStopped(FocusSession?)
    case breakStarted
    case breakCompleted
    case breakSkipped
    case paused
    case resumed
}

/// A Pomodoro-style timer. Time is derived from wall-clock dates, so it stays correct
/// if the Mac sleeps or the tick timer is delayed. Call `tick()` regularly (once a second is plenty).
@Observable
final class FocusTimer {
    private(set) var phase: FocusPhase = .focus
    private(set) var status: TimerStatus = .idle
    private(set) var remaining: TimeInterval
    /// Focus sessions completed since launch, used for the "session N" label.
    private(set) var completedCount = 0

    var focusDuration: TimeInterval {
        didSet { if status == .idle && phase == .focus { remaining = focusDuration } }
    }
    var breakDuration: TimeInterval {
        didSet { if status == .idle && phase == .shortBreak { remaining = breakDuration } }
    }
    var autoStartBreaks = true

    @ObservationIgnored var onEvent: ((FocusTimerEvent) -> Void)?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var endDate: Date?
    @ObservationIgnored private var phaseStartedAt: Date?

    init(focusDuration: TimeInterval = 25 * 60,
         breakDuration: TimeInterval = 5 * 60,
         now: @escaping () -> Date = { .now }) {
        self.focusDuration = focusDuration
        self.breakDuration = breakDuration
        self.remaining = focusDuration
        self.now = now
    }

    var phaseDuration: TimeInterval { phase == .focus ? focusDuration : breakDuration }

    /// 0...1 progress through the current phase.
    var progress: Double {
        guard phaseDuration > 0 else { return 0 }
        return min(1, max(0, 1 - remaining / phaseDuration))
    }

    var isFocusing: Bool { phase == .focus && status == .running }
    var isOnBreak: Bool { phase == .shortBreak && status != .idle }

    // MARK: Controls

    func start() {
        guard status == .idle else { return }
        remaining = phaseDuration
        phaseStartedAt = now()
        endDate = now().addingTimeInterval(remaining)
        status = .running
        onEvent?(phase == .focus ? .focusStarted : .breakStarted)
    }

    func pause() {
        guard status == .running else { return }
        updateRemaining()
        endDate = nil
        status = .paused
        onEvent?(.paused)
    }

    func resume() {
        guard status == .paused else { return }
        endDate = now().addingTimeInterval(remaining)
        status = .running
        onEvent?(.resumed)
    }

    /// Stops the current phase and returns to an idle focus phase.
    func reset() {
        if status != .idle {
            updateRemaining()
            if phase == .focus {
                onEvent?(.focusStopped(partialSession()))
            } else {
                onEvent?(.breakSkipped)
            }
        }
        phase = .focus
        status = .idle
        endDate = nil
        phaseStartedAt = nil
        remaining = focusDuration
    }

    /// Ends a break early and gets ready for the next focus session.
    func skipBreak() {
        guard phase == .shortBreak else { return }
        reset()
    }

    func tick() {
        guard status == .running else { return }
        updateRemaining()
        if remaining <= 0 { finishPhase() }
    }

    // MARK: Internals

    private func updateRemaining() {
        guard let endDate else { return }
        remaining = max(0, endDate.timeIntervalSince(now()))
    }

    private func finishPhase() {
        let end = now()
        switch phase {
        case .focus:
            completedCount += 1
            let session = FocusSession(startedAt: phaseStartedAt ?? end.addingTimeInterval(-focusDuration),
                                       endedAt: end,
                                       plannedSeconds: Int(focusDuration),
                                       focusedSeconds: Int(focusDuration),
                                       completed: true)
            phase = .shortBreak
            status = .idle
            remaining = breakDuration
            endDate = nil
            onEvent?(.focusCompleted(session))
            if autoStartBreaks { start() }
        case .shortBreak:
            phase = .focus
            status = .idle
            remaining = focusDuration
            endDate = nil
            phaseStartedAt = nil
            onEvent?(.breakCompleted)
        }
    }

    private func partialSession() -> FocusSession? {
        let focused = Int(focusDuration - remaining)
        guard focused >= 60, let started = phaseStartedAt else { return nil }
        return FocusSession(startedAt: started, endedAt: now(), plannedSeconds: Int(focusDuration),
                            focusedSeconds: focused, completed: false)
    }
}

extension TimeInterval {
    /// "25:00" style clock text.
    var clockText: String {
        let total = Int(self.rounded(.up))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
