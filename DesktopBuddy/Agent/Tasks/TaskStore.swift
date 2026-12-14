import Foundation

/// Saves every task in its own folder: `task.json` (state and journal) and
/// `conversation.json` (the AI conversation, kept apart from long-term memory).
/// Writes are atomic, so a crash leaves the last complete version on disk.
final class TaskStore {
    let root: URL?

    init(root: URL?) {
        self.root = root
    }

    private func folder(_ id: UUID) -> URL? { root?.appendingPathComponent(id.uuidString, isDirectory: true) }

    func save(_ task: AgentTask) {
        guard let folder = folder(task.id) else { return }
        write(task, to: folder.appendingPathComponent("task.json"))
    }

    func saveConversation(_ messages: [AIMessage], for id: UUID) {
        guard let folder = folder(id) else { return }
        write(messages, to: folder.appendingPathComponent("conversation.json"))
    }

    func loadConversation(for id: UUID) -> [AIMessage] {
        guard let url = folder(id)?.appendingPathComponent("conversation.json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder.agent.decode([AIMessage].self, from: data)) ?? []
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
        } catch {
            NSLog("Desktop Buddy: could not save agent task: \(error.localizedDescription)")
        }
    }
}
