import AppKit
import SwiftUI

/// Menu bar icon with a popover dashboard.
final class StatusBarController: NSObject, NSPopoverDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let coordinator: BuddyCoordinator
    private var tab: DashboardTab = .focus
    private var titleTimer: Timer?
    var openSettings: () -> Void = {}

    init(coordinator: BuddyCoordinator) {
        self.coordinator = coordinator
        super.init()
        if let button = statusItem.button {
            button.image = Self.icon()
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(togglePopover)
            button.toolTip = "Desktop Buddy"
        }
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        // Show the remaining focus time next to the icon while a session runs.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTitle() }
        }
        RunLoop.main.add(timer, forMode: .common)
        titleTimer = timer
    }

    func show(tab: DashboardTab) {
        self.tab = tab
        if popover.isShown { popover.performClose(nil) }
        openPopover()
    }

    /// Screen x just left of the menu bar item, where Bimo sits during focus sessions.
    var focusSpotX: CGFloat? {
        guard let frame = statusItem.button?.window?.frame, frame.width > 0 else { return nil }
        return frame.minX - 14
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil) } else { openPopover() }
    }

    private func openPopover() {
        guard let button = statusItem.button else { return }
        let view = DashboardView(coordinator: coordinator, initialTab: tab) { [weak self] in
            self?.popover.performClose(nil)
            self?.openSettings()
        }
        popover.contentViewController = NSHostingController(rootView: view)
        tab = .focus
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func updateTitle() {
        guard let button = statusItem.button else { return }
        let timer = coordinator.timer
        let title = timer.status == .idle ? "" : " " + timer.remaining.clockText
        if button.title != title {
            button.title = title
            button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        }
    }

    private static func icon() -> NSImage {
        let image = NSImage(systemSymbolName: "face.smiling", accessibilityDescription: "Desktop Buddy")
            ?? NSImage()
        image.isTemplate = true
        return image
    }
}
