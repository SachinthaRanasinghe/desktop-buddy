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
    /// Web addresses this step visited (for the report).
    var websites: [String] = []
    /// Apps this step used (for the report).
    var apps: [String] = []

    static func error(_ message: String) -> ToolResult { ToolResult(forModel: message, isError: true) }
}

/// Everything a tool may use while running.
struct ToolContext {
    let taskID: UUID
    /// Projects that the tasks before this one in the same conversation changed.
    var earlierProjects: Set<String> = []
    let outputFolder: URL
    let paths: PathPolicy
    let workspace: AgentWorkspace
    let memory: AgentMemory
    var browser: BrowserService? = nil
    var apps: AppControlService? = nil
    var coder: ClaudeCode? = nil
    /// Shows what a long step is doing.
    var activity: (String) -> Void = { _ in }
    /// Smaller page reads for models with small context windows (local models).
    var compactPages = false
    /// Web addresses this task has opened so far (for checking that cited sources were really read).
    var visitedPages: [String] = []

    func resolve(_ raw: String) throws -> URL { try paths.resolve(raw, relativeTo: outputFolder) }

    /// Resolves a path the tool will create or change. Inside Bimo's workspace only this task's output folder
    /// (and Projects) may be written: small models tend to invent folders such as `Tasks/2026-12-20_1400`
    /// instead of using the place the user named.
    func resolveWrite(_ raw: String) throws -> URL {
        let url = try resolve(raw)
        try checkWrite(url)
        return url
    }

    func checkWrite(_ url: URL) throws {
        let target = PathPolicy.canonical(url)
        guard PathPolicy.isInside(target, folder: PathPolicy.canonical(workspace.root)),
              !PathPolicy.isInside(target, folder: PathPolicy.canonical(outputFolder)),
              !PathPolicy.isInside(target, folder: PathPolicy.canonical(workspace.projectsFolder)) else { return }
        let example = url.lastPathComponent
        throw ToolError.notAllowed("""
            \(display(url)) is not in this task's output folder, so nothing was changed. Do not type the output \
            folder's path: give just a file name such as "\(example)", which is saved in this task's output folder \
            automatically. If the user named a place for this (for example a folder in Downloads), use exactly that place.
            """)
    }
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
    /// May look at the world (for example the element a click would hit) to describe exactly what would happen.
    func permissions(_ input: ToolInput, _ context: ToolContext) async throws -> [PermissionRequest]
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

/// The tools Bimo can use.
enum ToolRegistry {
    static func phase1() -> [AgentTool] {
        [SetPlanTool(), ReportProgressTool(), FinishTaskTool(),
         ListFolderTool(), FindFilesTool(), FileInfoTool(), ReadFileTool(),
         CreateFolderTool(), MoveItemsTool(), CopyItemsTool(), WriteTextFileTool(), MoveToTrashTool(),
         CreateDocumentTool(), CreateSpreadsheetTool(), OpenItemTool(),
         RememberTool(), RecallTool(), CheckKnownTool()]
    }

    /// Phase 2 adds the browser.
    static func browser() -> [AgentTool] {
        [WebSearchTool(), OpenPageTool(), ReadPageTool(), ClickTool(), TypeTextTool(), PressKeyTool(), SelectOptionTool(),
         ScrollPageTool(), GoBackTool(), DownloadFileTool(), SaveScreenshotTool()]
    }

    static let browserToolNames: Set<String> = Set(browser().map(\.name))

    /// Phase 3 adds operating other apps.
    static func apps() -> [AgentTool] {
        [ListAppsTool(), OpenAppTool(), ReadAppTool(), ClickInAppTool(), TypeInAppTool(), PressAppKeysTool(), ChooseMenuTool()]
    }

    static let appToolNames: Set<String> = Set(apps().map(\.name))

    /// Tools to leave out for a model with a small memory, where every tool description costs room for the task itself:
    /// the app tools unless the request is about an app, and then the browser unless it also mentions the web.
    static func leftOutForSmallModel(request: String, mentionsApp: Bool) -> Set<String> {
        let code = #"\b(code|coding|program|software|script|website|web ?app|web ?page|game|project|claude code|build|develop|bug|html|css|javascript|typescript|python|swift|react|git|github|commit|push|claude|skills?|videos?|slides|presentation)\b"#
        let research = #"\b(search|research|look up|online|internet|download|news)\b|https?:"#
        let isCode = request.range(of: code, options: [.regularExpression, .caseInsensitive]) != nil
        let isResearch = request.range(of: research, options: [.regularExpression, .caseInsensitive]) != nil
        // For software the browser is only needed to try pages out, unless the request also asks to look something up.
        var extra: Set<String> = !isCode ? codingToolNames : isResearch ? [] : ["web_search", "open_page", "download_file", "go_back"]
        if request.range(of: #"\b(git|github|commit|push)\b"#, options: [.regularExpression, .caseInsensitive]) == nil { extra.insert("commit_and_push") }
        if request.range(of: #"\b(claude|skills?|videos?|slides|presentation)\b"#, options: [.regularExpression, .caseInsensitive]) == nil { extra.insert("use_claude_skill") }
        return extra.union(leftOutAppsOrBrowser(request: request, mentionsApp: mentionsApp))
    }

    /// Phase 4: building software.
    static func coding(browser: Bool) -> [AgentTool] {
        [BuildSoftwareTool(), UseClaudeSkillTool(), RunProjectTool(), CommitAndPushTool()] + (browser ? [PreviewProjectTool()] : [])
    }
    static let codingToolNames: Set<String> = Set(coding(browser: true).map(\.name))

    private static func leftOutAppsOrBrowser(request: String, mentionsApp: Bool) -> Set<String> {
        guard mentionsApp else { return appToolNames }
        let web = #"\b(web|websites?|sites?|online|internet|search|research|look up|browse|browser|download|https?|links?|news|jobs?|compan(y|ies))\b|\.(com|org|net|io)\b"#
        return request.range(of: web, options: [.regularExpression, .caseInsensitive]) == nil ? browserToolNames : []
    }
}
