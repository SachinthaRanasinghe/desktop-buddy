#if DEBUG
import AppKit

/// Development aid for end-to-end runs without clicking: runs one real agent task with the real
/// engine, tools and AI provider, prints the journal and report, then quits.
///
///     BUDDY_AGENT_RUN="Organize ~/BimoTest"            the request
///     BUDDY_AGENT_PROVIDER=anthropic|openAICompatible
///     BUDDY_AGENT_MODEL=...   BUDDY_AGENT_BASE_URL=...
///     BUDDY_AGENT_KEY_ENV=NAME_OF_ENV_VAR_WITH_KEY      (the key itself is never passed on the command line)
///     BUDDY_AGENT_ALLOW=~/BimoTest:~/Other              folders approved for read/write; everything else is denied
///     BUDDY_AGENT_ALLOW_TRASH=1                         also approve Trash requests inside those folders
///     BUDDY_AGENT_STATE=/path                           where task state goes (default: a fresh temp folder)
///     BUDDY_AGENT_WORKSPACE=/path                       output workspace (default ~/Documents/Bimo)
///     BUDDY_AGENT_STOP_AFTER=seconds                    press Stop All after this long (tests stopping)
///     BUDDY_AGENT_RESUME=<task uuid>                    resume an existing task from BUDDY_AGENT_STATE instead
enum AgentCommandLine {
    static func runIfRequested() -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard env["BUDDY_AGENT_RUN"] != nil || env["BUDDY_AGENT_RESUME"] != nil else { return false }
        Task { @MainActor in
            let code = await run(env)
            exit(code)
        }
        return true
    }

    private static func say(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    private static func run(_ env: [String: String]) async -> Int32 {
        let paths = PathPolicy()
        let kind = AIProviderKind(rawValue: env["BUDDY_AGENT_PROVIDER"] ?? "") ?? .anthropic
        let key = env["BUDDY_AGENT_KEY_ENV"].flatMap { env[$0] }
        let provider: AIProvider
        do {
            provider = try AIProviderFactory.make(kind: kind, model: env["BUDDY_AGENT_MODEL"] ?? kind.defaultModel,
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

        let builtIn = [PermissionGrant(category: .fileRead, scope: workspace.root.path, duration: .always, grantedAt: .now),
                       PermissionGrant(category: .fileWrite, scope: workspace.root.path, duration: .always, grantedAt: .now)]
        let gate = PermissionGate(grants: PermissionGrantStore(fileURL: nil, builtIn: builtIn))
        gate.autoResponder = { prompt in
            let ok = prompt.requests.allSatisfy { request in
                let inside = allowed.contains { PathPolicy.isInside(URL(fileURLWithPath: request.scope), folder: $0) }
                switch request.category {
                case .fileRead, .fileWrite: return inside
                case .fileDelete: return inside && allowTrash
                default: return false
                }
            }
            for request in prompt.requests { say("  PERMISSION \(ok ? "ALLOWED" : "DENIED "): [\(request.category.rawValue)] \(request.action)") }
            return ok ? .allowForTask : .deny
        }
        let log = ActivityLog(fileURL: state.appendingPathComponent("activity.jsonl"))
        let engine = AgentEngine(store: TaskStore(root: state.appendingPathComponent("tasks")), gate: gate, log: log,
                                 memory: AgentMemory(fileURL: state.appendingPathComponent("memory.json")),
                                 workspace: workspace, paths: paths, makeProvider: { provider },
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
        say("FINAL STATUS: \(task.status.rawValue) · \(task.toolCallCount) tool calls · \(task.usage.total) tokens")
        return task.status == .completed ? 0 : 1
    }
}
#endif
