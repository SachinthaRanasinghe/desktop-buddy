import Foundation

enum BrowserError: Error, LocalizedError, Equatable {
    case chromeNotFound
    case launchFailed(String)
    case disconnected
    case protocolError(String)
    case timeout(String)

    var errorDescription: String? {
        switch self {
        case .chromeNotFound: "Google Chrome is not installed. Bimo's browser needs Chrome (google.com/chrome)."
        case .launchFailed(let m): "Bimo's browser could not start: \(m)"
        case .disconnected: "The connection to Bimo's browser was lost (was it closed?). Try the step again."
        case .protocolError(let m): "The browser reported an error: \(m)"
        case .timeout(let m): "The browser did not answer in time (\(m))."
        }
    }
}

/// One WebSocket connection to Chrome's DevTools Protocol (browser endpoint, flattened sessions).
/// Commands are matched to replies by id; events go to listeners.
final class CDPConnection {
    typealias Listener = (_ method: String, _ sessionID: String?, _ params: JSONValue) -> Void

    private let socket: URLSessionWebSocketTask
    private let session: URLSession
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var listeners: [UUID: Listener] = [:]
    private var receiver: Task<Void, Never>?
    private(set) var isOpen = true
    var onClose: (() -> Void)?

    init(url: URL) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3600
        session = URLSession(configuration: configuration)
        socket = session.webSocketTask(with: url)
        socket.maximumMessageSize = 64 * 1024 * 1024
        socket.resume()
        receiver = Task { [weak self] in await self?.receiveLoop() }
    }

    deinit {
        receiver?.cancel()
        socket.cancel(with: .normalClosure, reason: nil)
    }

    func close() {
        guard isOpen else { return }
        socket.cancel(with: .normalClosure, reason: nil)
        shutDown()
    }

    @discardableResult
    func addListener(_ listener: @escaping Listener) -> UUID {
        let id = UUID()
        listeners[id] = listener
        return id
    }

    func removeListener(_ id: UUID) { listeners[id] = nil }

    /// Sends one command and waits for its reply. Throws on protocol errors, timeouts and cancellation.
    func send(_ method: String, _ params: JSONValue = [:], session sessionID: String? = nil, timeout: Double = 30) async throws -> JSONValue {
        guard isOpen else { throw BrowserError.disconnected }
        try Task.checkCancellation()
        nextID += 1
        let id = nextID
        var message: [String: JSONValue] = ["id": .number(Double(id)), "method": .string(method), "params": params]
        if let sessionID { message["sessionId"] = .string(sessionID) }
        let data = try JSONEncoder().encode(JSONValue.object(message))
        guard let text = String(data: data, encoding: .utf8) else { throw BrowserError.protocolError("could not encode \(method)") }

        let timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            self?.fail(id, with: BrowserError.timeout(method))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
                socket.send(.string(text)) { [weak self] error in
                    guard let error else { return }
                    Task { @MainActor in self?.fail(id, with: BrowserError.protocolError(error.localizedDescription)) }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.fail(id, with: CancellationError()) }
        }
    }

    private func fail(_ id: Int, with error: Error) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func receiveLoop() async {
        while !Task.isCancelled {
            do {
                let message = try await socket.receive()
                let text: String? = switch message {
                case .string(let s): s
                case .data(let d): String(data: d, encoding: .utf8)
                @unknown default: nil
                }
                guard let text, let value = try? JSONValue.parse(text) else { continue }
                handle(value)
            } catch {
                shutDown()
                return
            }
        }
    }

    private func handle(_ value: JSONValue) {
        if let id = value["id"]?.intValue {
            guard let continuation = pending.removeValue(forKey: id) else { return }
            if let error = value["error"] {
                continuation.resume(throwing: BrowserError.protocolError(error["message"]?.stringValue ?? error.jsonString))
            } else {
                continuation.resume(returning: value["result"] ?? [:])
            }
        } else if let method = value["method"]?.stringValue {
            let params = value["params"] ?? [:]
            let sessionID = value["sessionId"]?.stringValue
            for listener in Array(listeners.values) { listener(method, sessionID, params) }
        }
    }

    private func shutDown() {
        guard isOpen else { return }
        isOpen = false
        session.finishTasksAndInvalidate()
        let waiting = pending
        pending = [:]
        for continuation in waiting.values { continuation.resume(throwing: BrowserError.disconnected) }
        onClose?()
    }
}
