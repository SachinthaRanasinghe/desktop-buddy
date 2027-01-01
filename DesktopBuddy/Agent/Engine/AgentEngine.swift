import Foundation
import Observation

/// Things the companion side reacts to (speech bubble, mood, window).
enum AgentEvent {
    case started(AgentTask)
    case progress(AgentTask, message: String, speak: Bool)
    case needsPermission(AgentTask, PermissionPrompt)
    case finished(AgentTask)
    case stopped(AgentTask)
}

/// Runs agent tasks one at a time, in order. Owns task state and journals every step to disk.
///
/// Lifecycle of a task: queued → running (⇄ waitingForPermission) → completed | partial | failed | cancelled,
/// or paused / interrupted, from which it can be resumed.
@Observable
final class AgentEngine {
    private(set) var tasks: [AgentTask] = []
    private(set) var runningID: UUID?

    let gate: PermissionGate
    let log: ActivityLog
    let memory: AgentMemory
    let workspace: AgentWorkspace
    let paths: PathPolicy
    /// Bimo's browser (nil when browsing is not available, e.g. in some tests).
    @ObservationIgnored let browser: BrowserService?
    /// Operates other apps (nil when not available, e.g. in some tests).
    @ObservationIgnored let apps: AppControlService?
    /// Builds software (nil when not available, e.g. in some tests).
    @ObservationIgnored let coder: ClaudeCode?
    @ObservationIgnored let store: TaskStore
    @ObservationIgnored private let tools: [String: AgentTool]
    @ObservationIgnored private let toolSpecs: [AIToolSpec]
    @ObservationIgnored var makeProvider: () throws -> AIProvider
    @ObservationIgnored var currentBudget: () -> TaskBudget
    @ObservationIgnored var onEvent: ((AgentEvent) -> Void)?
    /// Delays between retries of transient AI errors. Shortened in tests.
    @ObservationIgnored var retryDelays: [Double] = [2, 6, 15]

    /// Seconds until a task stopped by a connection problem is tried again: about two hours in all.
    static let laterRetries: [Double] = [60, 300, 900, 1800, 3600]
    @ObservationIgnored private var provider: AIProvider?
    @ObservationIgnored private var worker: Task<Void, Never>?
    /// The running provider's context window, when small (local models).
    @ObservationIgnored private var currentContextLimit: Int?
    @ObservationIgnored private var stopRequests: [UUID: TaskStatus] = [:]
    @ObservationIgnored private var sleepActivity: NSObjectProtocol?

    init(store: TaskStore, gate: PermissionGate, log: ActivityLog, memory: AgentMemory, workspace: AgentWorkspace,
         paths: PathPolicy = PathPolicy(), tools: [AgentTool]? = nil, browser: BrowserService? = nil,
         apps: AppControlService? = nil, coder: ClaudeCode? = nil, makeProvider: @escaping () throws -> AIProvider, currentBudget: @escaping () -> TaskBudget) {
        self.store = store
        self.gate = gate
        self.log = log
        self.memory = memory
        self.workspace = workspace
        self.paths = paths
        self.browser = browser
        self.apps = apps
        self.coder = coder
        let tools = tools ?? (ToolRegistry.phase1() + (browser == nil ? [] : ToolRegistry.browser())
                              + (apps == nil ? [] : ToolRegistry.apps()) + (coder == nil ? [] : ToolRegistry.coding(browser: browser != nil)))
        self.tools = Dictionary(uniqueKeysWithValues: tools.map { ($0.name, $0) })
        self.toolSpecs = tools.map(\.spec)
        self.makeProvider = makeProvider
        self.currentBudget = currentBudget
        self.tasks = store.loadAll()
    }

    // MARK: Queries

    func task(_ id: UUID) -> AgentTask? { tasks.first { $0.id == id } }
    /// The tasks before this one that it is a reply to, oldest first.
    func earlier(than task: AgentTask) -> [AgentTask] {
        var found: [AgentTask] = [], next = task.follows
        while let id = next, let before = self.task(id), !found.contains(where: { $0.id == id }) {
            found.insert(before, at: 0)
            next = before.follows
        }
        return found
    }

    /// A task with everything it replies to and every reply to it, oldest first.
    private func conversation(with id: UUID) -> [AgentTask] {
        guard let task = task(id) else { return [] }
        let first = earlier(than: task).first?.id ?? id
        return tasks.filter { $0.id == first || earlier(than: $0).first?.id == first }.sorted { $0.createdAt < $1.createdAt }
    }

    var activeAndQueued: [AgentTask] { tasks.filter { !$0.status.isFinished } }
    var history: [AgentTask] { tasks.filter(\.status.isFinished).reversed() }
    var isBusy: Bool { runningID != nil }

    // MARK: Commands

