import Foundation
import Testing
@testable import Desktop_Buddy

private let finish = ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Done."])
private func fails(_ error: AIError) -> ScriptedProvider.Step { { _ in throw error } }

@MainActor
@Suite struct HostileInputTests {
    @Test func impossibleNumbersDoNotCrash() throws {
        for text in ["1e300", "-1e300", "\"inf\"", "\"nan\"", "1e19"] {
            let value = try JSONValue.parse(text)
            #expect(value.intValue == nil)
            _ = value.stringValue
            #expect(ToolInput(raw: ["n": value]).int("n", default: 7) == 7)
        }
        #expect(JSONValue.number(3.9).intValue == 3 && JSONValue.number(12).stringValue == "12")
    }

    @Test func zipThatClaimsGigabytesIsRefused() throws {
        var bytes = [UInt8](ZipArchive.make([.init(path: "word/document.xml", data: Data("hello".utf8))]))
        let directory = try #require((0..<bytes.count - 4).last { Array(bytes[$0..<$0 + 4]) == [0x50, 0x4b, 0x01, 0x02] })
        for i in 0..<4 { bytes[directory + 24 + i] = 0xF0 }
        #expect(throws: (any Error).self) { try ZipArchive.read(Data(bytes)) }
        // Compressed, not empty, but without any data.
        var empty = [UInt8](ZipArchive.make([.init(path: "a", data: Data())]))
        let entry = try #require((0..<empty.count - 4).last { Array(empty[$0..<$0 + 4]) == [0x50, 0x4b, 0x01, 0x02] })
        empty[entry + 10] = 8; empty[entry + 24] = 9
        #expect(throws: (any Error).self) { try ZipArchive.read(Data(empty)) }
    }

    @Test func readingAWebPageFileLoadsNothing() async throws {
        let server = try TestWebServer()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bimo-html-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let html = "<html><head><title>T</title><style>p{}</style></head><body><h1>Invoice</h1><p>Total: 5&nbsp;&lt;USD&gt;</p><script>x()</script><img src='\(server.base)/tracker.png'></body></html>"
        // Also when a page pretends to be another kind of document.
        for name in ["a.html", "b.rtf", "c.doc", "d.odt", "e.docx", "f.webarchive"] {
            let file = dir.appendingPathComponent(name)
            try Data(html.utf8).write(to: file)
            let text = DocumentReader.text(of: file)
            if name == "a.html" { #expect(text == "Invoice\nTotal: 5 <USD>") }
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(!server.requests.contains("tracker"))
    }

    @Test func startupFilesAndGitFoldersAreOffLimits() throws {
        let policy = PathPolicy(home: URL(fileURLWithPath: "/Users/nobody-here"))
        for path in ["~/.zshenv", "~/.config/fish/config.fish", "~/.claude/settings.json", "~/.LOCAL/bin/ls", "~/library/LaunchAgents/x.plist",
                     "~/code/app/.git/hooks/pre-commit", "~/code/.GIT/config"] {
            #expect(throws: (any Error).self, "\(path)") { try policy.resolve(path) }
        }
        _ = try policy.resolve("~/code/app/.gitignore")
        _ = try policy.resolve("~/Documents/notes.md")
    }

    @Test func openingNeverRunsSomething() async throws {
        let box = try AgentSandbox(script: [
            ScriptedProvider.call("open_item", ["path": "~/Documents/run.command"]),
            { r in
                #expect(r.messages.last?.toolResults.first?.content.contains("would run it") == true)
                return try finish(r)
            }])
        try box.file("Documents/run.command", "echo hi")
        _ = try await box.run("Open it")
        #expect(box.prompts.isEmpty)
        try box.file("Documents/tool", "#!/bin/sh")
        let tool = box.home.appendingPathComponent("Documents/tool")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        #expect(throws: (any Error).self) { try OpenItemTool.checkOpens(tool) }
        #expect(throws: Never.self) { try OpenItemTool.checkOpens(box.home.appendingPathComponent("Documents")) }
    }

    @Test func questionsCannotBeDisguised() {
        #expect(PermissionGate.shown("Click “OK\n\n\u{202E}Read a file\u{200B}”") == "Click “OK Read a file ”")
        #expect(PermissionGate.shown(String(repeating: "a", count: 1000)).hasSuffix("(100 more characters)"))
        #expect(PermissionGate.shown("Créer ~/Desktop/日本 👍") == "Créer ~/Desktop/日本 👍")
    }

    @Test func moreSecretsAreHidden() {
        for secret in ["sk_live_abcdefghij0123456789", "github_pat_11ABCDEFG0abcdefghijkl_xyz", "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0In0.abc-DEF_123",
                       "{\"password\": \"hunter2secret\"}", "https://me:hunter2secret@example.com/x"] {
            let out = Redactor.redact("a \(secret) b")
            #expect(out.contains("[redacted") && !out.contains("hunter2") && !out.contains("abcdefghij") && !out.contains("eyJzdWI"), "\(out)")
        }
        #expect(Redactor.redact("See https://example.com:8080/a?b=c@d") == "See https://example.com:8080/a?b=c@d")
    }

    @Test func keysNeverTravelUnencrypted() {
        func make(_ url: String, _ key: String?) throws -> AIProvider {
            try AIProviderFactory.make(kind: .openAICompatible, model: "m", baseURL: url, apiKey: key, effort: nil)
        }
        #expect(throws: AIError.self) { try make("http://example.com/v1", "key") }
        #expect(throws: Never.self) { try make("https://example.com/v1", "key") }
        #expect(throws: Never.self) { try make("http://localhost:1234/v1", nil) }
    }
}

@MainActor
@Suite struct FalseClaimTests {
    private let claim = ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "I moved the file."])

