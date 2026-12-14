import Foundation
import Observation

/// Long-term memory that outlives tasks and AI conversations: results of earlier tasks,
/// facts the user wants kept, project folders, and research items (with a key so the same
/// job or company is not collected twice).
@Observable
final class AgentMemory {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case taskResult, fact, project, researchItem
    }

    struct Item: Codable, Identifiable, Equatable, Sendable {
        var id = UUID()
        var kind: Kind
        var title: String
        var body: String
        /// Optional identity used to avoid duplicates, e.g. a job posting URL.
        var key: String?
        var tags: [String] = []
        var sourceTaskID: UUID?
        var createdAt: Date
        var updatedAt: Date
    }

    private(set) var items: [Item] = []
    @ObservationIgnored private let fileURL: URL?

    init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL) {
            items = (try? JSONDecoder.agent.decode([Item].self, from: data)) ?? []
        }
    }

    enum StoreResult: Equatable { case added(Item), updated(Item), duplicate(Item) }

    /// Adds an item. With a `key` already known: updates it when `updateIfExists`, otherwise reports a duplicate.
    @discardableResult
    func remember(kind: Kind, title: String, body: String, key: String? = nil, tags: [String] = [],
                  taskID: UUID? = nil, updateIfExists: Bool = false, now: Date = .now) -> StoreResult {
        let normalizedKey = key.map(Self.normalize).flatMap { $0.isEmpty ? nil : $0 }
        if let normalizedKey, let index = items.firstIndex(where: { $0.kind == kind && $0.key == normalizedKey }) {
            guard updateIfExists else { return .duplicate(items[index]) }
            items[index].title = title
            items[index].body = body
            items[index].tags = tags
            items[index].updatedAt = now
            save()
            return .updated(items[index])
        }
        let item = Item(kind: kind, title: Redactor.redact(title), body: Redactor.redact(body), key: normalizedKey,
                        tags: tags, sourceTaskID: taskID, createdAt: now, updatedAt: now)
        items.append(item)
        save()
        return .added(item)
    }

    /// Simple keyword search: items whose words overlap the query, best first.
    func recall(_ query: String, kind: Kind? = nil, limit: Int = 10) -> [Item] {
        let words = Set(Self.words(query))
        let pool = items.filter { kind == nil || $0.kind == kind }
        guard !words.isEmpty else { return Array(pool.suffix(limit).reversed()) }
        let scored = pool.compactMap { item -> (Item, Int)? in
            let haystack = Set(Self.words(item.title + " " + item.body + " " + item.tags.joined(separator: " ") + " " + (item.key ?? "")))
            let score = words.intersection(haystack).count
            return score > 0 ? (item, score) : nil
        }
        return scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.updatedAt > $1.0.updatedAt }.prefix(limit).map(\.0)
    }

    func knows(key: String, kind: Kind) -> Bool {
        let normalized = Self.normalize(key)
        return items.contains { $0.kind == kind && $0.key == normalized }
    }

    func forget(_ id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    static func normalize(_ key: String) -> String {
        var k = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let url = URL(string: k), url.scheme != nil, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.query = nil
            components.fragment = nil
            k = components.string ?? k
            while k.hasSuffix("/") { k.removeLast() }
        }
        return k
    }

    private static let stopWords: Set<String> = ["the", "a", "an", "and", "or", "of", "to", "in", "for", "on", "my", "me", "find", "make", "create", "bimo", "please", "with", "into", "all", "this", "that", "it"]

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { $0.count > 1 && !stopWords.contains($0) }
    }

    private func save() {
        guard let fileURL else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder.agent.encode(items).write(to: fileURL, options: .atomic)
    }
}
