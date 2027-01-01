import Foundation

/// How one Claude Code run ended, from its own final message.
nonisolated struct CodingRun: Equatable, Sendable {
    var summary: String
    var isError: Bool
    /// Actions Claude Code wanted but was not allowed (for example running commands).
    var denied: [String] = []
    /// Websites its commands wanted but could not reach.
    var blockedSites: [String] = []
}

/// Runs the user's installed Claude Code without a terminal, limited to reading and editing files in one project folder.
/// Only for a skill (`runSkill`) does it get commands too, each one in a sandbox.
/// It has its own sign-in and billing, separate from Bimo's AI provider.
final class ClaudeCode {
    /// The user's setting. When off, tasks are not offered the coding tool.
    var allowed = true
    var model = "sonnet"
    let executable: URL?
    private let timeout: Double
    /// Making a video takes longer than writing code.
    private let skillTimeout: Double
    let skills: ClaudeSkills
    /// Runs and tests what was built.
    let runner = ProjectRunner()
    private(set) lazy var github = GitHub(runner: runner)
    private var previews: [UUID: PreviewServer] = [:]
    /// Pages looked at per task, so that later changes can be reported as not looked at again.
    private(set) var previewed: [UUID: Set<String>] = [:]
    /// The user's own projects a task has already started changing.
    private var opened: [UUID: Set<String>] = [:]

    /// How each project looked when Bimo last touched it, so a reply can go on with changes that are only Bimo's.
    private var left: [String: ProjectSnapshot] = [:]

    init(executable: URL? = ClaudeCode.find(), timeout: Double = 30 * 60, skillTimeout: Double = 90 * 60, skills: ClaudeSkills = ClaudeSkills()) {
        self.executable = executable
        self.timeout = timeout
        self.skillTimeout = skillTimeout
        self.skills = skills
    }

    static func find() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    func hasOpened(_ folder: URL, task: UUID) -> Bool { opened[task]?.contains(folder.path) == true }
    func leave(_ folder: URL, _ files: ProjectSnapshot) { left[folder.path] = files }
    func isLeft(_ folder: URL, _ files: ProjectSnapshot) -> Bool { left[folder.path] == files }
    func isAsLeft(_ folder: URL) -> Bool { left[folder.path] == ProjectSnapshot(folder) }
    func markOpened(_ folder: URL, task: UUID) { opened[task, default: []].insert(folder.path) }

    /// The address of `page` (a real path) in a preview of `root`.
    func preview(_ page: String, root: String, task: UUID) async throws -> URL {
        let server: PreviewServer
        if let current = previews[task], current.root == root { server = current } else {
            previews.removeValue(forKey: task)?.stop()
            server = try PreviewServer(root: root)
            try await server.start()
            previews[task] = server
        }
        previewed[task, default: []].insert(page)
        var address = URLComponents()
        address.scheme = "http"
        address.host = "127.0.0.1"
        address.port = Int(server.port)
        address.path = String(page.dropFirst(root.count))
        guard let url = address.url else { throw ToolError.failed("The page has no usable address.") }
        return url
    }

    func isPreview(_ address: String) -> Bool { previews.values.contains { address.hasPrefix("http://127.0.0.1:\($0.port)/") } }

    func endTask(_ id: UUID) {
        previews.removeValue(forKey: id)?.stop()
        previewed[id] = nil
        opened[id] = nil
        github.endTask(id)
    }

    /// Files Claude Code must not open even inside a project: secrets, and what Git would run later.
    static let offLimits = ["Read(**/.env)", "Read(**/.env.*)", "Edit(**/.env)", "Edit(**/.env.*)", "Edit(**/.git/**)"]

    /// No commands, no web, no personal settings, plugins or MCP servers; anything that would ask is refused.
    func arguments(continuing: Bool) -> [String] {
        ["--print", "--output-format", "stream-json", "--verbose", "--restricted", "--strict-mcp-config",
         "--tools", "Read,Edit,Write,Glob,Grep", "--permission-mode", "acceptEdits", "--permission-prompts", "none",
         "--disallowedTools", Self.offLimits.joined(separator: ","), "--model", model] + (continuing ? ["--continue"] : [])
    }