    /// Adds a task to the queue and starts it when nothing else is running.
    @discardableResult
    func submit(_ request: String, routineID: UUID? = nil, scheduleNote: String? = nil, follows: UUID? = nil, now: Date = .now) throws -> AgentTask {
        let trimmed = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ToolError.invalidInput("The request is empty.") }
        let title = AgentTask.makeTitle(from: trimmed)
        let folder = try workspace.makeTaskFolder(title: title, date: now)
        var task = AgentTask(request: trimmed, title: title, createdAt: now, updatedAt: now,
                             outputFolder: folder.path, budget: currentBudget())
        task.routineID = routineID
        task.scheduleNote = scheduleNote
        // A reply belongs to the end of the conversation, also when two were sent quickly.
        task.follows = follows.flatMap { conversation(with: $0).last?.id }
        tasks.append(task)
        store.save(task)
        log.add(.task, "New task: \(title)", task: task.id)
        pump()
        return task
    }

    /// Stops after the current step; the task can be resumed later.
    func pause(_ id: UUID) {
        guard let task = task(id) else { return }
        if task.status == .queued {
            update(id) { $0.status = .paused; $0.statusDetail = "Paused before it started." }
            log.add(.task, "Paused (was queued)", task: id)
        } else if task.status.isActive {
            stopRequests[id] = .paused
            gate.denyAll(taskID: id)
            worker?.cancel()
        }
    }

    func cancel(_ id: UUID) {
        guard let task = task(id), !task.status.isFinished else { return }
        if task.status.isActive {
            stopRequests[id] = .cancelled
            gate.denyAll(taskID: id)
            worker?.cancel()
        } else {
            finishStopped(id, as: .cancelled, reason: "Cancelled by you before it ran again.")
        }
    }

    /// Puts a paused or interrupted task back in the queue (at the front).
    func resume(_ id: UUID) { resume(id, byItself: false) }

    private func resume(_ id: UUID, byItself: Bool) {
        guard let task = task(id), task.status.canResume else { return }
        update(id) { t in
            t.retryAt = nil
            if !byItself { t.retries = nil }
            // A task that ran out of budget gets another full allowance.
            if t.toolCallCount >= t.budget.maxToolCalls { t.budget.maxToolCalls = t.toolCallCount + currentBudget().maxToolCalls }
            if t.usage.total >= t.budget.maxTokens { t.budget.maxTokens = t.usage.total + currentBudget().maxTokens }
            t.status = .queued
        }
        if let index = tasks.firstIndex(where: { $0.id == id }) {
            let item = tasks.remove(at: index)
            let firstQueued = tasks.firstIndex { $0.status == .queued } ?? tasks.endIndex
            tasks.insert(item, at: firstQueued)
        }
        log.add(.task, byItself ? "Trying again" : "Resumed", task: id)
        pump()
    }

    /// Continues tasks that a connection problem stopped, when their time has come. Called regularly.
    func resumeDue(now: Date = .now, online: Bool = true) {
        let due = tasks.filter { $0.status == .interrupted && ($0.retryAt ?? .distantFuture) <= now }
        guard !due.isEmpty, online || (try? makeProvider())?.isLocal == true else { return }
        for task in due { resume(task.id, byItself: true) }
    }

    /// The internet is back or the Mac woke up: no need to wait any longer.
    func retrySoon(now: Date = .now) {
        for task in tasks where task.status == .interrupted && task.retryAt != nil { update(task.id) { $0.retryAt = now } }
    }

    /// The Mac has been out of memory for a while: a local model would only make it unusable. Continues later.
    func stopForMemory() {
        guard let id = runningID, provider?.isLocal == true, task(id)?.status == .running, stopRequests[id] == nil else { return }
        stopRequests[id] = .interrupted
        worker?.cancel()
    }

    /// Marks a task as stopped by something that may pass, and plans the next try. After the last one the user decides.
    private func interrupt(_ id: UUID, _ why: String) {
        let count = task(id)?.retries ?? 0
        update(id) {
            $0.status = .interrupted
            if count < Self.laterRetries.count {
                let next = Date.now.addingTimeInterval(Self.laterRetries[count])
                $0.retryAt = next
                $0.retries = count + 1
                $0.statusDetail = "\(why) Bimo tries again by itself around \(next.formatted(date: .omitted, time: .shortened))."
            } else {
                $0.retryAt = nil
                $0.statusDetail = "\(why) Bimo tried \(count) times and stopped trying. Resume it when you are ready."
            }
        }
    }

    /// The global stop: cancels the running task and pauses everything queued.
    func stopAll() {
        for task in tasks where task.status == .queued {
            update(task.id) { $0.status = .paused; $0.statusDetail = "Paused by Stop All." }
        }
        for task in tasks where task.status == .interrupted && task.retryAt != nil {
            update(task.id) { $0.status = .paused; $0.retryAt = nil; $0.retries = nil; $0.statusDetail = "Paused by Stop All." }
        }
        if let runningID { cancel(runningID) }
        log.add(.system, "Stop All pressed")
    }

    /// Removes a finished task from history (its output files are kept).
    func remove(_ id: UUID) {
        guard let task = task(id), task.status.isFinished else { return }
        tasks.removeAll { $0.id == id }
        store.delete(id)
    }

    /// Clears the history. `keep` holds tasks that were still open when the user was asked, so no result disappears unseen.
    func removeFinished(keep: Set<UUID> = []) {
        // A reply that is not finished still needs what it replies to.
        let needed = Set(activeAndQueued.flatMap { earlier(than: $0).map(\.id) })
        let old = history.filter { !keep.contains($0.id) && !needed.contains($0.id) }
        guard !old.isEmpty else { return }
        for task in old { remove(task.id) }
        log.add(.system, "\(old.count) finished task(s) deleted from the history")
    }

    // MARK: Queue

    private func pump() {
        guard runningID == nil, let next = tasks.first(where: { $0.status == .queued }) else {
            if runningID == nil {
                endSleepPrevention()
                provider?.release()
                provider = nil
            }
            return
        }
        runningID = next.id
        beginSleepPrevention()
        worker = Task { [weak self] in
            await self?.run(next.id)
            guard let self else { return }
            self.runningID = nil
            self.worker = nil
            self.stopRequests[next.id] = nil
            self.gate.grants.endTask(next.id)
            if self.task(next.id)?.status.isFinished ?? true { self.apps?.endTask(next.id); self.coder?.endTask(next.id) }
            if let browser = self.browser, self.task(next.id)?.status.isFinished ?? true {
                await browser.closeTab(for: next.id)
            }
            self.pump()
        }
    }

    /// Waits until the queue is empty (used by tests and the command-line runner).
    func waitUntilIdle() async {
        while let worker { await worker.value }
    }

    private func beginSleepPrevention() {
        guard sleepActivity == nil else { return }
        sleepActivity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                              reason: "Bimo is working on a task")
    }

    private func endSleepPrevention() {
        if let sleepActivity { ProcessInfo.processInfo.endActivity(sleepActivity) }
        sleepActivity = nil
    }

    // MARK: Running one task

    private func run(_ id: UUID) async {
        guard var task = task(id) else { return }
        var provider: AIProvider
        do {
            provider = try makeProvider()
        } catch {
            update(id) { $0.status = .paused; $0.statusDetail = error.localizedDescription; $0.couldNotStart = true }
            log.add(.error, "Could not start: \(error.localizedDescription)", task: id)
            if let t = self.task(id) { onEvent?(.stopped(t)) }
            return
        }
        self.provider = provider
        let resuming = !task.steps.isEmpty || task.status == .interrupted || !store.loadConversation(for: id).isEmpty
        let resumeReason = task.statusDetail ?? "it was paused"
        update(id) { $0.status = .running; $0.statusDetail = nil; $0.couldNotStart = nil; $0.providerName = provider.displayName }
        task = self.task(id)!
        log.add(.task, resuming ? "Continuing with \(provider.displayName)" : "Started with \(provider.displayName)", task: id)
        onEvent?(.started(task))
        do {
            let ready = try await provider.readyForWork()
            try Task.checkCancellation()
            if ready.id != provider.id {
                log.add(.ai, "Not enough free memory for \(provider.displayName); using \(ready.displayName)", task: id)
                update(id) { $0.providerName = ready.displayName }
            }
            provider = ready
            self.provider = ready
        } catch {
            stopped(id, error)
            return
        }
        currentContextLimit = provider.contextLimit

        var conversation = store.loadConversation(for: id)
        if conversation.isEmpty {
            let granted = gate.grants.permanentGrants.filter { $0.category == .fileRead || $0.category == .fileWrite }
                .map { "\(paths.display(URL(fileURLWithPath: $0.scope))) (\($0.category.title.lowercased()))" }
            let memories = memory.recall(task.request, limit: 5)
            conversation = [.user(AgentPrompts.firstMessage(for: task, workspace: workspace, paths: paths,
                                                            grantedFolders: granted, memories: memories, earlier: earlier(than: task),
                                                            projects: coder?.allowed == true ? AgentWorkspace.projects(namedIn: task.request, home: paths.home, own: workspace.projectsFolder).map(PathPolicy.canonical).filter(paths.isAllowed).map(paths.display) : [],
                                                            claude: claudeNote(for: task.request)))]
        } else if resuming {
            repair(&conversation, taskID: id, reason: resumeReason)
        }
        store.saveConversation(conversation, for: id)

        let small = (provider.contextLimit ?? .max) <= 32_768
        let offered = offeredTools(for: task.request, small: small)
        var nudges = 0
        var objected = false
        var repeatsSkipped = 0
        var limit = provider.contextLimit
        var shortened = 0
        // What the model has been sent so far. Kept between steps so that it only grows at the end until it is full.
        var view: [AIMessage] = [], viewed = 0
        do {
            while true {
                try Task.checkCancellation()
                guard let current = self.task(id) else { return }
                if current.toolCallCount >= current.budget.maxToolCalls || current.usage.total >= current.budget.maxTokens {
                    let what = current.toolCallCount >= current.budget.maxToolCalls
                        ? "\(current.toolCallCount) tool calls" : "\(current.usage.total.formatted()) AI tokens"
                    update(id) { $0.status = .paused; $0.statusDetail = "Reached this task's limit (\(what)). Resume to give it more." }
                    log.add(.task, "Paused at its budget limit (\(what))", task: id)
                    onEvent?(.stopped(self.task(id)!))
                    return
                }

                var sent = conversation
                let system = AgentPrompts.system(compact: small)
                let specs = offered
                if let limit {
                    view = ContextFitter.fit(view + conversation[viewed...], contextTokens: limit, system: system, tools: specs,
                                            reserveForReply: OllamaProvider.replyTokens)
                    viewed = conversation.count
                    sent = view
                }
                let response: AIResponse
                do {
                    response = try await complete(provider, AIRequest(system: system, messages: sent, tools: specs), taskID: id)
                } catch let error as AIError where error.isTooLong && shortened < 4 {
                    // The model's limit is not known beforehand: shorten older results until it fits.
                    let size = ContextFitter.estimate(system) + specs.reduce(0) { $0 + ContextFitter.estimate($1.description + $1.inputSchema.jsonString) }
                        + sent.reduce(0) { $0 + ContextFitter.estimate($1) }
                    limit = Int(Double(size) * 0.7) + OllamaProvider.replyTokens
                    shortened += 1
                    log.add(.ai, "The conversation is too long for the model; shortening older results", task: id)
                    continue
                }
                update(id) { $0.usage = $0.usage + response.usage; $0.retries = nil }
                conversation.append(response.message)
                store.saveConversation(conversation, for: id)

                if response.stopReason == .refusal {
                    finalize(id, claim: FinishClaim(outcome: .failed, summary: "The AI provider declined to continue with this request.",
                                                    decisions: [], nextSteps: ["Rephrase the request or choose another model in Settings."],
                                                    needsUserInput: true, outputs: []),
                             notes: ["The AI provider stopped with a refusal."])
                    return
                }

                let calls = response.message.toolCalls
                if calls.isEmpty {
                    nudges += 1
                    if nudges > 2 {
                        let text = response.message.text ?? ""
                        finalize(id, claim: FinishClaim(outcome: .partial, summary: text.isEmpty ? "Bimo stopped without a final summary." : String(text.prefix(1500)),
                                                        decisions: [], nextSteps: [], needsUserInput: false, outputs: []),
                                 notes: ["The AI stopped without calling finish_task, so this report was put together from the task journal."])
                        return
                    }
                    conversation.append(.user(response.stopReason == .maxTokens ? AgentPrompts.cutOff : AgentPrompts.nudge))
                    store.saveConversation(conversation, for: id)
                    continue
                }
                nudges = 0

                var results: [AIToolResult] = []
                var claim: FinishClaim?
                for call in calls {
                    if claim != nil {
                        results.append(AIToolResult(toolCallID: call.id, content: "Not run: the task was already finished.", isError: true))
                        continue
                    }
                    if let earlier = repeatedLookup(call, taskID: id) {
                        // Small models forget results that were shortened to fit their memory and search again forever.
                        repeatsSkipped += 1
                        log.add(.step, "Skipped a repeated \(call.name) (same as step \(earlier))", task: id)
                        results.append(AIToolResult(toolCallID: call.id, content: AgentPrompts.repeated(call.name, step: earlier), isError: true))
                        continue
                    }
                    let (result, control) = try await execute(call, taskID: id)
                    if case .finish(let c) = control {
                        // Once: the AI may have forgotten something, or be claiming what it did not do.
                        if c.outcome == .completed, !objected, let task = self.task(id),
                           case let missing = TaskCheck.missing(task, previewed: coder?.previewed[id] ?? [], claimed: claimedPaths(c, task)), !missing.isEmpty {
                            objected = true
                            log.add(.step, "Not accepted as completed: \(missing.joined(separator: " "))", task: id)
                            results.append(AIToolResult(toolCallID: call.id, content: AgentPrompts.notDone(missing), isError: true))
                            continue
                        }
                        claim = c
                    }
                    results.append(result)
                }
                conversation.append(AIMessage(role: .user, toolResults: results))
                store.saveConversation(conversation, for: id)
                // The answers are safe in the conversation now; the journal needs only a short version.
                if store.problem == nil {
                    update(id) { t in
                        for i in t.steps.indices where (t.steps[i].resultForModel?.utf8.count ?? 0) > 700 {
                            t.steps[i].resultForModel = String(t.steps[i].resultForModel!.prefix(500)) + "…"
                        }
                    }
                }

                if let claim {
                    finalize(id, claim: claim, notes: [])
                    return
                }
                if repeatsSkipped >= Self.maxRepeats {
                    finalize(id, claim: FinishClaim(outcome: .failed, summary: "Bimo kept repeating the same lookups instead of making progress, so it was stopped.",
                                                    decisions: [], nextSteps: ["Try again, give a smaller task, or choose a more capable model in Settings."],
                                                    needsUserInput: true, outputs: []),
                             notes: ["The AI repeated identical lookups \(repeatsSkipped) times; Bimo stopped the task rather than loop."])
                    return
                }
            }
        } catch {
            stopped(id, error)
        }
    }

    /// A task ended early: decides whether it is paused, cancelled or tried again later.
    private func stopped(_ id: UUID, _ error: Error) {
        do { throw error } catch is CancellationError {
            let requested = stopRequests[id] ?? .paused
            if requested == .cancelled {
                finishStopped(id, as: .cancelled, reason: "You cancelled the task.")
            } else if requested == .interrupted {
                interrupt(id, "Your Mac ran out of memory, so Bimo stopped the local AI model. Closing apps helps.")
                log.add(.error, "Stopped: the Mac was out of memory", task: id)
                if let t = self.task(id) { onEvent?(.stopped(t)) }
            } else {
                update(id) { $0.status = .paused; $0.statusDetail = "Paused by you." }
                log.add(.task, "Paused", task: id)
                if let t = self.task(id) { onEvent?(.stopped(t)) }
            }
        } catch let error as AIError {
            if let limit = error.rateLimit, limit.daily {
                // Trying every few minutes would be refused every time.
                update(id) {
                    $0.status = limit.reset == nil ? .paused : .interrupted
                    $0.retryAt = limit.reset
                    $0.statusDetail = error.localizedDescription + (limit.reset.map { " Bimo continues by itself after \($0.formatted(date: .abbreviated, time: .shortened))." } ?? "")
                }
            } else if error.isTransient { interrupt(id, error.localizedDescription) }
            else { update(id) { $0.status = .paused; $0.statusDetail = error.localizedDescription } }
            log.add(.error, "AI request failed: \(error.localizedDescription)", task: id)
            if let t = self.task(id) { onEvent?(.stopped(t)) }
        } catch {
            update(id) { $0.status = .interrupted; $0.statusDetail = error.localizedDescription }
            log.add(.error, "Stopped: \(error.localizedDescription)", task: id)
            if let t = self.task(id) { onEvent?(.stopped(t)) }
        }
    }

    private func claimedPaths(_ claim: FinishClaim, _ task: AgentTask) -> [String] {
        claim.outputs.compactMap { try? paths.resolve($0, relativeTo: URL(fileURLWithPath: task.outputFolder)).path }
    }

    /// What the AI is told when the request needs Claude: how to ask it, or that it is not there.
    private func claudeNote(for request: String) -> AgentPrompts.Claude? {
        let skill = TaskCheck.wantsSkill(request) || TaskCheck.wantsVideo(request)
        guard skill || TaskCheck.wantsClaude(request) else { return nil }
        guard let coder, coder.allowed, coder.executable != nil else { return TaskCheck.wantsClaude(request) ? .missing : nil }
        return skill ? .skill(UseClaudeSkillTool.list(coder.skills.installed(), short: (provider?.contextLimit ?? .max) <= 32_768)) : .software
    }

    /// The tools described to the AI for this task.
    private func offeredTools(for request: String, small: Bool) -> [AIToolSpec] {
        var leftOut: Set<String> = apps?.allowed == true ? [] : ToolRegistry.appToolNames
        if small {
            leftOut.formUnion(ToolRegistry.leftOutForSmallModel(request: request, mentionsApp: apps?.allowed == true && apps!.isMentioned(in: request)))
        }
        if coder?.allowed != true { leftOut.formUnion(ToolRegistry.codingToolNames) }
        let specs = toolSpecs.filter { !leftOut.contains($0.name) }
        return small ? specs.map(\.compact) : specs
    }

    /// Pure lookups whose result does not change unless something else changed.
    static let lookupTools: Set<String> = ["web_search", "open_page", "read_file", "recall", "list_folder", "find_files"]
    static let maxRepeats = 6

    /// The step number of an identical earlier lookup, when nothing has changed since then.
    private func repeatedLookup(_ call: AIToolCall, taskID: UUID) -> Int? {
        guard Self.lookupTools.contains(call.name), let steps = task(taskID)?.steps else { return nil }
        let input = redacted(call.input)
        guard let index = steps.lastIndex(where: { $0.tool == call.name && $0.input == input && $0.state == .succeeded }) else { return nil }
        let changedSince = steps[(index + 1)...].contains { $0.mutating && $0.state == .succeeded }
        return changedSince ? nil : index + 1
    }

    /// Calls the provider, retrying network hiccups, rate limits and server errors.
    private func complete(_ provider: AIProvider, _ request: AIRequest, taskID: UUID) async throws -> AIResponse {
        var attempt = 0
        while true {
            do {
                return try await provider.complete(request)
            } catch let error as AIError where error.isTransient && attempt < retryDelays.count && !(provider.isLocal && error.isTimeout) {
                var delay = retryDelays[attempt]
                if let limit = error.rateLimit {
                    if limit.daily { throw error }
                    if let reset = limit.reset { delay = min(max(reset.timeIntervalSinceNow + 1, delay), 65) }
                }
                log.add(.ai, "AI request failed (\(error.localizedDescription)) Trying again in \(Int(delay.rounded(.up))) s", task: taskID)
                try await Task.sleep(for: .seconds(delay))
                attempt += 1
            }
        }
    }

    /// Runs one tool call: permission check, journal entry, execution, verification bookkeeping.
    private func execute(_ call: AIToolCall, taskID: UUID) async throws -> (AIToolResult, ToolControl?) {
        func reply(_ text: String, error: Bool = false) -> AIToolResult {
            AIToolResult(toolCallID: call.id, content: Redactor.redact(text), isError: error)
        }
        guard let tool = tools[call.name] else {
            return (reply("Unknown tool '\(call.name)'. Use only the tools provided.", error: true), nil)
        }
        if call.input["_invalid_json"] != nil {
            return (reply("The tool input was not valid JSON. Send it again as a JSON object.", error: true), nil)
        }
        guard let task = task(taskID) else { throw CancellationError() }
        let input = ToolInput(raw: call.input.coerced(to: tool.schema))
        var context = ToolContext(taskID: taskID, earlierProjects: Set(earlier(than: task).flatMap(\.modifiedPaths)), outputFolder: URL(fileURLWithPath: task.outputFolder), paths: paths,
                                  workspace: workspace, memory: memory, browser: browser, apps: apps, coder: coder,
                                  compactPages: (currentContextLimit ?? .max) <= 32_768,
                                  visitedPages: task.visitedSites ?? [])
        let summary = Redactor.redact(tool.summary(input, context))

        var step = TaskStep(toolCallID: call.id, tool: call.name, summary: summary, input: redacted(call.input),
                            mutating: tool.isMutating, state: .started, startedAt: .now)

        // 1. Policy and permission.
        let requests: [PermissionRequest]
        do {
            requests = try await tool.permissions(input, context)
            // Checking permissions may have learned more (e.g. a button's label); describe the step with it.
            step.summary = Redactor.redact(tool.summary(input, context))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            step.state = .failed
            step.error = error.localizedDescription
            step.endedAt = .now
            record(step, taskID: taskID)
            log.add(.step, "Blocked: \(summary) — \(error.localizedDescription)", task: taskID)
            return (reply(error.localizedDescription, error: true), nil)
        }
        if !requests.isEmpty {
            let covered = requests.allSatisfy { gate.grants.isCovered($0, taskID: taskID) }
            if !covered {
                update(taskID) { $0.status = .waitingForPermission }
                log.add(.permission, "Asked: " + requests.map(\.action).joined(separator: "; "), task: taskID)
                // The prompt object is created inside the gate; announce it once it exists.
                Task { @MainActor [weak self] in
                    guard let self, let t = self.task(taskID), let prompt = self.gate.prompt(for: taskID) else { return }
                    self.onEvent?(.needsPermission(t, prompt))
                }
            }
            let decision = await gate.authorize(requests, taskID: taskID, taskTitle: task.title)
            if stopRequests[taskID] != nil { throw CancellationError() }
            if !covered {
                update(taskID) { $0.status = .running }
                log.add(.permission, "Answer: \(decision.rawValue)", task: taskID)
            }
            guard decision.allows else {
                step.state = .denied
                step.endedAt = .now
                step.resultForModel = "The user did not allow this: " + requests.map(\.action).joined(separator: "; ")
                    + ". Do not try to work around it. Continue without it, or finish and explain."
                record(step, taskID: taskID)
                return (reply(step.resultForModel!, error: true), nil)
            }
        }

        // 2. Journal before running, so a crash leaves a trace.
        record(step, taskID: taskID)
        if tool.isMutating, let problem = store.problem {
            // Without a journal an interruption could not be sorted out afterwards.
            throw ToolError.failed("Bimo could not save its progress (\(problem)), so it stopped before changing anything else. Check that your disk is not full, then resume.")
        }
        if tool.isMutating { log.add(.step, "Started: \(summary)", task: taskID) }

        let stepID = step.id
        context.activity = { [weak self] text in
            self?.update(taskID) { t in
                guard let i = t.steps.firstIndex(where: { $0.id == stepID }), t.steps[i].state == .started else { return }
                t.steps[i].activity = Redactor.redact(text)
            }
        }

        // 3. Run.
        let result: ToolResult
        do {
            result = try await tool.run(input, context)
        } catch is CancellationError {
            // Left as "started": on resume the disk is checked to see whether it happened.
            step.error = "Stopped while running"
            record(step, taskID: taskID)
            throw CancellationError()
        } catch {
            step.state = .failed
            step.error = Redactor.redact(error.localizedDescription)
            step.resultForModel = "Error: \(step.error!)"
            step.endedAt = .now
            record(step, taskID: taskID)
            update(taskID) { $0.toolCallCount += 1 }
            log.add(.step, "Failed: \(summary) — \(step.error!)", task: taskID)
            return (reply(step.resultForModel!, error: true), nil)
        }

        // 4. Record the outcome.
        step.state = result.isError ? .failed : .succeeded
        step.endedAt = .now
        step.verification = result.verification
        step.resultForModel = String(Redactor.redact(result.forModel).prefix(30_000))
        if result.isError { step.error = String(step.resultForModel!.prefix(500)) }
        record(step, taskID: taskID)
        update(taskID) { t in
            t.toolCallCount += 1
            for output in result.outputs {
                t.outputs.removeAll { $0.path == output.path }
                t.outputs.append(output)
            }
            for path in result.modifiedPaths where !t.modifiedPaths.contains(path) { t.modifiedPaths.append(path) }
            var sites = t.visitedSites ?? []
            for site in result.websites where !site.isEmpty && coder?.isPreview(site) != true && !sites.contains(site) && sites.count < 300 { sites.append(Redactor.redact(site)) }
            if !sites.isEmpty { t.visitedSites = sites }
            for app in result.apps where t.usedApps?.contains(app) != true { t.usedApps = (t.usedApps ?? []) + [app] }
            switch result.control {
            case .setPlan(let understanding, let steps):
                t.understanding = Redactor.redact(understanding)
                t.plan = steps.map { PlanItem(text: Redactor.redact($0)) }
                if !t.plan.isEmpty { t.plan[0].state = .active }
            case .progress(let message, let completed, _):
                t.progressNotes.append(Redactor.redact(message))
                for n in completed where t.plan.indices.contains(n - 1) { t.plan[n - 1].state = .done }
                if let next = t.plan.firstIndex(where: { $0.state == .pending || $0.state == .active }) {
                    for i in t.plan.indices where t.plan[i].state == .active && i != next { t.plan[i].state = .pending }
                    t.plan[next].state = .active
                }
            default: break
            }
        }
        if tool.isMutating || result.isError {
            log.add(.step, "\(result.isError ? "Failed" : "Done"): \(summary)" + (result.verification.map { " (\($0))" } ?? ""), task: taskID)
        }
        if case .setPlan = result.control { log.add(.task, "Plan ready", task: taskID) }
        if case .progress(let message, _, let speak) = result.control, let t = self.task(taskID) {
            log.add(.task, "Progress: \(message)", task: taskID)
            onEvent?(.progress(t, message: Redactor.redact(message), speak: speak))
        }
        return (reply(result.forModel, error: result.isError), result.control)
    }

    private func redacted(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let s): .string(Redactor.redact(String(s.prefix(2000))))
        case .array(let a): .array(a.prefix(200).map(redacted))
        case .object(let o): .object(o.mapValues(redacted))
        default: value
        }
    }

    // MARK: Recovery

    /// Prepares a stored conversation for continuing: every unanswered tool call gets an answer
    /// based on the journal, checking the disk for steps that may or may not have happened.
    private func repair(_ conversation: inout [AIMessage], taskID: UUID, reason: String) {
        let note = AgentPrompts.resumeNote(reason: reason)
        guard let last = conversation.last else { return }
        if last.role == .assistant, !last.toolCalls.isEmpty {
            var results: [AIToolResult] = []
            for call in last.toolCalls {
                results.append(AIToolResult(toolCallID: call.id, content: recoveredResult(for: call, taskID: taskID), isError: false))
            }
            conversation.append(AIMessage(role: .user, text: note, toolResults: results))
        } else if last.role == .user {
            conversation[conversation.count - 1].text = [last.text, note].compactMap { $0 }.joined(separator: "\n\n")
        } else {
            conversation.append(.user(note))
        }
        log.add(.task, "Recovered the task journal before continuing", task: taskID)
    }

    private func recoveredResult(for call: AIToolCall, taskID: UUID) -> String {
        guard let task = task(taskID), let step = task.steps.last(where: { $0.toolCallID == call.id }) else {
            return "Not run: the task stopped before this step started. Run it again if it is still needed."
        }
        switch step.state {
        case .succeeded, .alreadyDone, .denied, .notRunInterrupted:
            return step.resultForModel ?? "\(step.state.title)."
        case .failed:
            return step.resultForModel ?? "Error: \(step.error ?? "the step failed")"
        case .started:
            // The app stopped in the middle of this step. Look at the disk instead of guessing.
            let context = ToolContext(taskID: taskID, outputFolder: URL(fileURLWithPath: task.outputFolder), paths: paths,
                                      workspace: workspace, memory: memory, browser: browser, apps: apps, coder: coder,
                                  compactPages: (currentContextLimit ?? .max) <= 32_768,
                                  visitedPages: task.visitedSites ?? [])
            let done = tools[call.name].flatMap { $0.alreadyDone(ToolInput(raw: call.input.coerced(to: $0.schema)), context) }
            var updated = step
            updated.endedAt = .now
            let text: String
            switch done {
            case true?:
                updated.state = .alreadyDone
                text = "This step had already completed before the interruption (checked on disk). Do not repeat it."
            case false?:
                updated.state = .notRunInterrupted
                text = "This step did not complete before the interruption (checked on disk). Run it again if still needed."
            case nil:
                updated.state = .notRunInterrupted
                text = ToolRegistry.browserToolNames.contains(call.name)
                    ? "It is unknown whether this browser action happened before the interruption (the page may have changed). Open or read the page again to check. Never repeat anything that sends, submits, applies or buys without asking the user."
                    : ToolRegistry.appToolNames.contains(call.name)
                    ? "It is unknown whether this app action happened before the interruption. Use open_app and look before doing anything again. Never repeat anything that sends, deletes or saves without asking the user."
                    : "It is unknown whether this step completed before the interruption. Check the current state before repeating it."
            }
            updated.resultForModel = text
            record(updated, taskID: taskID)
            log.add(.step, "Recovery check for “\(step.summary)”: \(updated.state.title)", task: taskID)
            return text
        }
    }

    // MARK: Finishing

    /// Checks the AI's claims against the disk, decides the real outcome and writes the report.
    private func finalize(_ id: UUID, claim: FinishClaim, notes: [String]) {
        guard var task = task(id) else { return }
        var engineNotes = notes
        var outcome = claim.outcome

        // Re-check every recorded output: it must still be where it was made.
        for index in task.outputs.indices {
            let output = task.outputs[index]
            if !FileManager.default.fileExists(atPath: output.path) {
                task.outputs[index].verified = false
                task.outputs[index].verification = "No longer at this location."
            }
        }
        // Every claimed output must exist.
        var missing: [String] = []
        for raw in claim.outputs {
            guard let url = try? paths.resolve(raw, relativeTo: URL(fileURLWithPath: task.outputFolder)) else {
                missing.append(raw); continue
            }
            if task.outputs.contains(where: { $0.path == url.path }) { continue }
            // Files Bimo moved or changed are reported as such, not as new outputs.
            if task.modifiedPaths.contains(url.path) && FileManager.default.fileExists(atPath: url.path) { continue }
            if FileManager.default.fileExists(atPath: url.path) {
                task.outputs.append(TaskOutput(path: url.path, kind: .forFile(url), verified: true,
                                               verification: "Exists on disk", createdAt: .now))
            } else {
                missing.append(paths.display(url))
            }
        }
        if !missing.isEmpty {
            engineNotes.append("Bimo listed \(missing.count) output(s) that do not exist: \(missing.joined(separator: ", ")).")
        }
        let unverified = task.outputs.filter { !$0.verified }
        if outcome == .completed && (!missing.isEmpty || !unverified.isEmpty) {
            outcome = .partial
            engineNotes.append("Marked as partly done because not every output passed its check.")
        }
        if outcome == .completed, let step = TaskCheck.unresolvedFailure(in: task.steps) {
            outcome = .partial
            engineNotes.append("Marked as partly done: “\(step.summary)” failed and nothing after it made up for that, whatever the summary says.")
        }
        let lacking = TaskCheck.missing(task, previewed: coder?.previewed[id] ?? [])
        if !lacking.isEmpty {
            if claim.outcome == .completed { outcome = task.modifiedPaths.isEmpty && TaskCheck.wantsClaude(task.request) ? .failed : .partial }
            engineNotes += lacking
        }
        let failed = task.steps.filter { $0.state == .failed || $0.state == .denied }
        if outcome == .completed && failed.contains(where: { $0.mutating }) {
            engineNotes.append("\(failed.count) step(s) failed or were not allowed along the way; see Results.")
        }

        let controlTools: Set<String> = ["set_plan", "report_progress", "finish_task"]
        let workSteps = task.steps.filter { !controlTools.contains($0.tool) }
        let report = TaskReport(
            outcome: outcome,
            requested: task.request,
            understood: task.understanding ?? "No plan was recorded.",
            summary: Redactor.redact(claim.summary),
            stepsCompleted: workSteps.filter { $0.state == .succeeded || $0.state == .alreadyDone }.map(\.summary),
            appsUsed: appsUsed(workSteps, task),
            websites: task.visitedSites ?? [],
            filesCreated: task.outputs.map(\.path),
            filesModified: task.modifiedPaths.filter { p in !task.outputs.contains { $0.path == p } },
            decisions: claim.decisions.map(Redactor.redact),
            successes: workSteps.filter { $0.mutating && ($0.state == .succeeded || $0.state == .alreadyDone) }
                .map { $0.summary + ($0.verification.map { " — \($0)" } ?? "") },
            failures: failed.map { "\($0.summary): \($0.state == .denied ? "not allowed by you" : ($0.error ?? "failed"))" },
            incomplete: outcome == .completed ? [] : task.plan.filter { $0.state != .done }.map(\.text),
            verification: task.outputs.map { "\(paths.display(URL(fileURLWithPath: $0.path))): \($0.verified ? "passed" : "FAILED") — \($0.verification)" },
            outputs: task.outputs,
            nextSteps: claim.nextSteps.map(Redactor.redact),
            needsUserInput: claim.needsUserInput,
            engineNotes: engineNotes,
            generatedAt: .now)
        task.status = outcome
        task.report = report
        if outcome == .completed { for i in task.plan.indices { task.plan[i].state = .done } }
        replace(task)
        store.deleteConversation(for: id)
        writeReport(id)
        if let t = self.task(id) {
            memory.remember(kind: .taskResult, title: t.title,
                            body: "\(outcome.title). " + (lacking.isEmpty ? "" : "Bimo's own check: \(lacking.joined(separator: " ")) The AI's account, which may be wrong: ") + "\(claim.summary)\nOutputs: " + t.outputs.map { paths.display(URL(fileURLWithPath: $0.path)) }.joined(separator: ", "),
                            key: "task:\(id.uuidString)", taskID: id, updateIfExists: true)
            log.add(.task, "Finished: \(outcome.title)", task: id)
            onEvent?(.finished(t))
        }
    }

    private func appsUsed(_ steps: [TaskStep], _ task: AgentTask) -> [String] {
        var apps = task.usedApps ?? []
        if steps.contains(where: { $0.tool == "open_item" && $0.state == .succeeded }) { apps.append("Finder / default app (open_item)") }
        if steps.contains(where: { ToolRegistry.browserToolNames.contains($0.tool) && $0.state == .succeeded }) {
            apps.append("Google Chrome (Bimo's own profile)")
        }
        return apps
    }

    /// For cancelled tasks: a report built only from the journal.
    private func finishStopped(_ id: UUID, as status: TaskStatus, reason: String) {
        guard var task = task(id) else { return }
        let workSteps = task.steps.filter { !["set_plan", "report_progress", "finish_task"].contains($0.tool) }
        task.status = status
        task.statusDetail = reason
        task.report = TaskReport(
            outcome: status, requested: task.request, understood: task.understanding ?? "No plan was recorded.",
            summary: reason, stepsCompleted: workSteps.filter { $0.state == .succeeded }.map(\.summary),
            appsUsed: appsUsed(workSteps, task), websites: task.visitedSites ?? [], filesCreated: task.outputs.map(\.path), filesModified: task.modifiedPaths,
            decisions: [], successes: workSteps.filter { $0.mutating && $0.state == .succeeded }.map(\.summary),
            failures: workSteps.filter { $0.state == .failed }.map { "\($0.summary): \($0.error ?? "failed")" },
            incomplete: task.plan.filter { $0.state != .done }.map(\.text),
            verification: task.outputs.map { "\(paths.display(URL(fileURLWithPath: $0.path))): \($0.verified ? "passed" : "not checked") — \($0.verification)" },
            outputs: task.outputs,
            nextSteps: workSteps.contains { $0.mutating && $0.state == .succeeded }
                ? ["Some changes were already made before the task stopped; they are listed above."] : [],
            needsUserInput: false, engineNotes: [], generatedAt: .now)
        replace(task)
        store.deleteConversation(for: id)
        writeReport(id)
        log.add(.task, "\(status.title): \(reason)", task: id)
        if let t = self.task(id) { onEvent?(.stopped(t)) }
    }

    /// Saves report.md in the task folder and checks it was written.
    private func writeReport(_ id: UUID) {
        guard var task = task(id), var report = task.report else { return }
        // Never write over a file the task itself produced (models like to call their own output "Report.md").
        let folder = URL(fileURLWithPath: task.outputFolder)
        let taken = Set(task.outputs.filter { $0.kind != .report }.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path })
        var url = folder.appendingPathComponent("Report.md")
        if taken.contains(url.standardizedFileURL.path) { url = folder.appendingPathComponent("Bimo task report.md") }
        let markdown = report.markdown(title: "Bimo task report: \(task.title)") { self.paths.display(URL(fileURLWithPath: $0)) }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(markdown.utf8).write(to: url, options: .atomic)
            let ok = (try? String(contentsOf: url, encoding: .utf8)) == markdown
            report.reportPath = url.path
            task.outputs.removeAll { $0.path == url.path }
            task.outputs.append(TaskOutput(path: url.path, kind: .report, verified: ok,
                                           verification: ok ? "Report written and read back" : "Report could not be read back",
                                           createdAt: .now))
            task.report = report
            replace(task)
        } catch {
            log.add(.error, "Could not write the report: \(error.localizedDescription)", task: id)
        }
    }

    // MARK: State helpers

    private func update(_ id: UUID, _ change: (inout AgentTask) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        change(&tasks[index])
        tasks[index].updatedAt = .now
        store.save(tasks[index])
    }

    private func replace(_ task: AgentTask) {
        update(task.id) { $0 = task }
    }

    private func record(_ step: TaskStep, taskID: UUID) {
        update(taskID) { t in
            if let i = t.steps.firstIndex(where: { $0.id == step.id }) { t.steps[i] = step } else { t.steps.append(step) }
        }
    }
}
