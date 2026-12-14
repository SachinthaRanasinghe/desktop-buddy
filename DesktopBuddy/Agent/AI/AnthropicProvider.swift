import Foundation

/// Claude through the Anthropic Messages API (raw HTTP: there is no official Swift SDK).
final class AnthropicProvider: AIProvider {
    let model: String
    let effort: String?
    private let apiKey: String
    private let baseURL: URL
    private let session: URLSession

    /// Models that accept the server-side refusal fallback (`fallbacks: "default"`).
    private static let fallbackModels: Set<String> = [
        "claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5",
    ]

    init(apiKey: String, model: String, effort: String? = "high",
         baseURL: URL = URL(string: "https://api.anthropic.com")!, session: URLSession = .shared) {
        self.apiKey = apiKey
        self.model = model
        self.effort = effort
        self.baseURL = baseURL
        self.session = session
    }

    var id: String { "anthropic:\(model)" }
    var displayName: String { "Anthropic · \(model)" }

    func complete(_ request: AIRequest) async throws -> AIResponse {
        var headers = ["x-api-key": apiKey, "anthropic-version": "2026-10-21"]
        let body = requestBody(for: request)
        if body["fallbacks"] != nil { headers["anthropic-beta"] = "server-side-fallback-2026-07-01" }
        let json = try await AIHTTP.post(baseURL.appendingPathComponent("v1/messages"),
                                         headers: headers, body: body, session: session)
        return try Self.parse(json, providerID: id)
    }

    // MARK: Encoding

    func requestBody(for request: AIRequest) -> JSONValue {
        var body: [String: JSONValue] = [
            "model": .string(model),
            "max_tokens": .number(Double(request.maxOutputTokens)),
            "system": .string(request.system),
            "messages": .array(request.messages.map(encode)),
        ]
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map {
                ["name": .string($0.name), "description": .string($0.description), "input_schema": $0.inputSchema]
            })
        }
        if let effort { body["output_config"] = ["effort": .string(effort)] }
        if Self.fallbackModels.contains(model) { body["fallbacks"] = "default" }
        return .object(body)
    }

    private func encode(_ message: AIMessage) -> JSONValue {
        var blocks: [JSONValue] = []
        switch message.role {
        case .user:
            for result in message.toolResults {
                blocks.append(["type": "tool_result", "tool_use_id": .string(result.toolCallID),
                               "content": .string(result.content), "is_error": .bool(result.isError)])
            }
            if let text = message.text, !text.isEmpty { blocks.append(["type": "text", "text": .string(text)]) }
        case .assistant:
            // Replay our own payload unchanged (keeps thinking blocks valid).
            if message.providerID == id, let raw = message.providerData {
                return ["role": "assistant", "content": raw]
            }
            if let text = message.text, !text.isEmpty { blocks.append(["type": "text", "text": .string(text)]) }
            for call in message.toolCalls {
                blocks.append(["type": "tool_use", "id": .string(call.id), "name": .string(call.name), "input": call.input])
            }
        }
        if blocks.isEmpty { blocks.append(["type": "text", "text": "(empty)"]) }
        return ["role": .string(message.role.rawValue), "content": .array(blocks)]
    }

    // MARK: Decoding

    static func parse(_ json: JSONValue, providerID: String) throws -> AIResponse {
        guard let content = json["content"]?.arrayValue else {
            throw AIError.decoding("missing content")
        }
        var texts: [String] = []
        var calls: [AIToolCall] = []
        for block in content {
            switch block["type"]?.stringValue {
            case "text": if let text = block["text"]?.stringValue { texts.append(text) }
            case "tool_use":
                guard let id = block["id"]?.stringValue, let name = block["name"]?.stringValue else { continue }
                calls.append(AIToolCall(id: id, name: name, input: block["input"] ?? [:]))
            default: break // thinking, fallback markers: kept in providerData only
            }
        }
        let stop: AIStopReason = switch json["stop_reason"]?.stringValue {
        case "end_turn", "stop_sequence": .endTurn
        case "tool_use": .toolUse
        case "max_tokens": .maxTokens
        case "refusal": .refusal
        case let other: .other(other ?? "unknown")
        }
        let usage = AIUsage(inputTokens: json["usage"]?["input_tokens"]?.intValue ?? 0,
                            outputTokens: json["usage"]?["output_tokens"]?.intValue ?? 0)
        let text = texts.joined(separator: "\n")
        let message = AIMessage(role: .assistant, text: text.isEmpty ? nil : text, toolCalls: calls,
                                providerID: providerID, providerData: .array(content))
        return AIResponse(message: message, stopReason: stop, usage: usage)
    }
}