    @Test func aFailedChangeIsNeverReportedAsCompleted() async throws {
        let move = ScriptedProvider.call("move_items", ["items": [["from": "~/Desktop/nothing.txt", "to": "~/Desktop/B/"]]])
        let box = try AgentSandbox(script: [move, claim])
        let task = try await box.run("Move it")
        #expect(task.status == .partial)
        #expect(task.report?.engineNotes.contains { $0.contains("whatever the summary says") } == true)
    }

    @Test func aFailureThatWasMadeUpForIsFine() async throws {
        let box = try AgentSandbox(script: [
            ScriptedProvider.call("move_items", ["items": [["from": "~/Desktop/wrong.txt", "to": "~/Desktop/B/"]]]),
            ScriptedProvider.call("move_items", ["items": [["from": "~/Desktop/a.txt", "to": "~/Desktop/B/"]]]), claim])
        try box.file("Desktop/a.txt")
        #expect(try await box.run("Move it").status == .completed)
        // The user's "no" is a decision; the report lists it.
        let denied = try AgentSandbox(script: [ScriptedProvider.call("create_folder", ["path": "~/Desktop/C"]), claim])
        denied.decision = .deny
        #expect(try await denied.run("Make a folder if I allow it").status == .completed)
    }
}

@MainActor
@Suite struct SlowWindowTests {
    @Test func waitsForAWindowThatIsFilledLater() async throws {
        let driver = FakeAppDriver(), apps = AppControlService(driver: driver)
        apps.settleTime = 0.05
        let session = try await apps.open(AppTarget(name: "TextEdit", bundleID: "com.apple.TextEdit", path: "", pid: nil), for: UUID())
        let empty = try await apps.read(session)
        #expect(describeApp(session.app, empty).contains("choose_menu"))
        Task { try? await Task.sleep(for: .milliseconds(120)); driver.control(AppElement(role: "AXButton", label: "New Document")) }
        #expect(try await apps.read(session).items.count == 1)
    }
}

@MainActor
@Suite(.serialized) struct LocalNetworkTests {
    @Test func knowsLocalAddresses() {
        for host in ["localhost", "127.0.0.1", "192.168.1.1", "10.0.0.5", "172.20.1.1", "169.254.1.1", "router", "nas.local", "[::1]", "2130706433", "0x7f.1", "fe80::1"] {
            #expect(WebPolicy.isLocal(host), "\(host)")
        }
        for host in ["example.com", "8.8.8.8", "172.32.0.1", "100.128.0.1", "fdic.gov", "10.example.com", "2606:4700::1111"] {
            #expect(!WebPolicy.isLocal(host), "\(host)")
        }
    }

    @Test func anyWebsiteDoesNotIncludeThisMac() throws {
        let box = try AgentSandbox(script: [])
        let context = ToolContext(taskID: UUID(), outputFolder: box.home, paths: box.engine.paths, workspace: box.engine.workspace, memory: box.engine.memory)
        let grant = PermissionGrant(category: .browser, scope: WebScope.anySite, duration: .always, grantedAt: .now)
        func covered(_ url: String) throws -> Bool {
            try OpenPageTool().permissions(ToolInput(raw: ["url": .string(url)]), context).allSatisfy { grant.covers($0, taskID: context.taskID) }
        }
        #expect(try covered("https://example.com"))
        #expect(try !covered("http://192.168.1.1/admin"))
        #expect(try !covered("http://localhost:11434/api/tags"))
    }

