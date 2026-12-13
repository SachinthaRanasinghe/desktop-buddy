import AppKit

// Desktop Buddy is an agent app (LSUIElement): no Dock icon, lives on the desktop and in the menu bar.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
