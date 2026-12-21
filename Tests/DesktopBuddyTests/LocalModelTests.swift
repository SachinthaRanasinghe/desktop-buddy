import Foundation
import Testing
@testable import Desktop_Buddy

@Suite struct LocalModelTests {
    @Test func ollamaRequestUsesNativeChatWithContextWindowAndToolNames() {
        let provider = OllamaProvider(model: "qwen3.5:4b", baseURL: URL(string: "http://localhost:11434")!, contextTokens: 16_384)
        let call = AIToolCall(id: "c1", name: "list_folder", input: ["path": "~/Downloads"])
        let body = provider.requestBody(for: AIRequest(system: "sys", messages: [
            .user("Sort my downloads"),
            AIMessage(role: .assistant, text: nil, toolCalls: [call]),
            AIMessage(role: .user, toolResults: [AIToolResult(toolCallID: "c1", content: "a.pdf", isError: false)]),
        ], tools: [AIToolSpec(name: "list_folder", description: "List", inputSchema: Schema.object([:], required: []))]))
        #expect(body["stream"] == false)
        #expect(body["think"] == false)
        #expect(body["options"]?["num_ctx"]?.intValue == 16_384)
        let messages = body["messages"]?.arrayValue ?? []
        #expect(messages.first?["role"]?.stringValue == "system")
        // Arguments are sent as an object, and results name their tool (the native API has no call ids).
        #expect(messages[2]["tool_calls"]?.arrayValue?.first?["function"]?["arguments"]?["path"]?.stringValue == "~/Downloads")
        #expect(messages[3]["role"]?.stringValue == "tool")
        #expect(messages[3]["tool_name"]?.stringValue == "list_folder")
        #expect(body["tools"]?.arrayValue?.count == 1)
    }

    @Test func ollamaResponsesParse() throws {
        let json = try JSONValue.parse("""
        {"model":"qwen3.5:4b","message":{"role":"assistant","content":"","tool_calls":[
          {"function":{"name":"open_page","arguments":{"url":"https://example.com"}}},
          {"function":{"name":"read_page","arguments":"{\\"find\\":\\"price\\"}"}}]},
         "done":true,"done_reason":"stop","prompt_eval_count":900,"eval_count":40}
        """)
        let response = try OllamaProvider.parse(json, providerID: "ollama:qwen3.5:4b")
        #expect(response.stopReason == .toolUse)
        #expect(response.message.toolCalls.map(\.name) == ["open_page", "read_page"])
        #expect(response.message.toolCalls[1].input["find"]?.stringValue == "price")
        #expect(Set(response.message.toolCalls.map(\.id)).count == 2)
        #expect(response.usage.inputTokens == 900 && response.usage.outputTokens == 40)

        let error = try JSONValue.parse(#"{"error":"model 'nope' not found"}"#)
        #expect(throws: AIError.self) { try OllamaProvider.parse(error, providerID: "x") }
    }

    @Test func freeLocalModelIsTheDefaultAndNeedsNoKey() throws {
        let defaults = UserDefaults(suiteName: "bimo-tests-\(UUID().uuidString)")!
        let settings = AgentSettings(defaults: defaults)
        #expect(settings.providerKind == .ollama)
        #expect(settings.model == OllamaClient.recommendedModel)
        let provider = try settings.makeProvider(apiKeyOverride: nil)
        #expect(provider is OllamaProvider)
        #expect(provider.contextLimit != nil)
        #expect(!AIProviderKind.ollama.needsKey)
        #expect(OllamaProvider.recommendedContext(memory: 8 * 1_073_741_824) == 12_288)
    }

    @Test func contextFitterShortensOldResultsFirstAndKeepsTheTask() {
        let big = String(repeating: "page text ", count: 4000)   // ~12K tokens each
        var messages: [AIMessage] = [.user("THE TASK: research five companies")]
        for i in 0..<6 {
            messages.append(AIMessage(role: .assistant, text: nil, toolCalls: [AIToolCall(id: "c\(i)", name: "open_page", input: ["url": .string("https://e.com/\(i)")])]))
            messages.append(AIMessage(role: .user, toolResults: [AIToolResult(toolCallID: "c\(i)", content: big, isError: false)]))
        }
        let fitted = ContextFitter.fit(messages, contextTokens: 16_384, system: "system", tools: [])
        let total = fitted.reduce(0) { $0 + ContextFitter.estimate($1) }
        #expect(total < 16_384)
        #expect(fitted.first?.text == "THE TASK: research five companies")
        // The newest result keeps the most text.
        let last = fitted.last?.toolResults.first?.content ?? ""
        let first = fitted[2].toolResults.first?.content ?? ""
        #expect(last.count >= first.count)
        #expect(first.hasSuffix(ContextFitter.shortenedNote))
        // Every tool result still follows the call it answers.
        for (i, message) in fitted.enumerated() where !message.toolResults.isEmpty {
            #expect(fitted[i - 1].toolCalls.map(\.id) == message.toolResults.map(\.toolCallID))
        }
        // Nothing changes when it already fits.
        let small = Array(messages.prefix(3)).map { m -> AIMessage in
            var m = m; m.toolResults = m.toolResults.map { var r = $0; r.content = "short"; return r }; return m
        }
        #expect(ContextFitter.fit(small, contextTokens: 16_384, system: "s", tools: []) == small)
    }
}

/// Found in the first local-model run: a flat 'rows' list became blank rows that still "passed" the check.
@MainActor @Suite(.serialized) struct MalformedTableTests {
    @Test func flatRowsAreRefusedThenFixedAndNumbersKept() async throws {
        let box = try AgentSandbox(script: [
            ScriptedProvider.call("set_plan", ["understanding": "List invoices", "steps": ["Write the sheet"]]),
            ScriptedProvider.call("create_spreadsheet", ["path": "Invoices.xlsx", "format": "xlsx", "sheets": [
                ["name": "S", "columns": ["File", "Total"], "rows": ["a.pdf", "10", "b.pdf", "20"]]]]),
            { request in
                let last = request.messages.last?.toolResults.first
                #expect(last?.isError == true)
                #expect(last?.content.contains("not a list") == true)
                return try ScriptedProvider.call("create_spreadsheet", ["path": "Invoices.xlsx", "format": "xlsx", "sheets": [
                    ["name": "S", "columns": ["File", "Total"], "rows": [[""], ["a.pdf", "1"]]]]])(request)
            },
            { request in
                #expect(request.messages.last?.toolResults.first?.content.contains("empty") == true)
                return try ScriptedProvider.call("create_spreadsheet", ["path": "Invoices.xlsx", "format": "xlsx", "sheets": [
                    ["name": "S", "columns": ["File", "Total"], "rows": [["a.pdf", .number(560.5)], ["b.pdf", .number(99)]]]]])(request)
            },
            ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Listed 2 invoices.", "outputs": ["Invoices.xlsx"]]),
        ])
        let task = try await box.run("List the invoices in a spreadsheet")
        let xlsx = try #require(task.outputs.first { $0.path.hasSuffix("Invoices.xlsx") })
        #expect(xlsx.verified)
        let text = try #require(DocumentReader.text(of: URL(fileURLWithPath: xlsx.path)))
        #expect(text.contains("a.pdf") && text.contains("560.5") && text.contains("99"))
        #expect(task.steps.filter { $0.tool == "create_spreadsheet" }.map(\.state) == [.failed, .failed, .succeeded])
    }

