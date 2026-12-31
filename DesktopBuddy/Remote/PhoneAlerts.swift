import Foundation

/// Tells the iPhone that something happened while its app is closed, through ntfy (ntfy.sh), because a free Apple account
/// has no push messages. They pass a server that is not ours, so they never say what a task is about.
final class PhoneAlerts {
    struct Alert: Equatable {
        var text: String
        var task: UUID?
        var urgent = false
    }

    static let server = URL(string: "https://ntfy.sh")!

    private let topic: () -> String?
    /// The app is open on the iPhone and shows everything itself.
    private let isAppOpen: () -> Bool
    private let isWaiting: (UUID) -> Bool
    /// The app has answered since then. Without an answer the iPhone may have lost its signal.
    private let hasAnswered: (Date) -> Bool
    private let log: (String) -> Void
    private let post: (URLRequest) async throws -> Int
    /// Questions answered within this time (at the Mac or in the app) need no alert.
    var questionDelay: Double = 4
    var retryDelay: Double = 10
    var answerTime: Double = 10

    init(topic: @escaping () -> String?, isAppOpen: @escaping () -> Bool, isWaiting: @escaping (UUID) -> Bool, hasAnswered: @escaping (Date) -> Bool = { _ in true }, log: @escaping (String) -> Void = { _ in },
         post: @escaping (URLRequest) async throws -> Int = PhoneAlerts.send) {
        self.topic = topic; self.isAppOpen = isAppOpen; self.isWaiting = isWaiting; self.hasAnswered = hasAnswered; self.log = log; self.post = post
    }

    /// Whoever knows the name can read the alerts, so it cannot be guessed.
    static func newTopic() -> String {
        "bimo-" + Remote.newKey().prefix(18).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    // MARK: What is worth an alert

    static func alert(for event: AgentEvent) -> Alert? {
        switch event {
        case .needsPermission(let task, _): Alert(text: "I need your OK to go on.", task: task.id, urgent: true)
        case .finished(let task):
            switch task.status {
            case .completed: Alert(text: "A task is finished.", task: task.id)
            case .partial: Alert(text: "A task is partly done. Have a look.", task: task.id)
            default: Alert(text: "A task didn't work. Have a look.", task: task.id)
            }
        case .stopped(let task):
            switch task.status {
            case .paused where task.statusDetail?.hasPrefix("Paused by") != true, .interrupted where task.retryAt == nil:
                Alert(text: "A task stopped and needs you.", task: task.id, urgent: true)
            default: nil
            }
        default: nil
        }
    }

    func handle(_ event: AgentEvent) {
        guard topic() != nil, let alert = Self.alert(for: event) else { return }
        let happened = Date.now
        Task {
            if case .needsPermission(_, let prompt) = event {
                try? await Task.sleep(for: .seconds(questionDelay))
                guard isWaiting(prompt.id) else { return }
            }
            if isAppOpen() {
                let end = Date.now.addingTimeInterval(answerTime)
                while !hasAnswered(happened), Date.now < end { try? await Task.sleep(for: .milliseconds(200)) }
                guard !hasAnswered(happened) else { return }
                if case .needsPermission(_, let prompt) = event, !isWaiting(prompt.id) { return }
            }
            _ = await send(alert)
        }
    }

    /// Nil when it worked, otherwise why not.
    func test() async -> String? { await send(Alert(text: "Alerts work. I'll tell you when a task is finished or needs you.")) }

    private func send(_ alert: Alert) async -> String? {
        var problem = "Alerts are turned off."
        for attempt in 0..<3 {
            guard let topic = topic() else { return problem }
            if attempt > 0 { try? await Task.sleep(for: .seconds(retryDelay)) }
            do {
                let code = try await post(Self.request(alert, topic: topic))
                if code == 200 { return nil }
                problem = code == 429 ? "ntfy has a daily limit, and it is used up." : "ntfy answered with error \(code)."
                if code < 500 { break }
            } catch { problem = error.localizedDescription }
        }
        log("An alert could not be sent to the iPhone: \(problem)")
        return problem
    }

    static func request(_ alert: Alert, topic: String) -> URLRequest {
        var body: [String: Any] = ["topic": topic, "title": "Bimo", "message": alert.text, "priority": alert.urgent ? 4 : 3]
        body["click"] = alert.task.map { "bimo://task/\($0.uuidString)" } ?? "bimo://open"
        var request = URLRequest(url: server, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    nonisolated static func send(_ request: URLRequest) async throws -> Int {
        let (_, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }
}
