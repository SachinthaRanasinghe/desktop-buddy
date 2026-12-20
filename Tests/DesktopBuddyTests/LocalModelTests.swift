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
        #expect(OllamaProvider.recommendedContext(memory: 8 * 1_073_741_824) == 16_384)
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
