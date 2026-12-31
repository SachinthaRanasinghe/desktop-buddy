import Foundation
import Observation

/// Which kind of AI backend Agent mode talks to.
enum AIProviderKind: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Free: a model running on this Mac through Ollama. The default.
    case ollama
    case anthropic
    case openAICompatible

    var id: String { rawValue }
    var title: String {
        switch self {
        case .ollama: "Free: local model on this Mac (Ollama)"
        case .anthropic: "Anthropic API"
        case .openAICompatible: "OpenAI-compatible API"
        }
    }
    var defaultModel: String {
        switch self {
        case .ollama: OllamaClient.recommendedModel
        case .anthropic: "claude-opus-5-5"
        case .openAICompatible: ""
        }
    }
    var defaultBaseURL: String {
        switch self {
        case .ollama: OllamaClient.defaultBaseURL
        case .anthropic: "https://api.anthropic.com"
        case .openAICompatible: "https://openrouter.ai/api/v1"
        }
    }
    var needsKey: Bool { self != .ollama }
    /// Keychain account name. Each provider kind keeps its own key.
    var keychainAccount: String { "ai-key.\(rawValue)" }
}

/// Agent mode preferences. Stored apart from the companion's settings and read only when needed:
/// with Agent mode off, nothing here causes any network, file or permission activity.
@Observable
final class AgentSettings {
    @ObservationIgnored private let defaults: UserDefaults

    var enabled: Bool { didSet { defaults.set(enabled, forKey: "agent.enabled") } }
    var providerKind: AIProviderKind { didSet { defaults.set(providerKind.rawValue, forKey: "agent.provider") } }
    var model: String { didSet { defaults.set(model, forKey: "agent.model.\(providerKind.rawValue)") } }
    var baseURL: String { didSet { defaults.set(baseURL, forKey: "agent.baseURL.\(providerKind.rawValue)") } }
    /// Anthropic only: reasoning effort (low, medium, high, xhigh, max).
    var effort: String { didSet { defaults.set(effort, forKey: "agent.effort") } }
    /// Most tool calls one task may make before it pauses and asks to continue.
    var maxToolCalls: Int { didSet { defaults.set(maxToolCalls, forKey: "agent.maxToolCalls") } }
    /// Most AI tokens (input + output) one task may use before it pauses.
    var maxTokens: Int { didSet { defaults.set(maxTokens, forKey: "agent.maxTokens") } }
    /// Short progress lines in the speech bubble.
    var speakProgress: Bool { didSet { defaults.set(speakProgress, forKey: "agent.speakProgress") } }
    /// macOS notifications for schedule news and questions from scheduled tasks.
    var notifications: Bool { didSet { defaults.set(notifications, forKey: "agent.notifications") } }
    /// Lets Bimo use the web through its own Chrome profile.
    var webEnabled: Bool { didSet { defaults.set(webEnabled, forKey: "agent.webEnabled") } }
    /// Lets Bimo hand software work to the user's Claude Code.
    var codingEnabled: Bool { didSet { defaults.set(codingEnabled, forKey: "agent.codingEnabled") } }
    /// Lets Bimo look at and operate other apps (macOS Accessibility must be allowed too).
    var appsEnabled: Bool { didSet { defaults.set(appsEnabled, forKey: "agent.appsEnabled") } }
    /// Lets paired iPhones give tasks and answer questions.
    var remoteEnabled: Bool { didSet { defaults.set(remoteEnabled, forKey: "agent.remoteEnabled") } }
    /// Lets paired iPhones browse and fetch files.
    /// Keeps the Mac awake for the iPhone while it is plugged in.
    var remoteAwake: Bool { didSet { defaults.set(remoteAwake, forKey: "agent.remoteAwake") } }
    var remoteFiles: Bool { didSet { defaults.set(remoteFiles, forKey: "agent.remoteFiles") } }
    /// The ntfy topic for alerts on the iPhone; nil when they are off.
    var alertTopic: String? { didSet { defaults.set(alertTopic, forKey: "agent.alertTopic") } }
    /// Shows Bimo's browser window while it works (otherwise Chrome runs without a window).
    var browserShowsWindow: Bool { didSet { defaults.set(browserShowsWindow, forKey: "agent.browserShowsWindow") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: "agent.enabled")
        let kind = AIProviderKind(rawValue: defaults.string(forKey: "agent.provider") ?? "") ?? .ollama
        providerKind = kind
        model = defaults.string(forKey: "agent.model.\(kind.rawValue)") ?? kind.defaultModel
        baseURL = defaults.string(forKey: "agent.baseURL.\(kind.rawValue)") ?? kind.defaultBaseURL
        effort = defaults.string(forKey: "agent.effort") ?? "high"
        maxToolCalls = defaults.object(forKey: "agent.maxToolCalls") as? Int ?? 80
        maxTokens = defaults.object(forKey: "agent.maxTokens") as? Int ?? 1_500_000
        speakProgress = defaults.object(forKey: "agent.speakProgress") as? Bool ?? true
        notifications = defaults.bool(forKey: "agent.notifications")
        webEnabled = defaults.object(forKey: "agent.webEnabled") as? Bool ?? true
        codingEnabled = defaults.object(forKey: "agent.codingEnabled") as? Bool ?? true
        appsEnabled = defaults.object(forKey: "agent.appsEnabled") as? Bool ?? true
        remoteEnabled = defaults.bool(forKey: "agent.remoteEnabled")
        remoteAwake = defaults.bool(forKey: "agent.remoteAwake")
        remoteFiles = defaults.object(forKey: "agent.remoteFiles") as? Bool ?? true
        alertTopic = defaults.string(forKey: "agent.alertTopic")
        browserShowsWindow = defaults.object(forKey: "agent.browserShowsWindow") as? Bool ?? true
    }