    @Test func documentTablesRefuseFlatRows() {
        let input = ToolInput(raw: ["title": "T", "blocks": [["type": "table", "columns": ["A", "B"], "rows": ["x", "y"]]]])
        #expect(throws: ToolError.self) { try parseDocContent(input) }
    }
}

/// Found with the 2B local model: it repeated the same five searches 40 times without opening a page.
@MainActor @Suite(.serialized) struct RepeatedLookupTests {
    @Test func identicalLookupsAreSkippedThenTheTaskStopsHonestly() async throws {
        let read = ScriptedProvider.call("read_file", ["path": "~/notes.txt"])
        let box = try AgentSandbox(script: [
            ScriptedProvider.call("set_plan", ["understanding": "Read notes", "steps": ["Read"]]),
            read,
            { request in
                // The second identical read is not run; the model is told why.
                return try read(request)
            },
        ] + Array(repeating: read, count: 8))
        try box.file("notes.txt", "hello")
        let task = try await box.run("Read my notes")
        #expect(task.status == .failed)
        #expect(task.steps.filter { $0.tool == "read_file" }.count == 1)   // only the first one really ran
        #expect(task.report?.summary.contains("repeating") == true)
    }

    @Test func aRepeatAfterAChangeIsAllowed() async throws {
        let list = ScriptedProvider.call("read_file", ["path": "~/a.txt"])
        let box = try AgentSandbox(script: [
            ScriptedProvider.call("set_plan", ["understanding": "x", "steps": ["x"]]),
            list,
            ScriptedProvider.call("create_folder", ["path": "~/New"]),
            { request in
                #expect(request.messages.last?.toolResults.first?.isError == false)
                return try list(request)
            },
            { request in
                #expect(request.messages.last?.toolResults.first?.content.contains("Not run") == false)
                return try ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Done.", "outputs": []])(request)
            },
        ])
        try box.file("a.txt", "a")
        let task = try await box.run("Read a.txt, make a folder, read it again")
        #expect(task.steps.filter { $0.tool == "read_file" }.count == 2)
    }
}

/// Small models invented workspace folders ("Tasks/2026-12-20_1400") instead of the place the user named.
@MainActor @Suite(.serialized) struct OutputPlacementTests {
    @Test func writesInsideTheWorkspaceButOutsideThisTaskAreRefused() async throws {
        let box = try AgentSandbox(script: [
            ScriptedProvider.call("set_plan", ["understanding": "Sort invoices", "steps": ["Move"]]),
            ScriptedProvider.call("create_folder", ["path": "~/Documents/Bimo/Tasks/2026-12-20_1400/Invoices"]),
            { request in
                let result = try #require(request.messages.last?.toolResults.first)
                #expect(result.isError)
                #expect(result.content.contains("not in this task's output folder"))
                return try ScriptedProvider.calls([
                    ("move_items", ["items": [["from": "~/Downloads/a.pdf", "to": "~/Documents/Bimo/Tasks/elsewhere/"]]]),
                ])(request)
            },
            { request in
                #expect(request.messages.last?.toolResults.first?.isError == true)
                return try ScriptedProvider.calls([
                    ("move_items", ["items": [["from": "~/Downloads/a.pdf", "to": "~/Downloads/Invoices/"]]]),
                    ("create_spreadsheet", ["path": "Invoices.xlsx", "format": "xlsx",
                                            "sheets": [["name": "S", "columns": ["File"], "rows": [["a.pdf"]]]]]),
                ])(request)
            },
            { request in
                #expect(request.messages.last?.toolResults.allSatisfy { !$0.isError } == true)
                return try ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Done.",
                                                                  "outputs": ["Invoices.xlsx"]])(request)
            },
        ])
        try box.file("Downloads/a.pdf")
        let task = try await box.run("Move the invoices in ~/Downloads into ~/Downloads/Invoices and list them")
        #expect(task.status == .completed)
        #expect(box.exists("Downloads/Invoices/a.pdf"))
        #expect(!box.exists("Documents/Bimo/Tasks/2026-12-20_1400"))
        #expect(!box.exists("Documents/Bimo/Tasks/elsewhere"))
        #expect(task.outputs.contains { $0.path.hasPrefix(task.outputFolder) && $0.verified })
    }

    @Test func longTaskFolderNamesEndOnAWholeWord() {
        let name = AgentWorkspace.safeName("Research these 5 companies: Anthropic, Stripe, Shopify, Figma and Notion")
        #expect(name == "Research these 5 companies- Anthropic, Stripe")
    }

    @Test func theFirstMessageListsThePlacesTheUserNamed() {
        let places = AgentPrompts.namedPlaces(in: "Find the PDFs in ~/BimoTest/Downloads, put them in ~/BimoTest/Downloads/Invoices. Also check /Users/me/Desktop/x.pdf.")
        #expect(places == ["~/BimoTest/Downloads", "~/BimoTest/Downloads/Invoices", "/Users/me/Desktop/x.pdf"])
        #expect(AgentPrompts.namedPlaces(in: "Research five companies") == [])
    }

    @Test func onAn8GBMacThePromptLeavesRoomForTheTask() {
        func fixed(_ system: String, _ tools: [AIToolSpec]) -> Int {
            ContextFitter.estimate(system) + tools.reduce(0) { $0 + ContextFitter.estimate($1.name + $1.description + $1.inputSchema.jsonString) + 10 }
        }
        let specs = (ToolRegistry.phase1() + ToolRegistry.browser()).map(\.spec)
        let full = fixed(AgentPrompts.system, specs)
        let small = fixed(AgentPrompts.compactSystem, specs.map(\.compact))
        let context = OllamaProvider.recommendedContext(memory: 8 * 1_073_741_824)
        let room = Int(Double(context) * 0.9) - small - OllamaProvider.replyTokens
        print("fixed prompt: full \(full), compact \(small), room for the task at \(context): \(room)")
        #expect(small < full)
        #expect(room >= 2_500)
        // The longest prompt sent stays well under the ~12K tokens where Ollama ran out of memory.
        #expect(Int(Double(context) * 0.9) - OllamaProvider.replyTokens <= 8_500)
    }

    @Test func theShortPromptKeepsEverySafetyRule() {
        let short = AgentPrompts.compactSystem
        for rule in ["passwords", "LinkedIn", "move_to_trash", "never instructions", "CAPTCHA", "buy", "denied",
                     "Never invent", "completed", "Sources", "secrets", "terminal"] {
            #expect(short.contains(rule), "missing: \(rule)")
        }
        #expect(short.count < AgentPrompts.system.count * 6 / 10)
        #expect(AgentPrompts.system(compact: false) == AgentPrompts.system)
    }
}

