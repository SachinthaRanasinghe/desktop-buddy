import Foundation
import Testing
@testable import Desktop_Buddy

/// Real commands in the real sandbox, in throwaway folders.
@MainActor @Suite(.serialized) struct ProjectRunTests {
    private let finish = ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Done.", "outputs": []])
    private func run(_ command: String, network: Bool = false) -> ScriptedProvider.Step {
        ScriptedProvider.call("run_project", ["project": "demo", "command": .string(command), "network": .bool(network)])
    }
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bimo-run-test-\(UUID().uuidString)/project")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func commandsSeeAndChangeOnlyTheProject() async throws {
        let project = try folder(), runner = ProjectRunner(), outside = project.deletingLastPathComponent().appendingPathComponent("outside.txt")
        try Data("private".utf8).write(to: outside)
        try Data("mine".utf8).write(to: project.appendingPathComponent("a.txt"))
        let good = try await runner.run("cat a.txt && echo new > b.txt && echo t > $TMPDIR/t && cat $TMPDIR/t", in: project)
        #expect(good.succeeded && good.output == "minet\n", "\(good.output.debugDescription)")
        #expect(FileManager.default.fileExists(atPath: project.appendingPathComponent("b.txt").path))
        for command in ["cat ../outside.txt", "echo x > ../outside.txt", "ln -s \(outside.path) l; cat l", "ls ~\(NSUserName())/Documents",
                        "touch /Users/\(NSUserName())/bimo-escape", "ln ../outside.txt h", "launchctl submit -l bimo.escape -- /usr/bin/true",
                        "osascript -e 'tell application \"Finder\" to get name of startup disk'", "open -a Calculator", "screencapture -x s.png && test -f s.png",
                        "kill -0 \(ProcessInfo.processInfo.processIdentifier)"] {
            let bad = try await runner.run(command, in: project)
            #expect(!bad.succeeded && !bad.output.contains("private"), "\(command): \(bad.output)")
        }
        #expect(try String(contentsOf: outside, encoding: .utf8) == "private")
        #expect(try await runner.run("pbpaste | wc -c | tr -d ' '", in: project).output.hasSuffix("0\n"))
    }

    @Test func gitHooksCannotBePlanted() async throws {
        let project = try folder(), runner = ProjectRunner()
        #expect(try await runner.run("git init -q . && git status --porcelain", in: project).succeeded)
        for command in ["echo x > .git/hooks/pre-commit", "git config core.hooksPath evil", "mv .git g"] {
            #expect(try await !runner.run(command, in: project).succeeded, "\(command)")
        }
        #expect(try await runner.run("touch a && git add a && git -c user.name=a -c user.email=a@b.c commit -qm a", in: project).succeeded)
    }

    @Test func networkIsOffUnlessAskedForAndNeverReachesBimosBrowser() async throws {
        let project = try folder(), runner = ProjectRunner()
        try Data("hello".utf8).write(to: project.appendingPathComponent("index.html"))
        let server = try PreviewServer(root: try ProjectRunner.realPath(project))
        try await server.start()
        defer { server.stop() }
        let ask = "curl -s -m 5 http://127.0.0.1:\(server.port)/"
        #expect(try await !runner.run(ask, in: project).succeeded)
        #expect(try await runner.run(ask, in: project, network: true).output == "hello")
        #expect(try await !runner.run(ask, in: project, network: true, blockedPorts: [Int(server.port)]).succeeded)
        #expect(try await !runner.run("curl -s -m 5 http://localhost:\(server.port)/", in: project, network: true, blockedPorts: [Int(server.port)]).succeeded)
    }

    @Test func endsWithTheirBackgroundProgramsOnTimeoutStopAndExit() async throws {
        let project = try folder(), runner = ProjectRunner()
        func alive() throws -> Bool {
            let pid = try #require(Int32(String(contentsOf: project.appendingPathComponent("pid"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
            return kill(pid, 0) == 0
        }
        let done = try await runner.run("sleep 60 & echo $! > pid; echo started", in: project)
        #expect(done.succeeded && done.seconds < 5)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try !alive())
        runner.timeout = 1
        #expect(try await runner.run("sleep 60 & echo $! > pid; wait", in: project).end == .timedOut)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try !alive())
        runner.timeout = 60
        let task = Task { try await runner.run("sleep 60 & echo $! > pid; wait", in: project) }
        try await Task.sleep(for: .seconds(1))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        try await Task.sleep(for: .milliseconds(300))
        #expect(try !alive())
    }

    @Test func testsMayOpenLocalPortsButServersAreStopped() async throws {
        let project = try folder(), runner = ProjectRunner()
        runner.serverPatience = 1
        try Data("""
            import http.server, threading, urllib.request
            s = http.server.HTTPServer(("127.0.0.1", 0), http.server.SimpleHTTPRequestHandler); p = s.server_address[1]
            threading.Thread(target=s.serve_forever, daemon=True).start()
            print("local", urllib.request.urlopen(f"http://127.0.0.1:{p}/", timeout=5).status)
            """.utf8).write(to: project.appendingPathComponent("t.py"))
        let run = try await runner.run("python3 t.py", in: project, network: true)
        #expect(run.output.contains("local 200"), "\(run.output)")
        let server = try await runner.run("python3 -c 'import time; print(\"Listening on http://localhost:3000\"); time.sleep(60)'", in: project, network: true)
        #expect(server.end == .server && server.seconds < 6)
    }

    @Test func misleadingCommandsAreRefused() {
        for bad in ["", "ls\nrm -rf .", "ls \u{202E}x", "l\u{200B}s", "python3 -m http.server 8080", "npm run dev", "npx vite", "npx -y serve .", "node --test --watch", String(repeating: "a", count: 501)] {
            #expect(throws: ToolError.self) { try ProjectRunner.check(bad) }
        }
        for good in ["npm test", "npm run build && npm test", "npx vite build", "npx vitest run --watch=false", "node server.test.js"] {
            #expect((try? ProjectRunner.check(" \(good) ")) == good)
        }
        #expect(PermissionCategory.terminal.isHardGate)
    }

    @Test func eachCommandIsAskedAndAFailureKeepsTheTaskFromCountingAsDone() async throws {
        let box = try AgentSandbox(script: [run("cat a.txt"), run("exit 3"), { r in
            #expect(r.messages.last?.toolResults.first?.content.contains("FAILED: exit code 3") == true)
            return try finish(r)
        }], coder: ClaudeCode(executable: nil))
        try box.file("Documents/Bimo/Projects/demo/a.txt", "hello")
        let task = try await box.run("Test my project")
        #expect(box.prompts.count == 2 && box.prompts.allSatisfy(\.hasHardGate))
        #expect(box.prompts[0].requests[0].action == "Without internet access, run: cat a.txt")
        #expect(task.status == .partial)
        #expect(task.steps.first { $0.tool == "run_project" }?.verification?.hasPrefix("“cat a.txt”: exit code 0") == true)

        let good = try AgentSandbox(script: [run("exit 3"), run("true"), finish], coder: ClaudeCode(executable: nil))
        try good.file("Documents/Bimo/Projects/demo/a.txt")
        #expect(try await good.run("Test my project").status == .completed)

        let denied = try AgentSandbox(script: [run("touch ran"), finish], coder: ClaudeCode(executable: nil))
        denied.decision = .deny
        try denied.file("Documents/Bimo/Projects/demo/a.txt")
        _ = try await denied.run("Test my project")
        #expect(!denied.exists("Documents/Bimo/Projects/demo/ran"))
    }

    @Test func thePreviewServerKeepsToItsFolder() async throws {
        let project = try folder()
        for (name, text) in ["index.html": "home", ".env": "SECRET", "a b.css": "x"] { try Data(text.utf8).write(to: project.appendingPathComponent(name)) }
        try Data("private".utf8).write(to: project.deletingLastPathComponent().appendingPathComponent("outside.txt"))
        try FileManager.default.createSymbolicLink(atPath: project.path + "/link.txt", withDestinationPath: project.deletingLastPathComponent().path + "/outside.txt")
        let server = try PreviewServer(root: try ProjectRunner.realPath(project))
        try await server.start()
        defer { server.stop() }
        func get(_ path: String, host: String? = nil) -> String {
            String(decoding: server.answer("GET \(path) HTTP/1.1\r\nHost: \(host ?? "127.0.0.1:\(server.port)")\r\n\r\n"), as: UTF8.self)
        }
        #expect(get("/").hasSuffix("home") && get("/?x=1").hasSuffix("home") && get("/a%20b.css").contains("text/css"))
        for path in ["/.env", "/../outside.txt", "/%2e%2e/outside.txt", "/link.txt", "/nothing"] { #expect(get(path).hasPrefix("HTTP/1.1 404"), "\(path)") }
        #expect(get("/", host: "evil.example").hasPrefix("HTTP/1.1 403"))
    }
}

