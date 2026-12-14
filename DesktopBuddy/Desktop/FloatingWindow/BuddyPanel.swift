import AppKit

/// Borderless, transparent, non-activating panel that floats above normal windows.
final class BuddyPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Just above the menu bar, so Bimo can walk along it.
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 1)
        isMovable = false               // we move it ourselves so clicks and drags can be told apart
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true
        // Bimo never takes clicks: everything passes through to the menu bar and apps.
        ignoresMouseEvents = true
        setAllSpaces(true)
    }

    func setAllSpaces(_ allSpaces: Bool) {
        collectionBehavior = allSpaces
            ? [.canJoinAllSpaces, .stationary, .ignoresCycle]
            : [.moveToActiveSpace, .stationary, .ignoresCycle]
    }

    /// Allow the window to overlap the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    // Never steal focus from the user's app.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