    /// Only what the program needs. API keys in Bimo's environment are left out, so the user's own sign-in is used.
    static func environment(_ all: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = all.filter { ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "SHELL"].contains($0.key) }
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        return env
    }

    func run(_ instructions: String, in folder: URL, continuing: Bool,
             activity: @escaping (String) -> Void = { _ in }) async throws -> CodingRun {
        guard let executable else { throw ToolError.failed("Claude Code is not installed.") }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments(continuing: continuing)
        process.currentDirectoryURL = folder
        process.environment = Self.environment()
        return try await follow(process, instructions: instructions, timeout: timeout, activity: activity)
    }

    // MARK: Skills

    /// The tools for a skill. No web tools: those work outside the sandbox.
    func skillArguments(settings: JSONValue, plugin: String?, source: String?, continuing: Bool) -> [String] {
        ["--print", "--output-format", "stream-json", "--verbose", "--restricted", "--strict-mcp-config", "--settings", settings.jsonString,
         "--tools", "Bash,Skill,Read,Edit,Write,Glob,Grep", "--permission-mode", "acceptEdits", "--permission-prompts", "none", "--model", model]
            + (plugin.map { ["--plugin-dir", $0] } ?? []) + [source, plugin].compactMap { $0 }.flatMap { ["--add-dir", $0] } + (continuing ? ["--continue"] : [])
    }

    /// Ends Claude Code and what it started when Bimo quits or crashes: its end of standard input closes then.
    /// Claude Code is asked first, because only it knows the commands it started.
    private static let skillWrapper = #"trap ':' TERM; exec 3<&0; { trap '' TERM; read -r _ <&3; kill -TERM 0; sleep 4; kill -KILL 0 } >/dev/null 2>&1 & exec 3<&-; file=$1; shift; "$@" <"$file"; exit $?"#

    /// Has Claude Code carry out one skill in `folder`. It can change only that folder, and read `source` besides.
    func runSkill(_ skill: ClaudeSkill, instructions: String, in folder: URL, source: URL?, sites: [String], continuing: Bool,
                  activity: @escaping (String) -> Void = { _ in }) async throws -> CodingRun {
        guard let executable else { throw ToolError.failed("Claude Code is not installed.") }
        let plugin = try skills.handOver(skills.installed()).map(ProjectRunner.realPath)
        let sourcePath = try source.map(ProjectRunner.realPath), tools = try ProjectRunner.realPath(skills.tools)
        let settings = skills.settings(source: sourcePath, skills: plugin, tools: tools, sites: sites)
        let note = """
            [From Bimo, the app that started you for the user]
            - Nobody can answer questions or approve anything. Decide for yourself and say at the end what you decided.
            - Work only in the current folder and put the finished files there.\(sourcePath.map { " The user's project or files are in \($0): read them, they cannot be changed." } ?? "")
            - Commands run in a sandbox. They reach only these websites: \((ClaudeSkills.usualSites + sites).joined(separator: ", ")). Do not try to get around it. \
            If something you really need is blocked, say exactly what, and which website.
            - For browsers use one that the tool downloads itself (headless), not the installed Google Chrome.
            - Finish everything before you stop, and stop programs you started in the background. Check that the result exists and is what was asked for. \
            End with the paths of the finished files, and say plainly what is missing or was not checked.
            """
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("bimo-skill-\(UUID().uuidString).txt")
        try Data(((continuing ? "Continue with the skill \(skill.command). " : "/\(skill.command) ") + instructions + "\n\n" + note).utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-f", "-c", Self.skillWrapper, "bimo", file.path, executable.path]
            + skillArguments(settings: settings, plugin: plugin, source: sourcePath, continuing: continuing)
        process.currentDirectoryURL = folder
        process.environment = skills.environment()
        return try await follow(process, instructions: nil, timeout: skillTimeout, activity: activity)
    }

    // MARK: Following a run

    /// Starts the program and waits for its final message. Without `instructions` its standard input stays open until the end.
    private func follow(_ process: Process, instructions: String?, timeout: Double, activity: @escaping (String) -> Void) async throws -> CodingRun {
        let input = Pipe(), output = Pipe(), errors = Pipe()
        // If Claude Code ends before it has read everything, writing must fail. By default macOS would end Bimo, without a crash report.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        let running = RunningProcess(process, wholeGroup: instructions == nil)
        // Something left behind could hold the output open, and Bimo would wait for it forever.
        if instructions == nil { process.terminationHandler = { _ in running.stopGroup() } }
        do { try process.run() } catch { throw ToolError.failed("Claude Code could not start: \(error.localizedDescription)") }
        let timer = Task {
            try await Task.sleep(for: .seconds(timeout))
            running.stop(timedOut: true)
        }
        defer { timer.cancel() }
        let (news, report) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let listener = Task { for await line in news { if let item = Self.activity(line) { activity(item) } } }
        defer { report.finish(); listener.cancel() }
        return try await withTaskCancellationHandler {
            // Read both pipes while it runs, so a full pipe can never block it.
            async let problems = offMain { String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
            async let transcript = offMain {
                var all = Data(), seen = 0
                while true {
                    let part = output.fileHandleForReading.availableData
                    if part.isEmpty { break }
                    all.append(part)
                    while let end = all[seen...].firstIndex(of: 10) {
                        let line = String(decoding: all[seen..<end], as: UTF8.self)
                        if line.contains("\"tool_use\"") { report.yield(line) }
                        seen = end + 1
                    }
                }
                return String(decoding: all, as: UTF8.self)
            }
            if let instructions { try await offMain {
                try? input.fileHandleForWriting.write(contentsOf: Data(instructions.utf8))
                try? input.fileHandleForWriting.close()
            } }
            let (text, problem) = try await (transcript, problems)
            try await offMain { process.waitUntilExit() }
            try? input.fileHandleForWriting.close()
            try Task.checkCancellation()
            if running.timedOut { throw ToolError.failed("Claude Code was stopped after \(Int(timeout / 60)) minutes. Files it had already changed are kept.") }
            if let run = Self.parse(text) { return run }
            let detail = Redactor.redact(String(problem.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400)))
            throw ToolError.failed("Claude Code stopped without a result (exit code \(process.terminationStatus))." + (detail.isEmpty ? "" : " \(detail)"))
        } onCancel: {
            running.stop(timedOut: false)
        }
    }

    /// What Claude Code is doing, from one line of its stream: "Writing index.html".
    static func activity(_ line: String) -> String? {
        guard let value = try? JSONValue.parse(line), value["type"]?.stringValue == "assistant",
              let call = value["message"]?["content"]?.arrayValue?.last(where: { $0["type"]?.stringValue == "tool_use" }) else { return nil }
        let file = (call["input"]?["file_path"]?.stringValue as NSString?)?.lastPathComponent
        switch (call["name"]?.stringValue, file) {
        case ("Write", let file?): return "Writing \(file)"
        case ("Edit", let file?): return "Changing \(file)"
        case ("Read", let file?): return "Reading \(file)"
        case ("Glob", _), ("Grep", _): return "Looking through the project"
        case ("Skill", _): return (call["input"]?["skill"]?.stringValue).map { "Using the skill \($0.split(separator: ":").last ?? "")" }
        case ("Bash", _): return (call["input"]?["description"]?.stringValue ?? call["input"]?["command"]?.stringValue).map { String(PermissionGate.shown($0).prefix(100)) }
        default: return nil
        }
    }

    /// Finds the final "result" message in the stream of JSON lines.
    static func parse(_ transcript: String) -> CodingRun? {
        for line in transcript.split(separator: "\n").reversed() {
            guard let value = try? JSONValue.parse(String(line)), value["type"]?.stringValue == "result" else { continue }
            let denied = (value["permission_denials"]?.arrayValue ?? []).compactMap { $0["tool_name"]?.stringValue }
            let failed = value["is_error"]?.boolValue ?? (value["subtype"]?.stringValue != "success")
            return CodingRun(summary: value["result"]?.stringValue ?? value["subtype"]?.stringValue ?? "", isError: failed, denied: denied, blockedSites: blockedSites(transcript))
        }
        return nil
    }

    /// Websites the sandbox refused, from its own notes in the transcript.
    static func blockedSites(_ transcript: String) -> [String] {
        guard let note = try? NSRegularExpression(pattern: #"deny network-outbound ([A-Za-z0-9.-]{1,200}):\d+"#) else { return [] }
        let text = transcript as NSString
        var seen = Set<String>()
        return note.matches(in: transcript, range: NSRange(location: 0, length: text.length)).map { text.substring(with: $0.range(at: 1)).lowercased() }
            .filter { seen.insert($0).inserted }
    }
}

/// Lets a timeout or a cancelled task stop the program from any thread.
nonisolated final class RunningProcess: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private let wholeGroup: Bool
    private var expired = false
    /// `wholeGroup`: stopping asks everything in the process's group to end, not only the process itself.
    init(_ process: Process, wholeGroup: Bool = false) { self.process = process; self.wholeGroup = wholeGroup }

    var timedOut: Bool { lock.withLock { expired } }

    /// Ends every program still in the process's own group.
    func stopGroup() {
        let id = process.processIdentifier
        // Never Bimo's own group: Foundation gives each program a new one, but do not rely on it.
        if id > 1, id != getpgrp() { kill(-id, SIGKILL) }
    }

    func stop(timedOut: Bool) {
        lock.withLock { if timedOut { expired = true } }
        guard process.isRunning else { return }
        let id = process.processIdentifier
        if wholeGroup, id > 1, id != getpgrp() { kill(-id, SIGTERM) } else { process.terminate() }
        let process = process
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
}

/// The files of a project, to see what a run really changed.
struct ProjectSnapshot: Equatable {
    private var files: [String: String] = [:]
    private static let skipped: Set<String> = [".git", "node_modules", ".build", "build", "dist", ".venv", "__pycache__"]

    init(_ folder: URL) {
        let root = folder.resolvingSymlinksInPath().path
        guard let walker = FileManager.default.enumerator(atPath: root) else { return }
        for case let path as String in walker {
            if Self.skipped.contains((path as NSString).lastPathComponent) { walker.skipDescendants(); continue }
            guard files.count < 20_000, let a = walker.fileAttributes, a[.type] as? FileAttributeType == .typeRegular else { continue }
            files[path] = "\(a[.size] ?? 0)|\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        }
    }

    var count: Int { files.count }

    func changes(since old: ProjectSnapshot) -> (added: [String], changed: [String], removed: [String]) {
        (files.keys.filter { old.files[$0] == nil }.sorted(),
         files.keys.filter { old.files[$0] != nil && old.files[$0] != files[$0] }.sorted(),
         old.files.keys.filter { files[$0] == nil }.sorted())
    }
}
