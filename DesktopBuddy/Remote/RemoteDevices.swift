import Foundation
import Observation

/// The iPhones that may reach Bimo. Names and dates are in a file; the keys are in the Keychain.
@Observable
final class RemoteDevices {
    struct Device: Codable, Identifiable, Equatable {
        var id: UUID
        var name: String
        var pairedAt: Date
        var lastSeen: Date
    }

    private struct File: Codable {
        var devices: [Device] = []
        /// Requests already turned into tasks, so one sent twice does not run twice.
        var submissions: [Submission] = []
    }
    private struct Submission: Codable { var id: UUID; var task: UUID }

    private var file = File()
    @ObservationIgnored private(set) var keys: [UUID: Data] = [:]
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let saveKeys: (String) -> Bool

    var all: [Device] { file.devices }

    init(fileURL: URL?, readKeys: () -> String? = { Keychain.read(account: "remote-devices") },
         saveKeys: @escaping (String) -> Bool = { Keychain.save($0, account: "remote-devices") }) {
        self.fileURL = fileURL
        self.saveKeys = saveKeys
        if let fileURL, let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder.agent.decode(File.self, from: data) { file = saved }
        guard !file.devices.isEmpty else { return }
        if let text = readKeys(), let saved = try? JSONDecoder().decode([UUID: Data].self, from: Data(text.utf8)) { keys = saved }
    }

    /// Returns false, and trusts nobody new, when the key cannot be stored.
    func add(_ device: Device, key: Data) -> Bool {
        var new = keys
        new[device.id] = key
        guard store(new) else { return false }
        file.devices.removeAll { $0.id == device.id }
        file.devices.append(device)
        save()
        return true
    }

    func remove(_ id: UUID) {
        // Forgotten at once even if the Keychain refuses; without its entry in the file the key is not used again.
        file.devices.removeAll { $0.id == id }
        var new = keys
        new[id] = nil
        if !store(new) { keys = new }
        save()
    }

    func seen(_ id: UUID, name: String) {
        guard let index = file.devices.firstIndex(where: { $0.id == id }) else { return }
        file.devices[index].lastSeen = .now
        file.devices[index].name = name
        save()
    }

    func task(for submission: UUID) -> UUID? { file.submissions.first { $0.id == submission }?.task }

    func remember(_ submission: UUID, task: UUID) {
        file.submissions.append(Submission(id: submission, task: task))
        file.submissions = file.submissions.suffix(200)
        save()
    }

    /// Only devices that are still listed.
    var trusted: [(device: UUID, key: Data)] { file.devices.compactMap { d in keys[d.id].map { (d.id, $0) } } }

    private func store(_ new: [UUID: Data]) -> Bool {
        guard let data = try? JSONEncoder().encode(new), saveKeys(new.isEmpty ? "" : String(decoding: data, as: UTF8.self)) else { return false }
        keys = new
        return true
    }

    private func save() {
        guard let fileURL else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder.agent.encode(file).write(to: fileURL, options: .atomic)
    }
}
