import AppKit
import Foundation
import PDFKit
import Testing
@testable import Desktop_Buddy

private func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("bimo-unit-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private let sampleDoc = DocContent(title: "Invoice Summary", subtitle: "December 2026", blocks: [
    .init(kind: .heading, text: "Overview", level: 1),
    .init(kind: .paragraph, text: "Three invoices were **found** & filed <safely>."),
    .init(kind: .bullets, items: ["Acme Corp", "Globex"]),
    .init(kind: .numbered, items: ["First step", "Second step"]),
    .init(kind: .table, columns: ["File", "Amount"], rows: [["inv-1.pdf", "120.50"], ["inv-2.pdf", "88"]]),
    .init(kind: .quote, text: "Keep receipts."),
    .init(kind: .divider),
])

@Suite struct PathPolicyTests {
    let policy = PathPolicy(home: URL(fileURLWithPath: "/Users/test"))

    @Test func resolvesHomeRelativeAndTaskRelativePaths() throws {
        #expect(try policy.resolve("~/Downloads/a.pdf").path == "/Users/test/Downloads/a.pdf")
        #expect(try policy.resolve("report.docx", relativeTo: URL(fileURLWithPath: "/Users/test/Documents/Bimo/Tasks/x")).path
                == "/Users/test/Documents/Bimo/Tasks/x/report.docx")
        #expect(try policy.resolve("~/Downloads/../Desktop").path == "/Users/test/Desktop")
    }

    @Test func blocksOutsideHomeAndSecrets() {
        for bad in ["/etc/hosts", "~/../other/file", "~/Library/Keychains/x", "~/.ssh/id_rsa", "~/.aws/credentials",
                    "~/project/.env", "~/project/.env.local", "~/certs/server.pem", "~/Applications/X.app", ""] {
            #expect(throws: (any Error).self, "\(bad) should be blocked") { try policy.resolve(bad) }
        }
        #expect(throws: Never.self) { try policy.resolve("~/Documents/environment-notes.txt") }
    }

    @Test func displayUsesTilde() {
        #expect(policy.display(URL(fileURLWithPath: "/Users/test/Downloads/a.pdf")) == "~/Downloads/a.pdf")
        #expect(policy.display(URL(fileURLWithPath: "/Users/test")) == "~")
    }
}

@Suite struct PermissionTests {
    let task = UUID()

    @Test func folderGrantCoversSubfoldersOnly() {
        let grant = PermissionGrant(category: .fileWrite, scope: "/Users/t/Downloads", duration: .always, grantedAt: .now)
        #expect(grant.covers(PermissionRequest(category: .fileWrite, scope: "/Users/t/Downloads/Invoices", action: ""), taskID: task))
        #expect(!grant.covers(PermissionRequest(category: .fileWrite, scope: "/Users/t/DownloadsOld", action: ""), taskID: task))
        #expect(!grant.covers(PermissionRequest(category: .fileRead, scope: "/Users/t/Downloads", action: ""), taskID: task))
    }

    @Test func hardGatesAreNeverCovered() {
        let grant = PermissionGrant(category: .fileDelete, scope: "/", duration: .always, grantedAt: .now)
        #expect(!grant.covers(PermissionRequest(category: .fileDelete, scope: "/Users/t", action: ""), taskID: task))
        let store = PermissionGrantStore(fileURL: nil, builtIn: [])
        store.add(PermissionRequest(category: .externalCommunication, scope: "/", action: ""), duration: .always, taskID: task)
        #expect(store.grants.isEmpty)
    }

    @Test func taskGrantsEndWithTheirTaskAndDoNotPersist() throws {
        let dir = try tempDir()
        let file = dir.appendingPathComponent("grants.json")
        let store = PermissionGrantStore(fileURL: file, builtIn: [])
        let request = PermissionRequest(category: .fileRead, scope: "/Users/t/Desktop", action: "")
        store.add(request, duration: .thisTask, taskID: task)
        store.add(PermissionRequest(category: .fileRead, scope: "/Users/t/Documents", action: ""), duration: .always, taskID: task)
        #expect(store.isCovered(request, taskID: task))
        #expect(!store.isCovered(request, taskID: UUID()))
        store.endTask(task)
        #expect(!store.isCovered(request, taskID: task))
        let reloaded = PermissionGrantStore(fileURL: file, builtIn: [])
        #expect(reloaded.grants.count == 1 && reloaded.grants[0].scope == "/Users/t/Documents")
    }
}

