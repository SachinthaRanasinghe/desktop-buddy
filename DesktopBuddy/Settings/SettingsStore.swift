import Foundation
import Observation

enum StartPosition: String, CaseIterable, Codable, Identifiable, Sendable {
    case remembered, bottomRight, bottomLeft, topRight, topLeft
    var id: String { rawValue }
    var title: String {
        switch self {
        case .remembered: "Where I left it"
        case .bottomRight: "Bottom right"
        case .bottomLeft: "Bottom left"
        case .topRight: "Top right"
        case .topLeft: "Top left"
        }
    }
}

/// User preferences, persisted in UserDefaults.
@Observable
final class SettingsStore {
    @ObservationIgnored private let defaults: UserDefaults

    // Companion
    var animationsEnabled: Bool { didSet { set(animationsEnabled, "animationsEnabled") } }
    var characterScale: Double { didSet { set(characterScale, "characterScale") } }
    var startPosition: StartPosition { didSet { set(startPosition.rawValue, "startPosition") } }
    var showOnAllSpaces: Bool { didSet { set(showOnAllSpaces, "showOnAllSpaces") } }
    var buddyVisible: Bool { didSet { set(buddyVisible, "buddyVisible") } }
    var clickThrough: Bool { didSet { set(clickThrough, "clickThrough") } }
    var reactToAppSwitches: Bool { didSet { set(reactToAppSwitches, "reactToAppSwitches") } }

    // Sound
    var soundEnabled: Bool { didSet { set(soundEnabled, "soundEnabled") } }
    var soundVolume: Double { didSet { set(soundVolume, "soundVolume") } }

    // Messages
    var chattiness: ChattinessLevel { didSet { set(chattiness.rawValue, "chattiness") } }
    var quietHours: QuietHours { didSet { setCodable(quietHours, "quietHours") } }

    // Sensitivity (minutes)
    var inactiveMinutes: Double { didSet { set(inactiveMinutes, "inactiveMinutes") } }
    var sleepMinutes: Double { didSet { set(sleepMinutes, "sleepMinutes") } }
    var longWorkMinutes: Double { didSet { set(longWorkMinutes, "longWorkMinutes") } }

    // Focus timer (minutes)
    var focusMinutes: Double { didSet { set(focusMinutes, "focusMinutes") } }
    var breakMinutes: Double { didSet { set(breakMinutes, "breakMinutes") } }
    var autoStartBreaks: Bool { didSet { set(autoStartBreaks, "autoStartBreaks") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        animationsEnabled = defaults.object(forKey: "animationsEnabled") as? Bool ?? true
        characterScale = defaults.object(forKey: "characterScale") as? Double ?? 1.0
        startPosition = StartPosition(rawValue: defaults.string(forKey: "startPosition") ?? "") ?? .remembered
        showOnAllSpaces = defaults.object(forKey: "showOnAllSpaces") as? Bool ?? true
        buddyVisible = defaults.object(forKey: "buddyVisible") as? Bool ?? true
        clickThrough = defaults.object(forKey: "clickThrough") as? Bool ?? false
        reactToAppSwitches = defaults.object(forKey: "reactToAppSwitches") as? Bool ?? true
        soundEnabled = defaults.object(forKey: "soundEnabled") as? Bool ?? true
        soundVolume = defaults.object(forKey: "soundVolume") as? Double ?? 0.5
        chattiness = ChattinessLevel(rawValue: defaults.string(forKey: "chattiness") ?? "") ?? .normal
        quietHours = (defaults.data(forKey: "quietHours"))
            .flatMap { try? JSONDecoder().decode(QuietHours.self, from: $0) } ?? QuietHours()
        inactiveMinutes = defaults.object(forKey: "inactiveMinutes") as? Double ?? 3
        sleepMinutes = defaults.object(forKey: "sleepMinutes") as? Double ?? 10
        longWorkMinutes = defaults.object(forKey: "longWorkMinutes") as? Double ?? 60
        focusMinutes = defaults.object(forKey: "focusMinutes") as? Double ?? 25
        breakMinutes = defaults.object(forKey: "breakMinutes") as? Double ?? 5
        autoStartBreaks = defaults.object(forKey: "autoStartBreaks") as? Bool ?? true
    }

    var activityThresholds: ActivityThresholds {
        ActivityThresholds(inactiveAfter: inactiveMinutes * 60,
                           sleepAfter: max(sleepMinutes, inactiveMinutes + 1) * 60,
                           restResetsAfter: 5 * 60,
                           longWorkAfter: longWorkMinutes * 60)
    }

    func resetToDefaults() {
        for key in ["animationsEnabled", "characterScale", "startPosition", "showOnAllSpaces",
                    "clickThrough", "reactToAppSwitches", "soundEnabled", "soundVolume", "chattiness",
                    "quietHours", "inactiveMinutes", "sleepMinutes", "longWorkMinutes", "focusMinutes",
                    "breakMinutes", "autoStartBreaks"] {
            defaults.removeObject(forKey: key)
        }
        let fresh = SettingsStore(defaults: defaults)
        animationsEnabled = fresh.animationsEnabled
        characterScale = fresh.characterScale
        startPosition = fresh.startPosition
        showOnAllSpaces = fresh.showOnAllSpaces
        clickThrough = fresh.clickThrough
        reactToAppSwitches = fresh.reactToAppSwitches
        soundEnabled = fresh.soundEnabled
        soundVolume = fresh.soundVolume
        chattiness = fresh.chattiness
        quietHours = fresh.quietHours
        inactiveMinutes = fresh.inactiveMinutes
        sleepMinutes = fresh.sleepMinutes
        longWorkMinutes = fresh.longWorkMinutes
        focusMinutes = fresh.focusMinutes
        breakMinutes = fresh.breakMinutes
        autoStartBreaks = fresh.autoStartBreaks
    }

    private func set(_ value: Any, _ key: String) { defaults.set(value, forKey: key) }
    private func setCodable<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
