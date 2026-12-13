import Foundation

/// A to-do item on the buddy's daily list.
struct BuddyTask: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var title: String
    var createdAt: Date
    var completedAt: Date?

    var isCompleted: Bool { completedAt != nil }
}

/// One focus session, recorded when it completes or when the user stops it early.
struct FocusSession: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var startedAt: Date
    var endedAt: Date
    /// Length the session was planned for, in seconds.
    var plannedSeconds: Int
    /// Seconds actually spent focusing (excludes pauses).
    var focusedSeconds: Int
    /// True when the full planned duration was reached.
    var completed: Bool
}

/// Everything Desktop Buddy stores on disk. Kept small on purpose:
/// no activity logs, no app names, no typed content.
struct AppData: Codable, Equatable, Sendable {
    var schemaVersion: Int = 1
    var tasks: [BuddyTask] = []
    var sessions: [FocusSession] = []
}
