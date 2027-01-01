import Foundation
import Observation

/// Kinds of access the agent can ask for.
enum PermissionCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case fileRead, fileWrite, fileDelete, appRead, appControl, sensitiveAppAction, browser, browserAction, codingAgent, claudeSkill, terminal, publishCode, systemSettings, externalCommunication

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fileRead: "Read files"
        case .fileWrite: "Create, edit and move files"
        case .fileDelete: "Move files to the Trash"
        case .appRead: "Look at an app"
        case .appControl: "Open and control apps"
        case .sensitiveAppAction: "Delete, replace, save or confirm in an app"
        case .browser: "Visit websites"
        case .browserAction: "Click and type on a website"
        case .codingAgent: "Build software with Claude Code"
        case .claudeSkill: "Use a Claude skill"
        case .terminal: "Run commands"
        case .publishCode: "Commit and push code"
        case .systemSettings: "Change system settings"
        case .externalCommunication: "Send, submit, publish or buy"
        }
    }

    var symbol: String {
        switch self {
        case .fileRead: "doc.text.magnifyingglass"
        case .fileWrite: "square.and.pencil"
        case .fileDelete: "trash"
        case .appRead: "macwindow.badge.plus"
        case .appControl: "macwindow"
        case .sensitiveAppAction: "exclamationmark.triangle"
        case .browser: "globe"
        case .browserAction: "cursorarrow.click"
        case .codingAgent: "hammer"
        case .claudeSkill: "wand.and.stars"
        case .terminal: "terminal"
        case .publishCode: "arrow.up.circle"
        case .systemSettings: "gearshape"
        case .externalCommunication: "paperplane"
        }
    }

    /// Why Bimo would need this, shown with every request.
    var explanation: String {
        switch self {
        case .fileRead: "Bimo needs to look at these files to understand them. Nothing is changed."
        case .fileWrite: "Bimo needs to create or change files here to do the task."
        case .fileDelete: "Items go to the Trash, so you can put them back. Nothing is erased for good."
        case .appRead: "Bimo reads the text and controls in this app's window. With an online AI provider, that text is sent to it."
        case .appControl: "Bimo needs to open or operate an app on your Mac."
        case .sensitiveAppAction: "This may delete, replace or save something in the app, and might not be undoable."
        case .browser: "Bimo reads web pages in its own Chrome profile (not yours). Nothing is clicked, typed or sent."
        case .browserAction: "Bimo needs to click links and buttons or fill in fields on this site. Anything that sends, submits or buys is asked separately."
        case .codingAgent: "Claude Code reads and edits files in this project folder only. The instructions and project files are sent to Anthropic, and it uses your Claude plan. Claude Code cannot run commands."
        case .claudeSkill: "Claude works on its own and runs commands without asking about each one. They are walled off: they can change only the folder named here, and cannot read your other files, control apps or use your passwords. They can reach the websites named here and other programs' ports on this Mac. What Claude reads is sent to Anthropic, and it uses your Claude plan, for a video quite a lot of it."
        case .terminal: "The command is walled off: it can change only this project folder and cannot read your other files, control apps or use your passwords."
        case .publishCode: "Exactly these changes are committed. When they are pushed, everyone who can see the repository on GitHub can see them, and a website connected to it may update."
        case .systemSettings: "This changes how your Mac is set up."
        case .externalCommunication: "This reaches other people or services and cannot be taken back."
        }
    }

    /// Hard gates are asked every single time and can never be granted permanently.
    var isHardGate: Bool {
        switch self {
        case .fileDelete, .sensitiveAppAction, .claudeSkill, .terminal, .publishCode, .systemSettings, .externalCommunication: true
        default: false
        }
    }
}

/// One thing the agent wants to do that needs approval.
struct PermissionRequest: Codable, Equatable, Sendable {
    var category: PermissionCategory
    /// Folder (absolute path), app or site the request is about.
    var scope: String
    /// Plain description of the exact action, e.g. "Move 12 files into ~/Downloads/Invoices".
    var action: String
    /// For code: what exactly would change.
    var changes: CodeChanges?
}

/// How a scope is shown to people: a folder as ~/..., a website or app by name.
func displayScope(_ scope: String, paths: PathPolicy) -> String {
    if AppScope.isApp(scope) { return AppScope.display(scope) }
    return WebScope.isWeb(scope) ? WebScope.display(scope) : paths.display(URL(fileURLWithPath: scope))
}

/// How long an approval lasts.
enum GrantDuration: String, Codable, Sendable {
    case thisTask, always
}

struct PermissionGrant: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var category: PermissionCategory
    /// Folder path. A grant covers the folder and everything inside it.
    var scope: String
    var duration: GrantDuration
    var taskID: UUID?
    var grantedAt: Date

    func covers(_ request: PermissionRequest, taskID: UUID) -> Bool {
        guard request.category == category, !category.isHardGate else { return false }
        if duration == .thisTask && self.taskID != taskID { return false }
        if AppScope.isApp(scope) || AppScope.isApp(request.scope) { return scope == request.scope }
        if WebScope.isWeb(scope) || WebScope.isWeb(request.scope) { return WebScope.covers(grant: scope, request: request.scope) }
        return PathPolicy.isInside(URL(fileURLWithPath: request.scope), folder: URL(fileURLWithPath: scope))
    }
}

/// The user's answer to a permission prompt.
enum PermissionDecision: String, Codable, Sendable {
    case allowOnce, allowForTask, allowAlways, deny

    var allows: Bool { self != .deny }
}

/// Remembered approvals. Built-in grants (Bimo's own workspace) are not stored and cannot be removed.
@Observable
final class PermissionGrantStore {
    private(set) var grants: [PermissionGrant] = []
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored let builtIn: [PermissionGrant]

    init(fileURL: URL?, builtIn: [PermissionGrant]) {
        self.fileURL = fileURL
        self.builtIn = builtIn
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder.agent.decode([PermissionGrant].self, from: data) {
            // Task-only grants do not survive a restart.
            grants = saved.filter { $0.duration == .always }
        }
    }

    func isCovered(_ request: PermissionRequest, taskID: UUID) -> Bool {
        (builtIn + grants).contains { $0.covers(request, taskID: taskID) }
    }

    func add(_ request: PermissionRequest, duration: GrantDuration, taskID: UUID, now: Date = .now) {
        guard !request.category.isHardGate else { return }
        grants.append(PermissionGrant(category: request.category, scope: request.scope, duration: duration,
                                      taskID: duration == .thisTask ? taskID : nil, grantedAt: now))
        save()
    }

    func revoke(_ id: UUID) {
        grants.removeAll { $0.id == id }
        save()
    }

    func endTask(_ taskID: UUID) {
        grants.removeAll { $0.taskID == taskID && $0.duration == .thisTask }
    }

    var permanentGrants: [PermissionGrant] { grants.filter { $0.duration == .always } }

    private func save() {
        guard let fileURL else { return }
        let always = grants.filter { $0.duration == .always }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder.agent.encode(always).write(to: fileURL, options: .atomic)
    }
}

extension JSONEncoder {
    static var agent: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

extension JSONDecoder {
    static var agent: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
