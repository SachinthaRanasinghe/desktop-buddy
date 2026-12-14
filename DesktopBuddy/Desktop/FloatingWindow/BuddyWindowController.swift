import AppKit
import SceneKit
import SwiftUI

/// Owns Bimo's window: he hangs from the Apple logo at the top-left of the main screen.
/// Handles rendering, dragging (he springs back home), hover and click-through.
final class BuddyWindowController {
    let panel: BuddyPanel
    let rig = RobotRig()
    let animator: RobotAnimator
    let bubble = SpeechBubbleModel()

    var onPoke: (() -> Void)?
    var onDragEnded: (() -> Void)?
    var menuProvider: (() -> NSMenu?)? {
        didSet { sceneView.menuProvider = menuProvider }
    }

    private let sceneView: BuddySceneView
    private let bubbleHost: NSHostingView<SpeechBubbleView>
    private var layout: HangPlacement.Layout
    private var mouseTimer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var hovering = false
    private var dragging = false
    private var lastMouse = CGPoint(x: -1, y: -1)
    private(set) var scale: CGFloat
    private(set) var clickThrough = false

    init(scale: CGFloat) {
        self.scale = scale
        layout = Self.currentLayout(scale: scale)
        panel = BuddyPanel(contentRect: layout.windowFrame)
        animator = RobotAnimator(rig: rig)

        sceneView = BuddySceneView(frame: .zero, options: [
            SCNView.Option.preferredRenderingAPI.rawValue: NSNumber(value: SCNRenderingAPI.metal.rawValue),
            SCNView.Option.preferLowPowerDevice.rawValue: NSNumber(value: true),
        ])
        sceneView.scene = rig.scene
        sceneView.pointOfView = rig.cameraNode
        sceneView.backgroundColor = .clear
        sceneView.antialiasingMode = .multisampling4X
        sceneView.preferredFramesPerSecond = 24
        sceneView.rendersContinuously = false
        sceneView.isPlaying = true
        sceneView.wantsLayer = true
        sceneView.layer?.isOpaque = false

        bubbleHost = NSHostingView(rootView: SpeechBubbleView(model: bubble, scale: scale))
        bubbleHost.wantsLayer = true
        bubbleHost.layer?.backgroundColor = .clear

        let container = NSView(frame: NSRect(origin: .zero, size: layout.windowFrame.size))
        container.wantsLayer = true
        container.layer?.backgroundColor = .clear
        container.addSubview(sceneView)
        container.addSubview(bubbleHost)
        panel.contentView = container
        applyLayout()

        sceneView.onPoke = { [weak self] in self?.onPoke?() }
        sceneView.onDragBegan = { [weak self] in
            self?.dragging = true
            self?.animator.beginDrag()
        }
        sceneView.onDragMoved = { [weak self] origin in self?.panel.setFrameOrigin(origin) }
        sceneView.onDragEnded = { [weak self] in
            guard let self else { return }
            self.dragging = false
            self.springHome()
            self.animator.endDrag()
            self.onDragEnded?()
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        }
    }

    // MARK: Showing

    func show() {
        relayout()
        panel.orderFrontRegardless()
        animator.resume()
        sceneView.isPlaying = true
        startMouseTracking()
    }

    func hide() {
        panel.orderOut(nil)
        animator.pause()
        sceneView.isPlaying = false
        mouseTimer?.invalidate()
        mouseTimer = nil
        bubble.clear()
    }

    var isVisible: Bool { panel.isVisible }

    func setScale(_ newScale: CGFloat) {
        guard abs(newScale - scale) > 0.001 else { return }
        scale = newScale
        bubbleHost.rootView = SpeechBubbleView(model: bubble, scale: newScale)
        relayout()
    }

    func setPalette(_ color: BimoColor) { rig.apply(BimoPalette.palette(for: color)) }

    func setFrameRate(for state: BuddyState) {
        let fps: Int
        switch state {
        case .sleeping: fps = 15
        case .celebrating, .encouraging, .curious: fps = 30
        default: fps = 24
        }
        if sceneView.preferredFramesPerSecond != fps { sceneView.preferredFramesPerSecond = fps }
    }

