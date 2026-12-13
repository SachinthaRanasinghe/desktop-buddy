import Foundation
import Observation

/// Loads and saves `AppData` as JSON in Application Support.
/// All data stays on this Mac.
@Observable
final class DataStore {
    private(set) var data: AppData
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private(set) var lastSaveError: Error?

    /// - Parameter fileURL: where to persist. `nil` keeps data in memory only (used by tests).
    init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let loaded = Self.load(from: fileURL) {
            data = loaded
        } else {
            data = AppData()
        }
    }

    static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("DesktopBuddy", isDirectory: true)
            .appendingPathComponent("data.json")
    }

    // MARK: Tasks

    @discardableResult
    func addTask(title: String, now: Date = .now) -> BuddyTask? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let task = BuddyTask(title: String(trimmed.prefix(200)), createdAt: now)
        data.tasks.append(task)
        save()
        return task
    }

    /// Toggles completion. Returns true when the task became completed.
    @discardableResult
    func toggleTask(id: UUID, now: Date = .now) -> Bool {
        guard let index = data.tasks.firstIndex(where: { $0.id == id }) else { return false }
        let becameComplete = data.tasks[index].completedAt == nil
        data.tasks[index].completedAt = becameComplete ? now : nil
        save()
        return becameComplete
    }

    func deleteTask(id: UUID) {
        data.tasks.removeAll { $0.id == id }
        save()
    }

    func renameTask(id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = data.tasks.firstIndex(where: { $0.id == id }) else { return }
        data.tasks[index].title = trimmed
        save()
    }

    // MARK: Sessions

    func record(_ session: FocusSession) {
        data.sessions.append(session)
        save()
    }

    func clearHistory() {
        data.sessions.removeAll()
        data.tasks.removeAll { $0.isCompleted }
        save()
    }

    // MARK: Disk

    private static func load(from url: URL) -> AppData? {
        guard let raw = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(AppData.self, from: raw)
    }

    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(data).write(to: fileURL, options: .atomic)
            lastSaveError = nil
        } catch {
            lastSaveError = error
        }
    }
}