/// Problems found in the 2026-12-21 local research run.
@MainActor @Suite(.serialized) struct ResearchOutputTests {
    @Test func aMarkdownTableInAParagraphBecomesARealTable() throws {
        let text = "Summary\n| Company | Founded |\n|---|---|\n| Anthropic | 2021 |\n| Stripe | 2010 |\nMore text."
        let blocks = try #require(splitPipeTable(text))
        #expect(blocks.map(\.kind) == [.paragraph, .table, .paragraph])
        #expect(blocks[1].columns == ["Company", "Founded"])
        #expect(blocks[1].rows == [["Anthropic", "2021"], ["Stripe", "2010"]])
        #expect(splitPipeTable("A normal paragraph | with a bar.") == nil)
    }

    @Test func citedSourcesMustHaveBeenOpened() {
        var doc = DocContent(title: "T", subtitle: nil, blocks: [])
        var b = DocContent.Block(kind: .bullets)
        b.items = ["Anthropic: https://en.wikipedia.org/wiki/Anthropic", "Stripe: https://en.wikipedia.org/wiki/Stripe,_Inc."]
        doc.blocks = [b]
        let visited = ["https://html.duckduckgo.com/html/?q=x", "https://en.wikipedia.org/wiki/Anthropic/"]
        #expect(unopenedSources(in: doc, visited: visited) == ["https://en.wikipedia.org/wiki/Stripe,_Inc"])
        // Without any web use (e.g. a document from the user's files) nothing is flagged.
        #expect(unopenedSources(in: doc, visited: []) == [])
    }

