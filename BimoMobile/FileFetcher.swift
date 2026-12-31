import CryptoKit
import Foundation
import Network
import Observation
#if canImport(Desktop_Buddy)
@testable import Desktop_Buddy
#endif

/// Brings files from the Mac, each over its own connection. A broken download goes on where it stopped,
/// and a file that has not changed is not sent again.
@Observable
final class FileFetcher {
    enum State: Equatable {
        case loading(Double)
        case ready(URL)
        case failed(String)
    }

    private struct Note: Codable { var name: String; var stamp: String; var size: Int64 }

    private(set) var states: [String: State] = [:]
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var running: [String: RemoteLink] = [:]
    /// Stopped because the app had to; they go on when it is back.
    @ObservationIgnored private var paused: Set<String> = []
    @ObservationIgnored var onIdle: () -> Void = {}
    /// A download broke off on the way and should go on.
    @ObservationIgnored var onBroken: (String) -> Void = { _ in }
    /// Breaks in a row without anything new arriving.
    @ObservationIgnored private var breaks: [String: Int] = [:]

    /// For the screen: something is on its way.
    var isLoading: Bool { states.values.contains { if case .loading = $0 { true } else { false } } }
    var isBusy: Bool { !running.isEmpty }

    init(folder: URL) {
        self.folder = folder
        // Copies are only for looking at; what the user wants to keep is saved with Share.
        let old = Date.now.addingTimeInterval(-3 * 86_400)
        for item in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where ((try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) < old {
            try? FileManager.default.removeItem(at: item)
        }
    }

    /// How much room the copies take on this iPhone.
    func storedSize() -> Int64 {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return 0 }
        return all.reduce(into: 0) { sum, item in
            guard let values = (item as? URL).flatMap({ try? $0.resourceValues(forKeys: keys) }), values.isRegularFile == true else { return }
            sum += Int64(values.fileSize ?? 0)
        }
    }

    func removeAll() {
        for path in Array(running.keys) { cancel(path) }
        states = [:]
        paused = []
        try? FileManager.default.removeItem(at: folder)
    }

    func cancel(_ path: String) {
        running.removeValue(forKey: path)?.cancel()
        states[path] = nil
        if running.isEmpty { onIdle() }
    }

    /// iOS is about to stop the app. What has arrived is kept.
    func pauseAll() {
        let stopped = Set(running.keys)
        paused.formUnion(stopped)
        for path in stopped { end(path, .failed("The download stopped. It goes on when your Mac is connected.")) }
    }

    func takePaused() -> Set<String> {
        defer { paused = [] }
        return paused
    }

    func isPaused(_ path: String) -> Bool { paused.contains(path) }

    /// The copy from before, for when the Mac cannot be reached.
    private func copy(_ path: String) -> URL? {
        let place = place(path)
        guard let note = note(place), case let file = place.appendingPathComponent(note.name), size(file) == note.size else { return nil }
        return file
    }

