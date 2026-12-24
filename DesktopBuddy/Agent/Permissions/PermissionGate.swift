import Foundation
import Observation

/// A question waiting for the user.
struct PermissionPrompt: Identifiable, Equatable {
    let id = UUID()
    let taskID: UUID
    let taskTitle: String
    let requests: [PermissionRequest]
    let createdAt: Date

    var hasHardGate: Bool { requests.contains { $0.category.isHardGate } }
}

/// Every tool call passes through here before it runs. Covered requests pass silently;
/// anything else waits for the user's answer, for as long as it takes.
@Observable
final class PermissionGate {
    let grants: PermissionGrantStore
    private(set) var pending: [PermissionPrompt] = []
    @ObservationIgnored private var waiting: [UUID: CheckedContinuation<PermissionDecision, Never>] = [:]

    /// Called when a new question appears (to open the window, let Bimo speak).
    @ObservationIgnored var onPrompt: ((PermissionPrompt) -> Void)?
    /// Answers prompts without a person. Used only by tests and the debug command-line runner.
    @ObservationIgnored var autoResponder: ((PermissionPrompt) -> PermissionDecision)?

    init(grants: PermissionGrantStore) {
        self.grants = grants
    }

    /// The question as shown. Button names and file names come from others: line breaks or invisible characters
    /// in them must not make the question look like something else.
    static func shown(_ text: String) -> String {
        let clean = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned: " "
            default: scalar
            }
        })).split(separator: " ").joined(separator: " ")
        return clean.count > 900 ? "\(clean.prefix(900))… (\(clean.count - 900) more characters)" : clean
    }

    /// Returns the decision covering all `requests`. `.allowOnce` when everything was already granted.
    func authorize(_ requests: [PermissionRequest], taskID: UUID, taskTitle: String) async -> PermissionDecision {
        var seen = Set<String>()
        let open = requests.filter { request in
            guard !grants.isCovered(request, taskID: taskID) else { return false }
            return seen.insert("\(request.category.rawValue)|\(request.scope)|\(request.action)").inserted
        }
        guard !open.isEmpty else { return .allowOnce }

        let prompt = PermissionPrompt(taskID: taskID, taskTitle: taskTitle, requests: open.map { var r = $0; r.action = Self.shown(r.action); return r }, createdAt: .now)
        var decision: PermissionDecision
        if let autoResponder {
            decision = autoResponder(prompt)
        } else {
            decision = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    waiting[prompt.id] = continuation
                    pending.append(prompt)
                    onPrompt?(prompt)
                }
            } onCancel: {
                Task { @MainActor [weak self] in self?.answer(prompt.id, with: .deny) }
            }
        }
        // Hard gates are only ever approved once.
        if prompt.hasHardGate && decision.allows { decision = .allowOnce }
        switch decision {
        case .allowForTask: open.forEach { grants.add($0, duration: .thisTask, taskID: taskID) }
        case .allowAlways: open.forEach { grants.add($0, duration: .always, taskID: taskID) }
        default: break
        }
        return decision
    }

    func answer(_ promptID: UUID, with decision: PermissionDecision) {
        pending.removeAll { $0.id == promptID }
        waiting.removeValue(forKey: promptID)?.resume(returning: decision)
    }

    /// Denies every open question of one task (used when it is cancelled or paused).
    func denyAll(taskID: UUID) {
        for prompt in pending where prompt.taskID == taskID { answer(prompt.id, with: .deny) }
    }

    func prompt(for taskID: UUID) -> PermissionPrompt? { pending.first { $0.taskID == taskID } }
}
