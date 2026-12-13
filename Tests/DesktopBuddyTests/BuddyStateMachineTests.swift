import Foundation
import Testing
@testable import Desktop_Buddy

@Suite struct BuddyStateMachineTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func baseStatePriority() {
        var sm = BuddyStateMachine()
        #expect(sm.state(at: t0) == .idle)
        sm.setFocusing(true)
        #expect(sm.state(at: t0) == .focused)
        sm.setOnBreak(true)
        #expect(sm.state(at: t0) == .onBreak)
        sm.setAsleep(true)
        #expect(sm.state(at: t0) == .sleeping)
    }

    @Test func reactionsExpire() {
        var sm = BuddyStateMachine()
        sm.setFocusing(true)
        let result1 = sm.react(.celebrating, for: 3, now: t0)
        #expect(result1)
        #expect(sm.state(at: t0.addingTimeInterval(2)) == .celebrating)
        #expect(sm.state(at: t0.addingTimeInterval(3.1)) == .focused)
        let result2 = sm.expireReactions(now: t0.addingTimeInterval(3.1))
        #expect(result2)
        #expect(sm.transient == nil)
    }

    @Test func lowerPriorityReactionCannotInterrupt() {
        var sm = BuddyStateMachine()
        sm.react(.celebrating, for: 5, now: t0)
        let result3 = sm.react(.curious, for: 2, now: t0.addingTimeInterval(1))
        #expect(!result3)
        #expect(sm.state(at: t0.addingTimeInterval(1)) == .celebrating)
        // But once it has finished, anything can play.
        let result4 = sm.react(.curious, for: 2, now: t0.addingTimeInterval(6))
        #expect(result4)
    }

    @Test func higherPriorityReactionInterrupts() {
        var sm = BuddyStateMachine()
        sm.react(.curious, for: 5, now: t0)
        let result5 = sm.react(.celebrating, for: 3, now: t0.addingTimeInterval(1))
        #expect(result5)
        #expect(sm.state(at: t0.addingTimeInterval(1)) == .celebrating)
    }

    @Test func noReactionsWhileAsleepAndWakingClearsThem() {
        var sm = BuddyStateMachine()
        sm.setAsleep(true)
        let result6 = sm.react(.encouraging, for: 3, now: t0)
        #expect(!result6)
        #expect(sm.state(at: t0) == .sleeping)
        sm.setAsleep(false)
        #expect(sm.state(at: t0) == .idle)
    }

    @Test func transientFlags() {
        #expect(BuddyState.allCases.filter(\.isTransient) == [.celebrating, .curious, .encouraging])
    }
}
