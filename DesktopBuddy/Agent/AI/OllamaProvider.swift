import Foundation

/// A model running on this Mac through Ollama's own chat API (free, private, no key).
///
/// The native API is used instead of Ollama's OpenAI-compatible one because it lets each request set
/// the context window (`num_ctx`); otherwise long agent conversations would be cut off silently.
final class OllamaProvider: AIProvider {
    let model: String
    let baseURL: URL
    /// Context window in tokens, sized so the model fits in this Mac's memory.
    let contextTokens: Int
    /// Let "thinking" models reason before answering. Off is much faster on small Macs.
    let think: Bool
    private let session: URLSession

    init(model: String, baseURL: URL, contextTokens: Int = OllamaProvider.recommendedContext(), think: Bool = false,
         session: URLSession = .shared) {
        self.model = model
        self.baseURL = baseURL
        self.contextTokens = contextTokens
        self.think = think
        self.session = session
    }

    var id: String { "ollama:\(model)" }
    var displayName: String { "Ollama on this Mac · \(model)" }
    var contextLimit: Int? { contextTokens }
    var isLocal: Bool { true }

    /// Takes the model out of memory. On Macs with 16 GB or less it would otherwise keep about 4 GB for 20 more minutes.
    func release() {
        guard ProcessInfo.processInfo.physicalMemory <= 17_179_869_184 else { return }
        let url = baseURL.appendingPathComponent("api/generate"), body: JSONValue = ["model": .string(model), "keep_alive": 0], session = session
        Task { _ = try? await AIHTTP.post(url, headers: [:], body: body, timeout: 30, session: session) }
    }

    /// Longest reply allowed; tool calls are short, documents are written in parts if needed.
    static let replyTokens = 3072

    /// 16K tokens on 8 GB Macs, 32K on 16 GB, 64K above.
    static func recommendedContext(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Int {
        let gb = memory / 1_073_741_824
        // On 8 GB Macs Ollama's MLX engine ran out of GPU memory on prompts of about 12K tokens (7.4K worked,
        // measured 2026-12-21 with qwen3.5:4b). 12K keeps each prompt under about 8K after the reply reserve.
        return gb <= 8 ? 12_288 : (gb <= 16 ? 32_768 : 65_536)
    }

    func complete(_ request: AIRequest) async throws -> AIResponse {
        let json: JSONValue
        do {
            // Local models can take a while on the first request (loading into memory).
            json = try await AIHTTP.post(baseURL.appendingPathComponent("api/chat"), headers: [:],
                                         body: requestBody(for: request), timeout: 900, session: session)
        } catch AIError.network {
            throw AIError.network("Ollama is not running on this Mac. Open the Ollama app, then resume the task.")
        } catch AIError.http(let status, let body) where body.localizedCaseInsensitiveContains("insufficient memory")
                    || body.localizedCaseInsensitiveContains("out of memory") {
            throw AIError.http(status: status == 0 ? 503 : status, body: "Your Mac ran out of memory for the local AI model. Close some apps (or Bimo's browser window) and resume the task, or choose a smaller model in Settings.")
        } catch AIError.http(let status, let body) where status == 404 {
            throw AIError.http(status: 404, body: "The model “\(model)” is not downloaded yet. Download it in Settings, Agent (\(Self.errorText(body))).")
        }
        return try Self.parse(json, providerID: id)
    }

    // MARK: Encoding

    func requestBody(for request: AIRequest) -> JSONValue {
        var messages: [JSONValue] = [["role": "system", "content": .string(request.system)]]
        var toolNames: [String: String] = [:]
        for message in request.messages {
            for call in message.toolCalls { toolNames[call.id] = call.name }
            messages.append(contentsOf: encode(message, toolNames: toolNames))
        }
        var body: [String: JSONValue] = [
            "model": .string(model), "messages": .array(messages), "stream": false, "keep_alive": "20m",
            "options": ["num_ctx": .number(Double(contextTokens)),
                        "num_predict": .number(Double(min(request.maxOutputTokens, Self.replyTokens))),
                        "temperature": .number(0.2)],
        ]
        body["think"] = .bool(think)
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map {
                ["type": "function",
                 "function": ["name": .string($0.name), "description": .string($0.description), "parameters": $0.inputSchema]]
            })
        }
        return .object(body)
    }

    private func encode(_ message: AIMessage, toolNames: [String: String]) -> [JSONValue] {
        switch message.role {
        case .user:
            var out: [JSONValue] = message.toolResults.map {
                ["role": "tool", "tool_name": .string(toolNames[$0.toolCallID] ?? ""),
                 "content": .string($0.isError ? "ERROR: \($0.content)" : $0.content)]
            }
            if let text = message.text, !text.isEmpty { out.append(["role": "user", "content": .string(text)]) }
            return out
        case .assistant:
            var entry: [String: JSONValue] = ["role": "assistant", "content": .string(message.text ?? "")]
            if !message.toolCalls.isEmpty {
                entry["tool_calls"] = .array(message.toolCalls.map {
                    ["function": ["name": .string($0.name), "arguments": $0.input]]
                })
            }
            return [.object(entry)]
        }
    }

    // MARK: Decoding

    static func parse(_ json: JSONValue, providerID: String) throws -> AIResponse {
        if let error = json["error"], error != .null {
            throw AIError.http(status: 0, body: errorText(error.stringValue ?? error.jsonString))
        }
        guard let message = json["message"] else { throw AIError.decoding("missing message") }
        var calls: [AIToolCall] = []
        for (index, call) in (message["tool_calls"]?.arrayValue ?? []).enumerated() {
            guard let name = call["function"]?["name"]?.stringValue else { continue }
            var input = call["function"]?["arguments"] ?? [:]
            // Some models send the arguments as a JSON string.
            if let raw = input.stringValue {
                input = (try? JSONValue.parse(raw.isEmpty ? "{}" : raw)) ?? ["_invalid_json": .string(String(raw.prefix(500)))]
            }
            if input.objectValue == nil { input = ["_invalid_json": .string(input.jsonString)] }
            let id = call["id"]?.stringValue ?? "call_\(UUID().uuidString.prefix(8))_\(index)"
            calls.append(AIToolCall(id: id, name: name, input: input))
        }
        let text = message["content"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let stop: AIStopReason = switch json["done_reason"]?.stringValue {
        case "length": .maxTokens
        default: calls.isEmpty ? .endTurn : .toolUse
        }
        let usage = AIUsage(inputTokens: json["prompt_eval_count"]?.intValue ?? 0, outputTokens: json["eval_count"]?.intValue ?? 0)
        let msg = AIMessage(role: .assistant, text: (text?.isEmpty ?? true) ? nil : text, toolCalls: calls,
                            providerID: providerID, providerData: nil)
        return AIResponse(message: msg, stopReason: stop, usage: usage)
    }

    static func errorText(_ body: String) -> String {
        (try? JSONValue.parse(body))?["error"]?.stringValue ?? body
    }
}

