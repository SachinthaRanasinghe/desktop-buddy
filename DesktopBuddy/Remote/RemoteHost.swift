import Foundation
import Network
import Observation

/// Lets paired iPhones use Agent mode: they give tasks, follow them and answer questions through the same engine
/// and permission gate as the windows on this Mac. Holds no task logic of its own.
@Observable
final class RemoteHost {
    enum Status: Equatable { case off, starting, ready, failed(String) }

    private final class Client {
        let link: RemoteLink
        let challenge = Remote.newKey()
        var device: UUID?
        var name = "iPhone"
        var newKey: Data?
        var watching: [UUID] = []
        var sentTasks: [UUID: RemoteTask]?
        var sentState: RemoteState?
        var sentDetails: [UUID: RemoteDetail] = [:]
        var heard = Date.distantPast
        init(_ link: RemoteLink) { self.link = link }
    }

    private(set) var status: Status = .off
    /// Shown as a QR code while the user pairs an iPhone.
    private(set) var pairing: RemotePairing?
    private(set) var connected: Set<UUID> = []
    let devices: RemoteDevices
    /// The iPhone that was just paired.
    @ObservationIgnored var onPaired: (String) -> Void = { _ in }

    /// Whether iPhones may browse and fetch files.
    @ObservationIgnored var allowsFiles: () -> Bool = { true }

    /// Alerts through ntfy while the app is closed.
    @ObservationIgnored var alertTopic: () -> String? = { nil }
    @ObservationIgnored var setAlerts: (Bool) -> Void = { _ in }
    @ObservationIgnored var testAlert: () async -> String? = { nil }
    @ObservationIgnored var macState: () -> RemoteMac? = { nil }
    @ObservationIgnored var setAwake: (Bool) -> Void = { _ in }

    @ObservationIgnored private let engine: AgentEngine
    @ObservationIgnored private let macName: String
    @ObservationIgnored private let hosts: () -> [String]
    @ObservationIgnored private let wantedPort: UInt16
    @ObservationIgnored private(set) var port: UInt16 = 0
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var isClosing = false
    @ObservationIgnored private var reopen: Task<Void, Never>?
    @ObservationIgnored var reopenDelay: Double = 3
    @ObservationIgnored private var clients: [UUID: Client] = [:]
    @ObservationIgnored private var pairingEnds: Timer?
    @ObservationIgnored private var pushPlanned = false
    @ObservationIgnored private var observing = false
    @ObservationIgnored private var awake: NSObjectProtocol?

    static let recentTasks = 200
    static let pairingTime: TimeInterval = 300
    /// Time for a new connection to prove itself.
    @ObservationIgnored var helloTime: TimeInterval = 10

    init(engine: AgentEngine, devices: RemoteDevices, macName: String = MacAddresses.name, port: UInt16 = Remote.defaultPort,
         hosts: @escaping () -> [String] = { MacAddresses.hosts() }) {
        self.engine = engine
        self.devices = devices
        self.macName = macName
        self.wantedPort = port
        self.hosts = hosts
    }

    // MARK: On and off

    func start() {
        guard status == .off else { return }
        observing = true
        observe()
        listen()
    }

    func stop() {
        observing = false
        stopPairing()
        reopen?.cancel()
        closeListener()
        clients.values.forEach { $0.link.cancel() }
        status = .off
    }

