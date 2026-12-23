import Foundation

/// How one Claude Code run ended, from its own final message.
nonisolated struct CodingRun: Equatable, Sendable {
    var summary: String
    var isError: Bool
    /// Actions Claude Code wanted but was not allowed (for example running commands).
    var denied: [String] = []
}

/// Runs the user's installed Claude Code without a terminal, limited to reading and editing files in one project folder.
/// It has its own sign-in and billing, separate from Bimo's AI provider.
final class ClaudeCode {
    /// The user's setting. When off, tasks are not offered the coding tool.
    var allowed = true
    var model = "sonnet"
    let executable: URL?
    private let timeout: Double

    init(executable: URL? = ClaudeCode.find(), timeout: Double = 30 * 60) {
        self.executable = executable
        self.timeout = timeout
    }

    static func find() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// No commands, no web, no personal settings, plugins or MCP servers; anything that would ask is refused.
    func arguments(continuing: Bool) -> [String] {
        ["--print", "--output-format", "stream-json", "--verbose", "--restricted", "--strict-mcp-config",
         "--tools", "Read,Edit,Write,Glob,Grep", "--permission-mode", "acceptEdits", "--permission-prompts", "none",
         "--model", model] + (continuing ? ["--continue"] : [])
    }

    /// Only what the program needs. API keys in Bimo's environment are left out, so the user's own sign-in is used.
    static func environment(_ all: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = all.filter { ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "SHELL"].contains($0.key) }
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        return env
    }

    func run(_ instructions: String, in folder: URL, continuing: Bool) async throws -> CodingRun {
        guard let executable else { throw ToolError.failed("Claude Code is not installed.") }
        let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
        process.executableURL = executable
        process.arguments = arguments(continuing: continuing)
        process.currentDirectoryURL = folder
        process.environment = Self.environment()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        do { try process.run() } catch { throw ToolError.failed("Claude Code could not start: \(error.localizedDescription)") }

        let running = RunningProcess(process)
        let timer = Task { [timeout] in
            try await Task.sleep(for: .seconds(timeout))
            running.stop(timedOut: true)
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            // Read both pipes while it runs, so a full pipe can never block it.
            async let problems = offMain { String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
            async let transcript = offMain { String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
            try await offMain {
                try? input.fileHandleForWriting.write(contentsOf: Data(instructions.utf8))
                try? input.fileHandleForWriting.close()
            }
            let (text, problem) = try await (transcript, problems)
            try await offMain { process.waitUntilExit() }
            try Task.checkCancellation()
            if running.timedOut { throw ToolError.failed("Claude Code was stopped after \(Int(timeout / 60)) minutes. Files it had already changed are kept.") }
            if let run = Self.parse(text) { return run }
            let detail = Redactor.redact(String(problem.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400)))
            throw ToolError.failed("Claude Code stopped without a result (exit code \(process.terminationStatus))." + (detail.isEmpty ? "" : " \(detail)"))
        } onCancel: {
            running.stop(timedOut: false)
        }
    }

    /// Finds the final "result" message in the stream of JSON lines.
    static func parse(_ transcript: String) -> CodingRun? {
        for line in transcript.split(separator: "\n").reversed() {
            guard let value = try? JSONValue.parse(String(line)), value["type"]?.stringValue == "result" else { continue }
            let denied = (value["permission_denials"]?.arrayValue ?? []).compactMap { $0["tool_name"]?.stringValue }
            let failed = value["is_error"]?.boolValue ?? (value["subtype"]?.stringValue != "success")
            return CodingRun(summary: value["result"]?.stringValue ?? value["subtype"]?.stringValue ?? "", isError: failed, denied: denied)
        }
        return nil
    }
}

/// Lets a timeout or a cancelled task stop the program from any thread.
nonisolated private final class RunningProcess: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var expired = false
    init(_ process: Process) { self.process = process }

    var timedOut: Bool { lock.withLock { expired } }

    func stop(timedOut: Bool) {
        lock.withLock { if timedOut { expired = true } }
        guard process.isRunning else { return }
        process.terminate()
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