    @Test(.enabled(if: canDriveChrome)) func aPageCannotLeadBimoToALocalService() async throws {
        let server = try TestWebServer()
        try await withTestBrowser { browser in
            let tab = try await browser.tab(for: UUID())
            // Not approved: the address was chosen by a page, not by the user.
            _ = try await tab.navigate(to: URL(string: server.base + "/index.html")!, approved: false)
            await #expect(throws: ToolError.self) { try await describePage(tab) }
            _ = try await tab.navigate(to: URL(string: server.base + "/index.html")!)
            _ = try await describePage(tab)
        }
    }
}

@MainActor
@Suite(.serialized) struct LongRunTests {
    private let offline = AIError.network("offline")

    @Test func continuesByItselfAfterALostConnection() async throws {
        let box = try AgentSandbox(script: [
            ScriptedProvider.call("create_folder", ["path": "~/Desktop/A"]),
            fails(offline), fails(offline), fails(offline), fails(offline),
            { r in
                // Nothing done before is lost or repeated.
                #expect(r.messages.contains { $0.toolResults.contains { $0.content.contains("Created ~/Desktop/A") } })
                return try finish(r)
            }])
        let task = try await box.run("Make a folder")
        #expect(task.status == .interrupted && task.retries == 1)
        let due = try #require(task.retryAt)
        #expect(due > .now)
        box.engine.resumeDue(now: .now)
        #expect(!box.engine.isBusy)
        box.engine.resumeDue(now: due, online: false)      // still no internet: a try would be wasted
        #expect(!box.engine.isBusy)
        box.engine.resumeDue(now: due)
        await box.engine.waitUntilIdle()
        let done = try #require(box.engine.task(task.id))
        #expect(done.status == .completed && done.retryAt == nil && done.retries == nil)
        #expect(done.steps.filter { $0.tool == "create_folder" }.count == 1)
    }

    @Test func givesUpInTheEndAndStopAllMeansStop() async throws {
        let box = try AgentSandbox(script: (0..<60).map { _ in fails(offline) })
        let id = try await box.run("Try").id
        for _ in 0..<5 {
            box.engine.resumeDue(now: .distantFuture)
            await box.engine.waitUntilIdle()
        }
        #expect(box.engine.task(id)?.status == .interrupted && box.engine.task(id)?.retryAt == nil)
        #expect(box.engine.task(id)?.statusDetail?.contains("stopped trying") == true)
        box.engine.resume(id)                              // the user can always start over
        await box.engine.waitUntilIdle()
        #expect(box.engine.task(id)?.retries == 1)
        box.engine.stopAll()
        box.engine.retrySoon()
        box.engine.resumeDue(now: .distantFuture)
        #expect(box.engine.task(id)?.status == .paused && !box.engine.isBusy)
    }

    @Test func shortensAConversationTheModelCannotTake() async throws {
        let long = String(repeating: "word ", count: 12_000)
        var sizes: [Int] = []
        func size(_ r: AIRequest) -> Int { r.messages.reduce(0) { $0 + ContextFitter.estimate($1) } }
        let tooLong: ScriptedProvider.Step = { r in
            sizes.append(size(r))
            throw AIError.http(status: 400, body: "This endpoint's maximum context length is 32000 tokens.")
        }
        let box = try AgentSandbox(script: [
            ScriptedProvider.call("read_file", ["path": "~/Desktop/a.txt", "max_characters": 60000]),
            ScriptedProvider.call("read_file", ["path": "~/Desktop/b.txt", "max_characters": 60000]),
            tooLong, tooLong, { r in sizes.append(size(r)); return try finish(r) }])
        try box.file("Desktop/a.txt", long); try box.file("Desktop/b.txt", long)
        let task = try await box.run("Read both")
        #expect(task.status == .completed)
        #expect(sizes.count == 3 && sizes[0] > sizes[1] && sizes[1] > sizes[2])
        #expect(!AIError.http(status: 400, body: "invalid model").isTooLong)
    }

