import Foundation

/// What a commit or push would change, for the user to look at before saying yes. Compiled into both apps.
nonisolated struct CodeChanges: Codable, Equatable, Sendable {
    struct File: Codable, Equatable, Identifiable, Sendable {
        var path: String
        /// Lines; nil for pictures and other files that are not text.
        var added: Int?
        var removed: Int?
        var isNew = false
        var isDeleted = false
        var id: String { path }
    }
    var files: [File]
    /// Files left out of the list because there are too many.
    var more = 0
    /// Commits made earlier that would go online too.
    var earlier: [String] = []
    /// The changed lines, as Git shows them.
    var diff: String
    /// The text above is not everything.
    var isCut = false
    /// Things to look at before saying yes.
    var warnings: [String] = []

    /// Code can hold invisible characters that make a line look like something else.
    static func visible(_ text: String, limit: Int = 300) -> String {
        let clean = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            if scalar == "\t" { return " " }
            return switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned: "\u{FFFD}"
            default: scalar
            }
        }))
        return clean.count > limit ? clean.prefix(limit) + "…" : clean
    }
}
