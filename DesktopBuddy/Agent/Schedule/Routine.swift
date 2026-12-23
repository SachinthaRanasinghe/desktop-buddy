import Foundation

/// When a routine runs: every so many minutes, or at a time of day on chosen weekdays.
nonisolated struct RoutineTiming: Codable, Equatable, Sendable {
    enum Repeats: String, Codable, Sendable { case interval, daily }
    var repeats: Repeats = .daily
    var minutes = 60
    var hour = 8
    var minute = 0
    /// Calendar weekdays, 1 = Sunday … 7 = Saturday.
    var weekdays: Set<Int> = Set(1...7)

    /// The first run after `date`.
    func next(after date: Date, calendar: Calendar = .current) -> Date {
        guard repeats == .daily else { return date.addingTimeInterval(Double(max(15, minutes)) * 60) }
        let today = calendar.startOfDay(for: date)
        for offset in 0...8 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  weekdays.contains(calendar.component(.weekday, from: day)),
                  let run = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day), run > date else { continue }
            return run
        }
        return date.addingTimeInterval(86_400)
    }

    func text(calendar: Calendar = .current) -> String {
        if repeats == .interval {
            return minutes < 60 ? "every \(minutes) minutes" : minutes == 60 ? "every hour" : "every \(minutes / 60) hours"
        }
        let time = String(format: "%02d:%02d", hour, minute)
        if weekdays.count == 7 { return "every day at \(time)" }
        if weekdays == Set(2...6) { return "on weekdays at \(time)" }
        return weekdays.sorted().map { calendar.shortWeekdaySymbols[$0 - 1] }.joined(separator: ", ") + " at \(time)"
    }
}

/// What a watch saw last time. A page is a list of text lines; a folder is file → size and date.
nonisolated struct WatchBaseline: Codable, Equatable, Sendable {
    var lines: [String] = []
    var files: [String: String] = [:]
    var takenAt: Date
}

nonisolated struct RoutineEvent: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case started, changed, finished, problem, skipped, summary }
    var id = UUID()
    var date: Date
    var kind: Kind
    var text: String
    /// A file with the details (what changed, or the summary).
    var reportPath: String?
    var taskID: UUID?
}

/// Something Bimo does by itself again and again.
nonisolated struct Routine: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case task, page, folder, summary
        var id: String { rawValue }
        var title: String {
            switch self {
            case .task: "Do a task"
            case .page: "Watch a web page"
            case .folder: "Watch a folder"
            case .summary: "Summary of Bimo's work"
            }
        }
        var symbol: String {
            switch self {
            case .task: "checklist"
            case .page: "globe"
            case .folder: "folder"
            case .summary: "list.bullet.rectangle"
            }
        }
    }

    var id = UUID()
    var name = ""
    var kind: Kind = .task
    /// The task, or for a watch what to do when something changed (may be empty).
    var request = ""
    /// Web address or folder of a watch.
    var target = ""
    /// Page watch: only tell about lines with one of these words (separated by commas).
    var keywords = ""
    var timing = RoutineTiming()
    var enabled = true
    var createdAt = Date.now
    var nextRun: Date?
    var lastRun: Date?
    var lastTaskID: UUID?
    var failuresInRow = 0
    var unread = false
    var baseline: WatchBaseline?
    var events: [RoutineEvent] = []

    var isWatch: Bool { kind == .page || kind == .folder }
    /// Starts an AI task (always for tasks, on changes for watches with an instruction).
    var usesAI: Bool { kind == .task || (isWatch && !request.isEmpty) }

    /// A checked and tidied copy, or an error to show in the form.
    @MainActor func validated(paths: PathPolicy) throws -> Routine {
        var copy = self
        copy.request = request.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if timing.repeats == .daily && timing.weekdays.isEmpty { throw ToolError.invalidInput("choose at least one day") }
        switch kind {
        case .task:
            guard !copy.request.isEmpty else { throw ToolError.invalidInput("say what Bimo should do") }
            if copy.name.isEmpty { copy.name = AgentTask.makeTitle(from: copy.request) }
        case .page:
            let url = try WebPolicy.checkURL(copy.target)
            guard url.host != nil else { throw ToolError.invalidInput("enter a web address") }
            guard url.user == nil, url.password == nil else { throw ToolError.notAllowed("Leave the user name and password out of the address.") }
            copy.target = url.absoluteString
            // Be gentle with other people's sites.
            copy.timing.minutes = max(60, timing.minutes)
            if copy.name.isEmpty { copy.name = WebPolicy.site(of: url) }
        case .folder:
            let url = try paths.resolve(copy.target)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else {
                throw ToolError.invalidInput("\(paths.display(url)) is not a folder")
            }
            copy.target = url.path
            if copy.name.isEmpty { copy.name = url.lastPathComponent }
        case .summary:
            copy.timing.repeats = .daily
            if copy.name.isEmpty { copy.name = "Bimo's summary" }
        }
        return copy
    }
}