    func fetch(_ path: String, from pairing: RemotePairing?, host: String?, device: String) {
        guard running[path] == nil else { return }
        paused.remove(path)
        #if DEBUG
        if isExample { return }
        #endif
        guard let pairing, let host else {
            states[path] = copy(path).map(State.ready) ?? .failed("Your Mac is not connected.")
            return
        }
        states[path] = .loading(0)
        let place = place(path)
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: pairing.port) ?? 47133,
                                      using: RemoteLink.parameters(keys: [(pairing.device, pairing.key)]))
        let link = RemoteLink(connection, limit: 1_048_576)
        running[path] = link
        var info: RemoteFileInfo?, handle: FileHandle?, got: Int64 = 0

        func finish(_ info: RemoteFileInfo, _ part: URL) {
            try? handle?.close()
            let file = place.appendingPathComponent(info.name)
            if part != file {
                try? FileManager.default.removeItem(at: file)
                do { try FileManager.default.moveItem(at: part, to: file) } catch { end(path, .failed("The file could not be stored: \(error.localizedDescription)")); return }
            }
            end(path, .ready(file))
        }

        link.onMessage = { [weak self, weak link] data in
            guard let self, let link, self.running[path] === link else { return }
            if let info {
                do { try handle?.write(contentsOf: data) } catch { self.end(path, .failed("The file could not be stored. Is the iPhone full?")); return }
                got += Int64(data.count)
                self.breaks[path] = nil
                if got >= info.size { finish(info, place.appendingPathComponent("part")) }
                else {
                    // Not for every part: that would redraw the screen hundreds of times a second.
                    let done = Double(got) / Double(info.size)
                    if case .loading(let shown) = self.states[path], done - shown >= 0.01 { self.states[path] = .loading(done) }
                }
                return
            }
            switch try? JSONDecoder().decode(RemoteEvent.self, from: data) {
            case .challenge(let challenge):
                let have = self.have(place)
                link.send(RemoteRequest(id: 1, action: .hello(version: Remote.version, device: pairing.device, name: device,
                                                              proof: Remote.proof(key: pairing.key, challenge: challenge, device: pairing.device),
                                                              fetch: RemoteFetch(path: path, offset: have.offset, stamp: have.stamp))))
            case .file(var new):
                new.name = Self.safe(new.name)
                info = new
                got = new.offset
                do { handle = try self.prepare(place, new) } catch { self.end(path, .failed(error.localizedDescription)); return }
                if handle == nil { finish(new, place.appendingPathComponent(new.name)) }   // already here
                else if got >= new.size { finish(new, place.appendingPathComponent("part")) }
            case .refused(let why): self.end(path, .failed(why))
            default: self.end(path, .failed("The Mac sent something unexpected. Update both apps."))
            }
        }
        link.onEnd = { [weak self, weak link] _ in
            guard let self, self.running[path] === link else { return }
            // On the move this is normal: go on where it stopped, but not for ever.
            self.breaks[path, default: 0] += 1
            guard self.breaks[path]! <= 3 else {
                self.breaks[path] = nil
                self.end(path, .failed("The connection was lost. Tap to go on."))
                return
            }
            self.paused.insert(path)
            self.end(path, .failed("The connection was lost. It goes on by itself when your Mac is connected."))
            self.onBroken(path)
        }
        link.start()
    }

    private func end(_ path: String, _ state: State) {
        states[path] = state
        running.removeValue(forKey: path)?.cancel()
        if running.isEmpty { onIdle() }
    }

    #if DEBUG
    @ObservationIgnored private var isExample = false
    func showExample(_ path: String, _ file: URL) { states[path] = .ready(file); isExample = true }
    #endif

    // MARK: On the iPhone

    private func place(_ path: String) -> URL {
        folder.appendingPathComponent(SHA256.hash(data: Data(path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined(), isDirectory: true)
    }

    private func note(_ place: URL) -> Note? {
        (try? Data(contentsOf: place.appendingPathComponent("note"))).flatMap { try? JSONDecoder().decode(Note.self, from: $0) }
    }

    private func size(_ file: URL) -> Int64? {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value
    }

    private func have(_ place: URL) -> (offset: Int64, stamp: String?) {
        guard let note = note(place) else { return (0, nil) }
        if size(place.appendingPathComponent(note.name)) == note.size { return (note.size, note.stamp) }
        return (size(place.appendingPathComponent("part")) ?? 0, note.stamp)
    }

    /// Opens the file to write to; nil when the whole file is already here.
    private func prepare(_ place: URL, _ info: RemoteFileInfo) throws -> FileHandle? {
        let part = place.appendingPathComponent("part"), files = FileManager.default
        if info.offset == info.size, size(place.appendingPathComponent(info.name)) == info.size { return nil }
        if info.offset == 0 {
            try? files.removeItem(at: place)
            try files.createDirectory(at: place, withIntermediateDirectories: true)
            guard files.createFile(atPath: part.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            try JSONEncoder().encode(Note(name: info.name, stamp: info.stamp, size: info.size)).write(to: place.appendingPathComponent("note"))
        }
        let room = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        if let room, room > 0, room < info.size - info.offset + 50_000_000 {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let handle = try FileHandle(forWritingTo: part)
        try handle.truncate(atOffset: UInt64(info.offset))
        try handle.seek(toOffset: UInt64(info.offset))
        return handle
    }

    /// A plain file name, whatever was sent.
    static func safe(_ name: String) -> String {
        let last = name.split(separator: "/").last.map(String.init) ?? ""
        if ["", ".", ".."].contains(last) { return "File" }
        return ["part", "note"].contains(last) ? "File \(last)" : last   // our own names in the same folder
    }
}