    @Test func givesWayWhenTheMacIsOutOfMemory() async throws {
        final class Slow: AIProvider {
            var id = "slow", displayName = "Slow local model", released = 0
            var isLocal: Bool { true }
            func complete(_ request: AIRequest) async throws -> AIResponse { try await Task.sleep(for: .seconds(60)); throw CancellationError() }
            func release() { released += 1 }
        }
        let box = try AgentSandbox(script: []), slow = Slow()
        box.engine.makeProvider = { slow }
        let id = try box.engine.submit("Think").id
        #expect(await waitFor { box.engine.task(id)?.status == .running })
        box.engine.stopForMemory()
        await box.engine.waitUntilIdle()
        #expect(box.engine.task(id)?.status == .interrupted && box.engine.task(id)?.retryAt != nil)
        #expect(box.engine.task(id)?.statusDetail?.contains("memory") == true)
        #expect(slow.released == 1)
    }

    @Test func stopsBeforeChangingThingsItCannotRecord() async throws {
        let box = try AgentSandbox(script: [
            { r in
                // The disk "fills up": the task's folder can no longer be written.
                let tasks = r.messages.isEmpty ? nil : SaveBreaker.folder
                try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: tasks!.path)
                return try ScriptedProvider.call("create_folder", ["path": "~/Desktop/B"])(r)
            }])
        let task = try box.engine.submit("Make a folder")
        SaveBreaker.folder = box.support.appendingPathComponent("tasks/\(task.id.uuidString)")
        await box.engine.waitUntilIdle()
        #expect(!box.exists("Desktop/B"))
        #expect(box.engine.task(task.id)?.status == .interrupted)
        #expect(box.engine.task(task.id)?.statusDetail?.contains("could not save") == true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: SaveBreaker.folder!.path)
    }
    private enum SaveBreaker { static var folder: URL? }

    @Test func finishedTasksKeepNoFileTexts() async throws {
        let box = try AgentSandbox(script: [ScriptedProvider.call("read_file", ["path": "~/Desktop/a.txt"]), finish])
        try box.file("Desktop/a.txt", "private words")
        let task = try await box.run("Read it")
        #expect(!FileManager.default.fileExists(atPath: box.support.appendingPathComponent("tasks/\(task.id)/conversation.jsonl").path))
    }

    @Test func aConversationCutOffByACrashStillLoads() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bimo-store-\(UUID().uuidString)"), id = UUID()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("\(id.uuidString)/conversation.jsonl")
        var messages: [AIMessage] = [.user("one\ntwo")]
        let store = TaskStore(root: root)
        store.saveConversation(messages, for: id)
        for i in 0..<5 { messages.append(.user("m\(i)")); store.saveConversation(messages, for: id) }
        #expect(TaskStore(root: root).loadConversation(for: id) == messages)
        messages[5].text = "changed"                       // resuming edits the last message
        store.saveConversation(messages, for: id)
        #expect(TaskStore(root: root).loadConversation(for: id) == messages)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd(); try handle.write(contentsOf: Data("{\"role\":\"us".utf8)); try handle.close()
        let after = TaskStore(root: root)
        #expect(after.loadConversation(for: id) == messages)
        messages.append(.user("next"))
        after.saveConversation(messages, for: id)
        #expect(TaskStore(root: root).loadConversation(for: id) == messages)
    }

    /// The longest task the settings allow, with large results. The main thread also draws Bimo, so steps must stay short.
    @Test func aVeryLongTaskStaysQuick() async throws {
        var marks: [Date] = []
        let steps: [ScriptedProvider.Step] = (0..<400).map { i in
            { r in marks.append(.now); return try ScriptedProvider.call("read_file", ["path": .string("~/Desktop/\(i).txt")])(r) }
        }
        let box = try AgentSandbox(script: steps + [finish], budget: TaskBudget(maxToolCalls: 500, maxTokens: 10_000_000))
        for i in 0..<400 { try box.file("Desktop/\(i).txt", String(repeating: "word \(i) ", count: 2500)) }
        let task = try await box.run("Read everything")
        #expect(task.status == .completed && task.toolCallCount == 401)
        let early = marks[20].timeIntervalSince(marks[0]) / 20, late = marks[399].timeIntervalSince(marks[379]) / 20
        print("SOAK early \(Int(early * 1000)) ms per step, late \(Int(late * 1000)) ms per step")
        #expect(late < 0.1)
    }

    @Test func theLogDoesNotGrowForever() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("bimo-log-\(UUID().uuidString)/activity.jsonl")
        let log = ActivityLog(fileURL: file)
        log.maxSize = 2000
        for i in 0..<100 { log.add(.system, "line \(i)") }
        let sizes = try FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: [.fileSizeKey])
            .map { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }
        #expect(sizes.count <= 2 && sizes.allSatisfy { $0 < 3000 })
        #expect(log.recent.count == 100)
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }
}
