import Foundation
import Network
import Observation
#if canImport(Desktop_Buddy)
@testable import Desktop_Buddy   // the Mac's tests run this file against the real Mac side
#endif

/// Tasks that are replies to each other, oldest first.
struct RemoteThread: Identifiable, Equatable {
    var tasks: [RemoteTask]
    var id: UUID { first.id }
    var first: RemoteTask { tasks[0] }
    var last: RemoteTask { tasks[tasks.count - 1] }
    var isFinished: Bool { tasks.allSatisfy(\.status.isFinished) }
}

/// The iPhone's side of the connection: finds the Mac, keeps what it last said, and sends requests.
@Observable
final class BimoClient {
    enum Status: Equatable {
        case notPaired, connecting, connected
        case offline(String)
    }

    /// A task given while the Mac could not be reached. Sent when it can.
    struct Waiting: Codable, Identifiable, Equatable {
        var id = UUID()
        var text: String
        var createdAt = Date.now
        var problem: String?
        /// The task it is a reply to.
        var follows: UUID?
    }

    private struct Saved: Codable {
        var tasks: [RemoteTask] = []
        var waiting: [Waiting] = []
    }

    private(set) var pairing: RemotePairing?
    private(set) var status: Status = .notPaired
    /// The address that worked, to show whether this is the local network or Tailscale.
    private(set) var host: String?
    private(set) var tasks: [RemoteTask] = []
    private(set) var prompts: [RemotePrompt] = []
    private(set) var details: [UUID: RemoteDetail] = [:]
    private(set) var waiting: [Waiting] = []
    /// The ntfy topic the Mac sends alerts to; nil when they are off.
    private(set) var alertTopic: String?
    /// Conversations, newest first.
    private(set) var threads: [RemoteThread] = []
    /// A task to show, from a tapped alert.
    var wanted: UUID?
    /// Why pairing or the last request did not work, for an alert.
    var problem: String?
    let files: FileFetcher
    /// The Mac refused this iPhone; trying again is pointless.
    private(set) var isRefused = false

    @ObservationIgnored private let deviceName: String
    @ObservationIgnored private let savePairing: (RemotePairing?) -> Bool
    @ObservationIgnored private let cacheURL: URL?
    @ObservationIgnored private var link: RemoteLink?
    @ObservationIgnored private var attempts: [String: RemoteLink] = [:]
    @ObservationIgnored private var active = false
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var nextID = 1
    @ObservationIgnored private var replies: [Int: (UUID?, String?) -> Void] = [:]
    @ObservationIgnored private var folders: [Int: (RemoteFolder) -> Void] = [:]
    @ObservationIgnored private var watched: [UUID] = []
    /// Waiting requests now on their way.
    @ObservationIgnored private var sending: Set<UUID> = []
    @ObservationIgnored var retryDelays: [Double] = [1, 2, 4, 8, 15]

