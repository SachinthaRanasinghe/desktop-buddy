import Foundation
import Testing
@testable import Desktop_Buddy

/// Uses a small shell script in place of Claude Code: real processes, no account, no cost.
@MainActor @Suite(.serialized) struct ClaudeCodeTests {
    private func fake(_ body: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fake-claude-\(UUID().uuidString)")
        try Data(("#!/bin/sh\n" + body).utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
    private let ok = #"echo '{"type":"result","subtype":"success","is_error":false,"result":"Built it.","permission_denials":[{"tool_name":"Bash"}]}'"#
    private let build = ScriptedProvider.call("build_software", ["project": "tip-calculator", "instructions": "Build a tip calculator"])
    private let finish = ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Done.", "outputs": []])

    @Test func runsRestrictedAndWithoutKeys() {
        let args = ClaudeCode(executable: nil).arguments(continuing: false)
        #expect(args.contains("--restricted") && args.contains("--strict-mcp-config") && !args.contains("--continue"))
        #expect(args[args.firstIndex(of: "--tools")! + 1] == "Read,Edit,Write,Glob,Grep")
        #expect(args[args.firstIndex(of: "--permission-prompts")! + 1] == "none")
        let env = ClaudeCode.environment(["HOME": "/h", "ANTHROPIC_API_KEY": "x", "OPENROUTER_API_KEY": "y"])
        #expect(env["HOME"] == "/h" && env.keys.allSatisfy { !$0.contains("KEY") })
    }

    @Test func buildsInItsOwnFolderAndReportsWhatChangedOnDisk() async throws {
        let coder = ClaudeCode(executable: try fake("cat > instructions.txt; echo hi > index.html; \(ok)"))
        let box = try AgentSandbox(script: [build, { request in
            let text = request.messages.last?.toolResults.first?.content ?? ""
            #expect(text.contains("New files: index.html, instructions.txt") && text.contains("Built it.") && text.contains("not allowed to use: Bash"))
            return try finish(request)
        }], coder: coder)
        let task = try await box.run("Build a tip calculator website")
        #expect(task.status == .completed)
        #expect(box.exists("Documents/Bimo/Projects/tip-calculator/index.html"))
        #expect(box.prompts.flatMap(\.requests).map(\.category) == [.codingAgent])
        #expect(task.report?.appsUsed == ["Claude Code"])
        #expect(task.outputs.contains { $0.kind == .folder && $0.verified && $0.verification.contains("not run or tested") })
    }

    @Test func deniedMeansNothingStarts() async throws {
        let box = try AgentSandbox(script: [build, finish], coder: ClaudeCode(executable: try fake("touch started; \(ok)")))
        box.decision = .deny
        _ = try await box.run("Build a tip calculator")
        #expect(!box.exists("Documents/Bimo/Projects/tip-calculator"))
    }

    @Test func claimsWithoutChangesAndCrashesAreNotSuccess() async throws {
        let box = try AgentSandbox(script: [build, { r in
            #expect(r.messages.last?.toolResults.first?.content.contains("No files changed") == true)
            return try finish(r)
        }], coder: ClaudeCode(executable: try fake("cat >/dev/null; \(ok)")))
        let task = try await box.run("Build it")
        #expect(!task.outputs.contains { $0.kind == .folder })
        let broken = ClaudeCode(executable: try fake("cat >/dev/null; echo 'please sign in' >&2; exit 1"))
        await #expect(throws: ToolError.failed("Claude Code stopped without a result (exit code 1). please sign in")) {
            try await broken.run("x", in: FileManager.default.temporaryDirectory, continuing: false)
        }
    }

    @Test func linksOutOfProjectsAreRefused() async throws {
        let box = try AgentSandbox(script: [build, finish], coder: ClaudeCode(executable: try fake("touch escaped; \(ok)")))
        try box.file("Private/secret.txt")
        try box.file("Documents/Bimo/Projects/readme.txt")
        try FileManager.default.createSymbolicLink(at: box.home.appendingPathComponent("Documents/Bimo/Projects/tip-calculator"),
                                                   withDestinationURL: box.home.appendingPathComponent("Private"))
        _ = try await box.run("Build it")
        #expect(box.prompts.isEmpty && !box.exists("Private/escaped"))
    }

    @Test func stoppingAndTimeoutsEndTheProgram() async throws {
        let folder = FileManager.default.temporaryDirectory
        let slow = ClaudeCode(executable: try fake("exec sleep 30"), timeout: 0.5)
        let start = Date()
        await #expect(throws: ToolError.self) { try await slow.run("x", in: folder, continuing: false) }
        let coder = ClaudeCode(executable: try fake("exec sleep 30"))
        let run = Task { try await coder.run("x", in: folder, continuing: false) }
        try await Task.sleep(for: .milliseconds(400))
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(Date().timeIntervalSince(start) < 8)
    }

    /// Uses the real Claude Code and a little of the user's plan, so only on request: TEST_RUNNER_BUDDY_LIVE_CLAUDE=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BUDDY_LIVE_CLAUDE"] == "1")) func realClaudeCode() async throws {
        let coder = ClaudeCode()
        coder.model = "haiku"
        let box = try AgentSandbox(script: [
            ScriptedProvider.call("build_software", ["project": "hello", "instructions": "Create hello.html, a minimal page with the heading Hello Bimo."]),
            ScriptedProvider.call("build_software", ["project": "hello", "instructions": "In the page you just made, change the heading to Goodbye Bimo.", "continue_previous": true]),
            finish,
        ], coder: coder)
        let task = try await box.run("Build a hello page")
        for step in task.steps { print("LIVECLAUDE", step.tool, step.state, step.verification ?? "", step.error ?? "") }
        let page = try String(contentsOf: box.home.appendingPathComponent("Documents/Bimo/Projects/hello/hello.html"), encoding: .utf8)
        #expect(page.contains("Goodbye Bimo"))
        #expect(task.steps.filter { $0.tool == "build_software" && $0.state == .succeeded }.count == 2)
    }
}
