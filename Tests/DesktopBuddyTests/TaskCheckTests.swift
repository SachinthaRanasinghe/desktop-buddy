import Foundation
import Testing
@testable import Desktop_Buddy

/// Bimo must not say "completed" for work that did not happen.
@MainActor
struct TaskCheckTests {
    private func run(_ command: String, _ project: String = "~/code/site") -> ScriptedProvider.Step {
        ScriptedProvider.call("run_project", ["project": .string(project), "command": .string(command)])
    }
    private func finish(_ outcome: String = "completed", _ summary: String = "I updated your portfolio website.") -> ScriptedProvider.Step {
        ScriptedProvider.call("finish_task", ["outcome": .string(outcome), "summary": .string(summary), "outputs": ["~/code/site"]])
    }
    private func coder(_ body: String) throws -> ClaudeCode {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("claude-\(UUID().uuidString)")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return ClaudeCode(executable: file)
    }
    private let ok = #"echo '{"type":"result","subtype":"success","is_error":false,"result":"Added them."}'"#
    private func site(_ box: AgentSandbox) async throws {
        try box.file("code/site/data.js")
        let git = "git init -q . && git add . && git -c user.name=a -c user.email=a@b.c commit -qm first"
        #expect(try await ProjectRunner().run(git, in: box.home.appendingPathComponent("code/site")).succeeded)
    }

    /// What really happened on Dec 31: Claude never asked, no file changed, the commit failed, "git status" worked, "Completed".
    @Test func theAIsWordIsNotEnough() async throws {
        let request = "Ask Claude to update my portfolio website with the new updates new projects and push the code to GitHub"
        let box = try AgentSandbox(script: [
            { r in
                #expect(r.messages.first?.text?.contains("The user asked for Claude. Claude is the tool build_software") == true)
                return try run("git status")(r)
            },
            run("git add . && git commit -m \"Add projects and push\" && git push origin main"), run("git status"), finish(),
            { r in
                let answer = try #require(r.messages.last?.toolResults.first)
                #expect(answer.isError && answer.content.contains("Claude was not used") && answer.content.contains("No files were changed") && answer.content.contains("Nothing was pushed"))
                return try finish()(r)
            },
        ], coder: try coder("cat >/dev/null; \(ok)"))
        try await site(box)
        let task = try await box.run(request)
        #expect(task.status == .failed)
        let notes = try #require(task.report?.engineNotes)
        #expect(notes.contains("You asked for Claude, but Claude was not used.") && notes.contains("No files were changed.") && notes.contains("Nothing was pushed to GitHub."))
        // Later tasks are not told that it was done.
        let memory = try #require(box.engine.memory.items.last)
        #expect(memory.body.hasPrefix("Failed. Bimo's own check: You asked for Claude, but Claude was not used."))
    }

    @Test func theAISecondChanceCanPutItRight() async throws {
        let box = try AgentSandbox(script: [
            finish(),
            ScriptedProvider.call("build_software", ["project": "~/code/site", "instructions": "Add two projects"]),
            finish(),
        ], coder: try coder("cat >/dev/null; echo new > data.js; \(ok)"))
        try await site(box)
        let task = try await box.run("Ask Claude to update my website")
        #expect(task.status == .completed && task.report?.engineNotes == [], "\(task.report?.engineNotes ?? [])")
        #expect(task.report?.appsUsed == ["Claude Code"])
    }

    @Test func saysSoWhenClaudeIsNotThere() async throws {
        let box = try AgentSandbox(script: [{ r in
            #expect(r.messages.first?.text?.contains("Claude Code is not installed or is turned off") == true)
            return try finish("failed", "Claude Code is turned off.")(r)
        }], coder: ClaudeCode(executable: nil))
        #expect(try await box.run("Tell Claude to fix my site").status == .failed)
    }

    @Test func aFailedCommitIsNotMadeUpForByLooking() {
        func step(_ command: String, _ state: TaskStep.State) -> TaskStep {
            TaskStep(toolCallID: "x", tool: "run_project", summary: command, input: ["command": .string(command)], mutating: true, state: state, startedAt: .now)
        }
        func open(_ steps: [(String, TaskStep.State)]) -> Bool { TaskCheck.unresolvedFailure(in: steps.map { step($0.0, $0.1) }) != nil }
        #expect(open([("git commit -m x", .failed), ("git status", .succeeded)]))
        #expect(open([("git add . && git commit -m x && git push", .failed), ("git commit -m x", .succeeded)]))
        #expect(open([("git commit -m x", .failed), ("npm test", .succeeded)]))
        #expect(open([("npm test", .failed), ("git log && ls -la", .succeeded)]))
        #expect(!open([("git commit -m x", .failed), ("git -c user.name=\"A B\" commit -m x", .succeeded)]))
        #expect(!open([("npm test", .failed), ("npx jest", .succeeded)]))
        #expect(!open([("cat nothing.txt", .failed), ("ls", .succeeded)]))
    }

    @Test func readsRequestsAndCommands() {
        for text in ["Ask Claude to do it", "tell claude to fix this", "use Claude Code for it", "Build a shop with Claude"] { #expect(TaskCheck.wantsClaude(text), "\(text)") }
        for text in ["Find my notes about Claude", "Research Claude Monet", "Who is Claude?", "Read the article on working with Claude"] { #expect(!TaskCheck.wantsClaude(text), "\(text)") }
        for text in ["Update my site", "Ask Claude to add two projects", "Check my site and fix it", "Please build a game"] { #expect(TaskCheck.wantsChange(text), "\(text)") }
        for text in ["What did the last update change?", "Run the tests in ~/code/fix", "Does my build pass?", "Run the build", "Test my project"] { #expect(!TaskCheck.wantsChange(text), "\(text)") }
        #expect(TaskCheck.wantsPush("fix it and push the code to GitHub") && TaskCheck.wantsPush("git push it") && !TaskCheck.wantsPush("find my GitHub projects"))
        for command in ["git status", "git --no-pager log -3", "git remote -v", "ls -la && cat a.txt", "git diff HEAD~1 | head"] { #expect(TaskCheck.onlyLooks(command), "\(command)") }
        for command in ["git push", "git remote add x y", "git branch new", "ls > a.txt", "npm test", "git status && npm test", "git config --global user.name x"] { #expect(!TaskCheck.onlyLooks(command), "\(command)") }
        #expect(TaskCheck.gitActions("git add . && git commit -m \"then git push\"") == ["commit"])
    }

    /// Ordinary work is not held up.
    @Test func honestWorkPasses() async throws {
        let box = try AgentSandbox(script: [run("git log --oneline"), finish("completed", "The last commit is first."),
                                            run("cat data.js && test -f data.js"), finish("completed", "All checks pass.")], coder: try coder("exit 1"))
        try await site(box)
        for request in ["What was my last commit in ~/code/site?", "Run the checks in ~/code/site"] {
            let task = try await box.run(request)
            #expect(task.status == .completed, "\(task.report?.engineNotes ?? []) \(task.statusDetail ?? "") \(task.steps.map { "\($0.summary): \($0.state) \($0.error ?? "")" })")
        }
    }
}
