import Foundation
import Network

/// One encrypted connection between the iPhone and the Mac: length-prefixed JSON messages over TLS.
/// Both sides prove themselves with the key shared at pairing (TLS-PSK with an ephemeral key exchange),
/// so no certificate or server in between is needed.
final class RemoteLink {
    enum Ending: Equatable {
        case closed
        /// The other side does not know this key (any more).
        case notTrusted
        case failed(String)
    }

    let id = UUID()
    private let connection: NWConnection
    /// The largest message accepted. Small until the other side has proved who it is.
    var limit: Int
    var onReady: () -> Void = {}
    var onMessage: (Data) -> Void = { _ in }
    var onEnd: (Ending) -> Void = { _ in }
    private var ended = false
    private var isFinishing = false
    private var partsOnTheWay = 0
    private var waiting: CheckedContinuation<Void, Never>?

    init(_ connection: NWConnection, limit: Int) {
        self.connection = connection
        self.limit = limit
    }

    static func parameters(keys: [(device: UUID, key: Data)]) -> NWParameters {
        let tls = NWProtocolTLS.Options(), options = tls.securityProtocolOptions
        for (device, key) in keys {
            sec_protocol_options_add_pre_shared_key(options, dispatchData(key), dispatchData(Data(device.uuidString.utf8)))
        }
        // The only suite offered. TLS 1.3 has no pre-shared keys from outside in Apple's implementation.
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: 0xCCAC)!)   // ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 15
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = 10
        // Something sent that never arrives: give up instead of trying for minutes.
        tcp.connectionDropTime = 25
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        return parameters
    }

    private static func dispatchData(_ data: Data) -> __DispatchData {
        data.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch state {
                case .ready:
                    self.onReady()
                    self.receive()
                // Waiting means "not now"; the caller decides when to try again.
                case .failed(let error), .waiting(let error): self.end(Self.ending(error))
                case .cancelled: self.end(.closed)
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    func send(_ message: some Encodable) {
        guard !ended, !isFinishing, let body = try? JSONEncoder().encode(message) else { return }
        var frame = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) }
        frame.append(body)
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            guard let error else { return }
            MainActor.assumeIsolated { self?.end(Self.ending(error)) }
        })
    }

    /// Sends part of a file. Several parts may be on their way; when there are enough it waits, so a slow network does not
    /// fill the memory. False when the connection ended.
    func send(part: Data) async -> Bool {
        guard !ended, !isFinishing else { return false }
        var frame = withUnsafeBytes(of: UInt32(part.count).bigEndian) { Data($0) }
        frame.append(part)
        partsOnTheWay += 1
        connection.send(content: frame, completion: .contentProcessed { [weak self] _ in
            MainActor.assumeIsolated {
                self?.partsOnTheWay -= 1
                self?.goOn()
            }
        })
        while partsOnTheWay >= 8, !ended { await withCheckedContinuation { waiting = $0 } }
        return !ended
    }

    private func goOn() {
        let next = waiting
        waiting = nil
        next?.resume()
    }

    /// Nothing more will be said. The other side hangs up when it has read everything: closing here would throw away
    /// what is still on its way, which on a real network is nearly all of it. `grace` is for a side that has gone silent.
    func finish(grace: TimeInterval = 20) {
        isFinishing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + grace) { self.cancel() }
    }

    func cancel() { end(.closed) }

    private func receive() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] head, _, _, error in
            MainActor.assumeIsolated {
                guard let self, !self.ended else { return }
                guard let head, head.count == 4 else { self.end(error.map(Self.ending) ?? .closed); return }
                let length = head.reduce(0) { $0 << 8 | Int($1) }
                guard length > 0, length <= self.limit else { self.end(.failed("A message was too large.")); return }
                self.connection.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, _, error in
                    MainActor.assumeIsolated {
                        guard !self.ended else { return }
                        guard let body, body.count == length else { self.end(error.map(Self.ending) ?? .closed); return }
                        if !self.isFinishing { self.onMessage(body) }
                        if !self.ended { self.receive() }
                    }
                }
            }
        }
    }

    private func end(_ ending: Ending) {
        guard !ended else { return }
        ended = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        goOn()
        let onEnd = onEnd
        self.onReady = {}; self.onMessage = { _ in }; self.onEnd = { _ in }
        onEnd(ending)
    }

    private static func ending(_ error: NWError) -> Ending {
        if case .tls(let status) = error, [-9864, -9820, -9846].contains(status) { return .notTrusted }   // unknown identity, wrong key
        return .failed(error.localizedDescription)
    }
}
