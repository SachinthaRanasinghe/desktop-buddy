import Foundation

/// Rules for which tasks appear on "today's" list.
enum DailyTaskList {
    /// Open tasks (from any day, so nothing gets lost) plus tasks completed today.
    /// Open tasks come first, oldest first; completed tasks follow, most recent first.
    static func tasks(from all: [BuddyTask], now: Date, calendar: Calendar = .current) -> [BuddyTask] {
        let open = all.filter { !$0.isCompleted }.sorted { $0.createdAt < $1.createdAt }
        let doneToday = all
            .filter { task in task.completedAt.map { calendar.isDate($0, inSameDayAs: now) } ?? false }
            .sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
        return open + doneToday
    }
}
