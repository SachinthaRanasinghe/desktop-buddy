import Foundation
import Network
import Testing
@testable import Desktop_Buddy

/// A network between the iPhone and the Mac that can go silent or break, like on the way out of the house.
@MainActor
private final class Road {
    private let target: UInt16
    private var listener: NWListener?
    private var open: [NWConnection] = []
    /// Everything that arrives is swallowed, and nobody is told.
    var isSilent = false
    var limit = Int.max
    private(set) var carried = 0
    private(set) var port: UInt16 = 0

    init(to target: UInt16) async throws {
        self.target = target
        let listener = try NWListener(using: .tcp, on: .any)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in MainActor.assumeIsolated { self?.accept(connection) } }
        listener.start(queue: .main)
        _ = await waitFor { listener.port?.rawValue ?? 0 != 0 }
        port = listener.port!.rawValue
    }

    private func accept(_ near: NWConnection) {
        let far = NWConnection(host: "127.0.0.1", port: .init(rawValue: target)!, using: .tcp)
        open += [near, far]
        near.start(queue: .main); far.start(queue: .main)
        carry(near, far, counts: false); carry(far, near, counts: true)
    }

    private func carry(_ from: NWConnection, _ to: NWConnection, counts: Bool) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isLast, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let data, !self.isSilent {
                    to.send(content: data, completion: .idempotent)
                    if counts { self.carried += data.count; if self.carried > self.limit { self.limit = .max; self.cut(); return } }
                }
                if isLast || error != nil { if !self.isSilent { to.cancel() }; return }
                self.carry(from, to, counts: counts)
            }
        }
    }

    func cut() { open.forEach { $0.cancel() }; open = [] }
    func end() { listener?.cancel(); cut() }
}

@MainActor
@Suite(.serialized) struct AwayFromHomeTests {
    private let box: AgentSandbox
    private let host: RemoteHost
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bimo-away-\(UUID().uuidString)")

    init() throws {
        box = try AgentSandbox(script: [], autoAnswer: false)
        host = RemoteHost(engine: box.engine, devices: RemoteDevices(fileURL: nil, readKeys: { nil }, saveKeys: { _ in true }), macName: "Test Mac", port: 0, hosts: { ["127.0.0.1"] })
        host.start()
    }

    /// A paired iPhone whose connection goes over `Road`.
    private func phone(pulse: (Double, Double) = (0.2, 0.3)) async throws -> (BimoClient, Road) {
        final class Kept { var pairing: RemotePairing? }
        let kept = Kept()
        host.startPairing()
        _ = await waitFor { host.status == .ready && host.pairing?.port ?? 0 != 0 }
        let first = BimoClient(deviceName: "Test iPhone", pairing: nil, savePairing: { if let new = $0 { kept.pairing = new }; return true }, cacheURL: nil, filesFolder: folder)
        first.pair(code: host.pairing!.code)
        #expect(await waitFor { first.status == .connected })
        first.stop()
        let road = try await Road(to: host.port)
        var pairing = try #require(kept.pairing)
        pairing.port = road.port
        let phone = BimoClient(deviceName: "Test iPhone", pairing: pairing, savePairing: { _ in true }, cacheURL: nil, filesFolder: folder)
        phone.retryDelays = [0.1]
        phone.pulse = (every: pulse.0, patience: pulse.1)
        phone.start()
        #expect(await waitFor { phone.status == .connected && host.status == .ready })
        return (phone, road)
    }

    private func end(_ phone: BimoClient, _ road: Road) { phone.stop(); road.end(); host.stop(); try? FileManager.default.removeItem(at: folder) }

