import Foundation
import Observation

/// Append-only record of everything the agent did or asked. One JSON object per line.
/// Holds descriptions, never file contents or secrets.
@Observable
final class ActivityLog {
    struct Entry: Codable, Identifiable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable {
            case task, step, permission, ai, error, system
        }
        var id = UUID()
        var time: Date
        var kind: Kind
        var taskID: UUID?
        var message: String
    }

    private(set) var recent: [Entry] = []
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let keep = 500
    @ObservationIgnored var maxSize: UInt64 = 5_000_000

    init(fileURL: URL?) {
        self.fileURL = fileURL
        loadTail()
    }

    func add(_ kind: Entry.Kind, _ message: String, task: UUID? = nil, now: Date = .now) {
        let entry = Entry(time: now, kind: kind, taskID: task, message: Redactor.redact(message))
        recent.append(entry)
        if recent.count > keep { recent.removeFirst(recent.count - keep) }
        append(entry)
    }

    func entries(for taskID: UUID) -> [Entry] { recent.filter { $0.taskID == taskID } }

    var fileLocation: URL? { fileURL }

    private func append(_ entry: Entry) {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var line = try? encoder.encode(entry) else { return }
        line.append(0x0A)
        let fm = FileManager.default
        if !fm.fileExists(atPath: fileURL.path) {
            try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: fileURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.write(contentsOf: line)
        if size > maxSize {
            // Keeps the current and one older file.
            let old = fileURL.deletingPathExtension().appendingPathExtension("old.jsonl")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: fileURL, to: old)
        }
    }

    private func loadTail() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder.agent
        let lines = data.split(separator: 0x0A).suffix(keep)
        recent = lines.compactMap { try? decoder.decode(Entry.self, from: Data($0)) }
    }
}
