import AppKit
import Carbon.HIToolbox
import Observation

/// Connects Agent mode to the rest of the app. With Agent mode off it holds only the settings:
/// no engine, no files, no network, no hot keys.
@Observable
final class AgentController {
    let settings: AgentSettings
    private(set) var engine: AgentEngine?
    /// Bimo's browser; nil until Agent mode is on, or when Chrome is not installed.
    private(set) var browser: BrowserService?
    /// Operates other apps, once macOS allows it.
    private(set) var apps: AppControlService?
    private(set) var coder: ClaudeCode?
    /// Scheduled tasks, watches and summaries.
    private(set) var scheduler: Scheduler?
    /// Last provider problem, shown in the task window.
    private(set) var setupProblem: String?

    @ObservationIgnored private weak var coordinator: BuddyCoordinator?
    @ObservationIgnored private var window: AgentWindowController?
    @ObservationIgnored private var lastSpoken = Date.distantPast
    @ObservationIgnored var openSettings: () -> Void = {}

    init(settings: AgentSettings = AgentSettings(), coordinator: BuddyCoordinator?) {
        self.settings = settings
        self.coordinator = coordinator
    }

    static var supportFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DesktopBuddy/Agent", isDirectory: true)
    }

    // MARK: Lifecycle

    func start() {
        if settings.enabled { activate() }
    }

    func setEnabled(_ enabled: Bool) {
        settings.enabled = enabled
        if enabled { activate() } else { deactivate() }
    }

    private func activate() {
        if engine == nil {
            let support = Self.supportFolder
            let paths = PathPolicy()
            let workspace = AgentWorkspace(root: AgentWorkspace.defaultRoot(home: paths.home))
            try? FileManager.default.createDirectory(at: workspace.tasksFolder, withIntermediateDirectories: true)
            let builtIn = [
                PermissionGrant(category: .fileRead, scope: workspace.root.path, duration: .always, grantedAt: .now),
                PermissionGrant(category: .fileWrite, scope: workspace.root.path, duration: .always, grantedAt: .now),
            ]
            let grants = PermissionGrantStore(fileURL: support.appendingPathComponent("permissions.json"), builtIn: builtIn)
            let browser = ChromeLauncher.isChromeInstalled
                ? BrowserService(launcher: ChromeLauncher(profileFolder: ChromeLauncher.defaultProfileFolder(),
                                                          mode: settings.browserShowsWindow ? .window : .hidden))
                : nil
            browser?.allowed = settings.webEnabled
            self.browser = browser
            let apps = AppControlService(driver: MacAppDriver())
            apps.allowed = settings.appsEnabled
            self.apps = apps
            let coder = ClaudeCode()
            coder.allowed = settings.codingEnabled
            self.coder = coder
            let engine = AgentEngine(store: TaskStore(root: support.appendingPathComponent("tasks", isDirectory: true)),
                                     gate: PermissionGate(grants: grants),
                                     log: ActivityLog(fileURL: support.appendingPathComponent("activity.jsonl")),
                                     memory: AgentMemory(fileURL: support.appendingPathComponent("memory.json")),
                                     workspace: workspace, paths: paths, browser: browser, apps: apps, coder: coder,
                                     makeProvider: { [weak self] in
                                         guard let self else { throw AIError.notConfigured("Agent mode is off") }
                                         return try self.makeProvider()
                                     },
                                     currentBudget: { [weak self] in self?.settings.budget ?? TaskBudget(maxToolCalls: 80, maxTokens: 1_500_000) })
            engine.onEvent = { [weak self] event in self?.handle(event) }
            self.engine = engine
            let scheduler = Scheduler(engine: engine, fileURL: support.appendingPathComponent("schedule.json"))
            scheduler.onNews = { [weak self] routine, event in self?.scheduleNews(routine, event) }
            self.scheduler = scheduler
            Notifier.shared.onOpen = { [weak self] in self?.showWindow() }
            engine.log.add(.system, "Agent mode turned on")
            let interrupted = engine.tasks.filter { $0.status == .interrupted }.count
            if interrupted > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    self?.coordinator?.sayAgentLine("\(interrupted) task\(interrupted == 1 ? " was" : "s were") interrupted. Open my task list to resume.", important: true)
                }
            }
        }
        scheduler?.start()
        registerHotKeys()
    }

    private func deactivate() {
        scheduler?.stop()
        if let engine {
            engine.stopAll()
            engine.log.add(.system, "Agent mode turned off")
        }
        HotKeyCenter.shared.unregisterAll()
        if let browser { Task { await browser.shutdown() } }
        window?.close()
        coordinator?.setAgentWorking(false)
    }

    private func makeProvider() throws -> AIProvider {
        do {
            let provider = try settings.makeProvider()
            setupProblem = nil
            return provider
        } catch {
            setupProblem = error.localizedDescription
            throw error
        }
    }

    /// Applies browser settings changed while Agent mode is on.
    func browserSettingsChanged() {
        browser?.allowed = settings.webEnabled
        browser?.launcher.mode = settings.browserShowsWindow ? .window : .hidden
    }

    func codingSettingsChanged() { coder?.allowed = settings.codingEnabled }

    func appSettingsChanged() { apps?.allowed = settings.appsEnabled }

    /// Opens Bimo's browser in a window so the user can sign in to sites themselves.
    func openBrowserForSignIn() async -> String? {
        guard let browser else { return ChromeLauncher.isChromeInstalled ? "Turn on Agent mode first." : BrowserError.chromeNotFound.localizedDescription }
        do {
            browser.launcher.mode = .window
            scheduler?.keepChromeOpen()
            defer { browser.launcher.mode = settings.browserShowsWindow ? .window : .hidden }
            try await browser.openForSignIn()
            // A hidden Chrome is brought to the front so the user can sign in.
            NSRunningApplication.runningApplications(withBundleIdentifier: ChromeLauncher.bundleID).forEach { $0.unhide() }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Hot keys

    private func registerHotKeys() {
        HotKeyCenter.shared.register(id: 1, keyCode: kVK_ANSI_B) { [weak self] in self?.showWindow(focusComposer: true) }
        HotKeyCenter.shared.register(id: 2, keyCode: kVK_ANSI_Period) { [weak self] in self?.stopAll() }
    }

    // MARK: Actions

    func showWindow(focusComposer: Bool = false) {
        guard settings.enabled, let engine else { openSettings(); return }
        if window == nil { window = AgentWindowController(controller: self, engine: engine) }
        window?.show(focusComposer: focusComposer)
    }

    func stopAll() {
        guard let engine else { return }
        let wasBusy = engine.isBusy || scheduler?.checkingID != nil
        scheduler?.cancelCheck()
        engine.stopAll()
        if wasBusy { coordinator?.sayAgentLine("Okay, I stopped.", important: true) }
    }

    @discardableResult
    func submit(_ request: String) -> String? {
        guard let engine else { return "Agent mode is off." }
        do {
            let task = try engine.submit(request)
            if engine.runningID != task.id {
                coordinator?.sayAgentLine("Got it! I'll start on that after my current task.", important: false)
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Menu bar icon state.
    var indicator: Indicator {
        guard settings.enabled, let engine else { return .off }
        if !engine.gate.pending.isEmpty { return .needsYou }
        return engine.isBusy ? .working : .idle
    }

    enum Indicator { case off, idle, working, needsYou }

    // MARK: Bimo's side

    private func handle(_ event: AgentEvent) {
        guard let coordinator else { return }
        switch event {
        case .started(let task):
            coordinator.setAgentWorking(true)
            speak("On it: \(task.title.lowercased())", important: false, force: true)
        case .progress(_, let message, let speak):
            if speak && settings.speakProgress { self.speak(message, important: false) }
        case .needsPermission(let task, _):
            coordinator.sayAgentLine("I need your OK before I continue. It's in my task list.", important: true)
            NSSound.beep()
            if task.routineID != nil { notify("Bimo needs your OK", task.title) }
        case .finished(let task):
            scheduler?.taskEnded(task)
            if task.routineID != nil { notify("\(task.title): \(task.status.title.lowercased())", task.report?.summary ?? "") }
            coordinator.setAgentWorking(engine?.isBusy == true && engine?.runningID != task.id)
            coordinator.agentTaskEnded(success: task.status == .completed)
            let line = switch task.status {
            case .completed: "Done! \(task.title) is finished. The report is in my task list."
            case .partial: "I finished part of \(task.title.lowercased()). Have a look at the report."
            default: "I couldn't finish \(task.title.lowercased()). The report says why."
            }
            coordinator.sayAgentLine(line, important: true)
        case .stopped(let task):
            scheduler?.taskEnded(task)
            coordinator.setAgentWorking(false)
            if task.status == .paused, let detail = task.statusDetail, detail.contains("not set up") || detail.contains("limit") {
                coordinator.sayAgentLine("I had to pause: \(detail)", important: true)
            } else if task.status == .interrupted {
                coordinator.sayAgentLine("I lost my connection, so I paused. You can resume from my task list.", important: true)
            }
        }
        // Sequential queue: the next task may already be starting.
        DispatchQueue.main.async { [weak self] in
            guard let self, let engine = self.engine else { return }
            self.coordinator?.setAgentWorking(engine.isBusy)
        }
    }

    /// A watch noticed something, a summary is ready, or a scheduled run had a problem. Spoken outside quiet hours; always kept in the Schedule tab.
    private func scheduleNews(_ routine: Routine, _ event: RoutineEvent) {
        let line = switch event.kind {
        case .changed: "Something changed: \(routine.name). Details are in my Schedule tab."
        case .summary: "Your summary is ready: \(event.text)."
        default: "\(routine.name): \(event.text)"
        }
        coordinator?.sayAgentLine(String(line.prefix(160)), important: false)
        notify(routine.name, event.text)
    }

    private func notify(_ title: String, _ text: String) {
        if settings.notifications { Notifier.shared.show(title, text) }
    }

    /// Progress lines are rate-limited so Bimo is useful, not noisy.
    private func speak(_ text: String, important: Bool, force: Bool = false) {
        guard settings.speakProgress || important else { return }
        guard force || Date().timeIntervalSince(lastSpoken) > 45 else { return }
        lastSpoken = .now
        coordinator?.sayAgentLine(text, important: important)
    }
}