    @Test func noticesASilentConnectionAndComesBackByItself() async throws {
        let (phone, road) = try await phone(); defer { end(phone, road) }
        try await Task.sleep(for: .seconds(1))
        #expect(phone.status == .connected)   // a quiet connection is not a dead one
        box.provider.steps = [ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Done."])]
        road.isSilent = true
        phone.give("Say hello")
        #expect(await waitFor({ phone.status != .connected }, timeout: 3))
        #expect(phone.waiting.count == 1 && box.engine.tasks.isEmpty)
        road.isSilent = false
        #expect(await waitFor({ phone.status == .connected && phone.tasks.first?.status == .completed }, timeout: 8))
        #expect(phone.waiting.isEmpty && box.engine.tasks.count == 1)
    }

    @Test func aChangeOfNetworkIsCheckedAtOnce() async throws {
        let (phone, road) = try await phone(pulse: (60, 0.3)); defer { end(phone, road) }
        road.isSilent = true
        phone.networkChanged(isOnline: true)
        #expect(await waitFor({ phone.status != .connected }, timeout: 3))
        // Waiting for a long time before the next try; a new network ends that.
        phone.retryDelays = [60]
        road.end()
        phone.networkChanged(isOnline: false)
        #expect(phone.status == .offline("This iPhone has no internet connection."))
        let other = try await Road(to: host.port); defer { other.end() }
        _ = other
        phone.networkChanged(isOnline: true)
        #expect(await waitFor { if case .offline(let why) = phone.status { why.contains("needs Tailscale") } else { false } })
    }

    @Test func aBrokenDownloadGoesOnByItself() async throws {
        let (phone, road) = try await phone(); defer { end(phone, road) }
        let big = Data((0..<6_000_000).map { UInt8(truncatingIfNeeded: $0 >> 5) })
        try box.file("Downloads/x")
        try big.write(to: box.home.appendingPathComponent("Downloads/big.bin"))
        road.limit = road.carried + 2_000_000
        let name = box.homePath + "/Downloads/big.bin"
        phone.fetch(name)
        #expect(await waitFor({ if case .ready? = phone.files.states[name] { true } else { false } }, timeout: 15))
        if case .ready(let copy)? = phone.files.states[name] { #expect(try Data(contentsOf: copy) == big) }
        #expect(road.carried < 7_500_000)   // went on, did not start again
    }

    /// The Mac must know whether the open app has really shown a result, or an alert is needed.
    @Test func theMacKnowsWhatHasArrived() async throws {
        let (phone, road) = try await phone(pulse: (60, 0.3)); defer { end(phone, road) }
        let finish = ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Done."])
        box.provider.steps = [finish, finish]
        var start = Date.now
        phone.give("One")
        #expect(await waitFor { phone.tasks.first?.status == .completed })
        #expect(await waitFor { host.heard(since: start.addingTimeInterval(0.2)) })
        road.isSilent = true
        start = .now
        _ = try box.engine.submit("Two")
        await box.engine.waitUntilIdle()
        try await Task.sleep(for: .seconds(1))
        #expect(!host.connected.isEmpty && !host.heard(since: start))
    }

    @Test func thePhoneCanKeepTheMacAwake() async throws {
        var awake = false
        host.macState = { RemoteMac(staysAwake: awake, isPluggedIn: true, battery: 80, opensAtLogin: true) }
        host.setAwake = { awake = $0 }
        let (phone, road) = try await phone(); defer { end(phone, road) }
        #expect(await waitFor { phone.macState?.staysAwake == false })
        phone.setAwake(true)
        #expect(await waitFor { phone.macState?.staysAwake == true })
        #expect(awake)
    }

    @Test func staysAwakeOnlyWhilePluggedIn() {
        var power: (pluggedIn: Bool, battery: Int?) = (true, 100), changes = 0
        let awake = StayAwake(read: { power })
        awake.onChange = { changes += 1 }
        #expect(!awake.isHolding)
        awake.isWanted = true
        #expect(awake.isHolding)
        power = (false, 90); awake.update()
        #expect(!awake.isHolding && changes == 1 && awake.battery == 90)
        power = (true, 91); awake.update()
        #expect(awake.isHolding && changes == 2)
        awake.isWanted = false
        #expect(!awake.isHolding)
        // The real reading works too.
        #expect((0...100).contains(StayAwake.power().battery ?? 50))
    }

    @Test func saysWhatToDo() {
        func why(_ online: Bool = true, _ mac: Bool = true, _ phone: Bool = true, _ state: RemoteMac? = nil) -> String {
            BimoClient.whyOffline("MacBook", isOnline: online, macHas: mac, phoneHas: phone, state)
        }
        #expect(why(false).contains("no internet"))
        #expect(why(true, false).contains("needs Tailscale"))
        #expect(why(true, true, false).contains("turn on Tailscale on this iPhone"))
        #expect(why(true, true, true, RemoteMac(staysAwake: true, isPluggedIn: false, battery: 9, opensAtLogin: true)).contains("on battery"))
        #expect(why(true, true, true, RemoteMac(staysAwake: false, isPluggedIn: true, battery: nil, opensAtLogin: true)).contains("Keep the Mac awake"))
        #expect(why().contains("lid may be closed"))
    }

    @Test func knowsWhenTheAppStopsWorking() throws {
        let list = try PropertyListSerialization.data(fromPropertyList: ["ExpirationDate": Date(timeIntervalSince1970: 1_800_000_000)], format: .xml, options: 0)
        #expect(AppExpiry.read(Data([0x30, 0x82, 0xFF]) + list + Data([0, 1, 2])) == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(AppExpiry.read(Data("nothing".utf8)) == nil)
        #expect(AppExpiry.isSoon(.now.addingTimeInterval(86_400)) && !AppExpiry.isSoon(.now.addingTimeInterval(5 * 86_400)) && !AppExpiry.isSoon(nil))
    }
}
