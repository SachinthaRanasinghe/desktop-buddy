import Foundation

private func kind(_ raw: String?) -> AgentMemory.Kind? {
    switch raw {
    case "fact": .fact
    case "project": .project
    case "research_item": .researchItem
    case "task_result": .taskResult
    default: nil
    }
}

private func line(_ item: AgentMemory.Item) -> String {
    var s = "- [\(item.kind.rawValue)] \(item.title)"
    if let key = item.key { s += " (key: \(key))" }
    s += " — saved \(item.updatedAt.formatted(date: .abbreviated, time: .omitted))\n  \(item.body.prefix(400))"
    return s
}

/// Saves something to Bimo's long-term memory (kept across tasks).
struct RememberTool: AgentTool {
    let name = "remember"
    let description = """
    Save something to long-term memory so later tasks can use it: a fact the user told you, a project folder, \
    or a research item (job posting, company...) with a 'key' such as its URL so it is never collected twice. \
    Do not store passwords or other secrets.
    """
    var schema: JSONValue {
        Schema.object([
            "kind": Schema.enumeration(["fact", "project", "research_item"], "What sort of memory."),
            "title": Schema.string("Short title."),
            "details": Schema.string("The content to remember."),
            "key": Schema.string("Unique identity (URL, path...). Duplicates are detected by this."),
            "update_if_exists": Schema.boolean("Replace an existing item with the same key. Default false."),
        ], required: ["kind", "title", "details"])
    }
    func summary(_ input: ToolInput, _ context: ToolContext) -> String { "Remember “\(input.optionalString("title") ?? "")”" }
    func run(_ input: ToolInput, _ context: ToolContext) async throws -> ToolResult {
        guard let kind = kind(input.optionalString("kind")), kind != .taskResult else { throw ToolError.invalidInput("kind must be fact, project or research_item") }
        let result = context.memory.remember(kind: kind, title: try input.string("title"), body: try input.string("details"),
                                             key: input.optionalString("key"), taskID: context.taskID,
                                             updateIfExists: input.bool("update_if_exists", default: false))
        switch result {
        case .added: return ToolResult(forModel: "Saved to memory.")
        case .updated: return ToolResult(forModel: "Updated the existing memory item.")
        case .duplicate(let item):
            return ToolResult(forModel: "Already known (saved \(item.createdAt.formatted(date: .abbreviated, time: .omitted))): \(item.title). Not added again.")
        }
    }
}

struct RecallTool: AgentTool {
    let name = "recall"
    let description = "Search long-term memory: earlier task results and reports, saved facts, project folders and research items."
    var schema: JSONValue {
        Schema.object([
            "query": Schema.string("Words to look for."),
            "kind": Schema.enumeration(["fact", "project", "research_item", "task_result"], "Only this kind (optional)."),
            "limit": Schema.integer("Default 10."),
        ], required: ["query"])
    }
    func summary(_ input: ToolInput, _ context: ToolContext) -> String { "Check memory for “\(input.optionalString("query") ?? "")”" }
    func run(_ input: ToolInput, _ context: ToolContext) async throws -> ToolResult {
        let items = context.memory.recall(try input.string("query"), kind: kind(input.optionalString("kind")),
                                          limit: min(max(input.int("limit", default: 10), 1), 50))
        return ToolResult(forModel: items.isEmpty ? "Nothing relevant in memory." : items.map(line).joined(separator: "\n"))
    }
}

struct CheckKnownTool: AgentTool {
    let name = "check_known"
    let description = "Check which research items (by key, e.g. job posting URLs) are already in memory, to avoid collecting them twice."
    var schema: JSONValue {
        Schema.object(["keys": Schema.array(["type": "string"], "Keys to check.")], required: ["keys"])
    }
    func summary(_ input: ToolInput, _ context: ToolContext) -> String { "Check \(input.strings("keys").count) item(s) against memory" }
    func run(_ input: ToolInput, _ context: ToolContext) async throws -> ToolResult {
        let keys = input.strings("keys")
        let known = keys.filter { context.memory.knows(key: $0, kind: .researchItem) }
        return ToolResult(forModel: known.isEmpty ? "None of the \(keys.count) keys are known yet."
                                                  : "Already known (\(known.count)):\n- " + known.joined(separator: "\n- "))
    }
}
