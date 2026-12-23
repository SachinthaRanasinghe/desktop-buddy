import Foundation
import Testing
@testable import Desktop_Buddy

/// An AI provider that replays a fixed script. Each step sees the request it answers.
final class ScriptedProvider: AIProvider {
    typealias Step = (AIRequest) throws -> AIResponse
    var steps: [Step]
    private(set) var requests: [AIRequest] = []
    init(_ steps: [Step]) { self.steps = steps }
    var id: String { "scripted" }
    var displayName: String { "Scripted test provider" }
    func complete(_ request: AIRequest) async throws -> AIResponse {
        requests.append(request)
        guard !steps.isEmpty else { throw AIError.decoding("script ran out") }
        return try steps.removeFirst()(request)
    }

    static func call(_ name: String, _ input: JSONValue, id: String = UUID().uuidString) -> Step {
        { _ in AIResponse(message: AIMessage(role: .assistant, text: nil, toolCalls: [AIToolCall(id: id, name: name, input: input)]),
                          stopReason: .toolUse, usage: AIUsage(inputTokens: 100, outputTokens: 20)) }
    }
    static func calls(_ list: [(String, JSONValue)]) -> Step {
        { _ in AIResponse(message: AIMessage(role: .assistant, text: nil,
                                             toolCalls: list.map { AIToolCall(id: UUID().uuidString, name: $0.0, input: $0.1) }),
                          stopReason: .toolUse, usage: AIUsage(inputTokens: 100, outputTokens: 20)) }
    }
}

/// A throwaway home folder with its own workspace, stores and engine.
@MainActor
final class AgentSandbox {
    let home: URL
    let support: URL
    let engine: AgentEngine
    var provider: ScriptedProvider
    var prompts: [PermissionPrompt] = []
    var decision: PermissionDecision? = .allowForTask

    /// Overrides `decision` per prompt when set.
    var decide: ((PermissionPrompt) -> PermissionDecision)?

    init(script: [ScriptedProvider.Step], budget: TaskBudget = TaskBudget(maxToolCalls: 50, maxTokens: 1_000_000),
         autoAnswer: Bool = true, browser: BrowserService? = nil, apps: AppControlService? = nil, coder: ClaudeCode? = nil) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("bimo-tests-\(UUID().uuidString)")
        home = base.appendingPathComponent("home")
        support = base.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let paths = PathPolicy(home: home)
        let workspace = AgentWorkspace(root: paths.home.appendingPathComponent("Documents/Bimo"))
        let grants = PermissionGrantStore(fileURL: support.appendingPathComponent("grants.json"), builtIn: [
            PermissionGrant(category: .fileRead, scope: workspace.root.path, duration: .always, grantedAt: .now),
            PermissionGrant(category: .fileWrite, scope: workspace.root.path, duration: .always, grantedAt: .now),
        ])
        let gate = PermissionGate(grants: grants)
        let provider = ScriptedProvider(script)
        self.provider = provider
        engine = AgentEngine(store: TaskStore(root: support.appendingPathComponent("tasks")), gate: gate,
                             log: ActivityLog(fileURL: support.appendingPathComponent("activity.jsonl")),
                             memory: AgentMemory(fileURL: support.appendingPathComponent("memory.json")),
                             workspace: workspace, paths: paths, browser: browser, apps: apps, coder: coder,
                             makeProvider: { provider }, currentBudget: { budget })
        engine.retryDelays = [0, 0, 0]
        if autoAnswer {
            gate.autoResponder = { [weak self] prompt in
                self?.prompts.append(prompt)
                if let decide = self?.decide { return decide(prompt) }
                return self?.decision ?? .deny
            }
        }
    }

    var homePath: String { PathPolicy(home: home).home.path }

    func file(_ relative: String, _ text: String = "x") throws {
        let url = home.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: home.appendingPathComponent(relative).path) }

    func run(_ request: String) async throws -> AgentTask {
        let task = try engine.submit(request)
        await engine.waitUntilIdle()
        return engine.task(task.id)!
    }

    deinit { try? FileManager.default.removeItem(at: home.deletingLastPathComponent()) }
}

