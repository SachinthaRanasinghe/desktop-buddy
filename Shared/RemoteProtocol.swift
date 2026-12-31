import CryptoKit
import Foundation

/// What Bimo on the Mac and the iPhone app say to each other. Compiled into both.
enum Remote {
    /// Raised when old and new apps can no longer understand each other.
    static let version = 1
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
    case hello(version: Int, device: UUID, name: String, proof: Data)
    /// The new key from `welcome` is stored; the one from the QR code can go.
    case keySaved
    /// `id` is made on the iPhone, so a request sent twice after a lost connection starts one task.
    case submit(id: UUID, text: String)
    case answer(prompt: UUID, RemoteAnswer)
    case cancel(UUID)
    case pause(UUID)
    case resume(UUID)
    /// Keep sending the details of this task; nil to stop.
    case watch(UUID?)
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
}

struct RemotePrompt: Codable, Equatable, Identifiable {
    struct Item: Codable, Equatable {
        var symbol: String
        var action: String
        var kind: String
        var place: String
        var why: String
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
