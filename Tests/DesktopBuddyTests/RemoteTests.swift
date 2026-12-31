import Foundation
import Network
import Testing
@testable import Desktop_Buddy

/// A Mac side with its own engine and an iPhone side, talking over a real encrypted connection on this Mac.
@MainActor
private final class RemotePair {
    let box: AgentSandbox
    let host: RemoteHost
    let devices: RemoteDevices
    private(set) var phone: BimoClient
    var stored: RemotePairing?
    var macKeys = ""
    let cache = FileManager.default.temporaryDirectory.appendingPathComponent("bimo-phone-\(UUID().uuidString).json")

    init(script: [ScriptedProvider.Step] = [], canStoreKeys: Bool = true) throws {
        box = try AgentSandbox(script: script, autoAnswer: false)
        var save: (String) -> Bool = { _ in false }
        devices = RemoteDevices(fileURL: box.support.appendingPathComponent("remote.json"), readKeys: { nil }, saveKeys: { save($0) })
        host = RemoteHost(engine: box.engine, devices: devices, macName: "Test Mac", port: 0, hosts: { ["127.0.0.1"] })
        phone = BimoClient(deviceName: "x", pairing: nil, savePairing: { _ in true }, cacheURL: nil)
        if canStoreKeys { save = { [weak self] in self?.macKeys = $0; return true } }
        phone = newPhone()
        host.start()
    }

    /// The app as after a restart: only what it stored is left.
    func newPhone() -> BimoClient {
        let client = BimoClient(deviceName: "Test iPhone", pairing: stored, savePairing: { [weak self] in self?.stored = $0; return true }, cacheURL: cache)
        client.retryDelays = [0.1]
        return client
    }

    func restartPhone() { phone.stop(); phone = newPhone(); phone.start() }

    func code() async -> String {
        host.startPairing()
        _ = await waitFor { self.host.status == .ready && (self.host.pairing?.port ?? 0) != 0 }
        return host.pairing!.code
    }

    func pair() async -> Bool {
        phone.pair(code: await code())
        return await waitFor { self.phone.status == .connected && self.host.connected.count == 1 }
    }

    func end() { phone.stop(); host.stop(); try? FileManager.default.removeItem(at: cache) }
}

