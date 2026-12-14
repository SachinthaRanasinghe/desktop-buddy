import Foundation

/// Decides which animation state the robot is in.
///
/// The *base* state comes from long-running conditions (asleep, on a break, focusing).
/// *Transient* reactions (celebrating, curious, encouraging) play on top for a few seconds
/// and then fall back to the base state. Pure logic with an injected clock, so it is unit-tested.
struct BuddyStateMachine {
    private(set) var isAsleep = false
    private(set) var isFocusing = false
    private(set) var isOnBreak = false
    private(set) var isWorking = false
    private(set) var transient: (state: BuddyState, until: Date)?

    var baseState: BuddyState {
        // An agent task keeps Bimo busy even while the user is away.
        if isWorking { return .working }
        if isAsleep { return .sleeping }
        if isOnBreak { return .onBreak }
        if isFocusing { return .focused }
        return .idle
    }

    func state(at now: Date) -> BuddyState {
        if let transient, transient.until > now { return transient.state }
        return baseState
    }

    mutating func setAsleep(_ value: Bool) {
        isAsleep = value
        // Waking up or nodding off cancels any reaction in progress.
        transient = nil
    }

    mutating func setFocusing(_ value: Bool) { isFocusing = value }
    mutating func setOnBreak(_ value: Bool) { isOnBreak = value }
    mutating func setWorking(_ value: Bool) { isWorking = value }

    /// Plays a transient reaction. Ignored while asleep, and ignored if a higher-priority
    /// reaction is still playing. Returns true if the reaction will play.
    @discardableResult
    mutating func react(_ state: BuddyState, for duration: TimeInterval, now: Date) -> Bool {
        precondition(state.isTransient, "Only transient states can be triggered as reactions")
        guard !isAsleep else { return false }
        if let current = transient, current.until > now,
           current.state.transientPriority > state.transientPriority {
            return false
        }
        transient = (state, now.addingTimeInterval(duration))
        return true
    }

    /// Drops an expired reaction. Returns true if something changed.
    @discardableResult
    mutating func expireReactions(now: Date) -> Bool {
        guard let transient, transient.until <= now else { return false }
        self.transient = nil
        return true
    }
}
