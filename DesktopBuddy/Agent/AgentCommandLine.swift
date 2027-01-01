#if DEBUG
import AppKit

/// Development aid for end-to-end runs without clicking: runs one real agent task with the real
/// engine, tools and AI provider, prints the journal and report, then quits.
///
///     BUDDY_AGENT_RUN="Organize ~/BimoTest"            the request
///     BUDDY_AGENT_PROVIDER=ollama|anthropic|openAICompatible   (ollama: free, on this Mac, no key)
///                                                       saved: the provider, model and key set in Bimo's Settings
///     BUDDY_AGENT_MODEL=...   BUDDY_AGENT_BASE_URL=...
///     BUDDY_AGENT_KEY_ENV=NAME_OF_ENV_VAR_WITH_KEY      (the key itself is never passed on the command line)
///     BUDDY_AGENT_ALLOW=~/BimoTest:~/Other              folders approved for read/write; everything else is denied
///     BUDDY_AGENT_ALLOW_TRASH=1                         also approve Trash requests inside those folders
///     BUDDY_AGENT_STATE=/path                           where task state goes (default: a fresh temp folder)
///     BUDDY_AGENT_WORKSPACE=/path                       output workspace (default ~/Documents/Bimo)
///     BUDDY_AGENT_STOP_AFTER=seconds                    press Stop All after this long (tests stopping)
///     BUDDY_AGENT_RESUME=<task uuid>                    resume an existing task from BUDDY_AGENT_STATE instead
///     BUDDY_AGENT_ALLOW_PUSH=1                          approve commits and pushes to GitHub (inside BUDDY_AGENT_ALLOW)
///     BUDDY_AGENT_GITHUB=<bare repository>              push there instead of GitHub
///     BUDDY_AGENT_WEB=1                                 approve visiting sites and clicking/typing on them
///     BUDDY_AGENT_ALLOW_SUBMIT=1                        also approve send/submit/buy prompts (default: denied)
///     BUDDY_AGENT_BROWSER_PROFILE=/path                 Chrome profile to use (default: a profile inside BUDDY_AGENT_STATE)
///     BUDDY_AGENT_BROWSER=window|hidden|headless        how Chrome runs (default hidden)
///     BUDDY_AGENT_CODE=1                                approve Claude Code and sandboxed commands in projects
///     BUDDY_AGENT_APPS=TextEdit:Notes                   apps approved for looking and operating; others are denied.
///                                                       Send/delete/save in apps stays denied unless BUDDY_AGENT_ALLOW_SUBMIT=1
enum AgentCommandLine {
    static func runIfRequested() -> Bool {
        let env = ProcessInfo.processInfo.environment
        if let smoke = env["BUDDY_BROWSER_SMOKE"] {
            Task { @MainActor in exit(await browserSmoke(smoke, env)) }
            return true
        }
        if let smoke = env["BUDDY_APP_SMOKE"] {
            Task { @MainActor in exit(await appSmoke(smoke, allowAll: env["BUDDY_AGENT_ALLOW_SUBMIT"] == "1")) }
            return true
        }
        if let addresses = env["BUDDY_WATCH_SMOKE"] {
            Task { @MainActor in exit(await watchSmoke(addresses, env)) }
            return true
        }
        guard env["BUDDY_AGENT_RUN"] != nil || env["BUDDY_AGENT_RESUME"] != nil else { return false }
        Task { @MainActor in
            let code = await run(env)
            exit(code)
        }
        return true
    }

