import Foundation

// Provider-neutral conversation types. The agent engine only ever sees these;
// each provider adapter translates them to and from its own wire format.

/// A tool the model may call.
struct AIToolSpec: Equatable, Sendable {
    var name: String
    var description: String
    var inputSchema: JSONValue

    /// The same tool with only the first sentence of its description, for models with a small memory.
    /// The input schema (and its field descriptions, which carry the formats) is kept whole.
    var compact: AIToolSpec {
        var copy = self
        if let end = description.range(of: ". ") { copy.description = String(description[..<end.lowerBound]) + "." }
        return copy
    }
}

/// A call the model asked for.
struct AIToolCall: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var input: JSONValue
}

/// What a tool returned, sent back to the model.
struct AIToolResult: Codable, Equatable, Sendable {
    var toolCallID: String
    var content: String
    var isError: Bool
}

struct AIMessage: Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable { case user, assistant }

    var role: Role
    var text: String?
    var toolCalls: [AIToolCall] = []
    var toolResults: [AIToolResult] = []
    /// The provider's own copy of this assistant turn (for example, thinking blocks that must be
    /// sent back unchanged). Only reused when `providerID` matches the provider in use.
    var providerID: String?
    var providerData: JSONValue?

    static func user(_ text: String) -> AIMessage { AIMessage(role: .user, text: text) }
}

struct AIRequest: Sendable {
    var system: String
    var messages: [AIMessage]
    var tools: [AIToolSpec]
    var maxOutputTokens: Int = 16_000
}

enum AIStopReason: Equatable, Sendable {
    case endTurn, toolUse, maxTokens, refusal, other(String)
}

struct AIUsage: Codable, Equatable, Sendable {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var total: Int { inputTokens + outputTokens }

    static func + (a: AIUsage, b: AIUsage) -> AIUsage {
        AIUsage(inputTokens: a.inputTokens + b.inputTokens, outputTokens: a.outputTokens + b.outputTokens)
    }
}

struct AIResponse: Sendable {
    var message: AIMessage
    var stopReason: AIStopReason
    var usage: AIUsage
}

enum AIError: Error, Equatable, LocalizedError {
    case notConfigured(String)
    case http(status: Int, body: String)
    case network(String)
    case decoding(String)
    /// No answer within the time allowed.
    case timedOut(String)
    /// This Mac has too little free memory for the local model right now.
    case lowMemory(String)

    /// The conversation is longer than the model can read. Services say this in their own words.
    var isTooLong: Bool {
        guard case .http(let status, let body) = self, [0, 400, 413, 422].contains(status) else { return false }
        return status == 413 || body.range(of: #"context.{0,20}(length|window|size|limit)|too long|too many (input )?tokens|maximum.{0,40}tokens|token limit|reduce the length|exceeds?.{0,30}context"#,
                                           options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Worth retrying later (rate limits, overloaded servers, dropped connections).
    var isTransient: Bool {
        switch self {
        case .http(let status, _): status == 408 || status == 409 || status == 429 || status >= 500
        case .network, .timedOut, .lowMemory: true
        default: false
        }
    }

    /// A service's "too many requests" answer. `reset` is when it says to come back, if it does.
    /// Refused requests can count against the limit too, so asking again early only makes it worse.
    var rateLimit: (daily: Bool, reset: Date?)? {
        guard case .http(429, let body) = self else { return nil }
        func number(_ pattern: String) -> Double? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
                  let range = Range(match.range(at: 1), in: body) else { return nil }
            return Double(body[range])
        }
        let daily = body.range(of: #"per[-_ ]?day|daily"#, options: [.regularExpression, .caseInsensitive]) != nil
        // OpenRouter: a time in milliseconds. Google and Groq: "retryDelay": "23s", "try again in 7.5s".
        let reset = number(#"X-RateLimit-Reset"\s*:\s*"?(\d{13})\b"#).map { Date(timeIntervalSince1970: $0 / 1000) }
            ?? (daily ? nil : number(#"(?:retryDelay"\s*:\s*"|(?:retry|try again) in )(\d+(?:\.\d+)?)s"#).map { Date.now.addingTimeInterval($0) })
        return (daily, reset)
    }

    /// A local model that just used up its time would only use it up again.
    var isTimeout: Bool { if case .timedOut = self { true } else { false } }

    var errorDescription: String? {
        switch self {
        case .notConfigured(let what): "The AI provider is not set up: \(what)"
        case .http(429, _) where rateLimit?.daily == true:
            "Today's free requests for this AI model are used up. Wait for the daily reset, or choose another model or provider in Settings, Agent."
        case .http(429, _): "The AI service is limiting how fast Bimo may ask."
        case .http(let status, let body): "The AI provider answered with HTTP \(status): \(body.prefix(300))"
        case .network(let message): "Network problem: \(message)"
        case .decoding(let message): "Could not read the AI provider's answer: \(message)"
        case .timedOut(let message), .lowMemory(let message): message
        }
    }
}

/// One AI backend. Implementations hold their own credentials and model choice.
protocol AIProvider: AnyObject {
    /// Stable identifier, e.g. "anthropic:claude-opus-5-5". Used to decide whether stored
    /// provider payloads can be replayed.
    var id: String { get }
    var displayName: String { get }
    /// Context window in tokens when it is small enough that the engine should trim old results (local models).
    var contextLimit: Int? { get }
    func complete(_ request: AIRequest) async throws -> AIResponse
    /// Runs on this Mac: needs no internet, but its memory.
    var isLocal: Bool { get }
    /// Called before a task starts. May return a lighter provider, or throw when this one cannot work well right now.
    func readyForWork() async throws -> AIProvider
    /// Nothing left to do for now: give back what the model holds.
    func release()
}

extension AIProvider {
    var contextLimit: Int? { nil }
    var isLocal: Bool { false }
    func readyForWork() async throws -> AIProvider { self }
    func release() {}
}

/// Shared HTTP helper for provider adapters.
enum AIHTTP {
    static func post(_ url: URL, headers: [String: String], body: JSONValue,
                     timeout: TimeInterval = 600, session: URLSession = .shared) async throws -> JSONValue {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.httpBody = Data(body.jsonString.utf8)

        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where error.code == .timedOut {
            throw AIError.timedOut("The AI took too long to answer.")
        } catch {
            throw AIError.network(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw AIError.http(status: status, body: Redactor.redact(String(decoding: data, as: UTF8.self)))
        }
        do {
            return try JSONValue.parse(data)
        } catch {
            throw AIError.decoding(error.localizedDescription)
        }
    }
}
