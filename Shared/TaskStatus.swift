import Foundation

enum TaskStatus: String, Codable, Sendable, CaseIterable {
    case queued, running, waitingForPermission, paused, interrupted
    case completed, partial, failed, cancelled

    var isFinished: Bool { [.completed, .partial, .failed, .cancelled].contains(self) }
    var isActive: Bool { self == .running || self == .waitingForPermission }
    var canResume: Bool { self == .paused || self == .interrupted }

    var title: String {
        switch self {
        case .queued: "Queued"
        case .running: "Working"
        case .waitingForPermission: "Waiting for your OK"
        case .paused: "Paused"
        case .interrupted: "Interrupted"
        case .completed: "Completed"
        case .partial: "Partly done"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }

    var symbol: String {
        switch self {
        case .queued: "clock"
        case .running: "gearshape.2"
        case .waitingForPermission: "hand.raised"
        case .paused: "pause.circle"
        case .interrupted: "exclamationmark.arrow.circlepath"
        case .completed: "checkmark.circle.fill"
        case .partial: "circle.lefthalf.filled"
        case .failed: "xmark.octagon.fill"
        case .cancelled: "stop.circle"
        }
    }
}
