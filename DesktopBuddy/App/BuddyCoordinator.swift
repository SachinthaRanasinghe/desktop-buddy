import AppKit
import Observation

/// Central brain: listens to the timer, tasks, activity and the user's pokes, then decides
/// what the robot does and says.
@Observable
final class BuddyCoordinator {
    let settings: SettingsStore
    let store: DataStore
    let timer: FocusTimer
    @ObservationIgnored let buddy: BuddyWindowController

    /// Current animation state, for display in the dashboard.
    private(set) var state: BuddyState = .idle
    private(set) var buddyVisible: Bool

    @ObservationIgnored private var stateMachine = BuddyStateMachine()
    @ObservationIgnored private var tracker: ActivityTracker
    @ObservationIgnored private var messages = MessageEngine()
    @ObservationIgnored private let sounds = SoundPlayer()
    @ObservationIgnored private let appSwitches = AppSwitchMonitor()
    @ObservationIgnored private var heartbeat: Timer?
    @ObservationIgnored private var lastActivityPoll = Date.distantPast
    @ObservationIgnored private var lastCuriousReaction = Date.distantPast
    @ObservationIgnored private var midSessionCheerDone = false
    @ObservationIgnored private let idleSeconds: () -> Double

    init(settings: SettingsStore, store: DataStore, idleSeconds: @escaping () -> Double = SystemIdleTime.seconds) {
        self.settings = settings
        self.store = store
        self.idleSeconds = idleSeconds
        timer = FocusTimer(focusDuration: settings.focusMinutes * 60, breakDuration: settings.breakMinutes * 60)
        tracker = ActivityTracker(thresholds: settings.activityThresholds)
        buddy = BuddyWindowController(scale: settings.characterScale)
        buddyVisible = settings.buddyVisible

        timer.onEvent = { [weak self] event in self?.handle(event) }
        buddy.onPetted = { [weak self] in self?.say(.petted, chance: 0.4) }
        appSwitches.onSwitch = { [weak self] in self?.appSwitched() }
        sounds.isMuted = { [weak self] in self?.settings.quietHours.contains(.now) ?? false }
    }