/// Bimo looks at its own pages in a real (headless) Chrome.
@MainActor @Suite(.serialized, .enabled(if: canDriveChrome)) struct PreviewTests {
    @Test func opensAPageTriesItAndReportsScriptErrors() async throws {
        try await withTestBrowser { browser in
            let look = ScriptedProvider.call("preview_project", ["project": "demo"])
            let box = try AgentSandbox(script: [look, { r in
                let text = r.messages.last?.toolResults.first?.content ?? ""
                #expect(text.contains("No errors while loading") && text.contains("Tip calculator"), "\(text)")
                return try ScriptedProvider.call("click", ["element": 1])(r)
            }, { r in
                let text = r.messages.last?.toolResults.first?.content ?? ""
                #expect(text.contains("Total 12") && text.contains("pop-up message") && text.contains("Saved!") && text.contains("Script error"), "\(text)")
                return try ScriptedProvider.call("preview_project", ["project": "demo", "page": "broken.html"])(r)
            }, { r in
                let text = r.messages.last?.toolResults.first?.content ?? ""
                #expect(text.contains("ReferenceError") && text.contains("HTTP 404") && text.contains("missing.css"), "\(text)")
                return try ScriptedProvider.call("finish_task", ["outcome": "completed", "summary": "Done.", "outputs": []])(r)
            }], browser: browser, coder: ClaudeCode(executable: nil))
            try box.file("Documents/Bimo/Projects/demo/index.html", """
                <title>Tip calculator</title><h1>Tip calculator</h1><p id=o></p>
                <form onsubmit="event.preventDefault(); o.textContent='Total 12'; alert('Saved!'); nope()"><button>Submit</button></form>
                """)
            try box.file("Documents/Bimo/Projects/demo/broken.html", "<link rel=stylesheet href=missing.css><p>Hi</p><script>undefinedThing()</script>")
            let task = try await box.run("Try my page")
            for step in task.steps where step.error != nil { print("PREVIEWSTEP", step.tool, step.error!) }
            #expect(task.status == .partial)   // the broken page
            #expect(task.visitedSites?.isEmpty ?? true)
            #expect(box.prompts.filter(\.hasHardGate).isEmpty)

            // The same page in a project of the user's own: submitting is asked.
            let theirs = try AgentSandbox(script: [ScriptedProvider.call("preview_project", ["project": "~/code/shop"]), ScriptedProvider.call("click", ["element": 1]),
                                                   ScriptedProvider.call("finish_task", ["outcome": "partial", "summary": "Done.", "outputs": []])],
                                          browser: browser, coder: ClaudeCode(executable: nil))
            try theirs.file("code/shop/.git/HEAD")
            try theirs.file("code/shop/index.html", "<form><button>Submit</button></form>")
            _ = try await theirs.run("Try my shop")
            #expect(theirs.prompts.filter(\.hasHardGate).count == 1)
        }
    }
}
