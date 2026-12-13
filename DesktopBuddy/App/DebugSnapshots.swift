#if DEBUG
import AppKit
import SwiftUI

/// Development aid: `BUDDY_SNAPSHOT_UI=/some/dir` renders the dashboard tabs and settings
/// to PNG files, then quits. Used to check layouts without clicking through the UI.
enum DebugSnapshots {
    static func runIfRequested(coordinator: BuddyCoordinator) -> Bool {
        guard let dir = ProcessInfo.processInfo.environment["BUDDY_SNAPSHOT_UI"] else { return false }
        let url = URL(fileURLWithPath: dir)
        for tab in DashboardTab.allCases {
            let view = DashboardView(coordinator: coordinator, initialTab: tab, openSettings: {})
                .background(Color(nsColor: .windowBackgroundColor))
            write(view, size: CGSize(width: 340, height: 520), to: url.appendingPathComponent("dashboard-\(tab.rawValue).png"))
        }
        let settings = SettingsView(coordinator: coordinator).background(Color(nsColor: .windowBackgroundColor))
        write(settings, size: CGSize(width: 500, height: 500), to: url.appendingPathComponent("settings.png"))
        return true
    }

    private static func write<V: View>(_ view: V, size: CGSize, to url: URL) {
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif
