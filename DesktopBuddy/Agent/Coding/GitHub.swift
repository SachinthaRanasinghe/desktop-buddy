import Foundation

/// Commits a project and pushes it to GitHub, after the user has seen exactly what goes up.
///
/// Everything that reads the project runs in the sandbox, because a project's Git settings can name programs to run.
/// Only the push itself runs outside, with the user's own GitHub sign-in from the keychain. It starts from an empty
/// repository that borrows the project's objects, so nothing in the project can change where it goes or see the sign-in.
final class GitHub {
    /// Everything that decides what is committed and where it goes. If any of it changes, the user is asked again.
    struct Plan: Equatable {
        var folder: URL
        var message: String
        var pushes: Bool
        var branch: String
        /// Nil in a project without commits.
        var head: String?
        /// The files as they would be committed.
        var tree: String
        var hasChanges: Bool
        var remote: String
        /// "owner/name" on GitHub.
        var repository: String
        /// The newest commit of this branch on GitHub; nil when the branch is not there yet.
        var online: String?
        var name: String
        var email: String

        var isEmpty: Bool { !hasChanges && (!pushes || (head != nil && head == online)) }
    }

    struct Done: Equatable {
        var commit: String
        var committed: Bool
        var pushed: Bool
    }

    private let runner: ProjectRunner
    /// What the user said yes to, per task.
    private var approved: [UUID: Plan] = [:]
    /// Replaced in tests, which never reach the real GitHub.
    var address: (_ repository: String) -> String = { "https://github.com/\($0).git" }
    var userSetting: ((String) -> String?)?

    init(runner: ProjectRunner) { self.runner = runner }

    func approve(_ plan: Plan, task: UUID) { approved[task] = plan }
    func takeApproved(_ task: UUID) -> Plan? { approved.removeValue(forKey: task) }
    func endTask(_ task: UUID) { approved[task] = nil }

    // MARK: Looking

