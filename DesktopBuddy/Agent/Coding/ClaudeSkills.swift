import AVFoundation
import Foundation

/// A skill the user has installed for Claude Code.
struct ClaudeSkill: Equatable, Sendable {
    /// How the user and the AI call it: "brag", or "hyperframes:slideshow" for one that came with a plugin.
    var name: String
    var summary: String
    var folder: URL
    /// The user's own skills are handed to Claude Code as a plugin called "personal", because `--restricted` leaves them out.
    var isPersonal: Bool { !name.contains(":") }
    var command: String { isPersonal ? "\(ClaudeSkills.personal):\(name)" : name }
}

/// Finds the user's Claude skills and describes the walls they work in.
///
/// A skill needs commands, so Claude Code gets its command tool here, with its own sandbox around every command
/// (macOS's sandbox, like `ProjectRunner`) and no way to ask for a command outside it.
struct ClaudeSkills: Sendable {
    static let personal = "personal"
    /// The user's home folder, where Claude Code keeps skills and plugins.
    var home = FileManager.default.homeDirectoryForCurrentUser
    /// Programs that skills download. Never the user's own caches: what a walled-off command leaves there would run later without walls.
    var cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("DesktopBuddy/ClaudeSkills", isDirectory: true)

    private var claude: URL { home.appendingPathComponent(".claude", isDirectory: true) }

    // MARK: What is installed

    func installed() -> [ClaudeSkill] {
        var found: [ClaudeSkill] = [], seen = Set<String>()
        func add(_ folder: URL, prefix: String = "") {
            let name = prefix + folder.lastPathComponent
            guard let text = try? String(contentsOf: folder.appendingPathComponent("SKILL.md"), encoding: .utf8), Self.isName(name), seen.insert(name).inserted else { return }
            found.append(ClaudeSkill(name: name, summary: Self.summary(text), folder: folder.resolvingSymlinksInPath()))
        }
        let own = claude.appendingPathComponent("skills", isDirectory: true)
        folders(in: own).forEach { add($0) }
        // Skills from the user's claude.ai account.
        for account in folders(in: own.appendingPathComponent("synced", isDirectory: true)) { folders(in: account).forEach { add($0) } }
        for (plugin, root, listed) in plugins() {
            for place in listed ?? ["skills"] {
                let folder = root.appendingPathComponent(place, isDirectory: true).standardizedFileURL
                guard PathPolicy.isInside(folder, folder: root) else { continue }
                add(folder, prefix: plugin + ":")
                folders(in: folder).forEach { add($0, prefix: plugin + ":") }
            }
        }
        return found
    }

    /// Accepts the full name, or the short one when only one skill has it ("slideshow"), with or without "/".
    static func find(_ raw: String, in skills: [ClaudeSkill]) -> ClaudeSkill? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while name.hasPrefix("/") { name.removeFirst() }
        if name.hasPrefix(personal + ":") { name.removeFirst(personal.count + 1) }
        if let exact = skills.first(where: { $0.name.lowercased() == name }) { return exact }
        let short = skills.filter { $0.name.lowercased().hasSuffix(":" + name) }
        return short.count == 1 ? short[0] : nil
    }

    private static func isName(_ name: String) -> Bool { name.range(of: #"^[A-Za-z0-9._-]+(:[A-Za-z0-9._-]+)?$"#, options: .regularExpression) != nil }

    private func folders(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func json(_ path: String) -> JSONValue? {
        (try? Data(contentsOf: claude.appendingPathComponent(path))).flatMap { try? JSONValue.parse($0) }
    }

    /// Plugins the user has switched on ("name@marketplace").
    private var enabledPlugins: [String] {
        (json("settings.json")?["enabledPlugins"]?.objectValue ?? [:]).filter { $0.value.boolValue == true }.keys.sorted()
    }

    private func plugins() -> [(name: String, root: URL, skills: [String]?)] {
        let all = json("plugins/installed_plugins.json")?["plugins"]
        return enabledPlugins.compactMap { id in
            guard let entry = all?[id]?.arrayValue?.last, let path = entry["installPath"]?.stringValue else { return nil }
            return (String(id.prefix { $0 != "@" }), URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL,
                    entry["entryDeclarations"]?["skills"]?.arrayValue?.compactMap(\.stringValue))
        }
    }

    /// The description from the top of a SKILL.md, on one line.
    static func summary(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return "" }
        let top = lines.dropFirst().prefix { $0.trimmingCharacters(in: .whitespaces) != "---" }
        guard let start = top.firstIndex(where: { $0.hasPrefix("description:") }) else { return "" }
        var parts = [String(top[start].dropFirst("description:".count)).trimmingCharacters(in: .whitespaces)]
        if [">", "|", ">-", "|-", ""].contains(parts[0]) { parts = [] }
        parts += top[(start + 1)...].prefix { $0.hasPrefix(" ") || $0.hasPrefix("\t") }.map { $0.trimmingCharacters(in: .whitespaces) }
        return parts.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
    }

    // MARK: The walls

    /// Where skills get their programs, fonts and libraries. Anything else has to be named and is shown to the user.
    static let usualSites = ["registry.npmjs.org", "storage.googleapis.com", "cdn.jsdelivr.net", "fonts.googleapis.com", "fonts.gstatic.com",
                             "raw.githubusercontent.com", "pypi.org", "files.pythonhosted.org"]

    /// A plain website name. Not this Mac, not the home network, not "everything".
    static func checkSite(_ raw: String) throws -> String {
        var site = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for start in ["https://", "http://"] where site.hasPrefix(start) { site.removeFirst(start.count) }
        site = String(site.prefix { $0 != "/" })
        guard site.range(of: #"^(\*\.)?([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$"#, options: .regularExpression) != nil,
              site.range(of: #"(^|\.)(local|localhost|internal|lan|home|arpa)$|^\*\.[a-z]+$"#, options: .regularExpression) == nil else {
            throw ToolError.invalidInput("'\(raw.prefix(60))' is not a website name such as api.example.com")
        }
        return site
    }

    /// Characters with a meaning in Claude Code's path rules. With one of them in the path, a wall could have a gap.
    static func hasRuleCharacters(_ path: String) -> Bool { path.contains { "*?[]{}()!\\".contains($0) } }

    private static let secrets = [".env", ".env.*", "*.pem", "*.key", "*.p12", "*.pfx", "id_rsa*", "id_ed25519*", ".npmrc", ".netrc", ".git-credentials", "credentials.json"]

    var tools: URL { cache.appendingPathComponent("tools", isDirectory: true) }
    private var handed: URL { cache.appendingPathComponent("skills", isDirectory: true) }

    /// Claude Code's settings for one run. `source` can only be read.
    func settings(source: String?, skills: String?, tools: String, sites: [String]) -> JSONValue {
        let readOnly = [source, skills].compactMap { $0 }
        var deny = ["Edit(**/.git/**)"]
        for place in [""] + [source].compactMap({ $0 }).map({ "/\($0)/" }) { deny += Self.secrets.map { "Read(\(place)**/\($0))" } }
        deny += Self.secrets.prefix(2).map { "Edit(**/\($0))" } + readOnly.map { "Edit(/\($0)/**)" }
        func list(_ items: [String]) -> JSONValue { .array(items.map { .string($0) }) }
        return [
            "sandbox": [
                "enabled": true, "failIfUnavailable": true, "autoAllowBashIfSandboxed": true, "allowUnsandboxedCommands": false,
                "filesystem": ["allowWrite": list([tools]), "allowRead": list([tools] + readOnly), "denyWrite": list(readOnly)],
                // Video tools show their pages from a small server on this Mac. Bimo's own browser is closed meanwhile.
                "network": ["allowLocalBinding": true, "strictAllowlist": true, "allowedDomains": list(Self.usualSites + sites)],
            ],
            "permissions": ["blockReadsOutsideWorkingDirectories": true, "blockWritesOutsideWorkingDirectories": true,
                            // Otherwise commands that only name a read-only folder wait for an answer nobody can give. They stay in the sandbox.
                            "allow": ["Bash"], "deny": list(deny)],
            // Hooks run outside the sandbox.
            "disableAllHooks": true,
            "enabledPlugins": .object(Dictionary(uniqueKeysWithValues: enabledPlugins.map { ($0, .bool(true)) })),
        ]
    }

    /// Programs look for their downloads in Bimo's own folder, and use the sandbox's way to the internet.
    func environment() -> [String: String] {
        var env = ClaudeCode.environment()
        for (name, folder) in ["npm_config_cache": "npm", "HYPERFRAMES_CACHE_DIR": "hyperframes", "PUPPETEER_CACHE_DIR": "puppeteer",
                               "PLAYWRIGHT_BROWSERS_PATH": "playwright", "UV_CACHE_DIR": "uv", "PIP_CACHE_DIR": "pip"] {
            env[name] = tools.appendingPathComponent(folder).path
        }
        env.merge(["NODE_USE_ENV_PROXY": "1", "DO_NOT_TRACK": "1", "HYPERFRAMES_NO_TELEMETRY": "1", "npm_config_update_notifier": "false",
                   "BASH_DEFAULT_TIMEOUT_MS": "600000", "BASH_MAX_TIMEOUT_MS": "1800000"]) { $1 }
        return env
    }

    /// A fresh copy of the user's own skills as a plugin, so a run can never change the originals. nil when there are none.
    func handOver(_ skills: [ClaudeSkill]) throws -> URL? {
        let fm = FileManager.default
        try? fm.removeItem(at: handed)
        try fm.createDirectory(at: tools, withIntermediateDirectories: true)
        let own = skills.filter(\.isPersonal)
        guard !own.isEmpty else { return nil }
        let manifest = handed.appendingPathComponent(".claude-plugin", isDirectory: true), list = handed.appendingPathComponent("skills", isDirectory: true)
        try fm.createDirectory(at: manifest, withIntermediateDirectories: true)
        try fm.createDirectory(at: list, withIntermediateDirectories: true)
        try Data(#"{"name":"\#(Self.personal)","version":"1.0.0","description":"The user's own skills"}"#.utf8).write(to: manifest.appendingPathComponent("plugin.json"))
        for skill in own { try fm.copyItem(at: skill.folder, to: list.appendingPathComponent(skill.name, isDirectory: true)) }
        return handed
    }
}

/// Whether a video file is really a video.
enum VideoCheck {
    nonisolated static let extensions: Set<String> = ["mp4", "mov", "m4v", "webm"]
    nonisolated static func isVideo(_ path: String) -> Bool { extensions.contains((path as NSString).pathExtension.lowercased()) }

    static func check(_ url: URL) async -> FileCheck {
        let size = ByteCountFormatter.string(fromByteCount: Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), countStyle: .file)
        // macOS cannot open WebM this way, so that one is only known to be there.
        if url.pathExtension.lowercased() == "webm" { return FileCheck(ok: true, note: "Exists, \(size); not opened (WebM)") }
        let asset = AVURLAsset(url: url)
        guard let (duration, playable) = try? await asset.load(.duration, .isPlayable), playable, duration.seconds > 0.1,
              let picture = try? await asset.loadTracks(withMediaType: .video).first, let shape = try? await picture.load(.naturalSize) else {
            return FileCheck(ok: false, note: "The video does not open.")
        }
        let sound = (try? await asset.loadTracks(withMediaType: .audio).isEmpty) == false
        let seconds = duration.seconds.formatted(.number.precision(.fractionLength(0...1)))
        return FileCheck(ok: true, note: "Opens: \(seconds) s, \(Int(abs(shape.width)))×\(Int(abs(shape.height))), \(sound ? "with sound" : "no sound"), \(size)")
    }
}