    /// Drives the real browser tools without an AI model:
    ///     BUDDY_BROWSER_SMOKE="search:<query>|open:<url>|find:<word>|click:<label>|download:<url>|shot:<name>"
    /// Steps are separated by "|". Permissions are auto-approved except send/submit/buy (denied).
    private static func browserSmoke(_ script: String, _ env: [String: String]) async -> Int32 {
        let paths = PathPolicy()
        let base = URL(fileURLWithPath: env["BUDDY_AGENT_STATE"] ?? NSTemporaryDirectory() + "bimo-smoke-\(UUID().uuidString)")
        let browser = BrowserService(launcher: ChromeLauncher(profileFolder: base.appendingPathComponent("Browser Profile"),
                                                              mode: ChromeLauncher.Mode(rawValue: env["BUDDY_AGENT_BROWSER"] ?? "") ?? .hidden))
        let workspace = AgentWorkspace(root: base.appendingPathComponent("Workspace"))
        let folder = base.appendingPathComponent("Workspace/Tasks/smoke")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let context = ToolContext(taskID: UUID(), outputFolder: folder, paths: paths, workspace: workspace,
                                  memory: AgentMemory(fileURL: nil), browser: browser)
        let tools = Dictionary(uniqueKeysWithValues: ToolRegistry.browser().map { ($0.name, $0) })
        var failures = 0
        for step in script.split(separator: "|").map(String.init) {
            let (verb, argument) = step.firstIndex(of: ":").map { (String(step[..<$0]), String(step[step.index(after: $0)...])) } ?? (step, "")
            var name = verb, input: JSONValue = [:]
            switch verb {
            case "search": name = "web_search"; input = ["query": .string(argument)]
            case "open": name = "open_page"; input = ["url": .string(argument)]
            case "find": name = "read_page"; input = ["find": .string(argument)]
            case "read": name = "read_page"
            case "download": name = "download_file"; input = ["url": .string(argument)]
            case "shot": name = "save_screenshot"; input = ["name": .string(argument)]
            case "click", "type":
                guard let tab = browser.existingTab(for: context.taskID),
                      let page = try? await describePage(tab, maxText: 0, maxElements: 400) else { say("no page"); failures += 1; continue }
                let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
                let line = page.text.split(separator: "\n").first { $0.hasPrefix("[") && $0.contains(parts[0]) }
                let n = line.flatMap { Int($0.dropFirst().prefix { $0 != "]" }) } ?? -1
                name = verb == "click" ? "click" : "type_text"
                input = verb == "click" ? ["element": .number(Double(n))]
                    : ["element": .number(Double(n)), "text": .string(parts.count > 1 ? parts[1] : ""), "press_enter": true]
            default: say("unknown step \(verb)"); failures += 1; continue
            }
            guard let tool = tools[name] else { continue }
            let toolInput = ToolInput(raw: input)
            say("\n=== \(tool.summary(toolInput, context)) ===")
            do {
                let requests = try await tool.permissions(toolInput, context)
                for r in requests { say("  permission: [\(r.category.rawValue)] \(r.action)") }
                if requests.contains(where: { $0.category.isHardGate }) { say("  DENIED (send/submit/buy is never auto-approved)"); continue }
                let started = Date()
                let result = try await tool.run(toolInput, context)
                say("  \(result.isError ? "ERROR" : "OK") in \(String(format: "%.1f", Date().timeIntervalSince(started)))s" + (result.verification.map { " — \($0)" } ?? ""))
                say(String(result.forModel.prefix(Int(env["BUDDY_SMOKE_CHARS"] ?? "") ?? 2500)))
                for output in result.outputs { say("  OUTPUT \(output.path) verified=\(output.verified) \(output.verification)") }
                if result.isError { failures += 1 }
            } catch {
                say("  THROWN: \(error.localizedDescription)")
                failures += 1
            }
        }
        await browser.quitBrowser()
        say("\nSMOKE DONE: \(failures) failing step(s)")
        return failures == 0 ? 0 : 1
    }

