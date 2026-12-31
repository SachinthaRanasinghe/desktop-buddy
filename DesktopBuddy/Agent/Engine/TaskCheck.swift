import Foundation

/// Facts from the journal that speak against "completed", whatever the AI says about its work.
enum TaskCheck {
    /// The user asked for Claude by name: Bimo must hand the work over, or say that he did not.
    static func wantsClaude(_ request: String) -> Bool {
        matches(request, #"\b(ask|tell|use|using|have|let|get|via)\s+claude\b"#)
            || matches(request, #"\b(build|make|create|update|fix|change|write|add|code|do)\b.{0,80}\bwith claude\b"#)
    }

    static func wantsPush(_ request: String) -> Bool { matches(request, #"\b(push|upload|publish)\b.{0,60}\bgit(hub)?\b|\bgit push\b"#) }

    static func wantsChange(_ request: String) -> Bool {
        // Names of folders are not verbs, and questions want an answer.
        let text = request.replacingOccurrences(of: #"[~/][^\s,;]*"#, with: "", options: .regularExpression)
        return !matches(text, #"^\s*(what|which|who|why|when|where|how|is|are|does|did|has|have)\b"#)
            && matches(text, #"(?<!\b(a|my|the|last|this)\s)\b(add|build|change|create|develop|edit|fix|implement|improve|redesign|remove|rename|rewrite|update|write)\b"#)
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: Commands

    /// The command without quoted text, so a commit message is not taken for a command.
    private static func bare(_ command: String) -> String {
        command.replacingOccurrences(of: #""(\\.|[^"\\])*"|'[^']*'"#, with: "_", options: .regularExpression)
    }

    /// Only shows something ("git status", "ls"): proves nothing about work that failed before it.
    static func onlyLooks(_ command: String) -> Bool {
        let bare = bare(command)
        guard !bare.contains(">") else { return false }
        let parts = bare.components(separatedBy: CharacterSet(charactersIn: "&|;\n")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return !parts.isEmpty && parts.allSatisfy {
            $0.range(of: #"^(git(\s+(-c\s+\S+|--no-pager))*\s+(status|diff|log|show|rev-parse|ls-files|remote(\s+-v)?$|branch(\s+-\S+)*$)|(ls|cat|pwd|echo|head|tail|grep|which|wc)\b)"#, options: .regularExpression) != nil
        }
    }

    /// What a command does to Git's history. If that fails, only the same thing makes up for it.
    static func gitActions(_ command: String) -> Set<String> {
        let bare = bare(command)
        return Set(["commit", "push", "merge", "pull", "rebase", "tag"].filter { bare.range(of: #"\bgit\b[^&|;\n]*\s\#($0)\b"#, options: .regularExpression) != nil })
    }

    static func command(_ step: TaskStep) -> String? { step.tool == "run_project" ? step.input["command"]?.stringValue : nil }

    // MARK: The verdict

    /// What is missing, in plain words for the user; empty when nothing speaks against "completed".
    /// `previewed` are pages that were only looked at.
    static func missing(_ task: AgentTask, previewed: Set<String> = []) -> [String] {
        let done = task.steps.filter { $0.state == .succeeded || $0.state == .alreadyDone }
        let coded = task.steps.contains { ToolRegistry.codingToolNames.contains($0.tool) }
        let askedClaude = done.contains { $0.tool == "build_software" }
        var missing: [String] = []
        if wantsClaude(task.request), !askedClaude { missing.append("You asked for Claude, but Claude was not used.") }
        let changed = !task.modifiedPaths.isEmpty || task.outputs.contains { $0.kind != .folder && $0.kind != .report && !previewed.contains($0.path) }
        if coded || wantsClaude(task.request), wantsChange(task.request), !changed { missing.append("No files were changed.") }
        if wantsPush(task.request), !done.contains(where: { command($0).map { gitActions($0).contains("push") } ?? false }) {
            missing.append("Nothing was pushed to GitHub.")
        }
        return missing
    }

    /// A change that failed, with no later change of the same kind (in apps, on the web, in projects, with files) that worked.
    /// Small models sometimes report such a step as done. Things the user did not allow are a decision, not a failure.
    static func unresolvedFailure(in steps: [TaskStep]) -> TaskStep? {
        func family(_ tool: String) -> Int {
            ToolRegistry.appToolNames.contains(tool) ? 1 : ToolRegistry.browserToolNames.contains(tool) ? 2 : ToolRegistry.codingToolNames.contains(tool) ? 3 : 4
        }
        func makesUp(_ later: TaskStep, for step: TaskStep) -> Bool {
            guard later.mutating, later.state == .succeeded || later.state == .alreadyDone, family(later.tool) == family(step.tool) else { return false }
            guard let failed = command(step), !onlyLooks(failed) else { return true }
            let needed = gitActions(failed)
            guard let new = command(later) else { return needed.isEmpty }
            return needed.isEmpty ? !onlyLooks(new) : needed.isSubset(of: gitActions(new))
        }
        for (index, step) in steps.enumerated() where step.mutating && step.state == .failed {
            if !steps[(index + 1)...].contains(where: { makesUp($0, for: step) }) { return step }
        }
        return nil
    }
}
