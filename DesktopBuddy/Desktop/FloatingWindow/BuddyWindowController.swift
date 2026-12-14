import AppKit
import SceneKit
import SwiftUI

/// Bimo's home: a click-through strip over the menu bar of the main screen, plus a small
/// speech-bubble panel that appears under the menu bar only while he is talking.
final class BuddyWindowController {
    let panel: BuddyPanel
    let rig = RobotRig()
    let animator: RobotAnimator
    let bubble = SpeechBubbleModel()

    /// Called when the cursor touches Bimo and he scoots away.
    var onDodge: (() -> Void)?
    /// Screen x of the focus timer in the menu bar, if it is showing.
    var focusSpotScreenX: (() -> CGFloat?)?

    private let sceneView: SCNView
    private let bubblePanel: BuddyPanel
    private let bubbleHost: NSHostingView<SpeechBubbleView>
    private static let bubbleSize = CGSize(width: 340, height: 44)
    private var pointsPerUnit: CGFloat = 13
    private var menuBarHeight: CGFloat = 0
    private var mouseTimer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var lastMouse = CGPoint(x: -1, y: -1)
    private var wantsVisible = false
    private(set) var scale: CGFloat

    init(scale: CGFloat) {
        self.scale = scale
        panel = BuddyPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 30))
        animator = RobotAnimator(rig: rig)

        sceneView = SCNView(frame: .zero, options: [
            SCNView.Option.preferredRenderingAPI.rawValue: NSNumber(value: SCNRenderingAPI.metal.rawValue),
            SCNView.Option.preferLowPowerDevice.rawValue: NSNumber(value: true),
        ])
        sceneView.scene = rig.scene
        sceneView.pointOfView = rig.cameraNode
        sceneView.backgroundColor = .clear
        sceneView.antialiasingMode = .multisampling4X
        sceneView.preferredFramesPerSecond = 30
        sceneView.rendersContinuously = false
        sceneView.isPlaying = true
        sceneView.wantsLayer = true
        sceneView.layer?.isOpaque = false
        panel.contentView = sceneView

        bubblePanel = BuddyPanel(contentRect: NSRect(origin: .zero, size: Self.bubbleSize))
        bubbleHost = NSHostingView(rootView: SpeechBubbleView(model: bubble, scale: scale))
        bubbleHost.wantsLayer = true
        bubbleHost.layer?.backgroundColor = .clear
        bubblePanel.contentView = bubbleHost

        bubble.onChange = { [weak self] text in self?.bubbleChanged(text) }
        animator.focusSpotX = { [weak self] in
            guard let self, let x = self.focusSpotScreenX?() else { return nil }
            return (x - self.panel.frame.minX) / self.pointsPerUnit
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        }
        relayout()
        // Start somewhere near the left, by the Apple logo.
        rig.root.position = SCNVector3(animator.planner.clamp((MenuBarLayout.logoCenterX + 60) / pointsPerUnit),
                                       animator.groundY, 0)
    }

    // MARK: Showing

    func show() {
        wantsVisible = true
        relayout()
        guard menuBarHeight > 0 else { return }
        panel.orderFrontRegardless()
        animator.resume()
        animator.start()
        sceneView.isPlaying = true
        startMouseTracking()
    }

    func hide() {
        wantsVisible = false
        panel.orderOut(nil)
        bubblePanel.orderOut(nil)
        animator.pause()
        sceneView.isPlaying = false
        mouseTimer?.invalidate()
        mouseTimer = nil
        bubble.clear()
    }

    var isVisible: Bool { panel.isVisible }

    func setScale(_ newScale: CGFloat) {
        guard abs(newScale - scale) > 0.001 else { return }
        let screenX = bimoScreenX
        scale = newScale
        bubbleHost.rootView = SpeechBubbleView(model: bubble, scale: newScale, tailX: bubbleHost.rootView.tailX)
        relayout()
        rig.root.position.x = animator.planner.clamp((screenX - panel.frame.minX) / pointsPerUnit)
    }

    func setPalette(_ color: BimoColor) { rig.apply(BimoPalette.palette(for: color)) }

    func setFrameRate(for state: BuddyState) {
        let fps = state == .sleeping ? 15 : 30
        if sceneView.preferredFramesPerSecond != fps { sceneView.preferredFramesPerSecond = fps }
    }

    func setAllSpaces(_ allSpaces: Bool) {
        panel.setAllSpaces(allSpaces)
        bubblePanel.setAllSpaces(allSpaces)
    }

    // MARK: Layout

    private static func homeScreen() -> NSScreen? { NSScreen.screens.first ?? NSScreen.main }

    private var bimoScreenX: CGFloat { panel.frame.minX + animator.currentX * pointsPerUnit }

    private func relayout() {
        guard let screen = Self.homeScreen() else { return }
        menuBarHeight = MenuBarLayout.menuBarHeight(screenFrame: screen.frame, visibleFrame: screen.visibleFrame)
        guard let frame = MenuBarLayout.windowFrame(screenFrame: screen.frame, menuBarHeight: menuBarHeight) else {
            // No menu bar to live in (hidden menu bar): step aside until it is back.
            menuBarHeight = 0
            panel.orderOut(nil)
            bubblePanel.orderOut(nil)
            return
        }
        panel.setFrame(frame, display: true)
        if wantsVisible && !panel.isVisible { panel.orderFrontRegardless() }
        pointsPerUnit = MenuBarLayout.pointsPerUnit(menuBarHeight: menuBarHeight, scale: scale)
        rig.frameCamera(viewSize: frame.size, pointsPerUnit: pointsPerUnit)
        animator.groundY = MenuBarLayout.groundInset / pointsPerUnit
        animator.effectSize = 2.6

        var notch: ClosedRange<CGFloat>?
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea, right.minX > left.maxX {
            notch = (left.maxX - frame.minX)...(right.minX - frame.minX)
        }
        let segments = MenuBarLayout.walkableSegments(width: frame.width, notch: notch)
            .map { ($0.lowerBound / pointsPerUnit)...($0.upperBound / pointsPerUnit) }
        let logo = MenuBarLayout.logoCenterX / pointsPerUnit
        animator.planner = WanderPlanner(segments: segments, minimumStep: 3, maximumStep: 40,
                                         logoX: segments.first?.contains(logo + 1.4) == true ? logo : nil)
        animator.snapToStage()
    }

    // MARK: Bubble

    private func bubbleChanged(_ text: String?) {
        if text != nil {
            positionBubble()
            bubblePanel.orderFrontRegardless()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, self.bubble.current == nil else { return }
                self.bubblePanel.orderOut(nil)
            }
        }
    }

    private func positionBubble() {
        guard let screen = Self.homeScreen(), menuBarHeight > 0 else { return }
        let size = CGSize(width: Self.bubbleSize.width, height: Self.bubbleSize.height * max(1, scale))
        let x = bimoScreenX
        let origin = MenuBarLayout.bubbleOrigin(bimoX: x, panelSize: size, screenFrame: screen.frame,
                                                menuBarHeight: menuBarHeight)
        bubblePanel.setFrame(NSRect(origin: origin, size: size), display: false)
        let tailX = x - origin.x
        if abs(bubbleHost.rootView.tailX - tailX) > 0.5 {
            bubbleHost.rootView = SpeechBubbleView(model: bubble, scale: scale, tailX: tailX)
        }
    }

    // MARK: Mouse

    /// Polls the cursor ~12 times a second while visible (no event taps, no permissions).
    /// Bimo's eyes follow a nearby cursor, and if it touches him he runs out of the way.
    private func startMouseTracking() {
        mouseTimer?.invalidate()
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        mouseTimer = timer
    }

    private func tick() {
        guard panel.isVisible else { return }
        if bubble.current != nil { positionBubble() }

        let mouse = NSEvent.mouseLocation
        guard mouse != lastMouse else { return }
        lastMouse = mouse
        let frame = panel.frame
        let bimoX = bimoScreenX
        let bodyHalfWidth = 0.8 * pointsPerUnit
        let inBar = mouse.y >= frame.minY - 3 && mouse.y <= frame.maxY + 1

        if inBar && abs(mouse.x - bimoX) < bodyHalfWidth + 6 {
            if animator.dodge(awayFrom: (mouse.x - frame.minX) / pointsPerUnit) { onDodge?() }
            return
        }
        let center = CGPoint(x: bimoX, y: frame.minY + MenuBarLayout.groundInset + 0.85 * pointsPerUnit)
        let dx = mouse.x - center.x, dy = mouse.y - center.y
        if hypot(dx, dy) < 220 {
            animator.follow(CGPoint(x: dx / 120, y: dy / 120))
        }
    }
}