    func start() {
        applySettings()
        observeSettings()
        if settings.buddyVisible {
            buddy.show()
        }
        appSwitches.start()
        let beat = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(beat, forMode: .common)
        heartbeat = beat

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.buddy.isVisible else { return }
            self.say(.greeting)
            self.react(.encouraging, for: 2.5)
            self.sounds.play(.hello)
        }
    }

    // MARK: User actions

    func setBuddyVisible(_ visible: Bool) {
        settings.buddyVisible = visible
        buddyVisible = visible
        if visible {
            buddy.show()
            refreshState()
        } else {
            buddy.hide()
        }
    }

    func addTask(_ title: String) {
        guard store.addTask(title: title) != nil else { return }
        if buddy.isVisible { buddy.animator.flash(.happy, for: 1.0) }
    }

    func toggleTask(_ id: UUID) {
        guard store.toggleTask(id: id) else { return }
        let openLeft = store.data.tasks.contains { !$0.isCompleted }
        react(.celebrating, for: openLeft ? 3.5 : 5)
        say(openLeft ? .taskCompleted : .allTasksDone)
        sounds.play(.taskDone)
    }

    func celebrate() {
        react(.celebrating, for: 4)
        sounds.play(.focusDone)
    }

    // MARK: Agent mode

    /// Bimo looks busy while an agent task runs.
    func setAgentWorking(_ working: Bool) {
        guard stateMachine.isWorking != working else { return }
        stateMachine.setWorking(working)
        refreshState()
    }

    /// Shows an agent progress line in the speech bubble. Ordinary updates respect quiet hours;
    /// `important` ones (permission needed, task finished) always show.
    func sayAgentLine(_ text: String, important: Bool) {
        guard buddy.isVisible, important || !settings.quietHours.contains(.now) else { return }
        buddy.bubble.say(text)
    }

    /// A short reaction when an agent task ends.
    func agentTaskEnded(success: Bool) {
        if success {
            react(.celebrating, for: 3.5)
            sounds.play(.taskDone)
        } else {
            react(.curious, for: 2.5)
        }
    }

    // MARK: Events

    private func handle(_ event: FocusTimerEvent) {
        switch event {
        case .focusStarted:
            midSessionCheerDone = false
            stateMachine.setFocusing(true)
            say(.focusStarted)
            sounds.play(.focusStart)
        case .focusCompleted(let session):
            store.record(session)
            stateMachine.setFocusing(false)
            react(.celebrating, for: 5)
            say(.focusCompleted)
            sounds.play(.focusDone)
        case .focusStopped(let partial):
            if let partial { store.record(partial) }
            stateMachine.setFocusing(false)
            say(.focusStoppedEarly)
        case .breakStarted:
            stateMachine.setOnBreak(true)
            tracker.noteDeliberateBreak()
            say(.breakStarted)
            sounds.play(.breakStart)
        case .breakCompleted:
            stateMachine.setOnBreak(false)
            tracker.noteDeliberateBreak()
            say(.breakOver)
            react(.encouraging, for: 3)
            sounds.play(.breakOver)
        case .breakSkipped:
            stateMachine.setOnBreak(false)
        case .paused:
            if timer.phase == .focus { stateMachine.setFocusing(false) }
        case .resumed:
            if timer.phase == .focus { stateMachine.setFocusing(true) }
        }
        refreshState()
    }

    private func handle(_ event: ActivityEvent) {
        switch event {
        case .becameInactive:
            if !timer.isOnBreak { say(.inactive) }
        case .fellAsleep:
            stateMachine.setAsleep(true)
            buddy.bubble.clear()
        case .returned(let away):
            stateMachine.setAsleep(false)
            if away >= settings.inactiveMinutes * 60 {
                say(.welcomeBack)
                react(.encouraging, for: 3)
                sounds.play(.hello)
            }
        case .longWorkStretch:
            guard !timer.isFocusing, !timer.isOnBreak else { return }
            if say(.longWork) { react(.curious, for: 2.5) }
        }
        refreshState()
    }

    private func appSwitched() {
        guard settings.reactToAppSwitches, buddy.isVisible, !stateMachine.isAsleep, !timer.isFocusing,
              Date().timeIntervalSince(lastCuriousReaction) > 20 else { return }
        lastCuriousReaction = .now
        react(.curious, for: 2.4)
        say(.appSwitched)
    }

    private func tick() {
        timer.tick()
        let now = Date()

        if now.timeIntervalSince(lastActivityPoll) >= 2 {
            lastActivityPoll = now
            for event in tracker.update(idleSeconds: idleSeconds(), now: now) { handle(event) }
        }

        // A single cheer halfway through a focus session.
        if timer.isFocusing, !midSessionCheerDone, timer.progress >= 0.5, timer.focusDuration >= 10 * 60 {
            midSessionCheerDone = true
            if say(.encouragement) { react(.encouraging, for: 2.5) }
        }

        if stateMachine.expireReactions(now: now) { refreshState() }
    }

    // MARK: Helpers

    private func react(_ reaction: BuddyState, for duration: TimeInterval) {
        stateMachine.react(reaction, for: duration, now: .now)
        refreshState()
    }

    private func refreshState() {
        var newState = stateMachine.state(at: .now)
        #if DEBUG
        // Development aid: pin a state, e.g. BUDDY_DEMO_STATE=celebrating.
        if let raw = ProcessInfo.processInfo.environment["BUDDY_DEMO_STATE"], let pinned = BuddyState(rawValue: raw) {
            newState = pinned
        }
        #endif
        if newState != state { state = newState }
        if buddy.isVisible {
            buddy.animator.apply(newState)
            buddy.setFrameRate(for: newState)
        }
    }

    /// Shows a line in the speech bubble if the message engine allows it. Returns true if shown.
    @discardableResult
    private func say(_ moment: BuddyMoment, chance: Double = 1) -> Bool {
        guard buddy.isVisible, Double.random(in: 0..<1) < chance,
              let line = messages.line(for: moment, now: .now) else { return false }
        // Lines mention the buddy by name; use the chosen character's.
        buddy.bubble.say(line.replacingOccurrences(of: "Bimo", with: settings.character.name))
        return true
    }

    // MARK: Settings

    private func observeSettings() {
        withObservationTracking {
            _ = settings.animationsEnabled; _ = settings.characterScale; _ = settings.bimoColor; _ = settings.showOnAllSpaces
            _ = settings.character; _ = settings.accessory
            _ = settings.soundEnabled; _ = settings.soundVolume
            _ = settings.chattiness; _ = settings.quietHours; _ = settings.inactiveMinutes
            _ = settings.sleepMinutes; _ = settings.longWorkMinutes; _ = settings.focusMinutes
            _ = settings.breakMinutes; _ = settings.autoStartBreaks
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                self?.applySettings()
                self?.observeSettings()
            }
        }
    }

    private func applySettings() {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        buddy.animator.animationsEnabled = settings.animationsEnabled && !reduceMotion
        buddy.setScale(settings.characterScale)
        buddy.setLook(settings.character, color: settings.bimoColor, accessory: settings.accessory)
        buddy.setAllSpaces(settings.showOnAllSpaces)
        sounds.enabled = settings.soundEnabled
        sounds.volume = Float(settings.soundVolume)
        messages.chattiness = settings.chattiness
        messages.quietHours = settings.quietHours
        tracker.thresholds = settings.activityThresholds
        timer.focusDuration = settings.focusMinutes * 60
        timer.breakDuration = settings.breakMinutes * 60
        timer.autoStartBreaks = settings.autoStartBreaks
    }

    func previewSound() { sounds.play(.taskDone, force: true) }
}
