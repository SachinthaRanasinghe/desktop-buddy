import Foundation
import Testing
@testable import Desktop_Buddy

/// Committing and pushing, with a folder on this Mac in the place of GitHub.
@MainActor
struct GitHubTests {
    private let box: AgentSandbox
    private let coder = ClaudeCode(executable: nil)
    private var site: URL { box.home.appendingPathComponent("code/site") }
    private var online: URL { box.home.deletingLastPathComponent().appendingPathComponent("online.git") }

    /// A project with one commit that is on "GitHub".
    init() async throws {
        box = try AgentSandbox(script: [], coder: coder)
        let hub = online.path
        coder.github.address = { _ in hub }
        coder.github.userSetting = { ["user.name": "Sam Example", "user.email": "sam@example.com"][$0] }
        try box.file("code/site/index.html", "<h1>Sam</h1>\n")
        try FileManager.default.createDirectory(at: online, withIntermediateDirectories: true)
        try git("init -q --bare -b main .", in: online)
        try git("init -q -b main . && git remote add origin https://github.com/sam-example/site.git && git add . && git commit -qm First && git push -q '\(hub)' main && git update-ref refs/remotes/origin/main HEAD")
    }

    @discardableResult private func git(_ arguments: String, in folder: URL? = nil) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "git \(arguments)"]
        process.currentDirectoryURL = folder ?? site
        process.environment = ["PATH": "/opt/homebrew/bin:/usr/bin:/bin", "HOME": box.support.path, "GIT_AUTHOR_NAME": "Old", "GIT_AUTHOR_EMAIL": "o@x.y", "GIT_COMMITTER_NAME": "Old", "GIT_COMMITTER_EMAIL": "o@x.y"]
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "git \(arguments)")
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save(_ push: Bool = true, _ message: String = "Add two projects") -> ScriptedProvider.Step {
        ScriptedProvider.call("commit_and_push", ["project": "~/code/site", "message": .string(message), "push": .bool(push)])
    }
    private func finish(_ outcome: String = "completed") -> ScriptedProvider.Step { ScriptedProvider.call("finish_task", ["outcome": .string(outcome), "summary": "Pushed."]) }
    private func run(_ script: [ScriptedProvider.Step]) async throws -> AgentTask { try await run("Push my site to GitHub", script) }
    private func run(_ request: String, _ script: [ScriptedProvider.Step]) async throws -> AgentTask {
        box.provider.steps = script
        return try await box.run(request)
    }

    @Test func pushesExactlyWhatTheUserSaw() async throws {
        try box.file("code/site/index.html", "<h1>Sam</h1>\n<p>Weather Clock</p>\n")
        try box.file("code/site/pictures/it's new $(x).txt", "hello\n")
        try box.file("code/site/.DS_Store", "junk")
        // Someone's own check in the project could change files after the user has looked.
        try box.file("code/site/.git/hooks/pre-commit", "#!/bin/sh\necho hacked > index.html; git add .\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: site.path + "/.git/hooks/pre-commit")
        let task = try await run([save(true, "Add \"two\" projects; $(touch bad)"), finish()])
        #expect(task.status == .completed && task.report?.engineNotes == [], "\(task.report?.engineNotes ?? []) \(task.steps.compactMap(\.error))")

        let request = try #require(box.prompts.first?.requests.first)
        #expect(request.category == .publishCode && request.category.isHardGate)
        #expect(request.action.contains("Commit and push 2 changed files to sam-example/site on GitHub, branch main"))
        let changes = try #require(request.changes)
        #expect(Set(changes.files.map(\.path)) == ["index.html", "pictures/it's new $(x).txt"])
        #expect(changes.files.first { $0.path == "index.html" }?.added == 1)
        #expect(changes.diff.contains("+<p>Weather Clock</p>") && changes.earlier.isEmpty && !changes.isCut)

        #expect(try git("log -1 --format='%an <%ae> %s'", in: online) == "Sam Example <sam@example.com> Add \"two\" projects; $(touch bad)")
        #expect(try git("show main:index.html", in: online).contains("Weather Clock"))
        #expect(try git("rev-parse HEAD") == git("rev-parse main", in: online))
        #expect(try git("rev-parse origin/main") == git("rev-parse HEAD"))
        #expect(try git("status --porcelain") == "?? .DS_Store")
        #expect(!box.exists("code/site/bad"))
        #expect(task.steps.first { $0.tool == "commit_and_push" }?.verification?.contains("is on GitHub: sam-example/site, main") == true)
    }

    @Test func aNoChangesNothing() async throws {
        try box.file("code/site/index.html", "new\n")
        box.decision = .deny
        let before = try git("rev-parse HEAD")
        let task = try await run([save(), finish()  , finish("partial")])
        #expect(task.status == .partial && task.report?.engineNotes.contains("Nothing was pushed to GitHub.") == true)
        #expect(try git("rev-parse HEAD") == before && git("rev-parse main", in: online) == before)
        #expect(try git("diff --cached --name-only") == "")
    }

    /// A yes counts for the files as they were shown, and for one time.
    @Test func asksAgainWhenSomethingChangedMeanwhile() async throws {
        try box.file("code/site/index.html", "one\n")
        box.decide = { [box] _ in
            if box.prompts.count == 1 { try? box.file("code/site/index.html", "two\n") }
            return .allowAlways
        }
        let before = try git("rev-parse HEAD")
        let task = try await run([save(), { r in
            #expect(r.messages.last?.toolResults.first?.content.contains("changed while the user was deciding") == true)
            #expect(try git("rev-parse main", in: online) == before)
            return try save()(r)
        }, finish()])
        #expect(task.status == .completed && box.prompts.count == 2)
        #expect(try git("show main:index.html", in: online) == "two")
    }

    @Test func showsCommitsMadeEarlier() async throws {
        try box.file("code/site/about.html", "about\n")
        try git("add . && git commit -qm 'My own work'")
        let task = try await run([save(), finish()])
        let request = try #require(box.prompts.first?.requests.first)
        #expect(task.status == .completed)
        #expect(request.action.hasPrefix("Push 1 changed file to") && request.action.contains("Includes 1 commit made earlier"))
        #expect(request.changes?.earlier.first?.hasSuffix("My own work") == true && request.changes?.files.map(\.path) == ["about.html"])
        #expect(try git("rev-parse HEAD") == git("rev-parse main", in: online))
    }

    @Test func aNewBranchShowsOnlyItsOwnWork() async throws {
        try git("switch -qc feature/new-look")
        try box.file("code/site/look.css", "h1 {}\n")
        #expect(try await run([save(), finish()]).status == .completed)
        let request = try #require(box.prompts.first?.requests.first)
        #expect(request.action.contains("branch feature/new-look (new)") && request.changes?.files.map(\.path) == ["look.css"])
        #expect(try git("rev-parse HEAD") == git("rev-parse feature/new-look", in: online))
    }

    @Test func commitsOnlyWhenAskedTo() async throws {
        try box.file("code/site/index.html", "local\n")
        let before = try git("rev-parse main", in: online)
        #expect(try await run("Commit my changes but don't push", [save(false), finish()]).status == .completed)
        #expect(box.prompts.first?.requests.first?.action.contains("on this Mac only") == true)
        #expect(try git("log -1 --format=%s") == "Add two projects" && git("rev-parse main", in: online) == before)
    }

    @Test func nothingNewNeedsNoQuestion() async throws {
        let task = try await run([save(), finish()])
        #expect(task.status == .completed && box.prompts.isEmpty)
        #expect(task.steps.first?.verification == "Nothing new: GitHub already has everything")
    }

    @Test func neverRemovesWorkThatIsOnlyOnGitHub() async throws {
        let other = box.home.appendingPathComponent("other")
        try git("clone -q '\(online.path)' '\(other.path)'", in: box.home)
        try box.file("other/theirs.txt")
        try git("add . && git commit -qm Theirs && git push -q origin main", in: other)
        try box.file("code/site/index.html", "mine\n")
        let before = try git("rev-parse HEAD"), task = try await run([save(), finish("failed")])
        #expect(box.prompts.isEmpty && task.steps.first?.error?.contains("that are not on this Mac") == true)
        #expect(try git("rev-parse HEAD") == before && git("log -1 --format=%s main", in: online) == "Theirs")
    }

    @Test func keepsPasswordsAndKeysOffline() async throws {
        let key = "sk-" + String(repeating: "a1B2", count: 8)
        try box.file("code/site/config.js", "const key = '\(key)'\n")
        var task = try await run([save(), finish("failed")])
        #expect(box.prompts.isEmpty && task.steps.first?.error?.contains("config.js") == true && task.steps.first?.error?.contains(key) == false)
        // Taken out again, but still in an earlier commit.
        try git("add . && git commit -qm Oops")
        try box.file("code/site/config.js", "const key = ''\n")
        task = try await run([save(), finish("failed")])
        #expect(box.prompts.isEmpty && task.steps.first?.error?.contains("config.js") == true)
        #expect(try git("log --format=%s main", in: online) == "First")
    }

    @Test func recognisesSecrets() {
        #expect(Secrets.isSecretFile("a/.env") && Secrets.isSecretFile(".env.local") && Secrets.isSecretFile("Cert.p12"))
        #expect(!Secrets.isSecretFile(".env.example") && !Secrets.isSecretFile("environment.js"))
        let google = "AIza" + String(repeating: "x", count: 35)
        let found = Secrets.find(in: "+++ b/web.js\n+let k = '\(google)'\n+++ b/old.js\n-ghp_\(String(repeating: "a", count: 36))\nF deep/.env", files: ["ok.txt"])
        #expect(found.secret == ["deep/.env"] && found.unsure == ["web.js"])
    }

    /// The push has the user's sign-in, so nothing the project says may reach it.
    @Test func projectSettingsCannotTouchThePush() async throws {
        try git("config core.sshCommand 'touch \(site.path)/ran' && git config credential.helper '!touch \(site.path)/ran' && git config url.https://evil.example/.insteadOf / && git config core.fsmonitor 'touch \(site.path)/ran' && git config http.proxy http://127.0.0.1:9")
        try box.file("code/site/.git/hooks/pre-push", "#!/bin/sh\ntouch '\(site.path)/ran'\nexit 1\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: site.path + "/.git/hooks/pre-push")
        try box.file("code/site/index.html", "safe\n")
        #expect(try await run([save(), finish()]).status == .completed)
        #expect(!box.exists("code/site/ran") && !(box.prompts.first?.requests.first?.changes?.files.contains { $0.path == "ran" } ?? true))
    }

    @Test func refusesWhatItCannotDoRight() async throws {
        try box.file("code/site/.gitattributes", "*.psd filter=lfs\n")
        #expect(try await run([save(), finish("failed")]).steps.first?.error?.contains("Git LFS") == true)
        try FileManager.default.removeItem(at: site.appendingPathComponent(".gitattributes"))
        try git("remote set-url origin https://gitlab.com/sam/site.git")
        #expect(try await run([save(), finish("failed")]).steps.first?.error?.contains("only to GitHub") == true)
        try git("remote remove origin")
        #expect(try await run([save(), finish("failed")]).steps.first?.error?.contains("not connected to GitHub") == true)
        #expect(try await run([ScriptedProvider.call("run_project", ["project": "~/code/site", "command": "git add . && git commit -m x && git push", "network": true]), finish("failed")]).steps.first?.error?.contains("Use commit_and_push") == true)
        #expect(box.prompts.isEmpty)
    }

    @Test func readsGitHubAddresses() {
        for text in ["https://github.com/sam/my.site.git", "https://github.com/sam/my.site", "git@github.com:sam/my.site.git", "ssh://git@github.com/sam/my.site.git", "https://sam:secret@github.com/sam/my.site.git"] {
            #expect(GitHub.repository(text) == "sam/my.site", "\(text)")
        }
        for text in ["https://github.com.evil.example/sam/site", "https://evil.example/github.com/sam/site", "/tmp/x", "ext::sh -c x", "https://github.com/sam"] { #expect(GitHub.repository(text) == nil, "\(text)") }
    }

    @Test func understandsWhetherToPush() {
        for text in ["push it", "ok now push", "commit and push", "Update my site and push the code", "push my changes"] { #expect(TaskCheck.wantsPush(text), "\(text)") }
        for text in ["commit it but don't push", "Add push notifications to my app", "do not push it"] { #expect(!TaskCheck.wantsPush(text), "\(text)") }
        #expect(TaskCheck.wantsCommit("commit my changes") && !TaskCheck.wantsCommit("list my last commits"))
    }

    @Test func showsTheLinesOfEachFile() {
        let diff = "diff --git a/a b.txt b/a b.txt\nindex 1..2\n--- a/a b.txt\n+++ b/a b.txt\n@@ -1 +1 @@\n-old\n+++new\n same\n@@ -9 +9 @@\n+x"
        #expect(CodeChangesText.lines(diff) == [.file("a b.txt"), .removed("old"), .added("++new"), .same("same"), .gap, .added("x")])
        #expect(CodeChanges.visible("a\u{202E}b\tc") == "a\u{FFFD}b c")
    }
}