    /// Watches real pages and folders with the real scheduler, looking twice at each, to see what counts as a change:
    ///     BUDDY_WATCH_SMOKE="https://example.com|~/BimoTest"   BUDDY_AGENT_STATE=/path   BUDDY_WATCH_WAIT=seconds between looks
    private static func watchSmoke(_ targets: String, _ env: [String: String]) async -> Int32 {
        let base = URL(fileURLWithPath: env["BUDDY_AGENT_STATE"] ?? NSTemporaryDirectory() + "bimo-watch-\(UUID().uuidString)")
        let browser = BrowserService(launcher: ChromeLauncher(profileFolder: base.appendingPathComponent("Browser Profile"), mode: .hidden))
        let engine = AgentEngine(store: TaskStore(root: nil), gate: PermissionGate(grants: PermissionGrantStore(fileURL: nil, builtIn: [])),
                                 log: ActivityLog(fileURL: nil), memory: AgentMemory(fileURL: nil), workspace: AgentWorkspace(root: base.appendingPathComponent("Workspace")),
                                 browser: browser, makeProvider: { throw AIError.notConfigured("no AI in this mode") },
                                 currentBudget: { TaskBudget(maxToolCalls: 1, maxTokens: 1) })
        let scheduler = Scheduler(engine: engine, fileURL: base.appendingPathComponent("schedule.json"))
        for target in targets.split(separator: "|").map(String.init) {
            do { try scheduler.save(Routine(kind: target.contains("://") ? .page : .folder, target: target)) } catch { say("\(target): \(error.localizedDescription)"); return 1 }
        }
        for look in 1...2 {
            for routine in scheduler.routines {
                let started = Date()
                scheduler.run(routine.id)
                await scheduler.waitUntilIdle()
                let now = scheduler.routine(routine.id)!
                say("look \(look) \(now.name): \(String(format: "%.1f", Date().timeIntervalSince(started)))s, \(now.baseline.map { "\($0.lines.count) lines, \($0.files.count) files" } ?? "nothing read"), Chrome \(await browser.launcher.runningEndpoint() == nil ? "closed" : "open")")
            }
            if look == 1 { try? await Task.sleep(for: .seconds(Double(env["BUDDY_WATCH_WAIT"] ?? "") ?? 5)) }
        }
        for routine in scheduler.routines { for event in routine.events { say("\(routine.name): [\(event.kind.rawValue)] \(event.text) \(event.reportPath ?? "")") } }
        return 0
    }

    /// Drives the real app tools without an AI model:
    /// Start it with `open -n --env … --stdout <file>`: started from a terminal, macOS checks the terminal's permission instead.
    ///     BUDDY_APP_SMOKE="allow:<seconds>|open:<app>|read|find:<word>|menu:<File > New>|click:<label>|type:<label or kind>=<text>|keys:<cmd+n>"
    /// Actions that ask every time (send, delete, save panels, settings) are denied unless BUDDY_AGENT_ALLOW_SUBMIT=1.
    private static func appSmoke(_ script: String, allowAll: Bool) async -> Int32 {
        let base = URL(fileURLWithPath: NSTemporaryDirectory() + "bimo-app-smoke-\(UUID().uuidString)")
        let apps = AppControlService(driver: MacAppDriver())
        let context = ToolContext(taskID: UUID(), outputFolder: base, paths: PathPolicy(), workspace: AgentWorkspace(root: base),
                                  memory: AgentMemory(fileURL: nil), apps: apps)
        let tools = Dictionary(uniqueKeysWithValues: ToolRegistry.apps().map { ($0.name, $0) })
        var failures = 0
        say("Accessibility allowed: \(apps.driver.isTrusted)")
        for step in script.split(separator: "|").map(String.init) {
            let (verb, argument) = step.firstIndex(of: ":").map { (String(step[..<$0]), String(step[step.index(after: $0)...])) } ?? (step, "")
            let name: String, input: JSONValue
            switch verb {
            case "allow":
                // Shows the macOS prompt, then waits for the user (seconds, default 60).
                if !apps.driver.isTrusted { apps.driver.requestTrust() }
                for _ in 0..<(Int(argument) ?? 60) where !apps.driver.isTrusted { try? await Task.sleep(for: .seconds(1)) }
                say("Accessibility allowed now: \(apps.driver.isTrusted)")
                continue
            case "list": name = "list_apps"; input = [:]
            case "open": name = "open_app"; input = ["app": .string(argument)]
            case "read": name = "read_app"; input = [:]
            case "find": name = "read_app"; input = ["find": .string(argument)]
            case "menu": name = "choose_menu"; input = ["path": .array(argument.split(separator: ">").map { .string(String($0)) })]
            case "keys": name = "press_app_keys"; input = ["keys": .string(argument)]
            case "click", "type":
                let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
                guard let session = apps.existingSession(for: context.taskID), let snapshot = try? await apps.read(session),
                      let item = snapshot.items.first(where: { $0.ref != nil && ($0.element.label == parts[0] || $0.element.kind == parts[0]) })
                        ?? snapshot.items.first(where: { $0.ref != nil && $0.element.label.contains(parts[0]) })
                else { say("no control “\(argument)”"); failures += 1; continue }
                let number = JSONValue.number(Double(item.ref!))
                name = verb == "click" ? "click_in_app" : "type_in_app"
                input = verb == "click" ? ["element": number] : ["element": number, "text": .string(parts.count > 1 ? parts[1] : "")]
            default: say("unknown step \(verb)"); failures += 1; continue
            }
            guard let tool = tools[name] else { continue }
            let toolInput = ToolInput(raw: input)
            do {
                let requests = try await tool.permissions(toolInput, context)
                say("\n=== \(tool.summary(toolInput, context)) ===")
                for r in requests { say("  permission: [\(r.category.rawValue)] \(r.action)") }
                if requests.contains(where: { $0.category.isHardGate }) && !allowAll { say("  DENIED (needs BUDDY_AGENT_ALLOW_SUBMIT=1)"); continue }
                let started = Date()
                let result = try await tool.run(toolInput, context)
                say("  \(result.isError ? "ERROR" : "OK") in \(String(format: "%.1f", Date().timeIntervalSince(started)))s" + (result.verification.map { " — \($0)" } ?? ""))
                say(String(result.forModel.prefix(3000)))
                if result.isError { failures += 1 }
            } catch {
                say("\n=== \(tool.summary(toolInput, context)) ===\n  THROWN: \(error.localizedDescription)")
                failures += 1
            }
        }
        say("\nSMOKE DONE: \(failures) failing step(s)")
        return failures == 0 ? 0 : 1
    }

