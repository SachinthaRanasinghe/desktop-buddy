import AppKit
import SceneKit

/// The SceneKit view that shows the robot and turns mouse input into pokes, drags and menus.
final class BuddySceneView: SCNView {
    var onPoke: (() -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragMoved: ((CGPoint) -> Void)?   // new window origin
    var onDragEnded: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?

    private var mouseDownScreenPoint: CGPoint?
    private var windowOriginAtMouseDown: CGPoint?
    private var dragging = false

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseDownScreenPoint = NSEvent.mouseLocation
        windowOriginAtMouseDown = window?.frame.origin
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownScreenPoint, let origin = windowOriginAtMouseDown else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - start.x, dy = now.y - start.y
        if !dragging && hypot(dx, dy) > 4 {
            dragging = true
            onDragBegan?()
        }
        if dragging { onDragMoved?(CGPoint(x: origin.x + dx, y: origin.y + dy)) }
    }

    override func mouseUp(with event: NSEvent) {
        if dragging { onDragEnded?() } else if mouseDownScreenPoint != nil { onPoke?() }
        dragging = false
        mouseDownScreenPoint = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menuProvider?() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func scrollWheel(with event: NSEvent) {
        // Swallow nothing: let scrolls fall through to whatever is below.
        nextResponder?.scrollWheel(with: event)
    }
}
