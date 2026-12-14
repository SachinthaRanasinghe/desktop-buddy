import Foundation

enum ToolError: Error, LocalizedError, Equatable {
    case invalidInput(String)
    case failed(String)
    case notAllowed(String)

    var errorDescription: String? {
        switch self {
        case .invalidInput(let m): "Invalid input: \(m)"
        case .failed(let m): m
        case .notAllowed(let m): m
        }
    }
}

/// Typed access to a tool call's JSON input.
struct ToolInput {
    let raw: JSONValue

    func string(_ key: String) throws -> String {
        guard let value = raw[key]?.stringValue, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolError.invalidInput("'\(key)' is required")
        }
        return value
    }
    func optionalString(_ key: String) -> String? {
        guard let value = raw[key]?.stringValue, !value.isEmpty else { return nil }
        return value
    }
    func bool(_ key: String, default value: Bool) -> Bool { raw[key]?.boolValue ?? value }
    func int(_ key: String, default value: Int) -> Int { raw[key]?.intValue ?? value }
    func array(_ key: String) throws -> [JSONValue] {
        guard let value = raw[key]?.arrayValue else { throw ToolError.invalidInput("'\(key)' must be a list") }
        return value
    }
    func strings(_ key: String) -> [String] { (raw[key]?.arrayValue ?? []).compactMap(\.stringValue) }
}

/// What the engine learns from special task-control tools.
enum ToolControl {
    case setPlan(understanding: String, steps: [String])
    case progress(message: String, completedSteps: [Int], speak: Bool)
    case finish(FinishClaim)
}

/// The AI's own account of how the task went. The engine checks it before believing it.
struct FinishClaim: Equatable {
    var outcome: TaskStatus
    var summary: String
    var decisions: [String]
    var nextSteps: [String]
    var needsUserInput: Bool
    var outputs: [String]
}

struct ToolResult {
    var forModel: String
    var isError = false
    var outputs: [TaskOutput] = []
    var modifiedPaths: [String] = []
    var verification: String?
    var control: ToolControl?

    static func error(_ message: String) -> ToolResult { ToolResult(forModel: message, isError: true) }
}

/// Everything a tool may use while running.
struct ToolContext {
    let taskID: UUID
    let outputFolder: URL
    let paths: PathPolicy
    let workspace: AgentWorkspace
    let memory: AgentMemory

    func resolve(_ raw: String) throws -> URL { try paths.resolve(raw, relativeTo: outputFolder) }
    func display(_ url: URL) -> String { paths.display(url) }
}

/// A capability the AI can use. Tools never decide permissions themselves: they describe what
/// they would touch (`permissions`), and the engine asks the gate before `run` is called.
protocol AgentTool {
    var name: String { get }
    var description: String { get }
    var schema: JSONValue { get }
    /// Changes something on disk or in the world. Mutating steps are journaled and probed on resume.
    var isMutating: Bool { get }
    /// One plain sentence for people ("Move 3 files into Invoices").
    func summary(_ input: ToolInput, _ context: ToolContext) -> String
    func permissions(_ input: ToolInput, _ context: ToolContext) throws -> [PermissionRequest]
    /// For recovery: has this exact operation already happened? `nil` means it cannot be told.
    func alreadyDone(_ input: ToolInput, _ context: ToolContext) -> Bool?
    func run(_ input: ToolInput, _ context: ToolContext) async throws -> ToolResult
}

extension AgentTool {
    var isMutating: Bool { false }
    func permissions(_ input: ToolInput, _ context: ToolContext) throws -> [PermissionRequest] { [] }
    func alreadyDone(_ input: ToolInput, _ context: ToolContext) -> Bool? { nil }
    var spec: AIToolSpec { AIToolSpec(name: name, description: description, inputSchema: schema) }
}

/// Folder a permission is scoped to: the item itself if it is a folder, otherwise its parent.
func permissionScope(for url: URL) -> String {
    var isDir: ObjCBool = false
    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue { return url.path }
    return url.deletingLastPathComponent().path
}

/// The set of tools available in Phase 1.
enum ToolRegistry {
    static func phase1() -> [AgentTool] {
        [SetPlanTool(), ReportProgressTool(), FinishTaskTool(),
         ListFolderTool(), FindFilesTool(), FileInfoTool(), ReadFileTool(),
         CreateFolderTool(), MoveItemsTool(), CopyItemsTool(), WriteTextFileTool(), MoveToTrashTool(),
         CreateDocumentTool(), CreateSpreadsheetTool(), OpenItemTool(),
         RememberTool(), RecallTool(), CheckKnownTool()]
    }
}
