import Foundation

/// Saves every task in its own folder: `task.json` (state and journal) and
/// `conversation.jsonl` (the AI conversation, one message per line, kept apart from long-term memory).
/// A crash leaves the last complete version of the task, and every complete message, on disk.
final class TaskStore {
    let root: URL?
    /// Set while state cannot be written (for example, a full disk).
    private(set) var problem: String?

    init(root: URL?) {
        self.root = root
    }

    private func folder(_ id: UUID) -> URL? { root?.appendingPathComponent(id.uuidString, isDirectory: true) }

    func save(_ task: AgentTask) {
        guard let folder = folder(task.id) else { return }
        write(task, to: folder.appendingPathComponent("task.json"))
    }

    func saveConversation(_ messages: [AIMessage], for id: UUID) {
        guard let folder = folder(id), let last = messages.last else { return }
        let url = folder.appendingPathComponent("conversation.jsonl")
        defer { saved[id] = problem == nil ? (messages.count, last) : nil }
        // Long conversations only grow at the end; writing all of it every time would take longer and longer.
        if let before = saved[id], before.count <= messages.count, messages[before.count - 1] == before.last,
           let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: Self.lines(messages[before.count...]))
                problem = nil
                return
            } catch { problem = error.localizedDescription }
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Self.lines(messages[...]).write(to: url, options: .atomic)
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("conversation.json"))
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    /// What `conversation.jsonl` holds: number of messages and the last one.
    private var saved: [UUID: (count: Int, last: AIMessage)] = [:]

    private static func lines(_ messages: ArraySlice<AIMessage>) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try messages.reduce(into: Data()) { $0 += try encoder.encode($1); $0.append(0x0A) }
    }

    func loadConversation(for id: UUID) -> [AIMessage] {
        guard let folder = folder(id) else { return [] }
        if let data = try? Data(contentsOf: folder.appendingPathComponent("conversation.jsonl")) {
            var messages: [AIMessage] = []
            for line in data.split(separator: 0x0A) {
                // A crash can cut off the last line. Nothing after a damaged line is used.
                guard let message = try? JSONDecoder.agent.decode(AIMessage.self, from: Data(line)) else { break }
                messages.append(message)
            }
            return messages
        }
        // Tasks saved before Phase 6.
        guard let url = Optional(folder.appendingPathComponent("conversation.json")),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder.agent.decode([AIMessage].self, from: data)) ?? []
    }

    /// A finished task needs its report and journal, not the file and page texts the AI saw.
    func deleteConversation(for id: UUID) {
        saved[id] = nil
        for name in ["conversation.jsonl", "conversation.json"] {
            if let url = folder(id)?.appendingPathComponent(name) { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// All saved tasks, oldest first. Tasks that were running when the app stopped come back
    /// as `interrupted`, never as running.
    func loadAll() -> [AgentTask] {
        guard let root, let entries = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil) else { return [] }
        var tasks: [AgentTask] = []
        for entry in entries {
            let url = entry.appendingPathComponent("task.json")
            guard let data = try? Data(contentsOf: url),
                  var task = try? JSONDecoder.agent.decode(AgentTask.self, from: data) else { continue }
            if task.status.isActive {
                task.status = .interrupted
                task.statusDetail = "Bimo stopped while this task was running (the app quit or the Mac restarted)."
                save(task)
            }
            tasks.append(task)
        }
        return tasks.sorted { $0.createdAt < $1.createdAt }
    }

    func delete(_ id: UUID) {
        guard let folder = folder(id) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder.agent.encode(value).write(to: url, options: .atomic)
            problem = nil
        } catch {
            problem = error.localizedDescription
            NSLog("Desktop Buddy: could not save agent task: \(error.localizedDescription)")
        }
    }
}
