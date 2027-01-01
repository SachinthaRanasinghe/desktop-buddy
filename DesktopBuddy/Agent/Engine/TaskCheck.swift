import Foundation

/// Facts from the journal that speak against "completed", whatever the AI says about its work.
enum TaskCheck {
    /// The user asked for Claude by name: Bimo must hand the work over, or say that he did not.
    static func wantsClaude(_ request: String) -> Bool {
        matches(request, #"\b(ask|tell|use|using|have|let|get|via)\s+claude\b"#)
            || matches(request, #"\b(build|make|create|generate|update|fix|change|write|add|code|do)\b.{0,80}\b(with|on|in|via|through) claude\b"#)
            || matches(request, #"^\W*((please|now|ok|okay|hey|bimo|and|then)\W+)*(on|in|with|via|through)\s+claude\b"#)
            || wantsSkill(request)
    }

    /// "On Claude use the brag skill …": one of the user's Claude skills, not software in general. Spelling mistakes in between do not matter.
    static func wantsSkill(_ request: String) -> Bool {
        !isQuestion(request) && !matches(request, #"^\W*(please\W+)?(list|show|find|explain|describe)\b"#)
            && (matches(request, #"\bclaude\b.{0,50}\bskills?\b"#) || matches(request, #"\bskills?\b.{0,30}\b(on|in|from|with|of|via)\s+claude\b"#))
    }

    /// The user wants a video file, not a text about one.
    static func wantsVideo(_ request: String) -> Bool {
        let film = #"\b(videos?|movie|mp4)\b(?!\s+(scripts?|ideas?|plans?|storyboards?|outlines?|lists?|titles?|descriptions?|summar\w+|players?|calls?|games?|websites?|pages?|apps?|folders?|files?|names?|concepts?|prompts?)\b)"#
        return !isQuestion(request) && !matches(request, #"\b(don'?t|don’t|do not|never|without)\b.{0,30}\bvideo"#)
            && (matches(request, #"\b(make|create|generate|produce|render)\b((?!\b(for|of|about|from|with|in|to|on|that|and|script|list|page|website|folder|summary)\b)[^.,;:\n]){0,60}"# + film)
                || matches(request, #"\bturn\b.{0,60}\binto\b.{0,20}"# + film))
    }

    private static func isQuestion(_ request: String) -> Bool {
        matches(request, #"^\W*(what|which|who|why|when|where|how|is|are|does|did|has|have)\b"#)
    }

    static func wantsPush(_ request: String) -> Bool {
        !matches(request, #"\b(don'?t|don’t|do not|never|without|not)\s+(\w+\s+){0,2}push"#)
            && (matches(request, #"\b(push|upload|publish)\b.{0,60}\bgit(hub)?\b|\bgit push\b"#)
                || matches(request, #"\bcommit\b.{0,30}\bpush\b|^\W*((ok|okay|yes|now|please|and|then)\W+)*push\b(?! notif)|\bpush (it|this|them|everything|(the|my|all)( the| my)? (code|changes?|updates?|commits?|project|website|site))\b"#))
    }

    static func wantsCommit(_ request: String) -> Bool {
        !matches(request, #"\b(don'?t|don’t|do not|never|without|not)\s+(\w+\s+){0,2}commit"#)
            && matches(request, #"\bgit commit\b|\bcommit (it|this|them|everything|and push|(the|my|all|these)( the| my)? (code|changes?|updates?|files?|project|website|site))\b"#)
    }

    static func wantsChange(_ request: String) -> Bool {
        // Names of folders are not verbs, and questions want an answer.
        let text = request.replacingOccurrences(of: #"[~/][^\s,;]*"#, with: "", options: .regularExpression)
        return !isQuestion(text)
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

    static func gitActions(_ step: TaskStep) -> Set<String> {
        if step.tool == "commit_and_push" { return CommitAndPushTool.pushes(step.input) ? ["commit", "push"] : ["commit"] }
        return command(step).map(gitActions) ?? []
    }

    static func command(_ step: TaskStep) -> String? { step.tool == "run_project" ? step.input["command"]?.stringValue : nil }

    // MARK: The verdict

    /// What is missing, in plain words for the user; empty when nothing speaks against "completed".
    /// `previewed` are pages that were only looked at; `claimed` are files the AI names as results.
    static func missing(_ task: AgentTask, previewed: Set<String> = [], claimed: [String] = []) -> [String] {
        let done = task.steps.filter { $0.state == .succeeded || $0.state == .alreadyDone }
        let coded = task.steps.contains { ToolRegistry.codingToolNames.contains($0.tool) }
        let usedSkill = done.contains { $0.tool == "use_claude_skill" && $0.input["skill"]?.stringValue?.lowercased() != "list" }
        let askedClaude = usedSkill || done.contains { $0.tool == "build_software" }
        var missing: [String] = []
        if wantsSkill(task.request) {
            if !usedSkill { missing.append("You asked for a Claude skill, but it was not used.") }
        } else if wantsClaude(task.request), !askedClaude { missing.append("You asked for Claude, but Claude was not used.") }
        if wantsVideo(task.request), !(task.outputs.filter(\.verified).map(\.path) + claimed).contains(where: { VideoCheck.isVideo($0) && FileManager.default.fileExists(atPath: $0) }) {
            missing.append("There is no video file.")
        }
        let changed = !task.modifiedPaths.isEmpty || task.outputs.contains { $0.kind != .folder && $0.kind != .report && !previewed.contains($0.path) }
        if coded || wantsClaude(task.request), wantsChange(task.request), !changed { missing.append("No files were changed.") }
        let git = done.reduce(into: Set<String>()) { $0.formUnion(gitActions($1)) }
        if wantsCommit(task.request), !git.contains("commit") { missing.append("Nothing was committed.") }
        if wantsPush(task.request), !git.contains("push") { missing.append("Nothing was pushed to GitHub.") }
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
            // Only Claude's skill can make what the skill could not.
            if step.tool == "use_claude_skill" { return later.tool == step.tool }
            let needed = gitActions(step)
            if !needed.isEmpty { return needed.isSubset(of: gitActions(later)) }
            // Committing something says nothing about whether it works.
            if later.tool == "commit_and_push" { return false }
            guard let failed = command(step), !onlyLooks(failed) else { return true }
            return command(later).map { !onlyLooks($0) } ?? true
        }
        for (index, step) in steps.enumerated() where step.mutating && step.state == .failed {
            if !steps[(index + 1)...].contains(where: { makesUp($0, for: step) }) { return step }
        }
        return nil
    }
}