/// Talks to the local Ollama service for setup: is it running, which models are installed, download one.
enum OllamaClient {
    static let defaultBaseURL = "http://localhost:11434"
    /// Small, tool-capable model that fits in 8 GB of memory next to Chrome and macOS.
    static let recommendedModel = "qwen3.5:4b"
    static let recommendedSize = "4 GB"

    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: "/Applications/Ollama.app")
            || FileManager.default.fileExists(atPath: "/opt/homebrew/bin/ollama")
            || FileManager.default.fileExists(atPath: "/usr/local/bin/ollama")
    }

    static func installedModels(baseURL: String = defaultBaseURL) async -> [String]? {
        guard let url = URL(string: baseURL)?.appendingPathComponent("api/tags") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, let json = try? JSONValue.parse(data) else { return nil }
        return (json["models"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }.sorted()
    }

    /// Downloads a model, reporting progress from 0 to 1. Throws if Ollama is not running or the name is unknown.
    static func pull(_ model: String, baseURL: String = defaultBaseURL, progress: @escaping (Double, String) -> Void) async throws {
        guard let url = URL(string: baseURL)?.appendingPathComponent("api/pull") else { return }
        var request = URLRequest(url: url, timeoutInterval: 7200)
        request.httpMethod = "POST"
        request.httpBody = Data(JSONValue.object(["model": .string(model), "stream": true]).jsonString.utf8)
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw AIError.http(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: "Ollama could not start the download.")
        }
        for try await line in bytes.lines {
            guard let event = try? JSONValue.parse(line) else { continue }
            if let error = event["error"]?.stringValue { throw AIError.http(status: 0, body: error) }
            let status = event["status"]?.stringValue ?? ""
            if let total = event["total"]?.doubleValue, total > 0, let done = event["completed"]?.doubleValue {
                progress(done / total, status)
            } else {
                progress(status == "success" ? 1 : 0, status)
            }
        }
    }
}