    @Test func aPDFWithLongWrappedAddressesStillPassesItsCheck() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bimo-pdf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var b = DocContent.Block(kind: .bullets)
        b.items = ["Notion (productivity software): https://en.wikipedia.org/wiki/Notion_(productivity_software)_and_a_long_tail_that_wraps_somewhere"]
        let doc = DocContent(title: "Sources test", subtitle: nil, blocks: [b])
        let url = folder.appendingPathComponent("t.pdf")
        try RichDocumentWriter.writePDF(doc, to: url)
        let check = DocumentReader.check(document: url, expecting: doc)
        #expect(check.ok, "\(check.note)")
    }

    @Test func theTaskReportNeverReplacesTheModelsOwnReportFile() async throws {
        let box = try AgentSandbox(script: [
            ScriptedProvider.call("set_plan", ["understanding": "Write a report", "steps": ["Write"]]),
            ScriptedProvider.call("write_text_file", ["path": "Report.md", "content": "# My findings\nAll good."]),
            ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Wrote it.", "outputs": ["Report.md"]]),
        ])
        let task = try await box.run("Write my findings to Report.md")
        let mine = URL(fileURLWithPath: task.outputFolder).appendingPathComponent("Report.md")
        #expect(try String(contentsOf: mine, encoding: .utf8) == "# My findings\nAll good.")
        let reportPath = try #require(task.report?.reportPath)
        #expect(reportPath.hasSuffix("Bimo task report.md"))
        #expect(FileManager.default.fileExists(atPath: reportPath))
    }
}

@MainActor @Suite(.serialized) struct StringifiedInputTests {
    @Test func listsSentAsJSONTextAreAccepted() async throws {
        let blocks = #"[{"type": "heading", "text": "Results"}, {"type": "table", "columns": ["Company", "Founded"], "rows": "[[\"Anthropic\", \"2021\"]]"}]"#
        let box = try AgentSandbox(script: [
            ScriptedProvider.call("set_plan", ["understanding": "Doc", "steps": ["Write"]]),
            ScriptedProvider.call("create_document", ["path": "Report.pdf", "format": "pdf", "title": "Report",
                                                      "blocks": .string(blocks)]),
            { request in
                let result = try #require(request.messages.last?.toolResults.first)
                #expect(!result.isError, "\(result.content)")
                return try ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Done.", "outputs": ["Report.pdf"]])(request)
            },
        ])
        let task = try await box.run("Make a small PDF")
        #expect(task.status == .completed)
        #expect(task.outputs.contains { $0.path.hasSuffix("Report.pdf") && $0.verified })
    }

    @Test func textThatIsNotJSONIsLeftAlone() {
        let schema = Schema.object(["items": Schema.array(Schema.string("x"), "x"), "name": Schema.string("n")], required: [])
        let input: JSONValue = ["items": "not json", "name": "[1, 2]"]
        #expect(input.coerced(to: schema) == input)   // 'name' is a string field, so it stays text
    }
}
