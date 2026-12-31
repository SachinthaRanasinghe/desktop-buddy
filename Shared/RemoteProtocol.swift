import CryptoKit
import Foundation

/// What Bimo on the Mac and the iPhone app say to each other. Compiled into both.
enum Remote {
    /// Raised when old and new apps can no longer understand each other.
    static let version = 4
    static let defaultPort: UInt16 = 47133

    static func newKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    /// Shows that the caller holds the device's key, for one challenge only.
    static func proof(key: Data, challenge: Data, device: UUID) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: challenge + Data(device.uuidString.utf8), using: SymmetricKey(data: key)))
    }

    static func isValid(_ proof: Data, key: Data, challenge: Data, device: UUID) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: challenge + Data(device.uuidString.utf8), using: SymmetricKey(data: key))
    }
}

/// Everything the iPhone needs to find and trust one Mac. The QR code holds this with a key that works once, for a few minutes.
struct RemotePairing: Codable, Equatable {
    var device: UUID
    var key: Data
    var mac: String
    var hosts: [String]
    var port: UInt16

    private static let prefix = "BIMO1:"

    var code: String {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return Self.prefix + data.base64EncodedString()
    }

    init?(code: String) {
        let text = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(Self.prefix), let data = Data(base64Encoded: String(text.dropFirst(Self.prefix.count))),
              let pairing = try? JSONDecoder().decode(Self.self, from: data), pairing.key.count == 32, !pairing.hosts.isEmpty else { return nil }
        self = pairing
    }

    init(device: UUID, key: Data, mac: String, hosts: [String], port: UInt16) {
        self.device = device; self.key = key; self.mac = mac; self.hosts = hosts; self.port = port
    }
}

// MARK: iPhone → Mac

struct RemoteRequest: Codable {
    var id: Int
    var action: RemoteAction
}

enum RemoteAction: Codable, Equatable {
    /// With `fetch`, this connection only brings one file, so a big one does not hold up everything else.
    case hello(version: Int, device: UUID, name: String, proof: Data, fetch: RemoteFetch?)
    /// The new key from `welcome` is stored; the one from the QR code can go.
    case keySaved
    /// `id` is made on the iPhone, so a request sent twice after a lost connection starts one task.
    /// With `follows`, it is a reply to that task and its answer.
    case submit(id: UUID, text: String, follows: UUID?)
    case answer(prompt: UUID, RemoteAnswer)
    case cancel(UUID)
    case pause(UUID)
    case resume(UUID)
    /// Removes a finished task from the history on the Mac. Files it made stay.
    case delete(UUID)
    /// All finished tasks, except those that were not finished yet when the user was asked.
    case deleteFinished(keep: [UUID])
    /// Keep sending the details of these tasks; none to stop.
    case watch([UUID])
    /// Alerts through ntfy while the app is closed. The answer is the event `alerts`.
    case setAlerts(Bool)
    case testAlert
    /// Is the Mac still there? Also tells the Mac that the app has shown what it was sent last.
    case ping
    /// Keep the Mac awake while it is plugged in. The answer is the event `mac`.
    case setAwake(Bool)
    /// What is in a folder; nil for the places to start from.
    case list(String?)
}

/// `offset` and `stamp` continue a download that broke off, if the file is still the same.
struct RemoteFetch: Codable, Equatable {
    var path: String
    var offset: Int64 = 0
    var stamp: String?
}

/// "Always allow" is left out on purpose: lasting permissions are given only at the Mac.
enum RemoteAnswer: String, Codable {
    case allowOnce, allowForTask, deny
}

// MARK: Mac → iPhone

enum RemoteEvent: Codable, Equatable {
    case challenge(Data)
    case welcome(mac: String, hosts: [String], newKey: Data?)
    case refused(String)
    case reply(id: Int, task: UUID?, problem: String?)
    case state(RemoteState)
    case detail(RemoteDetail)
    /// The ntfy topic the Mac sends alerts to; nil when they are off.
    case alerts(topic: String?)
    case mac(RemoteMac)
    case folder(id: Int, RemoteFolder)
    /// The answer to `fetch`. The file's bytes from `offset` on follow, as plain data.
    case file(RemoteFileInfo)
}

/// What decides whether the Mac can be reached later.
struct RemoteMac: Codable, Equatable {
    var staysAwake: Bool
    var isPluggedIn: Bool
    var battery: Int?
    var opensAtLogin: Bool
}

nonisolated struct RemoteFolder: Codable, Equatable, Sendable {
    var name: String
    var place: String
    var items: [RemoteFile]
    /// Items left out because there are too many.
    var more = 0
}

nonisolated struct RemoteFile: Codable, Equatable, Identifiable, Hashable, Sendable {
    var path: String
    var name: String
    var isFolder: Bool
    var size: Int64
    var modified: Date
    var id: String { path }
}

nonisolated struct RemoteFileInfo: Codable, Equatable, Sendable {
    var name: String
    var size: Int64
    /// Changes when the file does.
    var stamp: String
    var offset: Int64
}

/// The first one after `welcome` holds all recent tasks, later ones only those that changed.
struct RemoteState: Codable, Equatable {
    var full: Bool
    var prompts: [RemotePrompt]
    var tasks: [RemoteTask]
    var removed: [UUID]
}

struct RemoteTask: Codable, Equatable, Identifiable {
    var id: UUID
    var title: String
    var status: TaskStatus
    /// One line: what happens now, why it waits, or the start of the result.
    var line: String
    var createdAt: Date
    var updatedAt: Date
    var scheduled: Bool
    /// The task this one is a reply to.
    var follows: UUID?
}

struct RemotePrompt: Codable, Equatable, Identifiable {
    struct Item: Codable, Equatable {
        var symbol: String
        var action: String
        var kind: String
        var place: String
        var why: String
        /// For commits and pushes: what exactly would change.
        var changes: CodeChanges?
    }
    var id: UUID
    var task: UUID
    var taskTitle: String
    var items: [Item]
    /// Deleting, sending, running commands and the like: asked every time, confirmed with Face ID.
    var risky: Bool
}

struct RemoteDetail: Codable, Equatable, Identifiable {
    struct Step: Codable, Equatable, Identifiable {
        enum State: String, Codable { case active, done, failed, waiting, skipped }
        var id: UUID
        var text: String
        var note: String?
        var state: State
    }
    struct Output: Codable, Equatable, Identifiable {
        var id: UUID
        var name: String
        var place: String
        var symbol: String
        var verified: Bool
        var path: String
        var isFolder: Bool
        /// Nil when it is gone or cannot be sent.
        var size: Int64?
    }
    var id: UUID
    var request: String
    var understanding: String?
    var plan: [Step]
    var steps: [Step]
    var stepCount: Int
    var result: String?
    /// Where Bimo's own checks disagree with the AI's account.
    var warnings: [String]
    var nextSteps: [String]
    var outputs: [Output]
    var duration: String?
}
