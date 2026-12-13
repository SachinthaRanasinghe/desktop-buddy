import Foundation
import Testing
@testable import Desktop_Buddy

@Suite struct ActivityTrackerTests {
    let thresholds = ActivityThresholds(inactiveAfter: 180, sleepAfter: 600, restResetsAfter: 300, longWorkAfter: 3600)

    @Test func goesInactiveThenAsleepThenReturns() {
        let clock = TestClock()
        var tracker = ActivityTracker(thresholds: thresholds)
        #expect(tracker.update(idleSeconds: 0, now: clock.now).isEmpty)

        clock.advance(200)
        #expect(tracker.update(idleSeconds: 200, now: clock.now) == [.becameInactive])
        clock.advance(100)
        #expect(tracker.update(idleSeconds: 300, now: clock.now).isEmpty)  // no repeats
        clock.advance(400)
        #expect(tracker.update(idleSeconds: 700, now: clock.now) == [.fellAsleep])

        clock.advance(10)
        let events = tracker.update(idleSeconds: 1, now: clock.now)
        #expect(events.count == 1)
        guard case .returned(let away) = events.first else {
            Issue.record("expected returned"); return
        }
        // Last input before going idle was at t0; new input 1s before now.
        #expect(abs(away - 709) < 0.001)
        #expect(!tracker.isAsleep)
        #expect(!tracker.isInactive)
    }

    @Test func jumpingStraightToSleepReportsBoth() {
        var tracker = ActivityTracker(thresholds: thresholds)
        let events = tracker.update(idleSeconds: 900, now: Date())
        #expect(events == [.becameInactive, .fellAsleep])
    }

    @Test func longWorkFiresOncePerInterval() {
        let clock = TestClock()
        var tracker = ActivityTracker(thresholds: thresholds)
        var fired: [ActivityEvent] = []
        // Active every 30 s for two and a half hours.
        for _ in 0..<(150 * 2) {
            fired += tracker.update(idleSeconds: 5, now: clock.now)
            clock.advance(30)
        }
        let longWork = fired.filter { if case .longWorkStretch = $0 { true } else { false } }
        #expect(longWork.count == 2)
    }

    @Test func realPauseResetsWorkStretch() {
        let clock = TestClock()
        var tracker = ActivityTracker(thresholds: thresholds)
        for _ in 0..<100 { _ = tracker.update(idleSeconds: 1, now: clock.now); clock.advance(30) } // 50 min
        clock.advance(400)
        _ = tracker.update(idleSeconds: 400, now: clock.now)   // 6+ min away
        #expect(tracker.stretchStart == nil)
        var fired: [ActivityEvent] = []
        for _ in 0..<40 { fired += tracker.update(idleSeconds: 1, now: clock.now); clock.advance(30) } // 20 min
        #expect(!fired.contains { if case .longWorkStretch = $0 { true } else { false } })
    }

    @Test func deliberateBreakResetsStretch() {
        let clock = TestClock()
        var tracker = ActivityTracker(thresholds: thresholds)
        _ = tracker.update(idleSeconds: 0, now: clock.now)
        #expect(tracker.stretchStart != nil)
        tracker.noteDeliberateBreak()
        #expect(tracker.stretchStart == nil)
    }
}
