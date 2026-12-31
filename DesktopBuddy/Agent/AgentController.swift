import AppKit
import Carbon.HIToolbox
import Network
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
    private(set) var alerts: PhoneAlerts?
    /// Scheduled tasks, watches and summaries.
    private(set) var scheduler: Scheduler?
    /// The way in for paired iPhones; closed unless turned on in Settings.
    private(set) var remote: RemoteHost?
    @ObservationIgnored private var awake: StayAwake?
    /// Last provider problem, shown in the task window.
    private(set) var setupProblem: String?

    @ObservationIgnored private weak var coordinator: BuddyCoordinator?
    @ObservationIgnored private var window: AgentWindowController?
    @ObservationIgnored private var quick: QuickTaskController?
    @ObservationIgnored private var lastSpoken = Date.distantPast
    @ObservationIgnored private var care: Timer?
    @ObservationIgnored private var network: NWPathMonitor?
    @ObservationIgnored private var online = true
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var lowMemoryChecks = 0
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
            let remote = RemoteHost(engine: engine, devices: RemoteDevices(fileURL: support.appendingPathComponent("remote.json")))
            remote.allowsFiles = { [weak self] in self?.settings.remoteFiles ?? false }
            remote.onPaired = { [weak self] name in self?.coordinator?.sayAgentLine("Hello, \(name)! You can reach me from there now.", important: true) }
            self.remote = remote
            let alerts = PhoneAlerts(topic: { [weak self] in self?.settings.alertTopic }, isAppOpen: { [weak remote] in remote?.connected.isEmpty == false },
                                     isWaiting: { [weak engine] id in engine?.gate.pending.contains { $0.id == id } == true },
                                     hasAnswered: { [weak remote] in remote?.heard(since: $0) == true },
                                     log: { [weak engine] in engine?.log.add(.error, $0) })
            self.alerts = alerts
            remote.alertTopic = { [weak self] in self?.settings.alertTopic }
            remote.setAlerts = { [weak self] in self?.setPhoneAlerts($0) }
            remote.testAlert = { await alerts.test() }
            let awake = StayAwake()
            awake.onChange = { [weak remote] in remote?.sendMacState() }
            self.awake = awake
            remote.macState = { [weak self, weak awake] in
                guard let self, let awake else { return nil }
                return RemoteMac(staysAwake: self.settings.remoteAwake, isPluggedIn: awake.isPluggedIn, battery: awake.battery, opensAtLogin: LoginItem.isEnabled)
            }
            remote.setAwake = { [weak self] in self?.setStayAwake($0) }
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
        startCare()
        remoteSettingsChanged()
        registerHotKeys()
        coordinator?.buddy.onClicked = { [weak self] in self?.toggleQuickTask() }
    }

    /// Looks after long work: continues tasks after a lost connection or sleep, and gives way when the Mac is out of memory.
    private func startCare() {
        guard care == nil else { return }
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.takeCare() } }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        care = timer
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { @MainActor in
                guard let self, self.online != up else { return }
                self.online = up
                if up { self.connectionMayBeBack() }
            }
        }
        monitor.start(queue: .global(qos: .utility))
        network = monitor
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.connectionMayBeBack() }
        }
    }

    private func stopCare() {
        care?.invalidate(); care = nil
        network?.cancel(); network = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }

    private func connectionMayBeBack() {
        // Wi-Fi needs a few seconds to be really usable.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.care != nil, self.online else { return }
            self.engine?.retrySoon()
            self.takeCare()
        }
    }

    private func takeCare() {
        updateAwake()   // an iPhone may have been paired or removed
        engine?.resumeDue(online: online)
        lowMemoryChecks = Self.isOutOfMemory() ? lowMemoryChecks + 1 : 0
        // A short peak while a model loads is normal; a minute of it is not.
        if lowMemoryChecks >= 4 { lowMemoryChecks = 0; engine?.stopForMemory() }
    }

    /// macOS's own "critical" memory pressure level.
    static func isOutOfMemory() -> Bool {
        var level: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 && level >= 4
    }

    private func deactivate() {
        stopCare()
        remote?.stop()
        awake?.isWanted = false
        scheduler?.stop()
        if let engine {
            engine.stopAll()
            engine.log.add(.system, "Agent mode turned off")
        }
        HotKeyCenter.shared.unregisterAll()
        if let browser { Task { await browser.shutdown() } }
        window?.close()
        quick?.hide()
        coordinator?.buddy.onClicked = nil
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

    func remoteSettingsChanged() {
        if settings.remoteEnabled { remote?.start() } else { remote?.stop() }
        updateAwake()
    }

    func setStayAwake(_ on: Bool) {
        guard on != settings.remoteAwake else { return }
        settings.remoteAwake = on
        updateAwake()
        engine?.log.add(.system, on ? "This Mac stays awake for the iPhone while it is plugged in" : "This Mac may sleep again while the iPhone is away")
        remote?.sendMacState()
    }

    private func updateAwake() {
        awake?.isWanted = settings.enabled && settings.remoteEnabled && settings.remoteAwake && remote?.devices.all.isEmpty == false
    }

    /// A new topic each time, so turning alerts off and on locks out anyone who knew the old one.
    func setPhoneAlerts(_ on: Bool) {
        guard on != (settings.alertTopic != nil) else { return }
        settings.alertTopic = on ? PhoneAlerts.newTopic() : nil
        engine?.log.add(.system, "Alerts on the iPhone turned \(on ? "on" : "off")")
        remote?.sendAlertTopic()
    }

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
        HotKeyCenter.shared.register(id: 1, keyCode: kVK_ANSI_B) { [weak self] in self?.toggleQuickTask() }
        HotKeyCenter.shared.register(id: 2, keyCode: kVK_ANSI_Period) { [weak self] in self?.stopAll() }
    }

    // MARK: Actions

    func showWindow(focusComposer: Bool = false) {
        guard settings.enabled, let engine else { openSettings(); return }
        if window == nil { window = AgentWindowController(controller: self, engine: engine) }
        window?.show(focusComposer: focusComposer)
    }

    /// The small popup under Bimo: give a task, follow it, see the result.
    func toggleQuickTask() {
        guard settings.enabled, let engine else { openSettings(); return }
        if quick == nil {
            let quick = QuickTaskController(controller: self, engine: engine) { [weak self] in self?.coordinator?.buddy.popupAnchor }
            quick.onVisibility = { [weak self] in self?.coordinator?.buddy.bubbleHidden = $0 }
            self.quick = quick
        }
        quick?.toggle()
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
        quick?.handle(event)
        alerts?.handle(event)
        guard let coordinator else { return }
        switch event {
        case .started(let task):
            coordinator.setAgentWorking(true)
            speak("On it: \(task.title.lowercased())", important: false, force: true)
        case .progress(_, let message, let speak):
            if speak && settings.speakProgress { self.speak(message, important: false) }
        case .needsPermission(let task, _):
            coordinator.sayAgentLine("I need your OK before I continue. Click me to answer.", important: true)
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
                if task.retryAt == nil {
                    coordinator.sayAgentLine("I couldn't continue \(task.title.lowercased()). My task list says why.", important: true)
                    if task.routineID != nil { notify("Bimo stopped", task.title) }
                } else if task.retries == 1 {
                    coordinator.sayAgentLine("I have to wait a bit. I'll try again by myself.", important: false)
                }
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
