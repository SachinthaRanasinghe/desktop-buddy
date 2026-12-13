import Foundation

/// The robot's high-level animation states.
enum BuddyState: String, CaseIterable, Sendable {
    case idle
    case sleeping
    case focused
    case celebrating
    case onBreak
    case curious
    case encouraging

    /// Short-lived states that play over the base state and then expire.
    var isTransient: Bool {
        switch self {
        case .celebrating, .curious, .encouraging: true
        default: false
        }
    }

    /// Higher wins when two transient reactions compete.
    var transientPriority: Int {
        switch self {
        case .celebrating: 3
        case .encouraging: 2
        case .curious: 1
        default: 0
        }
    }
}
