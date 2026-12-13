import Foundation

/// Situations the buddy can talk about.
enum BuddyMoment: String, CaseIterable, Sendable {
    case welcomeBack
    case focusStarted
    case focusCompleted
    case focusStoppedEarly
    case taskCompleted
    case allTasksDone
    case longWork
    case inactive
    case appSwitched
    case breakStarted
    case breakOver
    case greeting
    case poke
    case encouragement
    case dragged

    /// Direct reactions to something the user just did. These ignore the chattiness
    /// cooldown, because silence would feel broken.
    var isUserInitiated: Bool {
        switch self {
        case .focusStarted, .focusCompleted, .focusStoppedEarly, .taskCompleted, .allTasksDone,
             .poke, .dragged, .breakStarted, .breakOver, .greeting:
            true
        default:
            false
        }
    }

    /// Minimum seconds between two messages of this kind.
    var ownCooldown: TimeInterval {
        switch self {
        case .appSwitched: 20 * 60
        case .encouragement: 15 * 60
        case .inactive: 10 * 60
        case .welcomeBack: 5 * 60
        case .longWork: 20 * 60
        case .poke, .dragged: 4
        default: 0
        }
    }
}

enum ChattinessLevel: String, CaseIterable, Codable, Identifiable, Sendable {
    case quiet, normal, chatty
    var id: String { rawValue }
    var title: String {
        switch self {
        case .quiet: "Quiet"
        case .normal: "Normal"
        case .chatty: "Chatty"
        }
    }
    /// Minimum seconds between automatic (not user-initiated) messages.
    var automaticInterval: TimeInterval {
        switch self {
        case .quiet: 15 * 60
        case .normal: 5 * 60
        case .chatty: 90
        }
    }
}

/// Picks what the buddy says. Avoids repeating recent lines and respects cooldowns,
/// chattiness and quiet hours.
struct MessageEngine {
    var catalog: [BuddyMoment: [String]] = MessageCatalog.lines
    var chattiness: ChattinessLevel = .normal
    var quietHours = QuietHours()

    private var lastShown: [BuddyMoment: Date] = [:]
    private var lastAutomatic: Date?
    private var recentLines: [BuddyMoment: [String]] = [:]

    /// Returns a line to show, or nil if the buddy should stay quiet right now.
    mutating func line<G: RandomNumberGenerator>(for moment: BuddyMoment, now: Date,
                                                 using generator: inout G) -> String? {
        guard let options = catalog[moment], !options.isEmpty else { return nil }
        if quietHours.contains(now) && !moment.isUserInitiated { return nil }
        if let last = lastShown[moment], now.timeIntervalSince(last) < moment.ownCooldown { return nil }
        if !moment.isUserInitiated, let last = lastAutomatic,
           now.timeIntervalSince(last) < chattiness.automaticInterval {
            return nil
        }

        // Avoid the most recent lines for this moment (up to half the pool).
        let memory = max(0, min(options.count - 1, options.count / 2 + 1))
        let recent = recentLines[moment, default: []]
        let fresh = options.filter { !recent.suffix(memory).contains($0) }
        let pool = fresh.isEmpty ? options : fresh
        let choice = pool[Int.random(in: 0..<pool.count, using: &generator)]

        lastShown[moment] = now
        if !moment.isUserInitiated { lastAutomatic = now }
        recentLines[moment, default: []].append(choice)
        if recentLines[moment]!.count > 8 { recentLines[moment]!.removeFirst() }
        return choice
    }

    mutating func line(for moment: BuddyMoment, now: Date) -> String? {
        var generator = SystemRandomNumberGenerator()
        return line(for: moment, now: now, using: &generator)
    }
}
