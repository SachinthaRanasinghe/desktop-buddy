import Foundation
import Testing
@testable import Desktop_Buddy

@Suite struct StatisticsTests {
    let cal = Calendar.testUTC
    func day(_ d: Int, hour: Int = 10) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 3, day: d, hour: hour))!
    }
    func session(_ d: Int, minutes: Int, completed: Bool = true) -> FocusSession {
        let end = day(d)
        return FocusSession(startedAt: end.addingTimeInterval(-Double(minutes) * 60), endedAt: end,
                            plannedSeconds: 1500, focusedSeconds: minutes * 60, completed: completed)
    }

    @Test func emptyDataGivesZeros() {
        let s = FocusStatistics.compute(sessions: [], tasks: [], now: day(10), calendar: cal)
        #expect(s.totalFocusMinutes == 0)
        #expect(s.currentStreak == 0)
        #expect(s.week.count == 7)
        #expect(s.week.allSatisfy { $0.focusMinutes == 0 })
    }

    @Test func totalsAndToday() {
        let sessions = [session(10, minutes: 25), session(10, minutes: 25), session(10, minutes: 12, completed: false),
                        session(9, minutes: 25)]
        let s = FocusStatistics.compute(sessions: sessions, tasks: [], now: day(10, hour: 18), calendar: cal)
        #expect(s.todayFocusMinutes == 62)
        #expect(s.todaySessions == 2)       // partial sessions count time but not sessions
        #expect(s.totalFocusMinutes == 87)
        #expect(s.week.last?.focusMinutes == 62)
        #expect(s.week[5].focusMinutes == 25)
        #expect(s.weekFocusMinutes == 87)
    }

    @Test func streakCountsConsecutiveDays() {
        let sessions = [8, 9, 10].map { session($0, minutes: 25) } + [session(5, minutes: 25)]
        let s = FocusStatistics.compute(sessions: sessions, tasks: [], now: day(10, hour: 20), calendar: cal)
        #expect(s.currentStreak == 3)
        #expect(s.bestStreak == 3)
    }

    @Test func streakSurvivesUntilTodayEnds() {
        let sessions = [8, 9].map { session($0, minutes: 25) }
        let s = FocusStatistics.compute(sessions: sessions, tasks: [], now: day(10, hour: 9), calendar: cal)
        #expect(s.currentStreak == 2)
    }

    @Test func streakBreaksAfterMissedDay() {
        let sessions = [6, 7].map { session($0, minutes: 25) }
        let s = FocusStatistics.compute(sessions: sessions, tasks: [], now: day(10), calendar: cal)
        #expect(s.currentStreak == 0)
        #expect(s.bestStreak == 2)
    }

    @Test func partialSessionsDoNotBuildStreaks() {
        let s = FocusStatistics.compute(sessions: [session(10, minutes: 10, completed: false)], tasks: [],
                                        now: day(10), calendar: cal)
        #expect(s.currentStreak == 0)
    }

    @Test func taskCounts() {
        let tasks = [
            BuddyTask(title: "a", createdAt: day(9), completedAt: day(10)),
            BuddyTask(title: "b", createdAt: day(9), completedAt: day(9)),
            BuddyTask(title: "c", createdAt: day(10), completedAt: nil),
        ]
        let s = FocusStatistics.compute(sessions: [], tasks: tasks, now: day(10), calendar: cal)
        #expect(s.todayTasksCompleted == 1)
        #expect(s.totalTasksCompleted == 2)
        #expect(s.week[5].tasksCompleted == 1)
    }

    @Test func minutesText() {
        #expect(0.minutesText == "0m")
        #expect(45.minutesText == "45m")
        #expect(60.minutesText == "1h")
        #expect(85.minutesText == "1h 25m")
    }
}