@Suite struct RedactorTests {
    @Test func hidesSecretsButKeepsOrdinaryText() {
        let text = "key sk-ant-api03-abcdefghijklmnop and password: hunter2 and ghp_abcdefghijklmnopqrstuvwxyz0123 card 4111 1111 1111 1111"
        let out = Redactor.redact(text)
        #expect(!out.contains("abcdefghijklmnop") && !out.contains("hunter2") && !out.contains("ghp_") && !out.contains("4111 1111"))
        #expect(Redactor.redact("Invoice 20261214093000.pdf, 3 files, 1.2 MB") == "Invoice 20261214093000.pdf, 3 files, 1.2 MB")
    }
}

@Suite struct DocumentFormatTests {
    @Test func zipRoundTrip() throws {
        let entries = [ZipArchive.Entry(path: "a.txt", data: Data("hello".utf8)),
                       ZipArchive.Entry(path: "dir/b.xml", data: Data("<x>ü</x>".utf8))]
        #expect(try ZipArchive.read(ZipArchive.make(entries)) == entries)
        #expect(ZipArchive.crc32(Data("123456789".utf8)) == 0xCBF43926)
        #expect(throws: (any Error).self) { try ZipArchive.read(Data("not a zip at all, definitely not".utf8)) }
    }

    @Test func readsZipFilesMadeByOtherTools() throws {
        // A deflate-compressed archive written by macOS's own zip tool.
        let dir = try tempDir()
        try Data(String(repeating: "compress me ", count: 200).utf8).write(to: dir.appendingPathComponent("t.txt"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = dir
        process.arguments = ["-q", "out.zip", "t.txt"]
        try process.run(); process.waitUntilExit()
        let entries = try ZipArchive.read(Data(contentsOf: dir.appendingPathComponent("out.zip")))
        #expect(String(decoding: entries[0].data, as: UTF8.self).hasPrefix("compress me compress me"))
    }

    @Test func docxOpensAndContainsEverything() throws {
        let url = try tempDir().appendingPathComponent("doc.docx")
        try DocxWriter.make(sampleDoc).write(to: url)
        let check = DocumentReader.check(document: url, expecting: sampleDoc)
        #expect(check.ok, "\(check.note)")
        // AppKit's independent Word importer sees the table text and the escaped characters.
        let opened = try NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
                                            documentAttributes: nil).string
        #expect(opened.contains("inv-2.pdf") && opened.contains("& filed <safely>"))
    }

    @Test func pdfHasPagesAndText() throws {
        let url = try tempDir().appendingPathComponent("doc.pdf")
        var long = sampleDoc
        long.blocks += (1...80).map { .init(kind: .paragraph, text: "Paragraph number \($0) with enough words to wrap across the line.") }
        try RichDocumentWriter.writePDF(long, to: url)
        let pdf = try #require(PDFDocument(url: url))
        #expect(pdf.pageCount >= 2)
        #expect(DocumentReader.check(document: url, expecting: long).ok)
    }

    @Test func markdownAndHTML() throws {
        let md = RichDocumentWriter.markdown(sampleDoc)
        #expect(md.contains("# Invoice Summary") && md.contains("| File | Amount |") && md.contains("1. First step"))
        let html = RichDocumentWriter.html(sampleDoc)
        #expect(html.contains("<strong>found</strong>") && html.contains("&amp; filed &lt;safely&gt;"))
    }

    @Test func xlsxAndCSVReadBack() throws {
        let dir = try tempDir()
        let sheets = [SheetContent(name: "Jobs/2026", columns: ["Company", "Salary", "Zip"], rows: [["Acme", "120000", "02139"], ["Globex, Inc", "", "x"]]),
                      SheetContent(name: "Jobs/2026", columns: ["A"], rows: [])]
        let xlsx = dir.appendingPathComponent("a.xlsx")
        try SpreadsheetWriter.xlsx(sheets).write(to: xlsx)
        #expect(DocumentReader.check(spreadsheet: xlsx, expecting: sheets).ok)
        let text = try #require(DocumentReader.text(of: xlsx))
        #expect(text.contains("Globex, Inc") && text.contains("02139"))
        #expect(SpreadsheetWriter.uniqueSheetNames(["Jobs/2026", "Jobs/2026"]) == ["Jobs2026", "Jobs2026 2"])
        #expect(SpreadsheetWriter.isNumber("120000") && !SpreadsheetWriter.isNumber("02139") && !SpreadsheetWriter.isNumber("1e5x"))

        let csv = dir.appendingPathComponent("a.csv")
        try SpreadsheetWriter.csv(sheets[0]).write(to: csv)
        #expect(DocumentReader.check(spreadsheet: csv, expecting: [sheets[0]]).ok)
        #expect(SpreadsheetWriter.parseCSV("a,\"b,\"\"c\"\"\"\r\n\"multi\nline\",d\r\n") == [["a", "b,\"c\""], ["multi\nline", "d"]])
    }

    @Test func checkCatchesWrongContent() throws {
        let url = try tempDir().appendingPathComponent("doc.docx")
        try DocxWriter.make(DocContent(title: "Other", subtitle: nil, blocks: [])).write(to: url)
        #expect(!DocumentReader.check(document: url, expecting: sampleDoc).ok)
        #expect(!DocumentReader.check(document: url.appendingPathExtension("missing"), expecting: sampleDoc).ok)
    }
}

@Suite struct ProviderFormatTests {
    let request = AIRequest(system: "sys", messages: [
        .user("hi"),
        AIMessage(role: .assistant, text: "ok", toolCalls: [AIToolCall(id: "t1", name: "list_folder", input: ["path": "~"])]),
        AIMessage(role: .user, text: "note", toolResults: [AIToolResult(toolCallID: "t1", content: "a.txt", isError: false)]),
    ], tools: [AIToolSpec(name: "list_folder", description: "d", inputSchema: Schema.object([:], required: []))])

