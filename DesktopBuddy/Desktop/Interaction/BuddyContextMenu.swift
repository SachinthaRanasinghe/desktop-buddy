import AppKit

/// Right-click menu on the robot.
final class BuddyContextMenu: NSObject {
    private let coordinator: BuddyCoordinator
    var openDashboard: (DashboardTab) -> Void = { _ in }
    var openSettings: () -> Void = {}

    init(coordinator: BuddyCoordinator) {
        self.coordinator = coordinator
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let timer = coordinator.timer

        let mood = NSMenuItem(title: coordinator.state.moodText, action: nil, keyEquivalent: "")
        mood.isEnabled = false
        menu.addItem(mood)
        menu.addItem(.separator())

        switch timer.status {
        case .idle:
            menu.addItem(item(timer.phase == .focus
                              ? "Start Focus (\(Int(timer.focusDuration / 60)) min)"
                              : "Start Break", #selector(startTimer)))
        case .running:
            menu.addItem(item("Pause \(timer.phase.title) · \(timer.remaining.clockText)", #selector(pauseTimer)))
        case .paused:
            menu.addItem(item("Resume \(timer.phase.title)", #selector(resumeTimer)))
        }
        if timer.status != .idle || timer.phase == .shortBreak {
            menu.addItem(item(timer.phase == .focus ? "Stop Focus" : "Skip Break", #selector(stopTimer)))
        }
        menu.addItem(.separator())
        menu.addItem(item("Tasks…", #selector(showTasks)))
        menu.addItem(item("Statistics…", #selector(showStats)))
        menu.addItem(item("Celebrate!", #selector(celebrate)))
        menu.addItem(.separator())

        let positions = NSMenuItem(title: "Move To", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for preset in StartPosition.allCases where preset != .remembered {
            let entry = item(preset.title, #selector(moveTo(_:)))
            entry.representedObject = preset.rawValue
            sub.addItem(entry)
        }
        positions.submenu = sub
        menu.addItem(positions)

        let clickThrough = item("Click-Through", #selector(toggleClickThrough))
        clickThrough.state = coordinator.settings.clickThrough ? .on : .off
        menu.addItem(clickThrough)
        menu.addItem(item("Hide Buddy", #selector(hideBuddy)))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(settings)))
        menu.addItem(item("Quit Desktop Buddy", #selector(quit)))
        return menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func startTimer() { coordinator.timer.start() }
    @objc private func pauseTimer() { coordinator.timer.pause() }
    @objc private func resumeTimer() { coordinator.timer.resume() }
    @objc private func stopTimer() {
        coordinator.timer.phase == .focus ? coordinator.timer.reset() : coordinator.timer.skipBreak()
    }
    @objc private func showTasks() { openDashboard(.tasks) }
    @objc private func showStats() { openDashboard(.stats) }
    @objc private func celebrate() { coordinator.celebrate() }
    @objc private func moveTo(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let preset = StartPosition(rawValue: raw) else { return }
        coordinator.moveBuddy(to: preset)
    }
    @objc private func toggleClickThrough() { coordinator.settings.clickThrough.toggle() }
    @objc private func hideBuddy() { coordinator.setBuddyVisible(false) }
    @objc private func settings() { openSettings() }
    @objc private func quit() { NSApp.terminate(nil) }
}