    func setClickThrough(_ enabled: Bool) {
        clickThrough = enabled
        panel.ignoresMouseEvents = enabled
    }

    func setAllSpaces(_ allSpaces: Bool) { panel.setAllSpaces(allSpaces) }

    // MARK: Layout

    /// The screen with the menu bar (the first screen in the list).
    private static func homeScreen() -> NSScreen? { NSScreen.screens.first ?? NSScreen.main }

    private static func currentLayout(scale: CGFloat) -> HangPlacement.Layout {
        let screen = homeScreen()
        return HangPlacement.layout(screenFrame: screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900),
                                    visibleFrame: screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 875),
                                    scale: scale)
    }

    private func relayout() {
        guard !dragging else { return }
        layout = Self.currentLayout(scale: scale)
        panel.setFrame(layout.windowFrame, display: true)
        applyLayout()
    }

    private func applyLayout() {
        sceneView.frame = layout.robotArea
        bubbleHost.frame = layout.bubbleArea
        rig.frameCamera(viewSize: layout.robotArea.size, gripPoint: layout.gripInWindow,
                        pointsPerUnit: layout.pointsPerUnit)
        if let screen = Self.homeScreen() {
            let bimo = CGPoint(x: layout.windowFrame.minX + layout.gripInWindow.x,
                               y: layout.windowFrame.minY + layout.gripInWindow.y - layout.pointsPerUnit)
            animator.workDirection = HangPlacement.directionToScreenCenter(from: bimo, screen: screen.visibleFrame)
        }
    }

    /// After a drag, Bimo zips back up to the logo.
    private func springHome() {
        let home = layout.windowFrame
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.35
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 1.3, 0.4, 1)
            panel.animator().setFrame(home, display: true)
        }
    }

    // MARK: Mouse

    /// Polls the cursor ~12 times a second while visible. The window only takes clicks when the
    /// cursor is on Bimo himself or on the speech bubble; everywhere else (including the rest of
    /// the menu bar) clicks pass straight through. No event taps, no permissions.
    private func startMouseTracking() {
        mouseTimer?.invalidate()
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackMouse() }
        }
        RunLoop.main.add(timer, forMode: .common)
        mouseTimer = timer
    }

    private func trackMouse() {
        guard panel.isVisible, !dragging else { return }
        let mouse = NSEvent.mouseLocation
        guard mouse != lastMouse else { return }
        lastMouse = mouse
        let frame = panel.frame

        var overInteractive = false
        if frame.contains(mouse) {
            let local = CGPoint(x: mouse.x - frame.minX, y: mouse.y - frame.minY)
            if sceneView.frame.contains(local) {
                let hits = sceneView.hitTest(local, options: [
                    .rootNode: rig.root,
                    .searchMode: SCNHitTestSearchMode.any.rawValue,
                ])
                overInteractive = !hits.isEmpty
            }
            if !overInteractive, bubble.current != nil {
                let f = bubble.bubbleFrame
                let host = bubbleHost.frame
                let bubbleRect = CGRect(x: host.minX + f.minX, y: host.minY + host.height - f.maxY,
                                        width: f.width, height: f.height)
                overInteractive = bubbleRect.contains(local)
            }
        }
        if !clickThrough { panel.ignoresMouseEvents = !overInteractive }

        if overInteractive != hovering {
            hovering = overInteractive
            if hovering { animator.hoverBegan() }
        }

        // Eyes follow a nearby cursor.
        let ppu = layout.pointsPerUnit
        let center = CGPoint(x: frame.minX + layout.gripInWindow.x,
                             y: frame.minY + layout.gripInWindow.y + RobotRig.bodyCenterY * ppu)
        let dx = mouse.x - center.x, dy = mouse.y - center.y
        if hypot(dx, dy) < 320 * scale {
            let range = 160 * scale
            animator.follow(CGPoint(x: dx / range, y: dy / range))
        }
    }
}
