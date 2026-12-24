import Foundation

/// Decides which paths the agent may touch at all, before any permission question is asked.
/// Phase 1 keeps the agent inside the user's home folder and away from credentials and app data.
nonisolated struct PathPolicy: Sendable {
    let home: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home.resolvingSymlinksInPath().standardizedFileURL
    }

    enum Violation: Error, Equatable, LocalizedError {
        case outsideHome(String)
        case sensitive(String)
        case invalid(String)

        var errorDescription: String? {
            switch self {
            case .outsideHome(let p): "\(p) is outside your home folder. Bimo only works inside your home folder."
            case .sensitive(let p): "\(p) may hold passwords, keys, app data or start-up settings, so Bimo never touches it."
            case .invalid(let p): "\(p) is not a valid path."
            }
        }
    }

    /// Folders under home that are always off limits.
    private static let blockedFolders = [
        "Library", ".ssh", ".gnupg", ".aws", ".azure", ".kube", ".docker", ".config/gcloud", ".config/gh",
        ".password-store", ".local/share/keyrings", "Applications",
    ]
    /// File names that usually hold secrets.
    private static let blockedNames: [String] = [".netrc", ".npmrc", ".pypirc", ".git-credentials", "id_rsa", "id_ed25519",
                                                 "id_ecdsa", "credentials", "credentials.json", ".pgpass"]
    private static let blockedExtensions: Set<String> = ["pem", "p12", "pfx", "key", "keychain", "keychain-db", "kdbx",
                                                          "mobileprovision", "cer"]

    /// Turns user/model input ("~/Downloads/a.pdf", relative paths, symlinks) into a checked absolute URL.
    /// Relative paths resolve against `base` (the task's output folder).
    func resolve(_ raw: String, relativeTo base: URL? = nil) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { throw Violation.invalid(raw) }
        var url: URL
        if trimmed == "~" {
            url = home
        } else if trimmed.hasPrefix("~/") {
            url = home.appendingPathComponent(String(trimmed.dropFirst(2)))
        } else if trimmed.hasPrefix("/") {
            url = URL(fileURLWithPath: trimmed)
        } else if let base {
            url = base.appendingPathComponent(trimmed)
        } else {
            url = home.appendingPathComponent(trimmed)
        }
        url = Self.canonical(url)
        try check(url)
        return url
    }

    /// Standardizes and resolves symlinks, including for paths whose last parts do not exist yet.
    static func canonical(_ url: URL) -> URL {
        let standard = url.standardizedFileURL
        var existing = standard
        var tail: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path) && existing.pathComponents.count > 1 {
            tail.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var resolved = existing.resolvingSymlinksInPath()
        for part in tail { resolved.appendPathComponent(part) }
        return resolved.standardizedFileURL
    }

    func check(_ url: URL) throws {
        let path = url.path
        let homePath = home.path
        guard path == homePath || path.hasPrefix(homePath + "/") else { throw Violation.outsideHome(display(url)) }
        let relative = String(path.dropFirst(homePath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let lower = relative.lowercased()
        for folder in Self.blockedFolders where lower == folder.lowercased() || lower.hasPrefix(folder.lowercased() + "/") {
            throw Violation.sensitive(display(url))
        }
        // Hidden items directly in the home folder are settings that programs read and run (.zshrc, .gitconfig, .claude);
        // Git runs what is in .git. Writing there would run commands outside every other check.
        let parts = lower.split(separator: "/")
        if parts.first?.hasPrefix(".") == true || parts.contains(".git") { throw Violation.sensitive(display(url)) }
        let name = url.lastPathComponent.lowercased()
        if Self.blockedNames.contains(name) || name.hasPrefix(".env") || name.hasPrefix("id_rsa")
            || Self.blockedExtensions.contains(url.pathExtension.lowercased()) {
            throw Violation.sensitive(display(url))
        }
    }

    func isAllowed(_ url: URL) -> Bool { (try? check(Self.canonical(url))) != nil }

    /// "~/Downloads/a.pdf" style text for people.
    func display(_ url: URL) -> String {
        let path = url.path
        if path == home.path { return "~" }
        if path.hasPrefix(home.path + "/") { return "~/" + path.dropFirst(home.path.count + 1) }
        return path
    }

    /// True when `url` is `folder` or inside it.
    static func isInside(_ url: URL, folder: URL) -> Bool {
        let p = url.standardizedFileURL.path, f = folder.standardizedFileURL.path
        return p == f || p.hasPrefix(f.hasSuffix("/") ? f : f + "/")
    }
}