    private static func say(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    private static func run(_ env: [String: String]) async -> Int32 {
        let paths = PathPolicy()
        let kind = AIProviderKind(rawValue: env["BUDDY_AGENT_PROVIDER"] ?? "") ?? .ollama
        let key = env["BUDDY_AGENT_KEY_ENV"].flatMap { env[$0] }
        let provider: AIProvider
        do {
            provider = env["BUDDY_AGENT_PROVIDER"] == "saved" ? try AgentSettings().makeProvider() : try AIProviderFactory.make(kind: kind, model: env["BUDDY_AGENT_MODEL"] ?? kind.defaultModel,
                                                  baseURL: env["BUDDY_AGENT_BASE_URL"] ?? kind.defaultBaseURL,
                                                  apiKey: key, effort: env["BUDDY_AGENT_EFFORT"] ?? "medium")
        } catch {
            say("SETUP ERROR: \(error.localizedDescription)")
            return 2
        }
        let state = URL(fileURLWithPath: env["BUDDY_AGENT_STATE"] ?? NSTemporaryDirectory() + "bimo-cli-\(UUID().uuidString)")
        let workspace = AgentWorkspace(root: env["BUDDY_AGENT_WORKSPACE"].map { URL(fileURLWithPath: $0) } ?? AgentWorkspace.defaultRoot(home: paths.home))
        let allowed = (env["BUDDY_AGENT_ALLOW"] ?? "").split(separator: ":").compactMap { try? paths.resolve(String($0)) }
        let allowTrash = env["BUDDY_AGENT_ALLOW_TRASH"] == "1"
        let allowWeb = env["BUDDY_AGENT_WEB"] == "1"
        let allowSubmit = env["BUDDY_AGENT_ALLOW_SUBMIT"] == "1"
        let apps = AppControlService(driver: MacAppDriver())
        let coder = ClaudeCode()
        coder.allowed = env["BUDDY_AGENT_CODE"] == "1"
        if let folder = env["BUDDY_AGENT_GITHUB"] { coder.github.address = { _ in folder } }
        if let model = env["BUDDY_AGENT_CODE_MODEL"] { coder.model = model }
        let allowedApps = (env["BUDDY_AGENT_APPS"] ?? "").split(separator: ":").compactMap { try? apps.find(String($0)) }
            .map { AppScope.app($0.bundleID) }
        apps.allowed = !allowedApps.isEmpty

        let builtIn = [PermissionGrant(category: .fileRead, scope: workspace.root.path, duration: .always, grantedAt: .now),
                       PermissionGrant(category: .fileWrite, scope: workspace.root.path, duration: .always, grantedAt: .now)]
        let gate = PermissionGate(grants: PermissionGrantStore(fileURL: nil, builtIn: builtIn))
        gate.autoResponder = { prompt in
            let ok = prompt.requests.allSatisfy { request in
                let inside = allowed.contains { PathPolicy.isInside(URL(fileURLWithPath: request.scope), folder: $0) }
                switch request.category {
                case .fileRead, .fileWrite: return inside
                case .fileDelete: return inside && allowTrash
                case .browser, .browserAction: return allowWeb
                case .appRead, .appControl: return allowedApps.contains(request.scope) || (request.scope == AppScope.runningList && !allowedApps.isEmpty)
                case .codingAgent, .claudeSkill, .terminal: return coder.allowed
                case .publishCode: return inside && env["BUDDY_AGENT_ALLOW_PUSH"] == "1"
                case .externalCommunication, .sensitiveAppAction:
                    return allowSubmit && (!AppScope.isApp(request.scope) || allowedApps.contains(request.scope))
                default: return false
                }
            }
            for request in prompt.requests { say("  PERMISSION \(ok ? "ALLOWED" : "DENIED "): [\(request.category.rawValue)] \(request.action)"); if let changes = request.changes { say(changes.diff) } }
            return ok ? .allowForTask : .deny
        }
        let profile = env["BUDDY_AGENT_BROWSER_PROFILE"].map { URL(fileURLWithPath: $0) } ?? state.appendingPathComponent("Browser Profile")
        let browser = ChromeLauncher.isChromeInstalled
            ? BrowserService(launcher: ChromeLauncher(profileFolder: profile, mode: ChromeLauncher.Mode(rawValue: env["BUDDY_AGENT_BROWSER"] ?? "") ?? .hidden))
            : nil
        let log = ActivityLog(fileURL: state.appendingPathComponent("activity.jsonl"))
        let engine = AgentEngine(store: TaskStore(root: state.appendingPathComponent("tasks")), gate: gate, log: log,
                                 memory: AgentMemory(fileURL: state.appendingPathComponent("memory.json")),
                                 workspace: workspace, paths: paths, browser: browser, apps: apps, coder: coder, makeProvider: { provider },
                                 currentBudget: { TaskBudget(maxToolCalls: Int(env["BUDDY_AGENT_MAX_CALLS"] ?? "") ?? 80, maxTokens: 2_000_000) })
        engine.onEvent = { event in
            switch event {
            case .started(let t): say("STARTED: \(t.title) (\(t.providerName ?? ""))")
            case .progress(_, let message, let speak): say("  BIMO\(speak ? " (speaks)" : ""): \(message)")
            case .finished(let t), .stopped(let t): say("ENDED: \(t.status.title)\(t.statusDetail.map { " — \($0)" } ?? "")")
            case .needsPermission: break
            }
        }

        let id: UUID
        if let resume = env["BUDDY_AGENT_RESUME"], let uuid = UUID(uuidString: resume) {
            guard engine.task(uuid) != nil else { say("No such task \(resume) in \(state.path)"); return 2 }
            id = uuid
            say("RESUMING \(uuid) (status was \(engine.task(uuid)!.status.title))")
            engine.resume(uuid)
        } else {
            do { id = try engine.submit(env["BUDDY_AGENT_RUN"] ?? "").id } catch { say("ERROR: \(error)"); return 2 }
        }
        say("TASK ID: \(id)\nSTATE: \(state.path)")
        if let stop = Double(env["BUDDY_AGENT_STOP_AFTER"] ?? "") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(stop))
                say("-- pressing Stop All --")
                engine.stopAll()
            }
        }
        await engine.waitUntilIdle()

        guard let task = engine.task(id) else { return 1 }
        say("\n== STEPS ==")
        for step in task.steps {
            say("[\(step.state.title)] \(step.tool): \(step.summary)" + (step.error.map { " — ERROR: \($0)" } ?? "") + (step.verification.map { " — \($0)" } ?? ""))
        }
        say("\n== ACTIVITY LOG ==")
        for entry in log.entries(for: id) { say("\(entry.time.formatted(date: .omitted, time: .standard)) [\(entry.kind.rawValue)] \(entry.message)") }
        if let path = task.report?.reportPath, let text = try? String(contentsOfFile: path, encoding: .utf8) {
            say("\n== REPORT (\(path)) ==\n\(text)")
        }
        if let browser { await browser.quitBrowser() }
        say("FINAL STATUS: \(task.status.rawValue) · \(task.toolCallCount) tool calls · \(task.usage.total) tokens")
        return task.status == .completed ? 0 : 1
    }
}
#endif