@MainActor
func waitFor(_ condition: () -> Bool, timeout: Double = 5) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > end { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

private let plan = ScriptedProvider.call("set_plan", ["understanding": "Sort invoices", "steps": ["Find PDFs", "Move them", "List them"]])

@MainActor
@Suite(.serialized) struct AgentEngineTests {

    @Test func organizesFilesAndProducesVerifiedReport() async throws {
        let box = try AgentSandbox(script: [
            plan,
            ScriptedProvider.call("find_files", ["folder": "~/Downloads", "extensions": ["pdf"]]),
            ScriptedProvider.calls([
                ("move_items", ["items": [["from": "~/Downloads/inv-1.pdf", "to": "~/Downloads/Invoices/"],
                                          ["from": "~/Downloads/inv-2.pdf", "to": "~/Downloads/Invoices/"]]]),
                ("report_progress", ["message": "Moved the invoices.", "completed_steps": [1, 2], "speak": true]),
            ]),
            ScriptedProvider.call("create_spreadsheet", ["path": "Invoices.xlsx", "format": "xlsx", "sheets": [
                ["name": "Invoices", "columns": ["File", "Size"], "rows": [["inv-1.pdf", "1"], ["inv-2.pdf", "1"]]]]]),
            { request in
                // The model saw the real spreadsheet check.
                let last = request.messages.last?.toolResults.first?.content ?? ""
                #expect(last.contains("Check passed"))
                return try ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Moved 2 invoices and listed them.",
                                                                  "outputs": ["Invoices.xlsx", "~/Downloads/Invoices"]])(request)
            },
        ])
        try box.file("Downloads/inv-1.pdf"); try box.file("Downloads/inv-2.pdf"); try box.file("Downloads/notes.txt")

        let task = try await box.run("Bimo, put the PDF invoices in Downloads into an Invoices folder and list them in a spreadsheet")

        #expect(task.status == .completed)
        #expect(box.exists("Downloads/Invoices/inv-1.pdf") && box.exists("Downloads/Invoices/inv-2.pdf"))
        #expect(!box.exists("Downloads/inv-1.pdf"))
        #expect(box.exists("Downloads/notes.txt"))
        #expect(task.understanding == "Sort invoices")
        #expect(task.plan.allSatisfy { $0.state == .done })
        #expect(task.steps.filter { $0.mutating }.allSatisfy { $0.state == .succeeded })
        let xlsx = try #require(task.outputs.first { $0.path.hasSuffix("Invoices.xlsx") })
        #expect(xlsx.verified)
        #expect(xlsx.path.hasPrefix(task.outputFolder))
        let reportPath = try #require(task.report?.reportPath)
        let report = try String(contentsOfFile: reportPath, encoding: .utf8)
        #expect(report.contains("Completed") && report.contains("Invoices.xlsx"))
        // Reading Downloads and writing into it were both asked once (allow for task covers the rest).
        let categories = box.prompts.flatMap(\.requests).map(\.category)
        #expect(categories.contains(.fileRead) && categories.contains(.fileWrite))
        #expect(box.engine.memory.recall("invoices", kind: .taskResult).count == 1)
        #expect(box.engine.log.entries(for: task.id).contains { $0.message.contains("Finished") })
    }

    @Test func falseCompletionClaimIsDowngraded() async throws {
        let box = try AgentSandbox(script: [
            plan,
            ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Created the report.", "outputs": ["~/Documents/Report.docx"]]),
        ])
        let task = try await box.run("Write a report")
        #expect(task.status == .partial)
        #expect(task.report?.engineNotes.contains { $0.contains("do not exist") } == true)
    }

    @Test func deniedPermissionIsRespected() async throws {
        let box = try AgentSandbox(script: [
            plan,
            { request in try ScriptedProvider.call("move_items", ["items": [["from": "~/Desktop/a.txt", "to": "~/Desktop/Old/"]]])(request) },
            { request in
                let result = request.messages.last?.toolResults.first
                #expect(result?.isError == true)
                #expect(result?.content.contains("did not allow") == true)
                return try ScriptedProvider.call("finish_task", ["outcome": "failed", "summary": "Not allowed to move files."])(request)
            },
        ])
        box.decision = .deny
        try box.file("Desktop/a.txt")
        let task = try await box.run("Tidy my desktop")
        #expect(box.exists("Desktop/a.txt"))
        #expect(task.status == .failed)
        #expect(task.steps.contains { $0.state == .denied })
    }

    @Test func blockedPathsNeverReachThePermissionPrompt() async throws {
        let box = try AgentSandbox(script: [
            plan,
            ScriptedProvider.call("read_file", ["path": "~/.ssh/id_rsa"]),
            ScriptedProvider.call("read_file", ["path": "/etc/hosts"]),
            ScriptedProvider.call("finish_task", ["outcome": "failed", "summary": "Blocked."]),
        ])
        try box.file(".ssh/id_rsa", "secret")
        let task = try await box.run("Read my key")
        #expect(box.prompts.isEmpty)
        #expect(task.steps.filter { $0.tool == "read_file" }.allSatisfy { $0.state == .failed })
    }

    @Test func deleteAlwaysAsksEvenAfterAllowAlways() async throws {
        let box = try AgentSandbox(script: [
            plan,
            ScriptedProvider.call("move_to_trash", ["paths": ["~/Documents/Bimo/old.txt"], "reason": "test"]),
            ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Done."]),
        ])
        box.decision = .allowAlways
        try box.file("Documents/Bimo/old.txt")
        _ = try await box.run("Remove old.txt")
        // Even inside the always-allowed workspace, the Trash needs a yes, and it is never remembered.
        #expect(box.prompts.count == 1 && box.prompts[0].hasHardGate)
        #expect(box.engine.gate.grants.permanentGrants.isEmpty)
    }

    @Test func cancelWhileWaitingForPermission() async throws {
        let box = try AgentSandbox(script: [
            plan,
            ScriptedProvider.call("move_items", ["items": [["from": "~/Desktop/a.txt", "to": "~/Desktop/Old/"]]]),
        ], autoAnswer: false)
        try box.file("Desktop/a.txt")
        let task = try box.engine.submit("Tidy my desktop")
        #expect(await waitFor { box.engine.gate.pending.count == 1 })
        #expect(box.engine.task(task.id)?.status == .waitingForPermission)
        box.engine.cancel(task.id)
        await box.engine.waitUntilIdle()
        let final = try #require(box.engine.task(task.id))
        #expect(final.status == .cancelled)
        #expect(final.report != nil)
        #expect(box.exists("Desktop/a.txt"))
        #expect(box.engine.gate.pending.isEmpty)
    }

    @Test func pauseThenResumeContinues() async throws {
        let box = try AgentSandbox(script: [
            plan,
            ScriptedProvider.call("create_folder", ["path": "~/Desktop/New"]),
        ], autoAnswer: false)
        let task = try box.engine.submit("Make a folder")
        #expect(await waitFor { !box.engine.gate.pending.isEmpty })
        box.engine.pause(task.id)
        await box.engine.waitUntilIdle()
        #expect(box.engine.task(task.id)?.status == .paused)
        #expect(!box.exists("Desktop/New"))

        // Resume: the interrupted call is answered from the journal, then the model asks again.
        box.provider.steps = [
            { request in
                let results = request.messages.last?.toolResults ?? []
                #expect(results.count == 1)
                #expect(request.messages.last?.text?.contains("resumed") == true)
                return try ScriptedProvider.call("create_folder", ["path": "~/Desktop/New"])(request)
            },
            ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Made it.", "outputs": ["~/Desktop/New"]]),
        ]
        box.engine.gate.autoResponder = { _ in .allowOnce }
        box.engine.resume(task.id)
        await box.engine.waitUntilIdle()
        #expect(box.engine.task(task.id)?.status == .completed)
        #expect(box.exists("Desktop/New"))
    }

    @Test func recoveryChecksDiskInsteadOfRepeating() async throws {
        // Simulate a crash in the middle of a move that had in fact completed.
        let box = try AgentSandbox(script: [])
        try box.file("Desktop/Old/a.txt")
        let store = box.engine.store
        let callID = "call-1"
        let input: JSONValue = ["items": [["from": "~/Desktop/a.txt", "to": "~/Desktop/Old/"]]]
        var task = AgentTask(request: "Tidy", title: "Tidy", createdAt: .now, updatedAt: .now, status: .running,
                             outputFolder: box.home.appendingPathComponent("Documents/Bimo/Tasks/t").path,
                             budget: TaskBudget(maxToolCalls: 50, maxTokens: 1_000_000))
        task.steps = [TaskStep(toolCallID: callID, tool: "move_items", summary: "Move a.txt", input: input, mutating: true,
                               state: .started, startedAt: .now)]
        store.save(task)
        store.saveConversation([.user("Tidy"), AIMessage(role: .assistant, toolCalls: [AIToolCall(id: callID, name: "move_items", input: input)])],
                               for: task.id)

        // A fresh engine (as after a restart) sees the task as interrupted.
        let restarted = AgentEngine(store: store, gate: box.engine.gate, log: box.engine.log, memory: box.engine.memory,
                                    workspace: box.engine.workspace, paths: box.engine.paths,
                                    makeProvider: { box.provider }, currentBudget: { TaskBudget(maxToolCalls: 50, maxTokens: 1_000_000) })
        #expect(restarted.task(task.id)?.status == .interrupted)

        box.provider.steps = [{ request in
            let result = request.messages.last?.toolResults.first
            #expect(result?.toolCallID == callID)
            #expect(result?.content.contains("already completed") == true)
            return try ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Tidied."])(request)
        }]
        restarted.resume(task.id)
        await restarted.waitUntilIdle()
        let final = try #require(restarted.task(task.id))
        #expect(final.status == .completed)
        #expect(final.steps.first?.state == .alreadyDone)
    }

    @Test func transientErrorsAreRetried() async throws {
        var failures = 0
        let box = try AgentSandbox(script: [
            { _ in failures += 1; throw AIError.http(status: 529, body: "overloaded") },
            plan,
            ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "ok"]),
        ])
        let task = try await box.run("Say hi")
        #expect(failures == 1)
        #expect(task.status == .completed)
    }

    @Test func persistentNetworkFailureInterruptsAndCanResume() async throws {
        let down: ScriptedProvider.Step = { _ in throw AIError.network("offline") }
        let box = try AgentSandbox(script: [down, down, down, down])
        let task = try await box.run("Say hi")
        #expect(task.status == .interrupted)
        #expect(task.statusDetail?.contains("offline") == true)
        box.provider.steps = [plan, ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "ok"])]
        box.engine.resume(task.id)
        await box.engine.waitUntilIdle()
        #expect(box.engine.task(task.id)?.status == .completed)
    }

    @Test func badCredentialsPauseWithoutRetrying() async throws {
        let box = try AgentSandbox(script: [{ _ in throw AIError.http(status: 401, body: "invalid x-api-key") }])
        let task = try await box.run("Say hi")
        #expect(task.status == .paused)
        #expect(box.provider.requests.count == 1)
    }

    @Test func budgetPausesTaskAndResumeExtendsIt() async throws {
        let box = try AgentSandbox(script: [
            plan,
            ScriptedProvider.call("list_folder", ["path": "~/Documents/Bimo"]),
        ], budget: TaskBudget(maxToolCalls: 2, maxTokens: 1_000_000))
        let task = try await box.run("Look around")
        #expect(task.status == .paused)
        #expect(task.statusDetail?.contains("limit") == true)
        box.provider.steps = [ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "ok"])]
        box.engine.resume(task.id)
        await box.engine.waitUntilIdle()
        #expect(box.engine.task(task.id)?.status == .completed)
    }

    @Test func queueRunsTasksOneAtATime() async throws {
        let box = try AgentSandbox(script: [
            plan, ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "one"]),
            plan, ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "two"]),
        ])
        let first = try box.engine.submit("First")
        let second = try box.engine.submit("Second")
        #expect(box.engine.task(second.id)?.status == .queued)
        await box.engine.waitUntilIdle()
        #expect(box.engine.task(first.id)?.status == .completed)
        #expect(box.engine.task(second.id)?.status == .completed)
        #expect(first.outputFolder != second.outputFolder)
        #expect(box.engine.task(first.id)!.report!.summary == "one")
    }

    @Test func stopsAfterRepeatedReplyWithoutTools() async throws {
        let talk: ScriptedProvider.Step = { _ in
            AIResponse(message: AIMessage(role: .assistant, text: "All done!"), stopReason: .endTurn, usage: AIUsage())
        }
        let box = try AgentSandbox(script: [talk, talk, talk])
        let task = try await box.run("Do something")
        #expect(task.status == .partial)
        #expect(task.report?.engineNotes.isEmpty == false)
    }

    @Test func unknownToolsAndBadInputAreReportedToTheModel() async throws {
        let box = try AgentSandbox(script: [
            ScriptedProvider.call("format_disk", [:]),
            { request in
                #expect(request.messages.last?.toolResults.first?.content.contains("Unknown tool") == true)
                return try ScriptedProvider.call("create_document", ["path": "a.docx", "format": "docx", "title": "T", "blocks": [["type": "heading"]]])(request)
            },
            { request in
                #expect(request.messages.last?.toolResults.first?.content.contains("needs 'text'") == true)
                return try ScriptedProvider.call("finish_task", ["outcome": "failed", "summary": "x"])(request)
            },
        ])
        let task = try await box.run("Test")
        #expect(task.status == .failed)
    }
}