    init(deviceName: String, pairing: RemotePairing?, savePairing: @escaping (RemotePairing?) -> Bool, cacheURL: URL?,
         filesFolder: URL = FileManager.default.temporaryDirectory.appendingPathComponent("bimo-files")) {
        files = FileFetcher(folder: filesFolder)
        self.deviceName = deviceName
        self.pairing = pairing
        self.savePairing = savePairing
        self.cacheURL = cacheURL
        guard pairing != nil else { return }
        isPaired = true
        status = .connecting
        if let cacheURL, let data = try? Data(contentsOf: cacheURL), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            tasks = saved.tasks
            threads = Self.threads(tasks)
            waiting = saved.waiting
        }
    }

    var activeTasks: [RemoteTask] { tasks.filter { !$0.status.isFinished } }
    var activeThreads: [RemoteThread] { threads.filter { !$0.isFinished } }
    var finishedThreads: [RemoteThread] { threads.filter(\.isFinished) }
    /// The conversation a task belongs to.
    func thread(with task: UUID) -> RemoteThread? { threads.first { $0.tasks.contains { $0.id == task } } }

    static func threads(_ tasks: [RemoteTask]) -> [RemoteThread] {
        let all = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        func root(_ task: RemoteTask) -> UUID {
            var current = task
            // A task that is gone (deleted) starts the conversation anew. The count guards against going round in circles.
            for _ in tasks { guard let next = current.follows.flatMap({ all[$0] }) else { break }; current = next }
            return current.id
        }
        return Dictionary(grouping: tasks, by: root).values.map { RemoteThread(tasks: $0.sorted { $0.createdAt < $1.createdAt }) }
            .sorted { $0.last.createdAt > $1.last.createdAt }
    }
    func task(_ id: UUID) -> RemoteTask? { tasks.first { $0.id == id } }

    // MARK: Pairing

    /// Takes the text of the QR code. The result shows up in `status` or `problem`.
    func pair(code: String) {
        guard let new = RemotePairing(code: code) else {
            problem = "This is not a Bimo pairing code. On the Mac, open Settings, iPhone, and choose Pair an iPhone."
            return
        }
        forget()
        pairing = new
        active = true
        connect()
    }

    /// Forgets the Mac on this iPhone. (The Mac forgets the iPhone in its own Settings.)
    func forget() {
        disconnect()
        _ = savePairing(nil)
        pairing = nil
        tasks = []; threads = []; prompts = []; details = [:]; waiting = []; host = nil; alertTopic = nil; wanted = nil
        isRefused = false
        failures = 0
        files.removeAll()
        status = .notPaired
        if let cacheURL { try? FileManager.default.removeItem(at: cacheURL) }
        isPaired = false
    }

    /// True once the Mac has given this iPhone its own key (or it had one from before).
    private var isPaired = false

    /// Paired, so the task list can be shown even while the Mac is out of reach.
    var isUsable: Bool { isPaired }

    // MARK: Connecting

    /// The app came to the front.
    func start() {
        active = true
        guard pairing != nil, link == nil, attempts.isEmpty, !isRefused else { return }
        failures = 0
        connect()
    }

    /// The app went to the background: iOS would cut the connection anyway.
    func stop() {
        active = false
        disconnect()
        if pairing != nil, !isRefused { status = .connecting }
    }

    func tryAgain() {
        isRefused = false
        disconnect()
        start()
    }

    private func disconnect() {
        retry?.cancel()
        retry = nil
        attempts.values.forEach { $0.onEnd = { _ in }; $0.cancel() }
        attempts = [:]
        link?.onEnd = { _ in }
        link?.cancel()
        link = nil
        dropReplies()
    }

    private func dropReplies() {
        let open = replies.values
        replies = [:]
        folders = [:]
        sending = []
        open.forEach { $0(nil, "The connection to your Mac was lost. Check the task before you try again.") }
    }

    /// Tries every known address at once; the first one that answers is used.
    private func connect() {
        guard let pairing, active else { return }
        retry?.cancel()
        if status != .connected, failures == 0 { status = .connecting }
        var notTrusted = false
        for host in Set(pairing.hosts) {
            let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: pairing.port) ?? 47133,
                                          using: RemoteLink.parameters(keys: [(pairing.device, pairing.key)]))
            let link = RemoteLink(connection, limit: 8_388_608)
            attempts[host] = link
            link.onMessage = { [weak self, weak link] data in
                guard let self, let link else { return }
                self.received(data, link, host: host)
            }
            link.onEnd = { [weak self, weak link] ending in
                guard let self else { return }
                if ending == .notTrusted { notTrusted = true }
                if let current = self.link, current === link { self.lost(ending) } else {
                    self.attempts[host] = nil
                    if self.attempts.isEmpty, self.link == nil { self.failed(notTrusted: notTrusted) }
                }
            }
            link.start()
        }
        // Addresses on other networks can stay silent for a long time.
        let round = attempts
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, let self, self.link == nil else { return }
            round.values.forEach { $0.cancel() }
        }
    }

    private func failed(notTrusted: Bool) {
        if !isPaired {
            let code = notTrusted ? "This code is not valid any more. Make a new one on the Mac."
                : "Your Mac did not answer. Check that both are on the same Wi-Fi (or both in Tailscale), and that the code is still showing."
            forget()
            problem = code
            return
        }
        if notTrusted { refused("This iPhone is not paired with your Mac any more. Pair it again."); return }
        status = .offline("Can't reach \(pairing?.mac ?? "your Mac"). It may be asleep, offline, or Bimo may not be running.")
        tryLater()
    }

    private func lost(_ ending: RemoteLink.Ending) {
        link = nil
        dropReplies()
        if !isPaired {
            forget()
            problem = "The connection ended before pairing was complete. Try again with a new code."
            return
        }
        status = .connecting
        tryLater()
    }

    private func tryLater() {
        guard active, !isRefused else { return }
        let delay = retryDelays[min(failures, retryDelays.count - 1)]
        failures += 1
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.connect()
        }
    }

    private func refused(_ why: String) {
        disconnect()
        if !isPaired { forget(); problem = why; return }
        isRefused = true
        prompts = []
        status = .offline(why)
    }

    // MARK: Messages

    private func received(_ data: Data, _ from: RemoteLink, host: String) {
        guard let event = try? JSONDecoder().decode(RemoteEvent.self, from: data) else {
            if from === link { refused("This app did not understand Bimo on the Mac. Update both.") }
            return
        }
        switch event {
        case .challenge(let challenge):
            guard link == nil, let pairing else { return }
            // First to answer: use this one, drop the other attempts.
            link = from
            self.host = host
            retry?.cancel()
            attempts[host] = nil
            attempts.values.forEach { $0.onEnd = { _ in }; $0.cancel() }
            attempts = [:]
            request(.hello(version: Remote.version, device: pairing.device, name: deviceName,
                           proof: Remote.proof(key: pairing.key, challenge: challenge, device: pairing.device), fetch: nil))
        case .welcome(let mac, let hosts, let newKey):
            welcomed(mac: mac, hosts: hosts, newKey: newKey)
        case .refused(let why): if from === link { refused(why) }
        case .reply(let id, let task, let problem): replies.removeValue(forKey: id)?(task, problem)
        case .state(let state): apply(state)
        case .detail(let detail): details[detail.id] = detail
        case .alerts(let topic): alertTopic = topic
        case .folder(let id, let folder):
            replies[id] = nil
            folders.removeValue(forKey: id)?(folder)
        case .file: break   // comes only on a connection of its own
        }
    }

    private func welcomed(mac: String, hosts: [String], newKey: Data?) {
        guard var pairing else { return }
        pairing.mac = mac
        // An address that just worked stays, even if the Mac does not list it.
        pairing.hosts = hosts + (host.map { hosts.contains($0) ? [] : [$0] } ?? [])
        if let newKey { pairing.key = newKey }
        guard savePairing(pairing) || newKey == nil else {
            forget()
            problem = "This iPhone could not store the key in its Keychain."
            return
        }
        self.pairing = pairing
        guard newKey != nil else { ready(); return }
        request(.keySaved) { [weak self] _, problem in
            guard let self else { return }
            if let problem { self.forget(); self.problem = problem } else { self.isPaired = true; self.ready() }
        }
    }

    private func ready() {
        failures = 0
        status = .connected
        if !watched.isEmpty { request(.watch(watched)) }
        sendWaiting()
        for path in files.takePaused() { fetch(path) }
    }

    private func apply(_ state: RemoteState) {
        var all = state.full ? [:] : Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        for id in state.removed { all[id] = nil; details[id] = nil }
        for task in state.tasks { all[task.id] = task }
        tasks = all.values.sorted { $0.createdAt > $1.createdAt }
        threads = Self.threads(tasks)
        prompts = state.prompts
        save()
    }

    @discardableResult
    private func request(_ action: RemoteAction, then: ((UUID?, String?) -> Void)? = nil) -> Int? {
        guard let link else { then?(nil, "Your Mac is not connected."); return nil }
        let id = nextID
        nextID += 1
        if let then { replies[id] = then }
        link.send(RemoteRequest(id: id, action: action))
        return id
    }

    private func save() {
        guard let cacheURL, let data = try? JSONEncoder().encode(Saved(tasks: tasks, waiting: waiting)) else { return }
        #if os(iOS)
        try? data.write(to: cacheURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: cacheURL, options: .atomic)
        #endif
    }

    // MARK: What the user does

    /// Sent now, or as soon as the Mac can be reached.
    func give(_ text: String, follows: UUID? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, pairing != nil else { return }
        waiting.append(Waiting(text: text, follows: follows))
        save()
        sendWaiting()
    }

    func removeWaiting(_ id: UUID) {
        waiting.removeAll { $0.id == id }
        save()
    }

    private func sendWaiting() {
        guard status == .connected else { return }
        for item in waiting where item.problem == nil && !sending.contains(item.id) {
            sending.insert(item.id)
            request(.submit(id: item.id, text: item.text, follows: item.follows)) { [weak self] task, problem in
                guard let self else { return }
                self.sending.remove(item.id)
                // No answer because the connection broke: it stays and is sent again under the same id.
                guard self.link != nil else { return }
                if task != nil { self.waiting.removeAll { $0.id == item.id } }
                else if let index = self.waiting.firstIndex(where: { $0.id == item.id }) { self.waiting[index].problem = problem ?? "The Mac did not accept this task." }
                self.save()
            }
        }
    }

    func answer(_ prompt: RemotePrompt, _ answer: RemoteAnswer) { tell(.answer(prompt: prompt.id, answer)) }
    func cancel(_ task: UUID) { tell(.cancel(task)) }
    func pause(_ task: UUID) { tell(.pause(task)) }
    func resume(_ task: UUID) { tell(.resume(task)) }
    /// The task leaves the list when the Mac says it is gone.
    func delete(_ task: UUID) { tell(.delete(task)) }
    func delete(_ thread: RemoteThread) { for task in thread.tasks.reversed() { delete(task.id) } }
    func setAlerts(_ on: Bool) { tell(.setAlerts(on)) }
    /// True when the Mac could send it.
    func testAlert() async -> Bool {
        let why: String? = await withCheckedContinuation { answer in request(.testAlert) { _, problem in answer.resume(returning: problem) } }
        if let why { problem = why }
        return why == nil
    }
    func deleteFinished(keep: [UUID]) { tell(.deleteFinished(keep: keep)) }

    private func tell(_ action: RemoteAction) {
        request(action) { [weak self] _, problem in if let problem { self?.problem = problem } }
    }

    struct FolderProblem: LocalizedError { let errorDescription: String? }

    /// What is in a folder on the Mac; nil for the places to start from.
    func list(_ path: String?) async throws -> RemoteFolder {
        try await withCheckedThrowingContinuation { continuation in
            // Exactly one of the two is called: the reply with a problem, or the folder.
            let id = request(.list(path)) { _, problem in
                continuation.resume(throwing: FolderProblem(errorDescription: problem ?? "The Mac did not send this folder."))
            }
            if let id { folders[id] = { continuation.resume(returning: $0) } }
        }
    }

    func fetch(_ path: String) {
        files.fetch(path, from: pairing, host: status == .connected ? host : nil, device: deviceName)
    }

    #if DEBUG
    /// Fills the screens without a Mac, for checking layouts.
    func showExample(_ state: RemoteState, details: [RemoteDetail], status: Status, alertTopic: String? = nil) {
        self.alertTopic = alertTopic
        apply(state)
        self.details = Dictionary(details.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        self.status = status
    }
    #endif

    /// Follows the details of these tasks while their screen is open.
    func watch(_ tasks: [UUID]) {
        guard tasks != watched else { return }
        watched = tasks
        if status == .connected { request(.watch(tasks)) }
    }
}
