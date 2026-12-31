import Foundation

/// How a command in a project ended.
nonisolated struct CommandRun: Equatable, Sendable {
    enum End: Equatable, Sendable { case exited(Int32), timedOut, tooMuchOutput, server }
    var end: End
    var output: String
    var seconds: Double
    var succeeded: Bool { end == .exited(0) }
}

/// Runs a command inside macOS's sandbox. It can change only the project folder and a temporary folder that is removed
/// afterwards. It cannot read the user's other files, reach the keychain, control apps or stop other programs.
/// Without `network` it has no network at all, not even this Mac's own servers.
final class ProjectRunner {
    var timeout: Double = 10 * 60
    /// How long a command may be silent after saying that it is serving, before it is taken for a server.
    var serverPatience: Double = 15
    private static let maxOutput = 20_000_000

    /// Commands are shown to the user before they run, so nothing in them may be invisible or misleading.
    static func check(_ command: String) throws -> String {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ToolError.invalidInput("'command' is required") }
        guard text.count <= 500 else { throw ToolError.invalidInput("The command is too long. Put the work in a script file in the project and run that.") }
        let hidden = CharacterSet.controlCharacters.union(.illegalCharacters).union(.newlines)
        guard text.unicodeScalars.allSatisfy({ !hidden.contains($0) && !$0.properties.isDefaultIgnorableCodePoint }) else {
            throw ToolError.invalidInput("The command must be one line without hidden characters.")
        }
        // Models start web servers out of habit, however plainly they are told not to.
        let servers = #"http\.server|\b(http-server|live-server|nodemon)\b|\bnpx (-\S+ )*serve\b|\brun (dev|serve|preview|watch)\b|\bvite( dev| serve| preview)?\s*($|[;&|])|\b(next|nuxt|astro) dev\b|\bflask run\b|--watch\b(?!=false)"#
        guard text.range(of: servers, options: .regularExpression) == nil else {
            throw ToolError.notAllowed("This starts a server or a watcher, which never ends. To look at web pages use preview_project (it needs no server). For a project with a build step, run its build first.")
        }
        return text
    }

    /// Later rules win. Services are closed unless listed: that is what keeps commands away from other apps, the clipboard,
    /// the screen and the keychain, which would otherwise count as Bimo's own access.
    static func profile(network: Bool, protectGit: Bool, blockedPorts: [Int]) -> String {
        var rules = """
        (version 1)
        (allow default)
        (deny file-write*)
        (allow file-write* (subpath (param "PROJECT")) (subpath (param "TEMP")) (literal "/dev/null") (literal "/dev/zero") (literal "/dev/tty") (literal "/dev/dtracehelper"))
        (deny file-read-data file-read-xattr (subpath "/Users") (subpath "/Volumes") (subpath "/private/tmp") (subpath "/private/var/folders") (subpath "/Library/Keychains"))
        (allow file-read* file-read-data file-read-xattr (subpath (param "PROJECT")) (subpath (param "TEMP")))
        (deny mach-lookup)
        (allow mach-lookup (global-name "com.apple.system.opendirectoryd.libinfo") (global-name "com.apple.system.logger") (global-name "com.apple.logd") (global-name "com.apple.system.notification_center") (global-name "com.apple.trustd") (global-name "com.apple.trustd.agent") (global-name "com.apple.SystemConfiguration.configd") (global-name "com.apple.FSEvents") (global-name "com.apple.dyld.closured") (global-name "com.apple.cfprefsd.daemon") (global-name "com.apple.cfprefsd.agent"))
        (deny appleevent-send)
        (deny lsopen)
        (deny job-creation)
        (deny signal)
        (allow signal (target same-sandbox))

        """
        // Git runs these later, outside the sandbox, when the user uses the project.
        if protectGit {
            rules += #"(deny file-write* (literal (string-append (param "PROJECT") "/.git")) (literal (string-append (param "PROJECT") "/.git/config")) (subpath (string-append (param "PROJECT") "/.git/hooks")))"# + "\n"
        }
        if network {
            rules += """
            (deny network-outbound (remote unix-socket))
            (allow network-outbound (literal "/private/var/run/mDNSResponder") (subpath (param "PROJECT")) (subpath (param "TEMP")))

            """
            for port in blockedPorts { rules += "(deny network-outbound (remote ip \"localhost:\(port)\"))\n" }
        } else {
            rules += "(deny network*)\n"
        }
        return rules
    }

    /// The path without links, as the sandbox sees it (URL's own version leaves out "/private").
    static func realPath(_ url: URL) throws -> String {
        guard let path = realpath(url.path, nil) else { throw ToolError.failed("\(url.lastPathComponent) could not be found.") }
        defer { free(path) }
        return String(cString: path)
    }

    func run(_ command: String, in folder: URL, network: Bool = false, blockedPorts: [Int] = [], keep: UInt64 = 60_000,
             activity: @escaping (String) -> Void = { _ in }) async throws -> CommandRun {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("bimo-run-\(UUID().uuidString)", isDirectory: true)
        let temp = scratch.appendingPathComponent("tmp", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }
        // A file rather than a pipe: a program left running in the background cannot keep Bimo waiting.
        let log = scratch.appendingPathComponent("output.txt")
        fm.createFile(atPath: log.path, contents: nil)
        let project = try Self.realPath(folder), tempPath = try Self.realPath(temp)
        let writer = try FileHandle(forWritingTo: log)
        defer { try? writer.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-D", "PROJECT=\(project)", "-D", "TEMP=\(tempPath)", "-p",
                             Self.profile(network: network, protectGit: fm.fileExists(atPath: project + "/.git"), blockedPorts: blockedPorts),
                             "/bin/zsh", "-f", "-c", Self.wrapper, "bimo", command]
        process.currentDirectoryURL = URL(fileURLWithPath: project)
        var environment = ClaudeCode.environment()
        environment.merge(["PYTHONUNBUFFERED": "1", "HOME": tempPath, "TMPDIR": tempPath, "SHELL": "/bin/zsh", "CI": "1", "NO_COLOR": "1"]) { $1 }
        // The real git, python3 and make: Apple's stand-ins in /usr/bin search for them again on every run, slowly and with warnings.
        if let tools = try? fm.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link") {
            environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(tools)/usr/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        }
        process.environment = environment
        let lifeline = Pipe()
        process.standardInput = lifeline
        defer { try? lifeline.fileHandleForWriting.close() }
        process.standardOutput = writer
        process.standardError = writer
        let start = Date()
        do { try process.run() } catch { throw ToolError.failed("The command could not start: \(error.localizedDescription)") }
        let running = RunningProcess(process)
        // Whatever happens, programs it started do not stay behind.
        defer { running.stopGroup() }

        var end: CommandRun.End?
        var shown = Date.distantPast, size = 0, lastOutput = Date()
        while process.isRunning {
            do { try await Task.sleep(for: .milliseconds(150)) } catch {
                running.stop(timedOut: false)
                throw error
            }
            if end == nil {
                if Date().timeIntervalSince(start) > timeout { end = .timedOut }
                let now = (try? fm.attributesOfItem(atPath: log.path)[.size] as? Int) ?? 0
                if now != size { size = now; lastOutput = .now }
                if size > Self.maxOutput { end = .tooMuchOutput }
                if network, size > 0, Date().timeIntervalSince(lastOutput) > serverPatience, Self.looksLikeServer(Self.tail(log, bytes: 2000)) { end = .server }
                if end != nil { running.stop(timedOut: true) }
            }
            if Date().timeIntervalSince(shown) > 1 {
                shown = .now
                if let line = Self.tail(log, bytes: 2000).split(whereSeparator: \.isNewline).last(where: { !$0.allSatisfy(\.isWhitespace) }) {
                    activity(String(line.prefix(120)))
                }
            }
        }
        return CommandRun(end: end ?? .exited(process.terminationReason == .exit ? process.terminationStatus : 128 + process.terminationStatus),
                          output: Self.tail(log, bytes: keep), seconds: Date().timeIntervalSince(start))
    }

    /// If Bimo quits or crashes, its end of standard input closes and everything the command started ends too.
    private static let wrapper = #"exec 3<&0 </dev/null; { read -r _ <&3; kill -KILL 0 } & exec 3<&-; /bin/zsh -f -c "$1"; exit $?"#

    static func looksLikeServer(_ output: String) -> Bool {
        output.range(of: #"(?i)(listening|serving|server|running|started|local:|ready).{0,60}(https?://|\bport\b|:\d{4})"#, options: .regularExpression) != nil
    }

    private static func tail(_ file: URL, bytes: UInt64) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > bytes ? size - bytes : 0)
        let text = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
        // Colours and other terminal codes.
        return text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
    }
}