    @Test func anthropicRequestShape() {
        let provider = AnthropicProvider(apiKey: "k", model: "claude-opus-5-5")
        let body = provider.requestBody(for: request)
        #expect(body["model"] == "claude-opus-5-5")
        #expect(body["system"] == "sys")
        #expect(body["fallbacks"] == "default")
        #expect(body["output_config"]?["effort"] == "high")
        let messages = body["messages"]?.arrayValue ?? []
        #expect(messages.count == 3)
        #expect(messages[1]["content"]?.arrayValue?[1]["type"] == "tool_use")
        let userBlocks = messages[2]["content"]?.arrayValue ?? []
        #expect(userBlocks.first?["type"] == "tool_result" && userBlocks.first?["tool_use_id"] == "t1")
        #expect(userBlocks.last?["type"] == "text")
        #expect(body["tools"]?.arrayValue?.first?["input_schema"] != nil)
    }

    @Test func anthropicReplaysItsOwnBlocksAndParsesResponses() throws {
        let raw: JSONValue = [
            "content": [["type": "thinking", "thinking": "", "signature": "sig"],
                        ["type": "text", "text": "Let me look."],
                        ["type": "tool_use", "id": "toolu_1", "name": "list_folder", "input": ["path": "~/Downloads"]]],
            "stop_reason": "tool_use", "usage": ["input_tokens": 10, "output_tokens": 5],
        ]
        let provider = AnthropicProvider(apiKey: "k", model: "claude-opus-5-5")
        let response = try AnthropicProvider.parse(raw, providerID: provider.id)
        #expect(response.stopReason == .toolUse)
        #expect(response.message.toolCalls == [AIToolCall(id: "toolu_1", name: "list_folder", input: ["path": "~/Downloads"])])
        #expect(response.usage == AIUsage(inputTokens: 10, outputTokens: 5))
        // The thinking block is sent back unchanged to the same provider...
        let replay = provider.requestBody(for: AIRequest(system: "", messages: [.user("x"), response.message], tools: []))
        #expect(replay["messages"]?.arrayValue?[1]["content"]?.arrayValue?.first?["type"] == "thinking")
        // ...but not to a different model.
        let other = AnthropicProvider(apiKey: "k", model: "claude-sonnet-5-5")
        let rebuilt = other.requestBody(for: AIRequest(system: "", messages: [.user("x"), response.message], tools: []))
        #expect(rebuilt["messages"]?.arrayValue?[1]["content"]?.arrayValue?.first?["type"] == "text")
    }

