import Foundation

/// What is different since the last look.
nonisolated struct WatchChange: Equatable, Sendable {
    var added: [String] = []
    var removed: [String] = []
    var changed: [String] = []
    var isEmpty: Bool { added.isEmpty && removed.isEmpty && changed.isEmpty }

    /// "2 new, 1 gone"
    var counts: String {
        [(added.count, "new"), (changed.count, "changed"), (removed.count, "gone")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
    }
}

/// Compares pages. Works on plain text lines, without AI.
nonisolated enum PageDiff {
    static func lines(of text: String) -> [String] {
        Array(text.split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }.prefix(6000))
    }

    /// "3 hours ago" becomes "4 hours ago" by itself, so ages do not count as changes.
    static func key(_ line: String) -> String {
        line.lowercased().replacingOccurrences(
            of: #"\b(?:(?:about |over |almost )?(?:\d+|an?|one)\+? ?(?:s|m|h|d|w|mo|y|secs?|mins?|hrs?|seconds?|minutes?|hours?|days?|weeks?|months?|years?) ago|just now)\b"#,
            with: "<age>", options: .regularExpression)
    }

    static func compare(_ old: [String], _ new: [String]) -> WatchChange {
        let before = Set(old.map(key)), after = Set(new.map(key))
        var seen = Set<String>()
        func pick(_ lines: [String], notIn other: Set<String>) -> [String] {
            lines.filter { let k = key($0); return !other.contains(k) && seen.insert(k).inserted }
        }
        return WatchChange(added: pick(new, notIn: before), removed: pick(old, notIn: after))
    }

    /// Keeps only changes seen in both of two readings, so advertisements that differ on every load are not reported.
    static func confirmed(_ first: WatchChange, _ second: WatchChange) -> WatchChange {
        let added = Set(first.added.map(key)), removed = Set(first.removed.map(key))
        return WatchChange(added: second.added.filter { added.contains(key($0)) }, removed: second.removed.filter { removed.contains(key($0)) })
    }

    /// The next baseline: only confirmed changes move it.
    static func apply(_ change: WatchChange, to old: [String]) -> [String] {
        let gone = Set(change.removed.map(key))
        return old.filter { !gone.contains(key($0)) } + change.added
    }

    static func matching(_ change: WatchChange, keywords: String) -> WatchChange {
        let words = keywords.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return change }
        func keep(_ line: String) -> Bool { let l = line.lowercased(); return words.contains { l.contains($0) } }
        return WatchChange(added: change.added.filter(keep), removed: change.removed.filter(keep))
    }
}

/// Looks at names, sizes and dates in a folder. Files are never opened.
nonisolated enum FolderScan {
    static let limit = 20_000
    static let unfinished: Set<String> = ["crdownload", "download", "part", "partial", "tmp"]

    static func scan(_ folder: URL, paths: PathPolicy, leavingOut: URL? = nil) throws -> [String: String] {
        // Fails here, instead of looking empty, when the folder is gone or not readable.
        _ = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey]
        var problem: Error?
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants, .producesRelativePathURLs],
                                                          errorHandler: { _, error in problem = error; return false }) else {
            throw CocoaError(.fileReadUnknown)
        }
        // The part of Bimo's own folder below the watched one, if it is inside.
        let own = leavingOut.flatMap { $0.path.hasPrefix(folder.path + "/") ? String($0.path.dropFirst(folder.path.count + 1)) : nil }
        var files: [String: String] = [:]
        while let url = walker.nextObject() as? URL {
            try Task.checkCancellation()
            let name = url.relativePath.hasSuffix("/") ? String(url.relativePath.dropLast()) : url.relativePath
            guard name != own, paths.isAllowed(url) else { walker.skipDescendants(); continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true && values?.isPackage != true { continue }
            guard !unfinished.contains(url.pathExtension.lowercased()) else { continue }
            guard files.count < limit else { throw ToolError.failed("This folder has more than \(limit) files. Watch a smaller folder.") }
            files[name] = "\(values?.fileSize ?? 0)|\(Int(values?.contentModificationDate?.timeIntervalSince1970 ?? 0))"
        }
        // A folder read halfway would look like files were removed.
        if let problem { throw problem }
        return files
    }

    static func compare(_ old: [String: String], _ new: [String: String]) -> WatchChange {
        WatchChange(added: new.keys.filter { old[$0] == nil }.sorted(), removed: old.keys.filter { new[$0] == nil }.sorted(),
                    changed: new.keys.filter { old[$0] != nil && old[$0] != new[$0] }.sorted())
    }
}

/// Reads a watched page in Bimo's browser. It only loads the address: nothing is clicked or typed.
enum PageReader {
    static func read(_ address: String, tab: BrowserTab) async throws -> [String] {
        let url = try WebPolicy.checkURL(address)
        let state: BrowserTab.PageState
        switch try await tab.navigate(to: url) {
        case .failed(let why): throw ToolError.failed(why)
        case .download: throw ToolError.failed("This address is a file download, not a page.")
        case .page(let page): state = page
        }
        if let status = state.httpStatus, status >= 400 { throw ToolError.failed("The site answered with an error (HTTP \(status)).") }
        let site = WebPolicy.site(of: url), arrived = WebPolicy.site(state.url)
        guard WebPolicy.matches(arrived, site) || WebPolicy.matches(site, arrived) else {
            throw ToolError.failed("The page now leads to \(arrived.isEmpty ? "another address" : arrived). It may need you to sign in, or it has moved.")
        }
        let page = try await tab.evaluate("""
            ({ text: ((document.body && document.body.innerText) || '').slice(0, 300000),
               asks: location.pathname !== \(JSONValue.string(url.path.isEmpty ? "/" : url.path).jsonString) && !!document.querySelector('input[type=password]') })
            """)
        if page["asks"]?.boolValue == true { throw ToolError.failed("The site asks you to sign in first (Settings, Agent, Browser).") }
        let lines = PageDiff.lines(of: page["text"]?.stringValue ?? "")
        guard !lines.isEmpty else { throw ToolError.failed("The page had no readable text.") }
        return lines
    }
}
