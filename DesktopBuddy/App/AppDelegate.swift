import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: BuddyCoordinator?
    private var statusBar: StatusBarController?
    private var settingsWindow: SettingsWindowController?
    private var contextMenu: BuddyContextMenu?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // When hosting unit tests, don't start the companion.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        NSApp.mainMenu = MainMenu.make()

        let coordinator = BuddyCoordinator(settings: SettingsStore(),
                                           store: DataStore(fileURL: DataStore.defaultFileURL()))
        let settingsWindow = SettingsWindowController(coordinator: coordinator)
        let statusBar = StatusBarController(coordinator: coordinator)
        let contextMenu = BuddyContextMenu(coordinator: coordinator)

        statusBar.openSettings = { [weak settingsWindow] in settingsWindow?.show() }
        contextMenu.openSettings = { [weak settingsWindow] in settingsWindow?.show() }
        contextMenu.openDashboard = { [weak statusBar] tab in statusBar?.show(tab: tab) }
        coordinator.buddy.menuProvider = { [weak contextMenu] in contextMenu?.makeMenu() }

        self.coordinator = coordinator
        #if DEBUG
        if DebugSnapshots.runIfRequested(coordinator: coordinator) { NSApp.terminate(nil); return }
        #endif
        self.statusBar = statusBar
        self.settingsWindow = settingsWindow
        self.contextMenu = contextMenu
        coordinator.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Opening the app again (e.g. from Finder) brings the buddy back if it was hidden.
        if coordinator?.buddyVisible == false { coordinator?.setBuddyVisible(true) }
        return false
    }
}
