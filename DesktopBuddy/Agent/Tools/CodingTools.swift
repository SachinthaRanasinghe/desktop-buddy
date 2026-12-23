import Foundation

/// Hands software work to Claude Code, inside one folder of Bimo's Projects.
struct BuildSoftwareTool: AgentTool {
    let name = "build_software"
    let description = """
    Have Claude Code write or change software in a project folder in Bimo's Projects. Give complete instructions: what to build, \
    for whom, the technology if the user named one, and how to tell that it works. It can read and edit the project's files \
    but cannot run, install or test anything. Use the same project name with continue_previous to refine earlier work.
    """
    var schema: JSONValue {
        Schema.object([
            "project": Schema.string("Short project name, e.g. 'tip-calculator'."),
            "instructions": Schema.string("What to build or change, in full."),
            "continue_previous": Schema.boolean("Continue the last conversation about this project. Default false."),
        ], required: ["project", "instructions"])
    }
    var isMutating: Bool { true }

    private func folder(_ input: ToolInput, _ context: ToolContext) throws -> URL {
        let name = AgentWorkspace.safeName(try input.string("project"))
        guard !name.hasPrefix("-") else { throw ToolError.invalidInput("'project' must be a plain name, not a path") }
        let url = PathPolicy.canonical(context.workspace.projectsFolder.appendingPathComponent(name, isDirectory: true))
        // A link in Projects must not lead anywhere else.
        guard url.deletingLastPathComponent().path == PathPolicy.canonical(context.workspace.projectsFolder).path else {
            throw ToolError.notAllowed("Claude Code only works inside Bimo's Projects folder.")
        }
        try context.paths.check(url)
        return url
    }

    private func coder(_ context: ToolContext) throws -> ClaudeCode {
        guard let coder = context.coder, coder.allowed else { throw ToolError.notAllowed("Building software with Claude Code is turned off.") }
        guard coder.executable != nil else {
            throw ToolError.failed("Claude Code is not installed. The user can get it from claude.com/claude-code and sign in once. Say this in next_steps.")
        }
        return coder
    }

    func summary(_ input: ToolInput, _ context: ToolContext) -> String { "Work on “\(input.optionalString("project") ?? "a project")” with Claude Code" }

    func permissions(_ input: ToolInput, _ context: ToolContext) throws -> [PermissionRequest] {
        _ = try coder(context)
        _ = try input.string("instructions")
        let folder = try folder(input, context)
        return [PermissionRequest(category: .codingAgent, scope: folder.path, action: "Let Claude Code write and change files in \(context.display(folder))")]
    }

    func run(_ input: ToolInput, _ context: ToolContext) async throws -> ToolResult {
        let coder = try coder(context), folder = try folder(input, context)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let before = ProjectSnapshot(folder)
        let run = try await coder.run(try input.string("instructions"), in: folder,
                                      continuing: input.bool("continue_previous", default: false) && before.count > 0)
        let after = ProjectSnapshot(folder), (added, changed, removed) = after.changes(since: before)
        let total = added.count + changed.count + removed.count
        func list(_ title: String, _ files: [String]) -> String {
            files.isEmpty ? "" : "\(title): \(files.prefix(40).joined(separator: ", "))\(files.count > 40 ? " and \(files.count - 40) more" : "")\n"
        }
        let facts = "Checked on disk in \(context.display(folder)):\n" + list("New files", added) + list("Changed files", changed) + list("Removed files", removed)
            + (total == 0 ? "No files changed.\n" : "")
        let told = "\nClaude Code's own account (not checked by Bimo; nothing was run or tested):\n\(run.summary.prefix(context.compactPages ? 1500 : 4000))"
        let refused = run.denied.isEmpty ? "" : "\nIt was not allowed to use: \(Set(run.denied).sorted().joined(separator: ", "))."
        let note = "\(added.count) new, \(changed.count) changed, \(removed.count) removed (checked on disk); not run or tested"
        if run.isError { return ToolResult(forModel: "Claude Code reported a problem.\n" + facts + told + refused, isError: true, verification: note, apps: ["Claude Code"]) }
        guard total > 0 else { return ToolResult(forModel: facts + told + refused, verification: "No files changed", apps: ["Claude Code"]) }
        let output = TaskOutput(path: folder.path, kind: .folder, verified: after.count > 0, verification: note, createdAt: .now)
        return ToolResult(forModel: facts + told + refused, outputs: [output], verification: note, apps: ["Claude Code"])
    }
}
