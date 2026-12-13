import AppKit
import SceneKit
import SwiftUI

/// Owns the floating buddy window: rendering, dragging, hover and click-through.
final class BuddyWindowController {
    static let baseRobotSize = CGSize(width: 230, height: 250)
    static let baseBubbleHeight: CGFloat = 96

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
    private var mouseTimer: Timer?
    private var hovering = false
    private var dragging = false
    private var lastMouse = CGPoint(x: -1, y: -1)
    private(set) var scale: CGFloat = 1
    private(set) var clickThrough = false

    private static let originKey = "buddyWindowOrigin"

    init(scale: CGFloat) {
        self.scale = scale
        let size = Self.windowSize(scale: scale)
        panel = BuddyPanel(contentRect: NSRect(origin: .zero, size: size))
        animator = RobotAnimator(rig: rig)

        sceneView = BuddySceneView(frame: .zero, options: [
            SCNView.Option.preferredRenderingAPI.rawValue: NSNumber(value: SCNRenderingAPI.metal.rawValue),
            SCNView.Option.preferLowPowerDevice.rawValue: NSNumber(value: true),
        ])
        sceneView.scene = rig.scene
        sceneView.pointOfView = rig.cameraNode
        sceneView.backgroundColor = .clear
        sceneView.antialiasingMode = .multisampling2X
        sceneView.preferredFramesPerSecond = 30
        sceneView.rendersContinuously = false
        sceneView.isPlaying = true
        sceneView.allowsCameraControl = false
        sceneView.wantsLayer = true
        sceneView.layer?.isOpaque = false

        bubbleHost = NSHostingView(rootView: SpeechBubbleView(model: bubble, scale: scale))
        bubbleHost.wantsLayer = true
        bubbleHost.layer?.backgroundColor = .clear

        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        container.layer?.backgroundColor = .clear
        container.addSubview(sceneView)
        container.addSubview(bubbleHost)
        panel.contentView = container
        layout()

        sceneView.onPoke = { [weak self] in self?.onPoke?() }
        sceneView.onDragBegan = { [weak self] in
            self?.dragging = true
            self?.animator.beginDrag()
        }
        sceneView.onDragMoved = { [weak self] origin in self?.panel.setFrameOrigin(origin) }
        sceneView.onDragEnded = { [weak self] in
            guard let self else { return }
            self.dragging = false
            self.animator.endDrag()
            self.rememberPosition()
            self.updateWorkDirection()
            self.onDragEnded?()
        }
    }

    static func windowSize(scale: CGFloat) -> CGSize {
        CGSize(width: baseRobotSize.width * scale, height: (baseRobotSize.height + baseBubbleHeight) * scale)
    }

    // MARK: Showing

    func show(at preset: StartPosition) {
        place(preset: preset)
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
        // Keep the robot's feet anchored where they are.
        let oldFrame = panel.frame
        scale = newScale
        let size = Self.windowSize(scale: newScale)
        let origin = CGPoint(x: oldFrame.midX - size.width / 2, y: oldFrame.minY)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        bubbleHost.rootView = SpeechBubbleView(model: bubble, scale: newScale)
        layout()
        rememberPosition()
    }

    /// Lower frame rates for calm states keep CPU and battery use down.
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

    func place(preset: StartPosition) {
        let remembered = UserDefaults.standard.string(forKey: Self.originKey).map { NSPointFromString($0) }
        let frames = NSScreen.screens.map(\.visibleFrame)
        let origin = BuddyPlacement.origin(preset: preset, size: panel.frame.size,
                                           remembered: remembered, visibleFrames: frames)
        panel.setFrameOrigin(origin)
        updateWorkDirection()
    }

    func moveTo(preset: StartPosition) {
        UserDefaults.standard.removeObject(forKey: Self.originKey)
        place(preset: preset)
        rememberPosition()
    }

    // MARK: Internals

    private func layout() {
        let size = panel.frame.size
        let robotHeight = Self.baseRobotSize.height * scale
        sceneView.frame = NSRect(x: 0, y: 0, width: size.width, height: robotHeight)
        // The bubble may overlap the top of the robot view slightly so it sits close to the head.
        let overlap = 22 * scale
        bubbleHost.frame = NSRect(x: 0, y: robotHeight - overlap, width: size.width,
                                  height: size.height - robotHeight + overlap)
    }

    private func rememberPosition() {
        UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: Self.originKey)
    }

    private func updateWorkDirection() {
        guard let screen = panel.screen ?? NSScreen.main else { return }
        let center = CGPoint(x: panel.frame.midX, y: panel.frame.minY + Self.baseRobotSize.height * scale * 0.55)
        animator.workDirection = BuddyPlacement.directionToScreenCenter(robotCenter: center,
                                                                        screen: screen.visibleFrame)
    }

    /// Polls the cursor ~12 times a second while visible. This decides whether the window should
    /// take the click (cursor on the robot or the bubble) or let it pass through to the app below,
    /// and lets the robot's eyes follow a nearby cursor. No event taps, no permissions.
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
                    .boundingBoxOnly: false,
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

        // Eyes follow the cursor when it is near.
        let robotCenter = CGPoint(x: frame.midX, y: frame.minY + Self.baseRobotSize.height * scale * 0.62)
        let dx = mouse.x - robotCenter.x, dy = mouse.y - robotCenter.y
        let distance = hypot(dx, dy)
        let reach: CGFloat = 420 * scale
        if distance < reach {
            let range = 220 * scale
            animator.follow(CGPoint(x: dx / range, y: dy / range))
        }
    }
}
