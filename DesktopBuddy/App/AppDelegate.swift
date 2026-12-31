import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: BuddyCoordinator?
    private var statusBar: StatusBarController?
    private var settingsWindow: SettingsWindowController?
    private var agent: AgentController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // When hosting unit tests, don't start the companion.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        NSApp.mainMenu = MainMenu.make()

        let coordinator = BuddyCoordinator(settings: SettingsStore(),
                                           store: DataStore(fileURL: DataStore.defaultFileURL()))
        #if DEBUG
        if AgentCommandLine.runIfRequested() { return }
        if LoginItem.runIfRequested() { exit(0) }
        #endif
        let agent = AgentController(coordinator: coordinator)
        let settingsWindow = SettingsWindowController(coordinator: coordinator, agent: agent)
        let statusBar = StatusBarController(coordinator: coordinator, agent: agent)

        statusBar.openSettings = { [weak settingsWindow] in settingsWindow?.show() }
        agent.openSettings = { [weak settingsWindow] in settingsWindow?.show(section: .agent) }
        coordinator.buddy.focusSpotScreenX = { [weak statusBar] in statusBar?.focusSpotX }

        self.coordinator = coordinator
        #if DEBUG
        if DebugSnapshots.runIfRequested(coordinator: coordinator) { NSApp.terminate(nil); return }
        #endif
        self.statusBar = statusBar
        self.settingsWindow = settingsWindow
        self.agent = agent
        coordinator.start()
        agent.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Opening the app again (e.g. from Finder) brings the buddy back if it was hidden.
        if coordinator?.buddyVisible == false { coordinator?.setBuddyVisible(true) }
        return false
    }
}