    /// `owner/name` from any usual way to write a GitHub address. A sign-in written into the address is not used or shown.
    static func repository(_ address: String) -> String? {
        let pattern = #"^(?:https://(?:[^/@\s]+@)?(?:www\.)?github\.com/|(?:ssh://)?git@github\.com[:/])([A-Za-z0-9-]+/[A-Za-z0-9._-]+?)(?:\.git)?/?$"#
        guard let match = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive).firstMatch(in: address, range: NSRange(address.startIndex..., in: address)),
              let range = Range(match.range(at: 1), in: address) else { return nil }
        return String(address[range])
    }

    static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func checkMessage(_ message: String) throws -> String {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 600 else { throw ToolError.invalidInput("'message' must say what changed, in 1 to 600 characters") }
        guard text.unicodeScalars.allSatisfy({ $0 == "\n" || !(CharacterSet.controlCharacters.contains($0) || $0.properties.isDefaultIgnorableCodePoint) }) else {
            throw ToolError.invalidInput("'message' must not have hidden characters")
        }
        return text
    }

    private static let git = "export GIT_NO_REPLACE_OBJECTS=1; g() { git -c core.fsmonitor=false -c core.hooksPath=/dev/null -c core.quotePath=false \"$@\"; }\n"

    func look(_ folder: URL, message: String, pushes: Bool) async throws -> Plan {
        let type = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(".git").path)[.type] as? FileAttributeType
        guard type == .typeDirectory else {
            throw ToolError.failed("This project does not use Git yet. Run “git init -b main” in it with run_project first.")
        }
        // The user's own list of files that never belong in a project.
        let global = await setting("core.excludesFile", isPath: true) ?? NSHomeDirectory() + "/.config/git/ignore"
        let ignored = ".DS_Store\n" + ((try? String(contentsOfFile: global, encoding: .utf8)) ?? "").prefix(20_000)
        // A second index: what is staged in the project stays as it is until the user has said yes.
        let script = Self.git + """
        for f in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD rebase-merge rebase-apply; do [ -e ".git/$f" ] && exit 41; done
        b=$(g symbolic-ref --short -q HEAD) || exit 42
        r=$(g config --get "branch.$b.remote" | head -1); [ -z "$r" -o "$r" = . ] && r=origin
        say() { print -r -- "$1 $(head -1)" }
        print -r -- "$b" | say branch; print -r -- "$r" | say remote
        g rev-parse -q --verify HEAD | say head
        { g config --get "remote.$r.pushurl" || g config --get "remote.$r.url" } | say url
        g config --get user.name | say name; g config --get user.email | say email
        print -r -- \(Self.quoted(ignored)) > "$TMPDIR/ignore"
        [ -e .git/index ] && cp .git/index "$TMPDIR/index"
        export GIT_INDEX_FILE="$TMPDIR/index"
        g -c core.excludesFile="$TMPDIR/ignore" add -A >"$TMPDIR/problem" 2>&1 || { tail -5 "$TMPDIR/problem"; exit 43 }
        { g ls-files -z -- .gitattributes '*/.gitattributes' | xargs -0 cat; cat .git/info/attributes } 2>/dev/null | grep -q 'filter=' && exit 44
        g write-tree | say tree
        g rev-parse -q --verify 'HEAD^{tree}' | say old
        """
        let run = try await runner.run(script, in: folder)
        switch run.end {
        case .exited(0): break
        case .exited(41): throw ToolError.failed("A merge or rebase is not finished in this project. The user has to finish it first.")
        case .exited(42): throw ToolError.failed("This project is not on a branch. The user has to choose one first (git switch).")
        case .exited(44): throw ToolError.notAllowed("This project uses Git LFS or another Git filter, which Bimo cannot commit correctly. The user has to commit and push it.")
        default: throw ToolError.failed("Git could not read the project: \(run.output.suffix(400))")
        }
        var facts: [String: String] = [:]
        for line in run.output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            if parts.count == 2 { facts[parts[0]] = parts[1] }
        }
        guard let branch = facts["branch"], let tree = facts["tree"] else { throw ToolError.failed("Git could not read the project.") }
        var repository = ""
        if pushes {
            guard let url = facts["url"] else {
                throw ToolError.failed("This project is not connected to GitHub. The user makes an empty repository on github.com and connects it once in Terminal: git remote add origin <its address>. Until then you can commit only (push: false).")
            }
            guard let found = Self.repository(url) else { throw ToolError.notAllowed("This project's address is not on github.com. Bimo pushes only to GitHub.") }
            repository = found
        }
        let name = if let own = facts["name"] { own } else { await setting("user.name") }
        let email = if let own = facts["email"] { own } else { await setting("user.email") }
        guard let name, let email else {
            throw ToolError.failed("Git does not know the user's name yet. They set it once in Terminal: git config --global user.name \"Name\" and git config --global user.email \"address\".")
        }
        return Plan(folder: folder, message: message, pushes: pushes, branch: branch, head: facts["head"], tree: tree, hasChanges: facts["old"] != tree && !(facts["head"] == nil && tree == Self.nothing),
                    remote: facts["remote"] ?? "origin", repository: repository, online: pushes ? try await online(repository, branch) : nil, name: name, email: email)
    }

    /// Git's name for a folder without files.
    private static let nothing = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"

    /// Everything that would go online (or into the commit), compared with what is there now.
    func changes(_ plan: Plan) async throws -> CodeChanges {
        let q = Self.quoted, head = plan.head ?? ""
        var script = Self.git + "H=\(q(head)); T=\(q(plan.tree)); R=\(q(plan.online ?? "")); O=\(q(plan.remote))\n"
        if !plan.pushes {
            script += "base=${H:-\(Self.nothing)}; range=()\n"
        } else if plan.online != nil {
            script += """
            g cat-file -e "$R^{commit}" 2>/dev/null && [ -n "$H" ] && g merge-base --is-ancestor "$R" "$H" || exit 45
            base=$R; range=("$R..$H")

            """
        } else {
            script += """
            base=""; range=()
            if [ -n "$H" ]; then
              range=("$H" --not "--remotes=$O")
              for x in HEAD main master; do [ -z "$base" ] && base=$(g merge-base "$H" "refs/remotes/$O/$x" 2>/dev/null); done
            fi
            base=${base:-\(Self.nothing)}

            """
        }
        let plain = "--no-color --no-ext-diff --no-textconv --no-renames"
        async let listing = runner.run(script + """
            g diff \(plain) --name-status "$base" "$T" | sed 's/^/S /' || exit 1
            g diff \(plain) --numstat "$base" "$T" | sed 's/^/N /'
            [ ${#range} -gt 0 ] && g log --format='C %h %s' $range | head -200
            exit 0
            """, in: plan.folder, keep: 2_000_000)
        async let shown = runner.run(script + "g diff \(plain) \"$base\" \"$T\" | head -c 60000; exit 0", in: plan.folder)
        // Every commit on the way, not only the end: what was removed again later would still be online.
        async let all = runner.run(script + """
            g diff \(plain) -U0 "$base" "$T"
            [ ${#range} -gt 0 ] && { g log \(plain) -p -U0 --format= $range; g log \(plain) --name-only --diff-filter=d --format= $range | sed 's/^/F /' }
            exit 0
            """, in: plan.folder, keep: 20_000_000)
        let (list, diff, everything) = try await (listing, shown, all)
        if list.end == .exited(45) {
            throw ToolError.failed("GitHub has changes on \(plan.branch) that are not on this Mac. The user has to bring them here first (git pull in Terminal). Nothing was committed or pushed.")
        }
        guard list.succeeded, diff.succeeded else { throw ToolError.failed("Git could not compare the changes: \((list.succeeded ? diff : list).output.suffix(300))") }
        guard everything.succeeded else { throw ToolError.notAllowed("There is too much new text to check for passwords and keys. The user has to push this one.") }

        var status: [String: Character] = [:], files: [CodeChanges.File] = [], earlier: [String] = []
        for line in list.output.split(separator: "\n") {
            let text = line.dropFirst(2)
            switch line.first {
            case "S":
                let parts = text.split(separator: "\t", maxSplits: 1)
                if parts.count == 2 { status[String(parts[1])] = parts[0].first }
            case "N":
                let parts = text.split(separator: "\t", maxSplits: 2).map(String.init)
                if parts.count == 3 {
                    files.append(.init(path: parts[2], added: Int(parts[0]), removed: Int(parts[1]), isNew: status[parts[2]] == "A", isDeleted: status[parts[2]] == "D"))
                }
            default: earlier.append(CodeChanges.visible(String(text), limit: 120))
            }
        }
        let names = files.filter { !$0.isDeleted }.map(\.path)
        let found = try await offMain { Secrets.find(in: everything.output, files: names) }
        guard found.secret.isEmpty else {
            throw ToolError.notAllowed("Not pushed or committed: \(found.secret.prefix(5).joined(separator: ", ")) seem\(found.secret.count == 1 ? "s" : "") to hold a password or secret key, which must not go into Git. Tell the user which file it is. It should be listed in .gitignore, and a key that is already in a commit should be replaced.")
        }
        for i in files.indices { files[i].path = CodeChanges.visible(files[i].path, limit: 200) }
        let lines = diff.output.split(separator: "\n", omittingEmptySubsequences: false)
        return CodeChanges(files: Array(files.prefix(100)), more: max(0, files.count - 100), earlier: Array(earlier.prefix(20)),
                           diff: lines.prefix(1200).map { CodeChanges.visible(String($0)) }.joined(separator: "\n"),
                           isCut: diff.output.utf8.count >= 59_000 || lines.count > 1200,
                           warnings: found.unsure.prefix(3).map { "\(CodeChanges.visible($0)) has a Google key in it. That is normal for some websites (Firebase, Maps); otherwise do not put it online." })
    }

    // MARK: Doing

    func carryOut(_ plan: Plan, activity: (String) -> Void) async throws -> Done {
        let q = Self.quoted, branch = "refs/heads/\(plan.branch)"
        var commit = plan.head ?? ""
        if plan.hasChanges {
            activity("Committing")
            // Exactly the files the user saw; the project's own Git programs (hooks) could change them, so they do not run.
            let run = try await runner.run(Self.git + """
                export GIT_AUTHOR_NAME=\(q(plan.name)) GIT_AUTHOR_EMAIL=\(q(plan.email)) GIT_COMMITTER_NAME=\(q(plan.name)) GIT_COMMITTER_EMAIL=\(q(plan.email))
                new=$(print -r -- \(q(plan.message)) | g commit-tree \(plan.tree) \(plan.head.map { "-p \($0)" } ?? "") -F -) || exit 1
                g update-ref -m \(q("commit: " + (plan.message.split(separator: "\n").first ?? ""))) \(q(branch)) "$new" \(plan.head ?? String(repeating: "0", count: 40)) || exit 1
                g reset -q
                print -r -- "commit $new"
                """, in: plan.folder)
            guard run.succeeded, let line = run.output.split(separator: "\n").last(where: { $0.hasPrefix("commit ") }) else {
                throw ToolError.failed("The commit did not work, and nothing was pushed: \(run.output.suffix(400))")
            }
            commit = String(line.dropFirst(7))
        }
        guard plan.pushes else { return Done(commit: commit, committed: plan.hasChanges, pushed: false) }
        guard commit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil else { throw ToolError.failed("There is no commit to push yet.") }
        activity("Pushing to GitHub")
        do {
            try await push(plan, commit, to: branch)
        } catch let error where !(error is CancellationError) {
            // The answer may have been lost on the way back.
            guard (try? await online(plan.repository, plan.branch)) == commit else {
                throw ToolError.failed((plan.hasChanges ? "The changes are committed on this Mac, but not pushed. " : "Nothing was pushed. ") + error.localizedDescription)
            }
        }
        guard try await online(plan.repository, plan.branch) == commit else { throw ToolError.failed("GitHub took the push but does not show the new commit. The user should look at github.com/\(plan.repository).") }
        // So that Git on this Mac knows about it too.
        _ = try? await runner.run(Self.git + "g update-ref \(q("refs/remotes/\(plan.remote)/\(plan.branch)")) \(commit)", in: plan.folder)
        return Done(commit: commit, committed: plan.hasChanges, pushed: true)
    }

    private func push(_ plan: Plan, _ commit: String, to branch: String) async throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("bimo-push-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }
        let project = try ProjectRunner.realPath(plan.folder) + "/.git"
        guard try await run(["init", "--quiet", "--bare", "--template=", scratch.path]).code == 0 else { throw ToolError.failed("Git could not prepare the push.") }
        let info = scratch.appendingPathComponent("objects/info")
        try fm.createDirectory(at: info, withIntermediateDirectories: true)
        try Data("\(project)/objects\n".utf8).write(to: info.appendingPathComponent("alternates"))
        if let shallow = try? Data(contentsOf: URL(fileURLWithPath: project + "/shallow")) { try shallow.write(to: scratch.appendingPathComponent("shallow")) }
        // Never with force: GitHub refuses anything that would remove commits.
        let result = try await run(["--git-dir=\(scratch.path)", "push", "--porcelain", "--no-verify", address(plan.repository), "\(commit):\(branch)"], timeout: 5 * 60)
        guard result.code == 0 else { throw ToolError.failed(Self.explain(result.output)) }
    }

    private func online(_ repository: String, _ branch: String) async throws -> String? {
        let result = try await run(["ls-remote", address(repository), "refs/heads/\(branch)"], timeout: 40)
        guard result.code == 0 else { throw ToolError.failed(Self.explain(result.output)) }
        return result.output.split(separator: "\n").first { $0.hasSuffix("\trefs/heads/\(branch)") }.map { String($0.prefix(40)) }
    }

    static func explain(_ output: String) -> String {
        func has(_ pattern: String) -> Bool { output.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        if has("could not resolve|could not connect|network is|timed out|connection was reset") { return "GitHub could not be reached. Check the internet connection." }
        if has("fetch first|non-fast-forward") { return "GitHub has newer changes that are not on this Mac. The user has to bring them here first (git pull)." }
        if has("workflow.{0,40}scope") { return "GitHub does not let this Mac's sign-in change workflow files. The user can allow it with: gh auth refresh -s workflow" }
        if has("protected branch|GH006|GH013|rule violations") { return "GitHub's rules for this repository refused the push: \(Redactor.redact(String(output.suffix(400))))" }
        if has("could not read username|authentication failed|repository not found|403|permission to .* denied|terminal prompts disabled") {
            return "GitHub did not accept this Mac's sign-in for this repository. The user signs in once in Terminal: gh auth login"
        }
        return "GitHub refused: \(Redactor.redact(String(output.suffix(400))))"
    }

    // MARK: Git outside the sandbox. Never inside the project, and never with its settings.

    private static func find(_ name: String) -> String? {
        ["/opt/homebrew/bin/", "/usr/local/bin/", "/usr/bin/"].map { $0 + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func setting(_ key: String, isPath: Bool = false) async -> String? {
        if let userSetting { return userSetting(key) }
        guard let result = try? await run(["config", "--global"] + (isPath ? ["--path"] : []) + ["--get", key], own: true), result.code == 0 else { return nil }
        let text = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// `own` reads the user's Git settings; everything else goes without them, too.
    private func run(_ arguments: [String], own: Bool = false, timeout: Double = 20) async throws -> (code: Int32, output: String) {
        guard let git = Self.find("git") else { throw ToolError.failed("Git is not installed.") }
        let fm = FileManager.default
        let log = fm.temporaryDirectory.appendingPathComponent("bimo-git-\(UUID().uuidString).txt")
        fm.createFile(atPath: log.path, contents: nil)
        defer { try? fm.removeItem(at: log) }
        let writer = try FileHandle(forWritingTo: log)
        defer { try? writer.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: git)
        var options = ["-c", "core.hooksPath=/dev/null", "-c", "credential.helper=osxkeychain"]
        if let gh = Self.find("gh") { options += ["-c", "credential.helper=!\(gh) auth git-credential"] }
        process.arguments = own ? arguments : options + arguments
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        var environment = ClaudeCode.environment()
        environment.merge(["GIT_TERMINAL_PROMPT": "0", "GIT_CONFIG_NOSYSTEM": "1", "LC_ALL": "C"]) { $1 }
        if !own { environment["GIT_CONFIG_GLOBAL"] = "/dev/null" }
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = writer
        process.standardError = writer
        do { try process.run() } catch { throw ToolError.failed("Git could not start: \(error.localizedDescription)") }
        let running = RunningProcess(process), start = Date()
        while process.isRunning {
            do { try await Task.sleep(for: .milliseconds(40)) } catch { running.stop(timedOut: false); throw error }
            if Date().timeIntervalSince(start) > timeout, !running.timedOut { running.stop(timedOut: true) }
        }
        if running.timedOut { throw ToolError.failed("GitHub did not answer in time.") }
        return (process.terminationStatus, String(decoding: (try? Data(contentsOf: log)) ?? Data(), as: UTF8.self))
    }
}

/// Finds passwords and keys in what is about to be committed.
nonisolated enum Secrets {
    private static let patterns = [
        #"-----BEGIN [A-Z ]*PRIVATE KEY"#, #"\bsk-[A-Za-z0-9_-]{20,}"#, #"\bsk_live_[A-Za-z0-9]{16,}"#, #"\bgh[pousr]_[A-Za-z0-9]{36}"#,
        #"\bgithub_pat_[A-Za-z0-9_]{40,}"#, #"\bglpat-[A-Za-z0-9_-]{20}"#, #"\bAKIA[0-9A-Z]{16}\b"#, #"\bxox[baprs]-[A-Za-z0-9-]{10,}"#,
        #"\bAQ\.[A-Za-z0-9_-]{30,}"#, #"_authToken\s*=\s*[A-Za-z0-9_-]{16,}"#,
    ].joined(separator: "|")
    /// Also used in the open, in web pages.
    private static let google = #"\bAIza[0-9A-Za-z_-]{35}"#

    static func isSecretFile(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        if name.hasPrefix(".env") { return ![".example", ".sample", ".template", ".dist"].contains { name.hasSuffix($0) } }
        return [".netrc", ".git-credentials", ".pgpass", "id_rsa", "id_ed25519", "id_ecdsa"].contains(name)
            || ["p12", "pfx", "keychain", "keychain-db", "kdbx"].contains((name as NSString).pathExtension)
    }

    /// `text` is Git's list of changes; only lines that are added count.
    static func find(in text: String, files: [String]) -> (secret: [String], unsure: [String]) {
        var secret: [String] = files.filter(isSecretFile), unsure: [String] = [], file = ""
        guard let sure = try? NSRegularExpression(pattern: patterns), let maybe = try? NSRegularExpression(pattern: google) else { return (["(not checked)"], []) }
        text.enumerateLines { line, _ in
            if line.hasPrefix("+++ ") { file = String(line.dropFirst(line.hasPrefix("+++ b/") ? 6 : 4)); return }
            if line.hasPrefix("F ") { let path = String(line.dropFirst(2)); if isSecretFile(path) { secret.append(path) }; return }
            guard line.hasPrefix("+") else { return }
            let range = NSRange(line.startIndex..., in: line)
            if sure.firstMatch(in: line, range: range) != nil { secret.append(file) }
            else if maybe.firstMatch(in: line, range: range) != nil { unsure.append(file) }
        }
        func once(_ list: [String]) -> [String] { var seen = Set<String>(); return list.filter { seen.insert($0).inserted } }
        return (once(secret), once(unsure))
    }
}