    @Test func openAICompatibleShapeAndParsing() throws {
        let provider = OpenAICompatibleProvider(apiKey: "k", model: "some/model", baseURL: URL(string: "https://openrouter.ai/api/v1")!)
        let body = provider.requestBody(for: request)
        let messages = body["messages"]?.arrayValue ?? []
        #expect(messages.map { $0["role"]?.stringValue ?? "" } == ["system", "user", "assistant", "tool", "user"])
        #expect(messages[2]["tool_calls"]?.arrayValue?.first?["function"]?["arguments"] == "{\"path\":\"~\"}")
        #expect(body["max_tokens"] != nil)

        let raw: JSONValue = ["choices": [["message": ["content": nil, "tool_calls": [
            ["id": "c1", "type": "function", "function": ["name": "read_file", "arguments": "{\"path\":\"a.txt\"}"]],
            ["id": "c2", "type": "function", "function": ["name": "read_file", "arguments": "{broken"]],
        ]], "finish_reason": "tool_calls"]], "usage": ["prompt_tokens": 7, "completion_tokens": 3]]
        let response = try OpenAICompatibleProvider.parse(raw, providerID: provider.id)
        #expect(response.stopReason == .toolUse)
        #expect(response.message.toolCalls[0].input == ["path": "a.txt"])
        #expect(response.message.toolCalls[1].input["_invalid_json"] != nil)
        #expect(throws: AIError.self) { try OpenAICompatibleProvider.parse(["error": ["message": "bad key", "code": 401]], providerID: "x") }
    }

    @Test func factoryExplainsMissingSetup() {
        #expect(throws: AIError.notConfigured("add an Anthropic API key")) {
            try AIProviderFactory.make(kind: .anthropic, model: "claude-opus-5-5", baseURL: "https://api.anthropic.com", apiKey: nil, effort: nil)
        }
        #expect(throws: Never.self) {
            try AIProviderFactory.make(kind: .openAICompatible, model: "llama3", baseURL: "http://localhost:11434/v1", apiKey: nil, effort: nil)
        }
    }

    @Test func transientErrors() {
        #expect(AIError.http(status: 429, body: "").isTransient)
        #expect(AIError.http(status: 529, body: "").isTransient)
        #expect(!AIError.http(status: 401, body: "").isTransient)
        #expect(AIError.network("x").isTransient)
    }
}

@Suite struct AgentMemoryTests {
    @Test func dedupesByKeyAndRecallsByWords() throws {
        let file = try tempDir().appendingPathComponent("memory.json")
        let memory = AgentMemory(fileURL: file)
        let first = memory.remember(kind: .researchItem, title: "iOS Engineer at Acme", body: "Remote, Swift",
                                    key: "https://jobs.example.com/123?utm_source=x")
        guard case .added = first else { Issue.record("expected added"); return }
        let again = memory.remember(kind: .researchItem, title: "iOS Engineer", body: "dup", key: "https://JOBS.example.com/123/")
        guard case .duplicate = again else { Issue.record("expected duplicate"); return }
        #expect(memory.knows(key: "https://jobs.example.com/123", kind: .researchItem))
        memory.remember(kind: .fact, title: "Preferred city", body: "The user lives in Dubai")
        #expect(memory.recall("jobs in dubai").first?.title == "Preferred city")
        #expect(AgentMemory(fileURL: file).items.count == 2)
    }
}

@Suite struct AgentStoreTests {
    @Test func runningTasksComeBackInterrupted() throws {
        let store = TaskStore(root: try tempDir())
        var task = AgentTask(request: "r", title: "t", createdAt: .now, updatedAt: .now, status: .running,
                             outputFolder: "/tmp/x", budget: TaskBudget(maxToolCalls: 1, maxTokens: 1))
        store.save(task)
        task.id = UUID(); task.status = .completed
        store.save(task)
        let loaded = store.loadAll()
        #expect(loaded.count == 2)
        #expect(loaded.filter { $0.status == .interrupted }.count == 1)
    }

    @Test func titlesAndFolderNames() {
        #expect(AgentTask.makeTitle(from: "Bimo, organize my Downloads folder") == "Organize my Downloads folder")
        #expect(AgentWorkspace.safeName("Report: Q4/2026") == "Report- Q4-2026")
        #expect(JSONValue.number(3).jsonString == "3")
    }
}
