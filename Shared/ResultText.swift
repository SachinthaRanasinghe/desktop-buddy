import Foundation
import SwiftUI

enum ResultText {
    /// Bold, code and links as Markdown. Text the AI wrote may quote web pages, so links are shown but not clickable.
    static func formatted(_ text: String) -> AttributedString {
        var out = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        out.link = nil
        return out
    }
}