@MainActor
@Suite(.serialized) struct RemoteTests {
    private let finish = ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "All done."])

    @Test func pairsOnceWithItsOwnKeyAndReconnects() async throws {
        let pair = try RemotePair(); defer { pair.end() }
        let code = await pair.code()
        let qrKey = try #require(RemotePairing(code: code)).key
        pair.phone.pair(code: code)
        #expect(await waitFor { pair.phone.status == .connected })
        #expect(pair.devices.all.map(\.name) == ["Test iPhone"])
        #expect(pair.host.pairing == nil)
        // The key from the QR code is replaced on both sides.
        #expect(pair.stored?.key != qrKey && pair.stored?.key == pair.devices.keys.values.first)
        #expect(pair.stored?.mac == "Test Mac")
        // The key is not in the file.
        let file = try String(contentsOf: pair.box.support.appendingPathComponent("remote.json"), encoding: .utf8)
        #expect(!file.contains(pair.stored!.key.base64EncodedString()))

        // A photo of the QR code is worthless now.
        let thief = BimoClient(deviceName: "Thief", pairing: nil, savePairing: { _ in true }, cacheURL: nil)
        #expect(await waitFor { pair.host.status == .ready })
        thief.pair(code: code)
        #expect(await waitFor { thief.problem != nil })
        #expect(thief.status == .notPaired && pair.devices.all.count == 1)

        pair.restartPhone()
        #expect(await waitFor { pair.phone.status == .connected })
    }

    @Test func givesATaskFollowsItAnswersAndSeesTheResult() async throws {
        let pair = try RemotePair(script: [
            ScriptedProvider.call("set_plan", ["understanding": "List them", "steps": ["Look", "Report"]]),
            ScriptedProvider.call("list_folder", ["path": "~/Downloads"]), finish,
        ]); defer { pair.end() }
        try pair.box.file("Downloads/a.txt")
        #expect(await pair.pair())
        pair.phone.give("  List my downloads ")
        #expect(await waitFor { !pair.phone.prompts.isEmpty })
        #expect(pair.phone.waiting.isEmpty)
        let task = try #require(pair.phone.tasks.first)
        #expect(task.title == "List my downloads" && task.status == .waitingForPermission)
        pair.phone.watch(task.id)
        #expect(await waitFor { pair.phone.details[task.id]?.plan.count == 2 })
        let prompt = try #require(pair.phone.prompts.first)
        #expect(prompt.items.first?.place == "~/Downloads" && !prompt.risky)

        pair.phone.answer(prompt, .allowForTask)
        #expect(await waitFor { pair.phone.task(task.id)?.status == .completed })
        #expect(await waitFor { pair.phone.details[task.id]?.result == "All done." })
        #expect(pair.phone.prompts.isEmpty)
        #expect(pair.box.engine.log.recent.contains { $0.message.contains("Sent from Test iPhone") })
        // Answering the same question again changes nothing and says so.
        pair.phone.answer(prompt, .deny)
        #expect(await waitFor { pair.phone.problem == "This question was already answered." })
    }

    @Test func cancelsFromThePhone() async throws {
        let pair = try RemotePair(script: [ScriptedProvider.call("list_folder", ["path": "~/Downloads"]), finish]); defer { pair.end() }
        try pair.box.file("Downloads/a.txt")
        #expect(await pair.pair())
        pair.phone.give("List my downloads")
        #expect(await waitFor { !pair.phone.prompts.isEmpty })
        pair.phone.cancel(pair.phone.tasks[0].id)
        #expect(await waitFor { pair.phone.tasks.first?.status == .cancelled })
        #expect(pair.box.engine.gate.pending.isEmpty && pair.phone.problem == nil)
        pair.phone.cancel(pair.phone.tasks[0].id)
        #expect(await waitFor { pair.phone.problem != nil })
    }

    @Test func keepsTasksGivenOfflineAndSendsEachOnce() async throws {
        let pair = try RemotePair(script: [finish, finish]); defer { pair.end() }
        #expect(await pair.pair())
        pair.host.stop()
        #expect(await waitFor { pair.phone.status != .connected })
        pair.phone.give("Later")
        #expect(pair.phone.waiting.count == 1)
        // It survives a restart of the app.
        pair.restartPhone()
        #expect(pair.phone.waiting.map(\.text) == ["Later"])
        let id = pair.phone.waiting[0].id
        #expect(await waitFor { if case .offline = pair.phone.status { true } else { false } })
        pair.host.start()
        #expect(await waitFor { pair.phone.waiting.isEmpty && pair.phone.tasks.count == 1 })
        await pair.box.engine.waitUntilIdle()
        // The same request again (the answer got lost) gives the same task, not a second one.
        #expect(pair.devices.task(for: id) == pair.box.engine.tasks.first?.id)
        let reloaded = RemoteDevices(fileURL: pair.box.support.appendingPathComponent("remote.json"), readKeys: { pair.macKeys }, saveKeys: { _ in true })
        #expect(reloaded.task(for: id) != nil && reloaded.trusted.count == 1)
        #expect(pair.box.engine.tasks.count == 1)
    }

    @Test func aRemovedPhoneIsCutOffAndStaysOut() async throws {
        let pair = try RemotePair(); defer { pair.end() }
        #expect(await pair.pair())
        pair.host.remove(pair.devices.all[0].id)
        #expect(await waitFor { pair.phone.isRefused })
        #expect(pair.host.connected.isEmpty && pair.devices.trusted.isEmpty)
        pair.phone.tryAgain()
        try await Task.sleep(for: .milliseconds(300))
        #expect(pair.phone.status != .connected)
        // Someone else is paired, so the port is open again: this phone's key is still not accepted.
        _ = await pair.code()
        pair.phone.tryAgain()
        #expect(await waitFor { pair.phone.isRefused })
    }

    @Test func nobodyIsPairedWhenTheMacCannotKeepTheKey() async throws {
        let pair = try RemotePair(canStoreKeys: false); defer { pair.end() }
        pair.phone.pair(code: await pair.code())
        #expect(await waitFor { pair.phone.problem != nil })
        #expect(pair.phone.status == .notPaired && pair.devices.all.isEmpty && pair.stored == nil)
    }

    /// Knows a valid key but does not follow the rules.
    @Test func strangersAndNonsenseGetNothing() async throws {
        let pair = try RemotePair(script: [finish]); defer { pair.end() }
        #expect(await pair.pair())
        let mine = try #require(pair.stored)
        func connect(limit: Int = 100_000) -> (RemoteLink, () -> [RemoteEvent], () -> RemoteLink.Ending?) {
            let link = RemoteLink(NWConnection(host: "127.0.0.1", port: .init(rawValue: mine.port)!, using: RemoteLink.parameters(keys: [(mine.device, mine.key)])), limit: limit)
            var events: [RemoteEvent] = [], ending: RemoteLink.Ending?
            link.onMessage = { if let e = try? JSONDecoder().decode(RemoteEvent.self, from: $0) { events.append(e) } }
            link.onEnd = { ending = $0 }
            link.start()
            return (link, { events }, { ending })
        }
        // Says nothing: cut off. (The usual time again afterwards: a busy Mac needs a moment for each connection.)
        pair.host.helloTime = 0.4
        let silent = connect()
        #expect(await waitFor { silent.2() != nil })
        pair.host.helloTime = 10
        // Skips the hello.
        let rude = connect()
        #expect(await waitFor { !rude.1().isEmpty })
        rude.0.send(RemoteRequest(id: 1, action: .submit(id: UUID(), text: "Do it")))
        #expect(await waitFor { rude.2() != nil })
        // Wrong proof, for instance one recorded earlier.
        let replay = connect()
        #expect(await waitFor { !replay.1().isEmpty })
        replay.0.send(RemoteRequest(id: 1, action: .hello(version: 1, device: mine.device, name: "x", proof: Remote.proof(key: mine.key, challenge: Data([1]), device: mine.device))))
        #expect(await waitFor { replay.1().contains { if case .refused = $0 { true } else { false } } })
        // Far too long before saying who it is.
        let big = connect()
        #expect(await waitFor { !big.1().isEmpty })
        big.0.send(String(repeating: "x", count: 50_000))
        #expect(await waitFor { big.2() != nil })
        #expect(pair.box.engine.tasks.isEmpty && pair.phone.status == .connected)
        // Without any key.
        let plain = NWConnection(host: "127.0.0.1", port: .init(rawValue: mine.port)!, using: .tcp)
        var got = Data()
        plain.start(queue: .main)
        plain.send(content: Data("GET / HTTP/1.1\r\n\r\n".utf8), completion: .idempotent)
        plain.receive(minimumIncompleteLength: 1, maximumLength: 1000) { data, _, _, _ in MainActor.assumeIsolated { got = data ?? Data() } }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!String(decoding: got, as: UTF8.self).contains("challenge"))
        plain.cancel()
    }

    @Test func offMeansNoOpenPort() async throws {
        let pair = try RemotePair(); defer { pair.end() }
        #expect(await pair.pair())
        let port = pair.host.port
        pair.host.stop()
        #expect(pair.host.status == .off && pair.host.connected.isEmpty)
        #expect(await waitFor { pair.phone.status != .connected })
        // The port can be taken by someone else.
        let other = try NWListener(using: .tcp, on: .init(rawValue: port)!)
        var ready = false
        other.stateUpdateHandler = { state in MainActor.assumeIsolated { if case .ready = state { ready = true } } }
        other.newConnectionHandler = { $0.cancel() }
        other.start(queue: .main)
        #expect(await waitFor { ready })
        other.cancel()
    }

    /// After pairing, the port is reopened for the new key. The old one must be gone first.
    @Test func thePortReopensEveryTime() async throws {
        let pair = try RemotePair(); defer { pair.end() }
        pair.host.reopenDelay = 60   // so that trying again later cannot hide a mistake here
        for _ in 0..<25 {
            _ = await pair.code()
            #expect(pair.host.status == .ready)
            pair.host.stopPairing()
            pair.host.startPairing()
            pair.host.stop()
            pair.host.start()
        }
        #expect(await pair.pair())
        for _ in 0..<5 {
            pair.restartPhone()
            #expect(await waitFor { pair.phone.status == .connected })
        }
    }

    @Test func waitsForAPortThatIsTaken() async throws {
        let other = try NWListener(using: .tcp)
        var port: UInt16 = 0
        other.newConnectionHandler = { $0.cancel() }
        other.stateUpdateHandler = { [weak other] state in MainActor.assumeIsolated { if case .ready = state { port = other?.port?.rawValue ?? 0 } } }
        other.start(queue: .main)
        #expect(await waitFor { port != 0 })
        let box = try AgentSandbox(script: [])
        let host = RemoteHost(engine: box.engine, devices: RemoteDevices(fileURL: nil, readKeys: { nil }, saveKeys: { _ in true }), macName: "x", port: port, hosts: { ["127.0.0.1"] })
        host.reopenDelay = 0.1
        host.start()
        host.startPairing()
        #expect(await waitFor { if case .failed = host.status { true } else { false } })
        other.cancel()
        #expect(await waitFor { host.status == .ready && host.pairing?.port == port })
        host.stop()
    }

    @Test func codesAndAddresses() {
        #expect(RemotePairing(code: "hello") == nil && RemotePairing(code: "BIMO1:e30=") == nil)
        #expect(MacAddresses.isTailscale("100.101.2.3") && !MacAddresses.isTailscale("100.200.2.3") && !MacAddresses.isTailscale("192.168.1.4"))
        #expect(MacAddresses.tailscale(in: ["a.local", "192.168.1.4", "100.64.0.9"]) == "100.64.0.9")
        #expect(!MacAddresses.hosts().contains("127.0.0.1"))
        #expect(RemoteSettingsView.qr(String(repeating: "x", count: 500)) != nil)
    }
}
