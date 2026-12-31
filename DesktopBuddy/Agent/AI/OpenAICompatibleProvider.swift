import Foundation

/// Any service that speaks the OpenAI Chat Completions format with function calling:
/// OpenAI, OpenRouter, Ollama, LM Studio and others. The base URL decides which.
final class OpenAICompatibleProvider: AIProvider {
    let model: String
    private let apiKey: String?
    private let baseURL: URL
    private let session: URLSession

    init(apiKey: String?, model: String, baseURL: URL, session: URLSession = .shared) {
        self.apiKey = apiKey
        self.model = model
        self.baseURL = baseURL
        self.session = session
    }

    var id: String { "openai-compatible:\(baseURL.host() ?? "local"):\(model)" }
    var displayName: String { "\(baseURL.host() ?? "local") · \(model)" }

    func complete(_ request: AIRequest) async throws -> AIResponse {
        var headers: [String: String] = [:]
        if let apiKey, !apiKey.isEmpty { headers["Authorization"] = "Bearer \(apiKey)" }
        let json = try await AIHTTP.post(baseURL.appendingPathComponent("chat/completions"),
                                         headers: headers, body: requestBody(for: request), session: session)
        return try Self.parse(json, providerID: id)
    }

    // MARK: Encoding

    func requestBody(for request: AIRequest) -> JSONValue {
        var messages: [JSONValue] = [["role": "system", "content": .string(request.system)]]
        for message in request.messages { messages.append(contentsOf: encode(message)) }
        var body: [String: JSONValue] = ["model": .string(model), "messages": .array(messages)]
        // OpenAI's own API renamed the limit; other services still use the old name.
        let limitKey = baseURL.host() == "api.openai.com" ? "max_completion_tokens" : "max_tokens"
        body[limitKey] = .number(Double(request.maxOutputTokens))
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map {
                ["type": "function",
                 "function": ["name": .string($0.name), "description": .string($0.description), "parameters": $0.inputSchema]]
            })
        }
        return .object(body)
    }

    private func encode(_ message: AIMessage) -> [JSONValue] {
        switch message.role {
        case .user:
            var out: [JSONValue] = message.toolResults.map {
                ["role": "tool", "tool_call_id": .string($0.toolCallID),
                 "content": .string($0.isError ? "ERROR: \($0.content)" : $0.content)]
            }
            if let text = message.text, !text.isEmpty { out.append(["role": "user", "content": .string(text)]) }
            return out
        case .assistant:
            var entry: [String: JSONValue] = ["role": "assistant", "content": message.text.map { .string($0) } ?? .null]
            if !message.toolCalls.isEmpty {
                let extras = message.providerID == id ? message.providerData : nil
                entry["tool_calls"] = .array(message.toolCalls.map {
                    var call: [String: JSONValue] = ["id": .string($0.id), "type": "function",
                                                     "function": ["name": .string($0.name), "arguments": .string($0.input.jsonString)]]
                    call["extra_content"] = extras?[$0.id]
                    return .object(call)
                })
            }
            return [.object(entry)]
        }
    }

    // MARK: Decoding

    static func parse(_ json: JSONValue, providerID: String) throws -> AIResponse {
        if let error = json["error"], error != .null {
            throw AIError.http(status: error["code"]?.intValue ?? 0, body: error["message"]?.stringValue ?? error.jsonString)
        }
        guard let choice = json["choices"]?.arrayValue?.first, let message = choice["message"] else {
            throw AIError.decoding("missing choices")
        }
        var calls: [AIToolCall] = []
        // Gemini signs its tool calls and refuses the next request when the signature does not come back.
        var extras: [String: JSONValue] = [:]
        for (index, call) in (message["tool_calls"]?.arrayValue ?? []).enumerated() {
            guard let name = call["function"]?["name"]?.stringValue else { continue }
            let raw = call["function"]?["arguments"]?.stringValue ?? "{}"
            let input: JSONValue
            if let parsed = try? JSONValue.parse(raw.isEmpty ? "{}" : raw) {
                input = parsed
            } else {
                input = ["_invalid_json": .string(String(raw.prefix(500)))]
            }
            let id = call["id"]?.stringValue ?? "call_\(index)"
            if let extra = call["extra_content"], extra != .null { extras[id] = extra }
            calls.append(AIToolCall(id: id, name: name, input: input))
        }
        let text = message["content"]?.stringValue
        let stop: AIStopReason = switch choice["finish_reason"]?.stringValue {
        case "tool_calls", "function_call": .toolUse
        case "length": .maxTokens
        case "content_filter": .refusal
        case "stop", nil: calls.isEmpty ? .endTurn : .toolUse
        case let other: .other(other ?? "unknown")
        }
        let usage = AIUsage(inputTokens: json["usage"]?["prompt_tokens"]?.intValue ?? 0,
                            outputTokens: json["usage"]?["completion_tokens"]?.intValue ?? 0)
        let msg = AIMessage(role: .assistant, text: (text?.isEmpty ?? true) ? nil : text, toolCalls: calls,
                            providerID: providerID, providerData: extras.isEmpty ? nil : .object(extras))
        return AIResponse(message: msg, stopReason: stop, usage: usage)
    }
}
