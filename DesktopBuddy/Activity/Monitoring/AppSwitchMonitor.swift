import AppKit

/// Notices when the frontmost app changes, using a public NSWorkspace notification.
/// Only the fact that a switch happened is used. App names are never stored or sent anywhere.
final class AppSwitchMonitor {
    var onSwitch: (() -> Void)?
    private var observer: NSObjectProtocol?
    private var lastBundleID: String?

    func start() {
        guard observer == nil else { return }
        lastBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            MainActor.assumeIsolated { self?.handle(bundleID) }
        }
    }

    func stop() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
    }

    private func handle(_ bundleID: String?) {
        // Ignore our own windows and repeated notifications for the same app.
        guard bundleID != Bundle.main.bundleIdentifier, bundleID != lastBundleID else { return }
        lastBundleID = bundleID
        onSwitch?()
    }
}