    /// (Re)opens the port for exactly the devices trusted now. Open connections are not touched.
    private func listen() {
        reopen?.cancel()
        closeListener()
        // The port is free only once the old listener has really ended; `closeListener` then comes back here.
        guard !isClosing else { status = .starting; return }
        var keys = devices.trusted
        if let pairing { keys.append((pairing.device, pairing.key)) }
        // Nobody could connect: keep the port closed.
        guard !keys.isEmpty else { status = .ready; return }
        do {
            let fixed = port != 0 ? port : wantedPort
            let listener = try NWListener(using: RemoteLink.parameters(keys: keys), on: fixed == 0 ? .any : NWEndpoint.Port(rawValue: fixed)!)
            listener.newConnectionHandler = { [weak self] connection in MainActor.assumeIsolated { self?.accept(connection) } }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.port = listener?.port?.rawValue ?? self.wantedPort
                        self.pairing?.port = self.port
                        self.status = .ready
                    case .failed(let error), .waiting(let error):
                        self.status = .failed(error.localizedDescription)
                        self.reopenLater()
                    default: break
                    }
                }
            }
            if case .failed = status {} else { status = .starting }   // no flicker while it keeps failing
            self.listener = listener
            listener.start(queue: .main)
        } catch {
            status = .failed(error.localizedDescription)
            reopenLater()
        }
    }

    private func closeListener() {
        guard let old = listener else { return }
        listener = nil
        isClosing = true
        old.newConnectionHandler = { $0.cancel() }
        old.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard case .cancelled = state, let self else { return }
                self.isClosing = false
                if self.status != .off { self.listen() }
            }
        }
        old.cancel()
    }

    /// Another program has the port, or the network is changing: keep trying, so an iPhone is not locked out until a restart.
    private func reopenLater() {
        reopen?.cancel()
        reopen = Task { [weak self, reopenDelay] in
            try? await Task.sleep(for: .seconds(reopenDelay))
            guard !Task.isCancelled, let self, self.status != .off else { return }
            self.listen()
        }
    }

    // MARK: Pairing

    /// Makes a new code. It works once and ends after a few minutes or when the QR code is closed.
    func startPairing() {
        guard status != .off else { return }
        pairing = RemotePairing(device: UUID(), key: Remote.newKey(), mac: macName, hosts: hosts(), port: port != 0 ? port : wantedPort)
        pairingEnds?.invalidate()
        let timer = Timer(timeInterval: Self.pairingTime, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.stopPairing() } }
        RunLoop.main.add(timer, forMode: .common)
        pairingEnds = timer
        listen()
    }

    func stopPairing() {
        pairingEnds?.invalidate()
        pairingEnds = nil
        guard pairing != nil else { return }
        pairing = nil
        if status != .off { listen() }
    }

    func remove(_ device: UUID) {
        devices.remove(device)
        for client in clients.values where client.device == device {
            client.link.send(RemoteEvent.refused("This iPhone was removed on the Mac."))
            client.link.finish()
            drop(client)
        }
        engine.log.add(.system, "An iPhone was removed")
        if status != .off { listen() }
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        guard clients.count < 16 else { connection.cancel(); return }
        let client = Client(RemoteLink(connection, limit: 4_096))
        clients[client.link.id] = client
        client.link.onReady = { [weak client] in if let client { client.link.send(RemoteEvent.challenge(client.challenge)) } }
        client.link.onMessage = { [weak self, weak client] data in
            guard let self, let client else { return }
            self.received(data, from: client)
        }
        client.link.onEnd = { [weak self, weak client] _ in if let client { self?.drop(client) } }
        client.link.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + helloTime) { [weak client] in
            if let client, client.device == nil { client.link.cancel() }
        }
    }

    private func drop(_ client: Client) {
        clients[client.link.id] = nil
        connectionsChanged()
    }

    private func connectionsChanged() {
        let now = Set(clients.values.compactMap(\.device))
        if connected != now { connected = now }
        // The Mac would fall asleep under an open app. Closing the app on the iPhone ends this.
        if now.isEmpty {
            if let awake { ProcessInfo.processInfo.endActivity(awake) }
            awake = nil
        } else if awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "An iPhone is using Bimo")
        }
    }

    private func received(_ data: Data, from client: Client) {
        guard let request = try? JSONDecoder().decode(RemoteRequest.self, from: data) else {
            client.link.send(RemoteEvent.refused("Bimo on the Mac did not understand this app. Update both."))
            client.link.finish()
            return
        }
        guard let device = client.device else {
            guard case .hello(let version, let device, let name, let proof, let fetch) = request.action else { client.link.cancel(); return }
            hello(client, version: version, device: device, name: name, proof: proof, fetch: fetch)
            return
        }
        client.heard = .now
        var task: UUID?, problem: String?
        switch request.action {
        case .hello: problem = "Already connected."
        case .keySaved: problem = finishPairing(client, device: device)
        case .submit(let id, let text, let follows): (task, problem) = submit(id, text, follows, device: device)
        case .answer(let prompt, let answer): problem = self.answer(prompt, answer, device: device)
        case .cancel(let id): problem = change(id, "cancelled", device, allowed: { !$0.isFinished }) { engine.cancel(id) }
        case .pause(let id): problem = change(id, "paused", device, allowed: { $0.isActive || $0 == .queued }) { engine.pause(id) }
        case .resume(let id): problem = change(id, "resumed", device, allowed: \.canResume) { engine.resume(id) }
        case .delete(let id): problem = change(id, "deleted", device, allowed: \.isFinished) { engine.remove(id) }
        case .deleteFinished(let keep):
            engine.log.add(.task, "History cleared on \(name(device))")
            engine.removeFinished(keep: Set(keep))
        case .watch(let ids):
            client.watching = Array(ids.prefix(50))
            client.sentDetails = [:]
        case .setAlerts(let on):
            setAlerts(on)
            client.link.send(RemoteEvent.alerts(topic: alertTopic()))
        case .ping:
            client.link.send(RemoteEvent.reply(id: request.id, task: nil, problem: nil))
            return
        case .setAwake(let on):
            setAwake(on)
            sendMacState()
        case .testAlert:
            let id = request.id
            Task { client.link.send(RemoteEvent.reply(id: id, task: nil, problem: await testAlert())) }
            return
        case .list(let path):
            list(path, request.id, client)
            return
        }
        client.link.send(RemoteEvent.reply(id: request.id, task: task, problem: problem))
        push()
    }

    private func hello(_ client: Client, version: Int, device: UUID, name: String, proof: Data, fetch: RemoteFetch?) {
        let isNew = pairing?.device == device
        guard let key = isNew ? pairing?.key : devices.trusted.first(where: { $0.device == device })?.key,
              Remote.isValid(proof, key: key, challenge: client.challenge, device: device) else {
            client.link.send(RemoteEvent.refused("This iPhone is not paired with this Mac."))
            client.link.finish()
            return
        }
        guard version == Remote.version else {
            client.link.send(RemoteEvent.refused("The app on the iPhone and Bimo on the Mac have different versions. Update both."))
            client.link.finish()
            return
        }
        client.device = device
        client.link.limit = 262_144
        if let fetch {
            guard !isNew else { client.link.cancel(); return }
            connectionsChanged()
            Task { await send(fetch, to: client) }
            return
        }
        client.name = String(PermissionGate.shown(name).prefix(60))
        if isNew { client.newKey = Remote.newKey() } else { devices.seen(device, name: client.name) }
        client.link.send(RemoteEvent.welcome(mac: macName, hosts: hosts(), newKey: client.newKey))
        if !isNew { welcomeDone(client) }
    }

    /// The iPhone has stored its own key, so the one in the QR code is not needed again.
    private func finishPairing(_ client: Client, device: UUID) -> String? {
        guard let key = client.newKey, pairing?.device == device else { return "The code has expired. Make a new one on the Mac." }
        guard devices.add(.init(id: device, name: client.name, pairedAt: .now, lastSeen: .now), key: key) else {
            return "The Mac could not save the key in its Keychain."
        }
        client.newKey = nil
        engine.log.add(.system, "Paired with \(client.name)")
        stopPairing()
        onPaired(client.name)
        welcomeDone(client)
        return nil
    }

    private func welcomeDone(_ client: Client) {
        client.sentTasks = [:]
        connectionsChanged()
        client.link.send(RemoteEvent.alerts(topic: alertTopic()))
        if let state = macState() { client.link.send(RemoteEvent.mac(state)) }
        push()
    }

    /// An open app has said something since `date`, so it has shown what happened before. A connection can look open for
    /// a while after the iPhone has lost its signal.
    func heard(since date: Date) -> Bool { clients.values.contains { $0.sentTasks != nil && $0.heard >= date } }

    // MARK: Requests

    func sendMacState() {
        guard let state = macState() else { return }
        for client in clients.values where client.sentTasks != nil { client.link.send(RemoteEvent.mac(state)) }
    }

    func sendAlertTopic() {
        for client in clients.values where client.sentTasks != nil { client.link.send(RemoteEvent.alerts(topic: alertTopic())) }
    }

    private func submit(_ id: UUID, _ text: String, _ follows: UUID?, device: UUID) -> (UUID?, String?) {
        if let task = devices.task(for: id) { return (task, nil) }
        guard text.count <= 20_000 else { return (nil, "The task is too long.") }
        do {
            if let follows, engine.task(follows) == nil { return (nil, "The task you replied to is not on the Mac any more. Send this as a new task.") }
            let task = try engine.submit(text, follows: follows)
            devices.remember(id, task: task.id)
            engine.log.add(.task, "Sent from \(name(device))", task: task.id)
            return (task.id, nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    private func answer(_ id: UUID, _ answer: RemoteAnswer, device: UUID) -> String? {
        guard let prompt = engine.gate.pending.first(where: { $0.id == id }) else { return "This question was already answered." }
        let decision: PermissionDecision = switch answer {
        case .allowOnce: .allowOnce
        case .allowForTask: .allowForTask
        case .deny: .deny
        }
        engine.log.add(.permission, "Answered on \(name(device))", task: prompt.taskID)
        engine.gate.answer(id, with: decision)
        return nil
    }

    private func change(_ id: UUID, _ what: String, _ device: UUID, allowed: (TaskStatus) -> Bool, _ action: () -> Void) -> String? {
        guard let task = engine.task(id) else { return "This task is not on the Mac any more." }
        guard allowed(task.status) else { return "This task can't be \(what) now: \(task.status.title.lowercased())." }
        engine.log.add(.task, "\(what.capitalized) on \(name(device))", task: id)
        action()
        return nil
    }

    private func name(_ device: UUID) -> String { devices.all.first { $0.id == device }?.name ?? "iPhone" }

    // MARK: Files

    private func list(_ path: String?, _ id: Int, _ client: Client) {
        guard allowsFiles() else { client.link.send(RemoteEvent.reply(id: id, task: nil, problem: RemoteFiles.off)); return }
        let paths = engine.paths, workspace = engine.workspace.root
        Task {
            do {
                // Off the main thread: a slow disk, or macOS asking for access to the folder, must not freeze Bimo.
                let folder = try await Task.detached { try path.map { try RemoteFiles.list($0, paths) } ?? RemoteFiles.places(paths, workspace: workspace) }.value
                client.link.send(RemoteEvent.folder(id: id, folder))
            } catch {
                client.link.send(RemoteEvent.reply(id: id, task: nil, problem: error.localizedDescription))
            }
        }
    }

    private func send(_ fetch: RemoteFetch, to client: Client) async {
        let paths = engine.paths
        do {
            guard allowsFiles() else { throw RemoteFiles.Problem(RemoteFiles.off) }
            let file = try await Task.detached { try RemoteFiles.Reader(fetch, paths) }.value
            engine.log.add(.system, "\(name(client.device!)) fetched \(paths.display(file.url))")
            client.link.send(RemoteEvent.file(file.info))
            while let part = try await Task.detached(operation: { try file.next() }).value {
                guard await client.link.send(part: part) else { return }
            }
            client.link.finish(grace: 120)
        } catch {
            client.link.send(RemoteEvent.refused(error.localizedDescription))
            client.link.finish()
        }
    }

    // MARK: Updates

    /// Follows the engine the way a window does, so the engine does not need to know about iPhones.
    private func observe() {
        withObservationTracking {
            _ = engine.tasks
            _ = engine.gate.pending
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.observing else { return }
                self.observe()
                self.planPush()
            }
        }
    }

    private func planPush() {
        guard !pushPlanned, !connected.isEmpty else { return }
        pushPlanned = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.pushPlanned = false
            self?.push()
        }
    }

    private func push() {
        let ready = clients.values.filter { $0.sentTasks != nil }
        guard !ready.isEmpty else { return }
        let tasks = engine.tasks.suffix(Self.recentTasks).map(RemoteView.task)
        let prompts = engine.gate.pending.map { RemoteView.prompt($0, paths: engine.paths) }
        for client in ready {
            let old = client.sentTasks ?? [:], new = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            var state = RemoteState(full: client.sentState == nil, prompts: prompts, tasks: tasks.filter { old[$0.id] != $0 },
                                    removed: old.keys.filter { new[$0] == nil })
            if state.full || !state.tasks.isEmpty || !state.removed.isEmpty || client.sentState?.prompts != prompts {
                client.link.send(RemoteEvent.state(state))
                state.full = false
                client.sentState = state
                client.sentTasks = new
            }
            for id in client.watching {
                // A finished task stays as it was sent; looking at its files again and again would slow down long conversations.
                guard let task = engine.task(id), client.sentDetails[id]?.result == nil else { continue }
                let detail = RemoteView.detail(task, paths: engine.paths)
                if detail != client.sentDetails[id] {
                    client.link.send(RemoteEvent.detail(detail))
                    client.sentDetails[id] = detail
                }
            }
        }
    }
}
