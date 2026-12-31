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

    let filesFolder = FileManager.default.temporaryDirectory.appendingPathComponent("bimo-files-\(UUID().uuidString)")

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
        let client = BimoClient(deviceName: "Test iPhone", pairing: stored, savePairing: { [weak self] in self?.stored = $0; return true }, cacheURL: cache, filesFolder: filesFolder)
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

    func end() { phone.stop(); host.stop(); try? FileManager.default.removeItem(at: cache); try? FileManager.default.removeItem(at: filesFolder) }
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
        pair.phone.watch([task.id])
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

    @Test func deletesTheHistoryButNoFilesAndNoOpenTasks() async throws {
        let pair = try RemotePair(script: [finish, finish, finish, ScriptedProvider.call("list_folder", ["path": "~/Downloads"]), finish]); defer { pair.end() }
        try pair.box.file("Downloads/a.txt")
        #expect(await pair.pair())
        let engine = pair.box.engine
        for name in ["One", "Two", "Three"] {
            pair.phone.give(name)
            #expect(await waitFor { pair.phone.tasks.first { $0.title == name }?.status == .completed })
        }
        pair.phone.give("List my downloads")
        #expect(await waitFor { !pair.phone.prompts.isEmpty })
        func id(_ title: String) throws -> UUID { try #require(engine.tasks.first { $0.title == title }).id }
        let one = try id("One"), two = try id("Two"), three = try id("Three"), open = try id("List my downloads")
        let folders = engine.tasks.map(\.outputFolder)
        func saved() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: pair.box.support.appendingPathComponent("tasks").path) }

        pair.phone.delete(one)
        #expect(await waitFor { pair.phone.task(one) == nil })
        #expect(engine.task(one) == nil && pair.phone.tasks.count == 3 && pair.phone.problem == nil)
        // A task that is not finished stays.
        pair.phone.delete(open)
        #expect(await waitFor { pair.phone.problem != nil })
        #expect(engine.task(open) != nil)

        // "Three" was still open when the user was asked.
        pair.phone.deleteFinished(keep: [three])
        #expect(await waitFor { pair.phone.task(two) == nil })
        #expect(Set(engine.tasks.map(\.id)) == [three, open])
        pair.phone.deleteFinished(keep: [])
        #expect(await waitFor { pair.phone.tasks.map(\.id) == [open] })
        #expect(engine.task(open)?.status == .waitingForPermission && !pair.phone.prompts.isEmpty)
        // Gone from the disk too; what the tasks made is not.
        #expect(try saved() == [open.uuidString])
        #expect(folders.count == 4 && folders.allSatisfy { FileManager.default.fileExists(atPath: $0) })
        // And not back after a restart of the app.
        pair.restartPhone()
        #expect(await waitFor { pair.phone.status == .connected })
        #expect(pair.phone.tasks.map(\.id) == [open])
    }

    @Test func repliesGoOnWithTheEarlierWork() async throws {
        let pair = try RemotePair(script: [
            ScriptedProvider.call("create_document", ["path": "Bikes.md", "format": "md", "title": "Bikes", "blocks": [["type": "paragraph", "text": "Long text"]]]),
            ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "I compared five bikes.", "outputs": ["Bikes.md"]]),
            { r in
                let text = try #require(r.messages.first?.text)
                #expect(text.contains("This is a reply in a conversation") && text.contains("User: Compare bikes") && text.contains("You (completed): I compared five bikes."))
                #expect(text.contains("Now make it shorter") && text.contains("Bikes.md\n") && !text.contains("Report.md"))
                return try finish(r)
            },
            { r in
                let text = try #require(r.messages.first?.text)
                let first = try #require(text.range(of: "User: Compare bikes")), second = try #require(text.range(of: "User: Now make it shorter"))
                #expect(first.lowerBound < second.lowerBound)
                return try finish(r)
            },
            { r in
                #expect(r.messages.first?.text?.contains("This is a reply") == false)
                return try finish(r)
            },
        ]); defer { pair.end() }
        #expect(await pair.pair())
        pair.phone.give("Compare bikes")
        #expect(await waitFor { pair.phone.tasks.first?.status == .completed })
        let first = pair.phone.tasks[0].id
        pair.phone.give("Now make it shorter", follows: first)
        #expect(await waitFor { pair.phone.tasks.count == 2 && pair.phone.tasks.allSatisfy { $0.status == .completed } })
        // Also a reply to the first task belongs to the end of the conversation.
        pair.phone.give("And in blue", follows: first)
        #expect(await waitFor { pair.phone.tasks.count == 3 && pair.phone.tasks.allSatisfy { $0.status == .completed } })
        pair.phone.give("Something else")
        #expect(await waitFor { pair.phone.tasks.count == 4 && pair.phone.tasks.allSatisfy { $0.status == .completed } })
        #expect(pair.phone.threads.map { $0.tasks.map(\.title) } == [["Something else"], ["Compare bikes", "Now make it shorter", "And in blue"]])
        // All parts are sent to the open screen.
        let thread = try #require(pair.phone.thread(with: first))
        pair.phone.watch(thread.tasks.map(\.id))
        #expect(await waitFor { thread.tasks.allSatisfy { pair.phone.details[$0.id]?.result != nil } })
        // Deleting it deletes all of it.
        pair.phone.delete(thread)
        #expect(await waitFor { pair.phone.tasks.map(\.title) == ["Something else"] })
        #expect(pair.phone.problem == nil)
        pair.phone.give("Shorter still", follows: first)
        #expect(await waitFor { pair.phone.waiting.first?.problem?.contains("not on the Mac any more") == true })
    }

    @Test func clearingTheHistoryKeepsWhatAnOpenReplyNeeds() async throws {
        let box = try AgentSandbox(script: [finish, finish, ScriptedProvider.call("list_folder", ["path": "~/Downloads"]), finish], autoAnswer: false)
        try box.file("Downloads/a.txt")
        let one = try await box.run("One"), other = try await box.run("Other")
        let reply = try box.engine.submit("Go on", follows: one.id)
        #expect(await waitFor { !box.engine.gate.pending.isEmpty })
        box.engine.removeFinished()
        #expect(Set(box.engine.tasks.map(\.id)) == [one.id, reply.id] && box.engine.task(other.id) == nil)
        box.engine.cancel(reply.id)
        await box.engine.waitUntilIdle()
        box.engine.removeFinished()
        #expect(box.engine.tasks.isEmpty)
    }

    @Test func alertsAreSetUpFromThePhone() async throws {
        let pair = try RemotePair(); defer { pair.end() }
        var topic: String?, tests = 0
        pair.host.alertTopic = { topic }
        pair.host.setAlerts = { topic = $0 ? "bimo-x" : nil }
        pair.host.testAlert = { tests += 1; return tests == 1 ? nil : "No internet." }
        #expect(await pair.pair())
        #expect(pair.phone.alertTopic == nil)
        pair.phone.setAlerts(true)
        #expect(await waitFor { pair.phone.alertTopic == "bimo-x" })
        #expect(await pair.phone.testAlert())
        #expect(await !pair.phone.testAlert())
        #expect(pair.phone.problem == "No internet.")
        pair.restartPhone()
        #expect(await waitFor { pair.phone.alertTopic == "bimo-x" })
        pair.phone.setAlerts(false)
        #expect(await waitFor { pair.phone.alertTopic == nil })
    }

    @Test func deletesTheCopiesOnThePhoneOnly() async throws {
        let pair = try RemotePair(); defer { pair.end() }
        try pair.box.file("Downloads/a.txt", String(repeating: "x", count: 50_000))
        #expect(await pair.pair())
        #expect(pair.phone.files.storedSize() == 0)
        let name = path(pair, "Downloads/a.txt")
        pair.phone.fetch(name)
        #expect(await waitFor { if case .ready? = pair.phone.files.states[name] { true } else { false } })
        #expect(pair.phone.files.storedSize() >= 50_000)
        pair.phone.files.removeAll()
        #expect(pair.phone.files.storedSize() == 0 && FileManager.default.fileExists(atPath: name))
        // It can be opened again.
        pair.phone.fetch(name)
        #expect(await waitFor { if case .ready? = pair.phone.files.states[name] { true } else { false } })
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
        rude.0.send(RemoteRequest(id: 1, action: .submit(id: UUID(), text: "Do it", follows: nil)))
        #expect(await waitFor { rude.2() != nil })
        // Wrong proof, for instance one recorded earlier.
        let replay = connect()
        #expect(await waitFor { !replay.1().isEmpty })
        replay.0.send(RemoteRequest(id: 1, action: .hello(version: Remote.version, device: mine.device, name: "x", proof: Remote.proof(key: mine.key, challenge: Data([1]), device: mine.device), fetch: nil)))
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

    // MARK: Files

    private func path(_ pair: RemotePair, _ name: String) -> String { pair.box.homePath + "/" + name }

    private func fetched(_ pair: RemotePair, _ name: String) async -> FileFetcher.State? {
        pair.phone.fetch(path(pair, name))
        _ = await waitFor({ if case .loading? = pair.phone.files.states[path(pair, name)] { false } else { true } }, timeout: 20)
        return pair.phone.files.states[path(pair, name)]
    }

    @Test func browsesFoldersWithoutSecrets() async throws {
        let pair = try RemotePair(); defer { pair.end() }
        for name in ["Downloads/a.pdf", "Downloads/.hidden", "Downloads/.env", "Downloads/server.pem", "Downloads/Sub/b.txt", ".ssh/id_rsa", "Library/x.txt"] { try pair.box.file(name) }
        try FileManager.default.createSymbolicLink(atPath: path(pair, "Downloads/link"), withDestinationPath: path(pair, ".ssh"))
        #expect(await pair.pair())
        let places = try await pair.phone.list(nil)
        #expect(places.items.map(\.name) == ["Downloads"])
        let downloads = try await pair.phone.list(places.items[0].path)
        #expect(Set(downloads.items.map(\.name)) == ["a.pdf", "Sub"] && downloads.place == "~/Downloads")
        for bad in [path(pair, ".ssh"), path(pair, "Library"), "/etc", path(pair, "Downloads/link"), path(pair, "Downloads/../.ssh"), path(pair, "Nothing"), "Downloads"] {
            await #expect(throws: (any Error).self) { try await pair.phone.list(bad) }
        }
        // The connection is fine after all these refusals.
        #expect(pair.phone.status == .connected)
        pair.host.allowsFiles = { false }
        await #expect(throws: (any Error).self) { try await pair.phone.list(nil) }
        #expect(await fetched(pair, "Downloads/a.pdf") == .failed(RemoteFiles.off))
    }

    @Test func bringsAFileExactlyAndOnlyOnce() async throws {
        let pair = try RemotePair(); defer { pair.end() }
        try pair.box.file("Downloads/empty.txt", "")
        let big = Data((0..<5_000_003).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) }), url = URL(fileURLWithPath: path(pair, "Downloads/video.mov"))
        try big.write(to: url)
        #expect(await pair.pair())
        guard case .ready(let copy)? = await fetched(pair, "Downloads/video.mov") else { Issue.record("not fetched: \(String(describing: pair.phone.files.states))"); return }
        #expect(copy.lastPathComponent == "video.mov")
        #expect(try Data(contentsOf: copy) == big)
        guard case .ready(let empty)? = await fetched(pair, "Downloads/empty.txt") else { Issue.record("empty file not fetched"); return }
        #expect(try Data(contentsOf: empty).isEmpty)

        // Unchanged: the copy on the iPhone is used (it is marked here to tell).
        let handle = try FileHandle(forWritingTo: copy)
        try handle.write(contentsOf: Data([9, 9, 9])); try handle.close()
        #expect(await fetched(pair, "Downloads/video.mov") == .ready(copy))
        #expect(try Data(contentsOf: copy).prefix(3) == Data([9, 9, 9]))
        // Changed on the Mac: sent again.
        try Data("new".utf8).write(to: url)
        #expect(await fetched(pair, "Downloads/video.mov") == .ready(copy))
        #expect(try Data(contentsOf: copy) == Data("new".utf8))
        // Mac away: the last copy still opens.
        pair.host.stop()
        #expect(await waitFor { pair.phone.status != .connected })
        #expect(await fetched(pair, "Downloads/video.mov") == .ready(copy))
        #expect(pair.box.engine.log.recent.contains { $0.message.contains("fetched ~/Downloads/video.mov") })
    }

    @Test func goesOnWhereADownloadStopped() async throws {
        let pair = try RemotePair(); defer { pair.end() }
        let big = Data((0..<40_000_000).map { UInt8(truncatingIfNeeded: $0 >> 7) })
        try big.write(to: { let u = URL(fileURLWithPath: path(pair, "Downloads/big.bin")); try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true); return u }())
        #expect(await pair.pair())
        let name = path(pair, "Downloads/big.bin")
        pair.phone.fetch(name)
        #expect(await waitFor { if case .loading(let done)? = pair.phone.files.states[name] { done > 0.1 } else { false } })
        pair.phone.files.pauseAll()
        let part = try #require(FileManager.default.enumerator(at: pair.filesFolder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.first { $0.lastPathComponent == "part" })
        let before = try Data(contentsOf: part).count
        #expect(before > 0 && before < big.count)
        let info = try RemoteFiles.Reader(RemoteFetch(path: name), pair.box.engine.paths).info
        #expect(try RemoteFiles.Reader(RemoteFetch(path: name, offset: Int64(before), stamp: info.stamp), pair.box.engine.paths).info.offset == Int64(before))
        #expect(try RemoteFiles.Reader(RemoteFetch(path: name, offset: Int64(before), stamp: "other"), pair.box.engine.paths).info.offset == 0)
        guard case .ready(let copy)? = await fetched(pair, "Downloads/big.bin") else { Issue.record("not finished"); return }
        #expect(try Data(contentsOf: copy) == big)
        // Paused by leaving the app: goes on by itself when it is back.
        pair.phone.files.removeAll()
        pair.phone.fetch(name)
        #expect(await waitFor { if case .loading(let done)? = pair.phone.files.states[name] { done > 0.1 } else { false } })
        pair.phone.stop()
        pair.phone.files.pauseAll()
        pair.phone.start()
        #expect(await waitFor({ if case .ready? = pair.phone.files.states[name] { true } else { false } }, timeout: 20))
        #expect(try Data(contentsOf: copy) == big)
        // A big file does not hold up the rest.
        #expect(pair.phone.status == .connected)
    }

    @Test func refusesFilesItMustNotSend() async throws {
        let pair = try RemotePair(); defer { pair.end() }
        for name in [".ssh/id_rsa", "Downloads/.env", "Projects/x/.git/config", "Library/secret.txt", "Downloads/key.pem", "Downloads/ok.txt"] { try pair.box.file(name) }
        try FileManager.default.createSymbolicLink(atPath: path(pair, "Downloads/nice.txt"), withDestinationPath: "/etc/hosts")
        mkfifo(path(pair, "Downloads/pipe"), 0o600)
        #expect(await pair.pair())
        for name in [".ssh/id_rsa", "Downloads/.env", "Projects/x/.git/config", "Library/secret.txt", "Downloads/key.pem", "Downloads/nice.txt", "Downloads/pipe", "Downloads", "Downloads/none.txt", "../../../../etc/hosts"] {
            let state = await fetched(pair, name)
            #expect({ if case .failed? = state { true } else { false } }(), "\(name): \(String(describing: state))")
        }
        if case .ready? = await fetched(pair, "Downloads/ok.txt") {} else { Issue.record("a normal file must work") }
        #expect(FileFetcher.safe("../../a.txt") == "a.txt" && FileFetcher.safe("..") == "File" && FileFetcher.safe("note") == "File note")
    }

    /// On a real network the last bytes are still on their way when the Mac has handed them over. If it hung up then, they
    /// would be lost. (Seen on an iPhone: every download failed. Two ends on one Mac are too fast to show it.)
    @Test func theMacLeavesHangingUpToThePhone() async throws {
        let pair = try RemotePair(); defer { pair.end() }
        try pair.box.file("Downloads/a.txt", "hello")
        #expect(await pair.pair())
        let mine = try #require(pair.stored)
        for (name, answer) in [("Downloads/a.txt", 3), ("Downloads/none.txt", 2)] {
            let link = RemoteLink(NWConnection(host: "127.0.0.1", port: .init(rawValue: mine.port)!, using: RemoteLink.parameters(keys: [(mine.device, mine.key)])), limit: 100_000)
            var messages = 0, ended = false
            link.onMessage = { data in
                messages += 1
                guard case .challenge(let challenge)? = try? JSONDecoder().decode(RemoteEvent.self, from: data) else { return }
                link.send(RemoteRequest(id: 1, action: .hello(version: Remote.version, device: mine.device, name: "x",
                                                              proof: Remote.proof(key: mine.key, challenge: challenge, device: mine.device), fetch: RemoteFetch(path: path(pair, name)))))
            }
            link.onEnd = { _ in ended = true }
            link.start()
            #expect(await waitFor { messages == answer })   // challenge, then the file and its bytes, or the refusal
            try await Task.sleep(for: .milliseconds(600))
            #expect(!ended, "\(name)")
            link.cancel()
        }
    }

    /// "Find the QR code and give it to me": the file is in the result and can be opened.
    @Test func aFoundFileCanBeOpenedFromTheResult() async throws {
        let pair = try RemotePair(script: [ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Here it is.", "outputs": ["~/Downloads/IMG_1.heic"]])]); defer { pair.end() }
        try pair.box.file("Downloads/IMG_1.heic", "picture")
        #expect(await pair.pair())
        pair.phone.give("Find the QR code and give it to me")
        #expect(await waitFor { pair.phone.tasks.first?.status == .completed })
        let id = pair.phone.tasks[0].id
        pair.phone.watch([id])
        #expect(await waitFor { pair.phone.details[id]?.result != nil })
        let file = try #require(pair.phone.details[id]?.outputs.first { $0.name == "IMG_1.heic" })
        #expect(file.size == 7 && !file.isFolder)
        if case .ready(let copy)? = await fetched(pair, "Downloads/IMG_1.heic") { #expect(try Data(contentsOf: copy) == Data("picture".utf8)) } else { Issue.record("not fetched") }
    }

    @Test func codesAndAddresses() {
        #expect(RemotePairing(code: "hello") == nil && RemotePairing(code: "BIMO1:e30=") == nil)
        #expect(NetworkAddresses.isTailscale("100.101.2.3") && !NetworkAddresses.isTailscale("100.200.2.3") && !NetworkAddresses.isTailscale("192.168.1.4"))
        #expect(MacAddresses.tailscale(in: ["a.local", "192.168.1.4", "100.64.0.9"]) == "100.64.0.9")
        #expect(!MacAddresses.hosts().contains("127.0.0.1"))
        #expect(RemoteSettingsView.qr(String(repeating: "x", count: 500)) != nil)
    }
}
