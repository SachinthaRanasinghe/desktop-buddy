import Foundation

struct DayStat: Identifiable, Equatable, Sendable {
    var day: Date            // start of day
    var focusMinutes: Int
    var tasksCompleted: Int
    var id: Date { day }
}

/// Statistics computed from real recorded sessions and tasks. Nothing is estimated or invented.
struct FocusStatistics: Equatable, Sendable {
    var totalFocusMinutes: Int
    var todayFocusMinutes: Int
    var todaySessions: Int
    var todayTasksCompleted: Int
    var totalTasksCompleted: Int
    /// Consecutive days, ending today (or yesterday if today has none yet), with a completed session.
    var currentStreak: Int
    var bestStreak: Int
    /// Last 7 days, oldest first, ending today.
    var week: [DayStat]

    var weekFocusMinutes: Int { week.reduce(0) { $0 + $1.focusMinutes } }

    static func compute(sessions: [FocusSession], tasks: [BuddyTask], now: Date,
                        calendar: Calendar = .current) -> FocusStatistics {
        let today = calendar.startOfDay(for: now)

        var minutesByDay: [Date: Int] = [:]
        var completedSessionDays = Set<Date>()
        var todaySessions = 0
        var totalSeconds = 0
        for session in sessions {
            let day = calendar.startOfDay(for: session.endedAt)
            minutesByDay[day, default: 0] += session.focusedSeconds
            totalSeconds += session.focusedSeconds
            if session.completed {
                completedSessionDays.insert(day)
                if day == today { todaySessions += 1 }
            }
        }
        // minutesByDay holds seconds until here; convert.
        minutesByDay = minutesByDay.mapValues { $0 / 60 }

        var tasksByDay: [Date: Int] = [:]
        for case let done? in tasks.map(\.completedAt) {
            tasksByDay[calendar.startOfDay(for: done), default: 0] += 1
        }

        let week: [DayStat] = (0..<7).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return DayStat(day: day, focusMinutes: minutesByDay[day] ?? 0, tasksCompleted: tasksByDay[day] ?? 0)
        }

        return FocusStatistics(
            totalFocusMinutes: totalSeconds / 60,
            todayFocusMinutes: minutesByDay[today] ?? 0,
            todaySessions: todaySessions,
            todayTasksCompleted: tasksByDay[today] ?? 0,
            totalTasksCompleted: tasks.filter(\.isCompleted).count,
            currentStreak: currentStreak(days: completedSessionDays, today: today, calendar: calendar),
            bestStreak: bestStreak(days: completedSessionDays, calendar: calendar),
            week: week)
    }

    static func currentStreak(days: Set<Date>, today: Date, calendar: Calendar) -> Int {
        var cursor = today
        if !days.contains(cursor) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
                  days.contains(yesterday) else { return 0 }
            cursor = yesterday
        }
        var streak = 0
        while days.contains(cursor) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return streak
    }

    static func bestStreak(days: Set<Date>, calendar: Calendar) -> Int {
        var best = 0
        var run = 0
        var previous: Date?
        for day in days.sorted() {
            if let previous, calendar.date(byAdding: .day, value: 1, to: previous) == day {
                run += 1
            } else {
                run = 1
            }
            best = max(best, run)
            previous = day
        }
        return best
    }
}

extension Int {
    /// "1h 25m" / "40m" style text for a number of minutes.
    var minutesText: String {
        let hours = self / 60, minutes = self % 60
        if hours == 0 { return "\(minutes)m" }
        return minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m"
    }
}
