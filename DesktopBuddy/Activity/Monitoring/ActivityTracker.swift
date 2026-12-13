import Foundation

enum ActivityEvent: Equatable, Sendable {
    /// No input for the inactivity threshold.
    case becameInactive
    /// No input for the sleep threshold.
    case fellAsleep
    /// Input resumed after being inactive. Carries how long the user was away.
    case returned(awaySeconds: TimeInterval)
    /// The user has been active without a real pause for the long-work threshold.
    case longWorkStretch(minutes: Int)
}

struct ActivityThresholds: Equatable, Sendable {
    var inactiveAfter: TimeInterval = 3 * 60
    var sleepAfter: TimeInterval = 10 * 60
    /// A pause at least this long counts as a real break and resets the work stretch.
    var restResetsAfter: TimeInterval = 5 * 60
    var longWorkAfter: TimeInterval = 60 * 60
}

/// Turns "seconds since the last keyboard/mouse event" into activity events.
/// It only ever sees a single number from the system idle timer: never which keys,
/// never what was typed, never screen content.
struct ActivityTracker {
    var thresholds: ActivityThresholds
    private(set) var isInactive = false
    private(set) var isAsleep = false
    private(set) var stretchStart: Date?
    private var longWorkNotifiedAt: Date?
    private var awaySince: Date?

    init(thresholds: ActivityThresholds = .init()) {
        self.thresholds = thresholds
    }

    mutating func update(idleSeconds: TimeInterval, now: Date) -> [ActivityEvent] {
        var events: [ActivityEvent] = []
        let lastInput = now.addingTimeInterval(-idleSeconds)

        if idleSeconds >= thresholds.inactiveAfter {
            if !isInactive {
                isInactive = true
                awaySince = lastInput
                events.append(.becameInactive)
            }
            if idleSeconds >= thresholds.sleepAfter && !isAsleep {
                isAsleep = true
                events.append(.fellAsleep)
            }
            if idleSeconds >= thresholds.restResetsAfter {
                stretchStart = nil
                longWorkNotifiedAt = nil
            }
            return events
        }

        // User is active.
        if isInactive {
            isInactive = false
            isAsleep = false
            let away = awaySince.map { lastInput.timeIntervalSince($0) } ?? 0
            awaySince = nil
            events.append(.returned(awaySeconds: max(0, away)))
        }
        if stretchStart == nil { stretchStart = lastInput }

        if let start = stretchStart {
            let worked = now.timeIntervalSince(start)
            let since = longWorkNotifiedAt.map { now.timeIntervalSince($0) } ?? worked
            if worked >= thresholds.longWorkAfter && since >= thresholds.longWorkAfter {
                longWorkNotifiedAt = now
                events.append(.longWorkStretch(minutes: Int(worked / 60)))
            }
        }
        return events
    }

    /// Call when the user takes a deliberate break (e.g. a Pomodoro break) so the
    /// long-work reminder does not nag right after it.
    mutating func noteDeliberateBreak() {
        stretchStart = nil
        longWorkNotifiedAt = nil
    }
}