    /// Switches provider kind and loads that kind's saved model and URL.
    func selectProvider(_ kind: AIProviderKind) {
        providerKind = kind
        model = defaults.string(forKey: "agent.model.\(kind.rawValue)") ?? kind.defaultModel
        baseURL = defaults.string(forKey: "agent.baseURL.\(kind.rawValue)") ?? kind.defaultBaseURL
    }

    var apiKey: String? { Keychain.read(account: providerKind.keychainAccount) }

    func saveAPIKey(_ key: String) -> Bool {
        Keychain.save(key.trimmingCharacters(in: .whitespacesAndNewlines), account: providerKind.keychainAccount)
    }

    var budget: TaskBudget { TaskBudget(maxToolCalls: maxToolCalls, maxTokens: maxTokens) }

    /// Builds the configured provider, or explains what is missing.
    func makeProvider(apiKeyOverride: String? = nil) throws -> AIProvider {
        try AIProviderFactory.make(kind: providerKind, model: model, baseURL: baseURL,
                                   apiKey: apiKeyOverride ?? apiKey, effort: effort)
    }
}

enum AIProviderFactory {
    static func make(kind: AIProviderKind, model: String, baseURL: String, apiKey: String?,
                     effort: String?) throws -> AIProvider {
        let model = model.trimmingCharacters(in: .whitespaces)
        guard !model.isEmpty else { throw AIError.notConfigured("choose a model") }
        guard let url = URL(string: baseURL.trimmingCharacters(in: .whitespaces)), url.scheme != nil else {
            throw AIError.notConfigured("the base URL is not valid")
        }
        let isLocal = ["localhost", "127.0.0.1", "::1"].contains(url.host() ?? "")
        // Over plain http anyone on the network could read the key and everything Bimo sends.
        if url.scheme?.lowercased() != "https", !isLocal, kind != .ollama {
            throw AIError.notConfigured("the base URL must start with https://")
        }
        switch kind {
        case .ollama:
            return OllamaProvider(model: model, baseURL: url)
        case .anthropic:
            guard let apiKey, !apiKey.isEmpty else { throw AIError.notConfigured("add an Anthropic API key") }
            return AnthropicProvider(apiKey: apiKey, model: model, effort: effort, baseURL: url)
        case .openAICompatible:
            // Local servers (Ollama, LM Studio) need no key.
            guard isLocal || !(apiKey ?? "").isEmpty else { throw AIError.notConfigured("add an API key") }
            return OpenAICompatibleProvider(apiKey: apiKey, model: model, baseURL: url)
        }
    }
}

/// Limits for one task. When reached, the task pauses (it does not fail) and can be continued.
struct TaskBudget: Codable, Equatable, Sendable {
    var maxToolCalls: Int
    var maxTokens: Int
}
