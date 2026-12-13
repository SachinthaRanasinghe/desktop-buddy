import Foundation

/// A daily window (by hour) when the buddy stays silent. Handles windows that cross midnight.
struct QuietHours: Codable, Equatable, Sendable {
    var enabled = false
    var startHour = 22
    var endHour = 8

    func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard enabled, startHour != endHour else { return false }
        let hour = calendar.component(.hour, from: date)
        if startHour < endHour { return hour >= startHour && hour < endHour }
        return hour >= startHour || hour < endHour
    }
}
