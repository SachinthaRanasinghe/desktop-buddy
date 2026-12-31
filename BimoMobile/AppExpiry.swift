import Foundation

/// Apps installed with a free Apple account stop working after 7 days. The date is in the app itself.
nonisolated enum AppExpiry {
    static let date: Date? = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }.flatMap(read)

    /// The signed file has a readable property list in the middle.
    static func read(_ data: Data) -> Date? {
        guard let start = data.range(of: Data("<?xml".utf8)), let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let list = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any]
        return list?["ExpirationDate"] as? Date
    }

    static func isSoon(_ date: Date?, now: Date = .now) -> Bool { date.map { $0.timeIntervalSince(now) < 2 * 86_400 } ?? false }
}
