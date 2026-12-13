import Foundation
import Testing
@testable import Desktop_Buddy

@Suite struct FocusTimerTests {
    func makeTimer(_ clock: TestClock, focus: TimeInterval = 25 * 60, rest: TimeInterval = 5 * 60)
        -> (FocusTimer, Box) {
        let timer = FocusTimer(focusDuration: focus, breakDuration: rest, now: { clock.now })
        let box = Box()
        timer.onEvent = { box.events.append($0) }
        return (timer, box)
    }

    final class Box { var events: [FocusTimerEvent] = [] }

    @Test func defaultsArePomodoro() {
        let timer = FocusTimer()
        #expect(timer.focusDuration == 25 * 60)
        #expect(timer.breakDuration == 5 * 60)
        #expect(timer.remaining == 25 * 60)
        #expect(timer.status == .idle)
    }

    @Test func countsDownFromWallClock() {
        let clock = TestClock()
        let (timer, _) = makeTimer(clock)
        timer.start()
        clock.advance(600)
        timer.tick()
        #expect(timer.remaining == 15 * 60)
        #expect(abs(timer.progress - 0.4) < 0.0001)
    }

    @Test func pauseFreezesRemainingTime() {
        let clock = TestClock()
        let (timer, box) = makeTimer(clock)
        timer.start()
        clock.advance(60)
        timer.pause()
        clock.advance(3600)   // a long pause must not count
        timer.tick()
        #expect(timer.remaining == 24 * 60)
        timer.resume()
        clock.advance(60)
        timer.tick()
        #expect(timer.remaining == 23 * 60)
        #expect(box.events == [.focusStarted, .paused, .resumed])
    }

    @Test func completingFocusRecordsSessionAndStartsBreak() throws {
        let clock = TestClock()
        let (timer, box) = makeTimer(clock)
        timer.start()
        clock.advance(25 * 60 + 1)
        timer.tick()
        guard case .focusCompleted(let session) = box.events[1] else {
            Issue.record("expected focusCompleted, got \(box.events)")
            return
        }
        #expect(session.completed)
        #expect(session.focusedSeconds == 25 * 60)
        #expect(box.events.last == .breakStarted)
        #expect(timer.phase == .shortBreak)
        #expect(timer.status == .running)
        #expect(timer.completedCount == 1)
    }

    @Test func breakWithoutAutoStartWaitsForUser() {
        let clock = TestClock()
        let (timer, box) = makeTimer(clock)
        timer.autoStartBreaks = false
        timer.start()
        clock.advance(25 * 60)
        timer.tick()
        #expect(timer.phase == .shortBreak)
        #expect(timer.status == .idle)
        #expect(!box.events.contains(.breakStarted))
    }

    @Test func breakCompletionReturnsToIdleFocus() {
        let clock = TestClock()
        let (timer, box) = makeTimer(clock)
        timer.start()
        clock.advance(25 * 60); timer.tick()
        clock.advance(5 * 60); timer.tick()
        #expect(box.events.last == .breakCompleted)
        #expect(timer.phase == .focus)
        #expect(timer.status == .idle)
        #expect(timer.remaining == 25 * 60)
    }

    @Test func stoppingEarlyKeepsPartialSessionOverAMinute() {
        let clock = TestClock()
        let (timer, box) = makeTimer(clock)
        timer.start()
        clock.advance(10 * 60)
        timer.reset()
        guard case .focusStopped(let partial?) = box.events.last else {
            Issue.record("expected partial session, got \(box.events)")
            return
        }
        #expect(partial.focusedSeconds == 600)
        #expect(!partial.completed)
        #expect(timer.status == .idle)
    }

    @Test func stoppingAlmostImmediatelyRecordsNothing() {
        let clock = TestClock()
        let (timer, box) = makeTimer(clock)
        timer.start()
        clock.advance(20)
        timer.reset()
        #expect(box.events.last == .focusStopped(nil))
    }

    @Test func changingDurationWhileIdleUpdatesDisplay() {
        let timer = FocusTimer()
        timer.focusDuration = 50 * 60
        #expect(timer.remaining == 50 * 60)
    }

    @Test func changingDurationWhileRunningDoesNotJump() {
        let clock = TestClock()
        let (timer, _) = makeTimer(clock)
        timer.start()
        clock.advance(60); timer.tick()
        timer.focusDuration = 50 * 60
        #expect(timer.remaining == 24 * 60)
    }

    @Test func clockText() {
        #expect(TimeInterval(1500).clockText == "25:00")
        #expect(TimeInterval(59.2).clockText == "01:00")
        #expect(TimeInterval(0).clockText == "00:00")
    }
}
