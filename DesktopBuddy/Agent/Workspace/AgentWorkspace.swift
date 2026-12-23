import Foundation

/// Where Bimo's outputs live: `~/Documents/Bimo`.
///
///     Bimo/
///       Tasks/2026-12-14 1030 Organize test folder/   ← one folder per task: outputs + report.md
///       Projects/                                     ← software projects (Phase 4)
///       Reports/                                      ← what watches found, and summaries (Phase 5)
///
/// Bimo may always read and write inside this folder; anything else needs the user's approval.
struct AgentWorkspace: Sendable {
    let root: URL

    static func defaultRoot(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Documents/Bimo", isDirectory: true)
    }

    var tasksFolder: URL { root.appendingPathComponent("Tasks", isDirectory: true) }
    var projectsFolder: URL { root.appendingPathComponent("Projects", isDirectory: true) }

    var reportsFolder: URL { root.appendingPathComponent("Reports", isDirectory: true) }

    /// Creates a new, uniquely named folder for a task's outputs.
    func makeTaskFolder(title: String, date: Date = .now) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        let base = "\(formatter.string(from: date)) \(Self.safeName(title))"
        let fm = FileManager.default
        var candidate = tasksFolder.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = tasksFolder.appendingPathComponent("\(base) \(n)", isDirectory: true)
            n += 1
        }
        try fm.createDirectory(at: candidate, withIntermediateDirectories: true)
        try? fm.createDirectory(at: projectsFolder, withIntermediateDirectories: true)
        return candidate
    }

    /// A file-system-safe name: no slashes or colons, at most 50 characters.
    static func safeName(_ text: String) -> String {
        let cleaned = text.replacingOccurrences(of: "~/", with: "").map { "/:\\\0\n\r\t~".contains($0) ? "-" : $0 }
        let edges = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".…,;-"))
        var name = String(cleaned).trimmingCharacters(in: edges)
        if name.count > 50 {
            // Cut at a word boundary: models "complete" a half word ("Sho" → "Shopify") and then miss the folder.
            var cut = String(name.prefix(50))
            if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) >= 20 { cut = String(cut[..<space]) }
            name = cut.trimmingCharacters(in: edges)
        }
        return name.isEmpty ? "Task" : name
    }
}
