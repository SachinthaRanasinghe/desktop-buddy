import Foundation
import Network

/// Shows a project's web pages to Bimo's browser: a read-only file server for one folder, reachable only from this Mac.
nonisolated final class PreviewServer: @unchecked Sendable {
    let root: String
    private let listener: NWListener
    private let queue = DispatchQueue(label: "bimo.preview")
    private(set) var port: UInt16 = 0

    /// `root` must be a real path (no links).
    init(root: String) throws {
        self.root = root
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            connection.start(queue: self.queue)
            self.receive(connection, Data())
        }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.port = self?.listener.port?.rawValue ?? 0
                    if once.first() { done.resume() }
                case .failed(let error), .waiting(let error): if once.first() { done.resume(throwing: error) }
                case .cancelled: if once.first() { done.resume(throwing: CancellationError()) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func first() -> Bool { lock.withLock { defer { used = true }; return !used } }
    }

    private func receive(_ connection: NWConnection, _ sofar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, ended, error in
            guard let self, let data, error == nil else { return connection.cancel() }
            let all = sofar + data
            if all.range(of: Data("\r\n\r\n".utf8)) != nil {
                connection.send(content: self.answer(String(decoding: all, as: UTF8.self)), completion: .contentProcessed { _ in connection.cancel() })
            } else if ended || all.count > 65_536 { connection.cancel() } else { self.receive(connection, all) }
        }
    }

    func answer(_ request: String) -> Data {
        func reply(_ status: String, _ type: String = "text/plain", _ body: Data = Data(), head: Bool = false) -> Data {
            Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8) + (head ? Data() : body)
        }
        let lines = request.components(separatedBy: "\r\n"), parts = lines[0].split(separator: " ")
        // Other web sites must not be able to read the project through a name that points here.
        guard lines.contains(where: { $0.lowercased() == "host: 127.0.0.1:\(port)" }) else { return reply("403 Forbidden") }
        guard parts.count == 3, parts[0] == "GET" || parts[0] == "HEAD" else { return reply("405 Method Not Allowed") }
        let path = parts[1].split(separator: "?", omittingEmptySubsequences: false)[0]
        guard let decoded = String(path).removingPercentEncoding, let file = file(for: decoded), let body = try? Data(contentsOf: URL(fileURLWithPath: file)) else {
            return reply("404 Not Found", "text/plain", Data("Not found".utf8), head: parts[0] == "HEAD")
        }
        return reply("200 OK", Self.type((file as NSString).pathExtension.lowercased()), body, head: parts[0] == "HEAD")
    }

    /// The file for an address, if it is really inside the folder and not hidden (such as .env or .git).
    func file(for path: String) -> String? {
        guard !path.contains("\0"), !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return nil }
        var isFolder: ObjCBool = false
        var full = root + "/" + path
        if FileManager.default.fileExists(atPath: full, isDirectory: &isFolder), isFolder.boolValue { full += "/index.html" }
        guard let real = realpath(full, nil) else { return nil }
        defer { free(real) }
        let resolved = String(cString: real)
        guard resolved.hasPrefix(root + "/"), !resolved.dropFirst(root.count).split(separator: "/").contains(where: { $0.hasPrefix(".") }),
              FileManager.default.fileExists(atPath: resolved, isDirectory: &isFolder), !isFolder.boolValue else { return nil }
        return resolved
    }

    private static func type(_ ext: String) -> String {
        ["html": "text/html; charset=utf-8", "htm": "text/html; charset=utf-8", "css": "text/css; charset=utf-8",
         "js": "text/javascript; charset=utf-8", "mjs": "text/javascript; charset=utf-8", "json": "application/json", "map": "application/json",
         "svg": "image/svg+xml", "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp",
         "ico": "image/x-icon", "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "wasm": "application/wasm",
         "mp3": "audio/mpeg", "wav": "audio/wav", "mp4": "video/mp4", "txt": "text/plain; charset=utf-8", "webmanifest": "application/manifest+json"][ext]
            ?? "application/octet-stream"
    }
}
