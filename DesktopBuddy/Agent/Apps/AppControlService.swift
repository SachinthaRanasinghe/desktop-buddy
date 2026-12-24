import Foundation

/// The parts of macOS that app control needs. `MacAppDriver` is the real one; tests use a fake.
protocol AppDriver: AnyObject {
    /// Whether macOS lets Bimo use Accessibility (System Settings → Privacy & Security → Accessibility).
    var isTrusted: Bool { get }
    /// While the screen is locked, macOS hides every window from Accessibility.
    var isScreenLocked: Bool { get }
    /// Shows the macOS prompt that leads to that setting.
    func requestTrust()
    func runningApps() -> [AppTarget]
    func installedApps() -> [AppTarget]
    /// Starts the app if needed and brings it to the front.
    func launch(_ app: AppTarget) async throws -> AppTarget
    func isRunning(_ app: AppTarget) -> Bool
    /// Reads the front window and numbers its controls (numbers stay valid until the next read).
    /// `everything` includes list rows that are scrolled out of view. Without `renumber` it only looks.
    func read(_ app: AppTarget, everything: Bool, renumber: Bool) async throws -> AppSnapshot
    func element(_ ref: Int, in app: AppTarget) async -> AppElement?
    func focusedElement(in app: AppTarget) async -> AppElement?
    func defaultButton(in app: AppTarget) async -> AppElement?
    func press(_ ref: Int, in app: AppTarget) async throws
    /// Returns the field's value afterwards.
    func type(_ text: String, into ref: Int, replace: Bool, in app: AppTarget) async throws -> String
    func press(_ keys: KeyCombo, in app: AppTarget) async throws
    func lookUpMenu(_ path: [String], in app: AppTarget) async throws -> AppMenuLookup
    func pressMenu(_ path: [String], in app: AppTarget) async throws
}

/// The app one task is working in.
final class AppSession {
    var app: AppTarget
    /// The controls as they were when permission was asked.
    var judged: [Int: AppElement] = [:]
    /// What was asked for the pending key press and menu command; they must still hold when it happens.
    var keyVerdict: AppPolicy.Verdict?
    var menuPath: [String]?
    init(app: AppTarget) { self.app = app }
}

/// Lets tasks read and operate other apps. Holds which app each task is using.
final class AppControlService {
    let driver: AppDriver
    /// The user's setting. When off, tasks are not offered the app tools.
    var allowed = true
    /// How long to let an app react before looking again. Zero in tests.
    var settleTime = 0.4
    private var sessions: [UUID: AppSession] = [:]

    init(driver: AppDriver) { self.driver = driver }

    static let notTrusted = """
        macOS does not let Bimo operate apps yet. The user must turn on Desktop Buddy in System Settings > Privacy & Security > \
        Accessibility (there is a button in Bimo's Settings > Agent > Apps). Say this in next_steps and do the parts that do not need it.
        """

    func checkReady() throws {
        guard allowed else { throw ToolError.notAllowed("Using other apps is turned off in Bimo's settings.") }
        guard driver.isTrusted else { throw ToolError.failed(Self.notTrusted) }
        guard !driver.isScreenLocked else {
            throw ToolError.failed("The Mac's screen is locked, so apps cannot be seen or used. Do the parts that need no app, and say in next_steps that this part needs the Mac unlocked.")
        }
    }

    /// Finds an app by name: running apps first, then installed ones. Blocked apps are refused here.
    func find(_ name: String) throws -> AppTarget {
        let wanted = Self.normalize(name)
        let running = driver.runningApps(), installed = driver.installedApps()
        let all = running + installed.filter { app in !running.contains { $0.bundleID == app.bundleID } }
        var matches = all.filter { Self.normalize($0.name) == wanted || $0.bundleID.lowercased() == wanted }
        if matches.isEmpty {
            matches = all.filter { let n = Self.normalize($0.name); return n.hasPrefix(wanted + " ") || n.hasSuffix(" " + wanted) }
            if matches.count > 1 {
                throw ToolError.failed("Several apps match “\(name)”: \(matches.map(\.name).sorted().joined(separator: ", ")). Use the exact name.")
            }
        }
        guard let app = matches.first else {
            let words = Set(wanted.split(separator: " ").map(String.init).filter { $0.count > 2 })
            let close = all.map(\.name).filter { n in words.contains { Self.normalize(n).contains($0) } }.sorted().prefix(6)
            throw ToolError.failed("No app called “\(name)” is installed." + (close.isEmpty ? "" : " Similar: \(close.joined(separator: ", "))."))
        }
        if case .blocked(let why) = AppPolicy.access(app.bundleID) { throw ToolError.notAllowed(why) }
        return app
    }

    static func normalize(_ name: String) -> String {
        var n = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if n.hasSuffix(".app") { n.removeLast(4) }
        return n
    }

    func session(for taskID: UUID) throws -> AppSession {
        guard let session = sessions[taskID] else { throw ToolError.failed("No app is open in this task. Use open_app first.") }
        guard driver.isRunning(session.app) else {
            sessions[taskID] = nil
            throw ToolError.failed("\(session.app.name) is no longer running. Use open_app to start it again.")
        }
        return session
    }

    func existingSession(for taskID: UUID) -> AppSession? { sessions[taskID] }

    func open(_ app: AppTarget, for taskID: UUID) async throws -> AppSession {
        let session = AppSession(app: try await driver.launch(app))
        sessions[taskID] = session
        return session
    }

    /// Reads the window and forgets what was judged before, since the numbers are new.
    func read(_ session: AppSession, everything: Bool = false) async throws -> AppSnapshot {
        var snapshot = try await driver.read(session.app, everything: everything, renumber: true)
        // Some windows, such as macOS's Open window, appear first and are filled a moment later.
        for _ in 0..<6 where snapshot.window != nil && snapshot.items.isEmpty {
            try await Task.sleep(for: .seconds(settleTime))
            snapshot = try await driver.read(session.app, everything: everything, renumber: true)
        }
        session.judged = [:]
        return snapshot
    }

    /// The window right before an action, to compare with afterwards.
    func baseline(_ session: AppSession) async throws -> AppSnapshot {
        try await driver.read(session.app, everything: false, renumber: false)
    }

    /// Waits for the app to react to an action, then reads it. `changed` compares it with the window before.
    func readAfterAction(_ session: AppSession, before: AppSnapshot) async throws -> (snapshot: AppSnapshot, changed: Bool) {
        var snapshot = AppSnapshot()
        for _ in 0..<3 {
            try await Task.sleep(for: .seconds(settleTime))
            snapshot = try await read(session)
            if snapshot != before { return (snapshot, true) }
        }
        return (snapshot, false)
    }

    func endTask(_ taskID: UUID) { sessions[taskID] = nil }

    /// Whether a request is about using an app, e.g. "in Notes", "open TextEdit" or "the Music app".
    /// Decides if small local models are offered the app tools, which cost them scarce memory.
    func isMentioned(in request: String) -> Bool {
        if request.range(of: #"\b(apps?|applications?)\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        let names = Set((driver.runningApps() + driver.installedApps()).map(\.name))
        return names.contains { name in
            request.range(of: #"\b(?i:open|launch|start|quit|in|into|using|use|with|from|to|on)\s+(?i:the\s+|my\s+)?"#
                          + NSRegularExpression.escapedPattern(for: name) + #"\b"#, options: .regularExpression) != nil
        }
    }
}
