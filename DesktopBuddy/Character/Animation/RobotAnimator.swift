import AppKit
import SceneKit

/// Drives the robot's body, face and effects for each `BuddyState`.
///
/// Motion loops are SceneKit actions (rendered off the main thread, cheap). Randomised
/// "life" (blinks, glances, little quirks) is scheduled with main-run-loop timers at
/// irregular intervals so the robot never looks like it is on a fixed loop.
final class RobotAnimator {
    let rig: RobotRig
    private(set) var state: BuddyState = .idle
    private(set) var expression: Expression = .neutral

    /// When false, body motion and particles stop. Blinks and expressions remain.
    var animationsEnabled = true {
        didSet { if oldValue != animationsEnabled { enter(state, force: true) } }
    }
    /// Normalised direction (-1...1) from the robot towards the middle of the screen.
    var workDirection = CGPoint(x: -0.4, y: 0.1)

    private var baseExpression: Expression = .neutral
    private var expressionRestore: Timer?
    private var stateTimers: [Timer] = []
    private var blinkTimer: Timer?
    private var gazeFollowUntil = Date.distantPast
    private var isDragging = false
    private var isPaused = false

    private static let stateKey = "state"
    private var animatedNodes: [SCNNode] {
        [rig.root, rig.torso, rig.headPivot, rig.leftArm, rig.rightArm, rig.leftLeg, rig.rightLeg, rig.mug,
         rig.antennaTip]
    }

    init(rig: RobotRig) {
        self.rig = rig
        scheduleBlink()
        enter(.idle, force: true)
    }

    // MARK: Public API

    func apply(_ newState: BuddyState) {
        enter(newState, force: false)
    }

    /// Shows an expression briefly, then returns to the state's own expression.
    func flash(_ expression: Expression, for duration: TimeInterval) {
        setExpression(expression)
        expressionRestore?.invalidate()
        expressionRestore = after(duration) { [weak self] in
            guard let self else { return }
            self.setExpression(self.baseExpression)
        }
    }

    /// Point the eyes and head toward a normalised position (-1...1, y up).
    func follow(_ point: CGPoint) {
        guard state != .sleeping else { return }
        gazeFollowUntil = Date().addingTimeInterval(1.2)
        look(at: point, duration: 0.2)
    }

    func poke() {
        guard !isDragging else { return }
        flash(.wink, for: 1.3)
        guard animationsEnabled else { return }
        let squash = SCNAction.sequence([.scale(to: 0.9, duration: 0.08), .scale(to: 1.06, duration: 0.12),
                                         .scale(to: 1.0, duration: 0.15)])
        rig.torso.runAction(squash, forKey: "poke")
        hop(height: 0.18)
    }

    func hoverBegan() {
        guard state == .idle || state == .focused else { return }
        if Int.random(in: 0..<3) == 0 { flash(.happy, for: 1.0) }
    }

    func beginDrag() {
        isDragging = true
        setExpression(.surprised)
        expressionRestore?.invalidate()
        guard animationsEnabled else { return }
        rig.leftArm.runAction(ease(.rotateTo(x: 0, y: 0, z: -1.25, duration: 0.18)), forKey: Self.stateKey)
        rig.rightArm.runAction(ease(.rotateTo(x: 0, y: 0, z: 1.25, duration: 0.18)), forKey: Self.stateKey)
        let dangle = SCNAction.repeatForever(.sequence([
            ease(.rotateTo(x: 0.35, y: 0, z: 0, duration: 0.25)), ease(.rotateTo(x: -0.25, y: 0, z: 0, duration: 0.25)),
        ]))
        rig.leftLeg.runAction(dangle, forKey: Self.stateKey)
        rig.rightLeg.runAction(.sequence([.wait(duration: 0.12), dangle]), forKey: Self.stateKey)
    }

    func endDrag() {
        isDragging = false
        enter(state, force: true)
        flash(.happy, for: 1.0)
        if animationsEnabled {
            rig.torso.runAction(.sequence([.scale(to: 0.92, duration: 0.08), .scale(to: 1.0, duration: 0.2)]),
                                forKey: "poke")
        }
    }

    /// Stops all timers and actions (for when the buddy is hidden).
    func pause() {
        isPaused = true
        stateTimers.forEach { $0.invalidate() }
        stateTimers.removeAll()
        blinkTimer?.invalidate()
        rig.scene.isPaused = true
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        rig.scene.isPaused = false
        scheduleBlink()
        enter(state, force: true)
    }

    // MARK: States

    private func enter(_ newState: BuddyState, force: Bool) {
        guard force || newState != state else { return }
        let previous = state
        state = newState
        stateTimers.forEach { $0.invalidate() }
        stateTimers.removeAll()
        guard !isPaused else { return }

        baseExpression = expression(for: newState)
        setExpression(baseExpression)
        expressionRestore?.invalidate()
        rig.blush.runAction(.fadeOpacity(to: baseExpression.showsBlush ? 1 : 0, duration: 0.3))

        let restDuration = previous == .onBreak || newState == .onBreak ? 0.5 : 0.3
        returnToRest(duration: restDuration, keepMug: newState == .onBreak)

        if newState == .sleeping {
            look(at: .zero, duration: 0.8)
        } else if newState == .focused {
            look(at: workDirection, duration: 0.5)
        }

        guard animationsEnabled else {
            if newState == .onBreak { sitDown(animated: false) }
            if newState == .sleeping { rig.antennaTip.opacity = 0.35 }
            return
        }

        let delay = restDuration
        switch newState {
        case .idle: runIdle(after: delay)
        case .sleeping: runSleeping(after: delay)
        case .focused: runFocused(after: delay)
        case .celebrating: runCelebrating()
        case .onBreak: runBreak()
        case .curious: runCurious(after: delay)
        case .encouraging: runEncouraging()
        }
    }

    private func expression(for state: BuddyState) -> Expression {
        switch state {
        case .idle: .neutral
        case .sleeping: .sleeping
        case .focused: .determined
        case .celebrating: .happy
        case .onBreak: .relaxed
        case .curious: .curious
        case .encouraging: .happy
        }
    }

    private func returnToRest(duration: TimeInterval, keepMug: Bool) {
        for node in animatedNodes { node.removeAction(forKey: Self.stateKey) }
        let rest = RobotRig.restArmAngle
        rig.root.runAction(ease(.group([.move(to: SCNVector3(0, 0, 0), duration: duration),
                                        .rotateTo(x: 0, y: RobotRig.restYaw, z: 0, duration: duration,
                                                  usesShortestUnitArc: true)])),
                           forKey: Self.stateKey)
        rig.torso.runAction(ease(.group([.move(to: SCNVector3(0, 0.4, 0), duration: duration),
                                         .rotateTo(x: 0, y: 0, z: 0, duration: duration),
                                         .scale(to: 1, duration: duration)])), forKey: Self.stateKey)
        rig.headPivot.runAction(ease(.rotateTo(x: 0, y: 0, z: 0, duration: duration)), forKey: Self.stateKey)
        rig.leftArm.runAction(ease(.rotateTo(x: 0, y: 0, z: -rest, duration: duration)), forKey: Self.stateKey)
        rig.rightArm.runAction(ease(.rotateTo(x: 0, y: 0, z: rest, duration: duration)), forKey: Self.stateKey)
        rig.leftLeg.runAction(ease(.rotateTo(x: 0, y: 0, z: 0, duration: duration)), forKey: Self.stateKey)
        rig.rightLeg.runAction(ease(.rotateTo(x: 0, y: 0, z: 0, duration: duration)), forKey: Self.stateKey)
        rig.antennaTip.runAction(.fadeOpacity(to: 1, duration: duration), forKey: Self.stateKey)
        if !keepMug { rig.mug.runAction(.fadeOut(duration: 0.2), forKey: Self.stateKey) }
    }

    private func runIdle(after delay: TimeInterval) {
        breathe(depth: 1.018, period: 3.4, after: delay)
        let sway = SCNAction.repeatForever(.sequence([
            ease(.rotateTo(x: 0, y: 0, z: 0.045, duration: 2.3)),
            ease(.rotateTo(x: 0, y: 0, z: -0.035, duration: 2.7)),
        ]))
        rig.headPivot.runAction(.sequence([.wait(duration: delay), sway]), forKey: Self.stateKey)
        let rest = RobotRig.restArmAngle
        for (arm, side, offset) in [(rig.leftArm, CGFloat(-1), 0.0), (rig.rightArm, 1, 0.6)] {
            let armSway = SCNAction.repeatForever(.sequence([
                ease(.rotateTo(x: 0.05, y: 0, z: (rest + 0.06) * side, duration: 1.9)),
                ease(.rotateTo(x: -0.03, y: 0, z: rest * side, duration: 2.1)),
            ]))
            arm.runAction(.sequence([.wait(duration: delay + offset), armSway]), forKey: Self.stateKey)
        }
        pulseAntenna(low: 0.7, period: 2.6)
        scheduleLookAround(every: 2.5...6)
        repeatRandomly(every: 10...22) { [weak self] in self?.idleQuirk() }
    }

    private func idleQuirk() {
        switch Int.random(in: 0..<5) {
        case 0: flash(.happy, for: 1.6)
        case 1:
            flash(.curious, for: 1.8)
            rig.headPivot.runAction(.sequence([ease(.rotateTo(x: 0, y: 0, z: 0.22, duration: 0.35)),
                                               .wait(duration: 1.2),
                                               ease(.rotateTo(x: 0, y: 0, z: 0, duration: 0.4))]),
                                    forKey: "quirk")
        case 2: hop(height: 0.12)
        case 3: wave(arm: rig.rightArm, side: 1, times: 2)
        default:
            // Stretch.
            let up = SCNAction.group([ease(.scale(to: 1.05, duration: 0.5))])
            rig.torso.runAction(.sequence([up, .wait(duration: 0.4), ease(.scale(to: 1, duration: 0.5))]),
                                forKey: "quirk")
            flash(.relaxed, for: 1.4)
        }
    }

    private func runSleeping(after delay: TimeInterval) {
        breathe(depth: 1.03, period: 5, after: delay)
        rig.headPivot.runAction(.sequence([.wait(duration: delay),
                                           ease(.rotateTo(x: 0.2, y: 0, z: 0.14, duration: 1.4))]),
                                forKey: Self.stateKey)
        rig.antennaTip.runAction(.sequence([.wait(duration: delay), .fadeOpacity(to: 0.3, duration: 1.5)]),
                                 forKey: Self.stateKey)
        repeatEvery(1.8, initialDelay: 1.0) { [weak self] in
            guard let self else { return }
            SceneEffects.floatZ(in: self.rig.effects, from: SCNVector3(0.55, 2.55, 0.4))
        }
    }

    private func runFocused(after delay: TimeInterval) {
        breathe(depth: 1.015, period: 3, after: delay)
        rig.torso.runAction(.sequence([.wait(duration: delay), ease(.rotateTo(x: 0.06, y: 0, z: 0, duration: 0.6))]),
                            forKey: "lean")
        // Small encouragements: a determined nod or a fist pump now and then.
        repeatRandomly(every: 9...16) { [weak self] in
            guard let self else { return }
            if Bool.random() {
                self.wave(arm: self.rig.rightArm, side: 1, times: 1, high: 2.3)
            } else {
                self.rig.headPivot.runAction(.sequence([ease(.rotateTo(x: 0.12, y: 0, z: 0, duration: 0.18)),
                                                        ease(.rotateTo(x: 0, y: 0, z: 0, duration: 0.25))]),
                                             forKey: "quirk")
            }
            self.look(at: self.workDirection, duration: 0.4)
        }
        // Occasionally glance away and back, like checking on the user.
        repeatRandomly(every: 6...12) { [weak self] in
            guard let self, Date() > self.gazeFollowUntil else { return }
            self.look(at: CGPoint(x: CGFloat.random(in: -0.3...0.3), y: 0), duration: 0.3)
            self.after(0.9) { [weak self] in
                guard let self, self.state == .focused else { return }
                self.look(at: self.workDirection, duration: 0.35)
            }
        }
    }

    private func runCelebrating() {
        look(at: .zero, duration: 0.2)
        let jump = SCNAction.sequence([
            ease(.moveBy(x: 0, y: 0.38, z: 0, duration: 0.24), mode: .easeOut),
            ease(.moveBy(x: 0, y: -0.38, z: 0, duration: 0.22), mode: .easeIn),
            .wait(duration: 0.06),
        ])
        let spinJump = SCNAction.group([jump, .rotateBy(x: 0, y: .pi * 2, z: 0, duration: 0.52)])
        rig.root.runAction(.repeatForever(.sequence([jump, jump, spinJump])), forKey: Self.stateKey)
        for (arm, side, phase) in [(rig.leftArm, CGFloat(-1), 0.0), (rig.rightArm, 1, 0.13)] {
            let waveLoop = SCNAction.repeatForever(.sequence([
                ease(.rotateTo(x: 0, y: 0, z: 2.75 * side, duration: 0.26)),
                ease(.rotateTo(x: 0, y: 0, z: 2.2 * side, duration: 0.26)),
            ]))
            arm.runAction(.sequence([ease(.rotateTo(x: 0, y: 0, z: 2.5 * side, duration: 0.18)),
                                     .wait(duration: phase), waveLoop]), forKey: Self.stateKey)
        }
        for (leg, phase) in [(rig.leftLeg, 0.0), (rig.rightLeg, 0.25)] {
            let kick = SCNAction.repeatForever(.sequence([ease(.rotateTo(x: -0.4, y: 0, z: 0, duration: 0.25)),
                                                          ease(.rotateTo(x: 0.15, y: 0, z: 0, duration: 0.25))]))
            leg.runAction(.sequence([.wait(duration: phase), kick]), forKey: Self.stateKey)
        }
        SceneEffects.confettiBurst(in: rig.effects, at: SCNVector3(0, 2.9, -0.2))
        repeatEvery(1.8, initialDelay: 1.8) { [weak self] in
            guard let self else { return }
            SceneEffects.confettiBurst(in: self.rig.effects, at: SCNVector3(CGFloat.random(in: -0.4...0.4), 2.9, -0.2))
        }
    }

    private func runBreak() {
        sitDown(animated: true)
        breathe(depth: 1.02, period: 4, after: 0.6)
        look(at: CGPoint(x: 0.1, y: 0.15), duration: 0.6)
        rig.mug.runAction(.sequence([.wait(duration: 0.4), .fadeIn(duration: 0.3)]), forKey: Self.stateKey)
        repeatRandomly(every: 4.5...7.5) { [weak self] in self?.sip() }
    }

    private func sitDown(animated: Bool) {
        let d = animated ? 0.5 : 0
        rig.root.runAction(ease(.move(to: SCNVector3(0, -0.24, 0), duration: d)), forKey: Self.stateKey)
        rig.leftLeg.runAction(ease(.rotateTo(x: -1.35, y: 0, z: -0.12, duration: d)), forKey: Self.stateKey)
        rig.rightLeg.runAction(ease(.rotateTo(x: -1.35, y: 0, z: 0.12, duration: d)), forKey: Self.stateKey)
        rig.rightArm.runAction(ease(.rotateTo(x: -1.05, y: 0, z: 0.35, duration: d)), forKey: Self.stateKey)
        rig.leftArm.runAction(ease(.rotateTo(x: 0, y: 0, z: -0.35, duration: d)), forKey: Self.stateKey)
        // Counter-rotate so the mug stays upright in the raised hand.
        rig.mug.eulerAngles = SCNVector3(1.05, 0, -0.35)
        if !animated { rig.mug.opacity = 1 }
    }

    private func sip() {
        guard state == .onBreak else { return }
        let raise = ease(.rotateTo(x: -1.75, y: 0, z: 0.75, duration: 0.6))
        let lower = ease(.rotateTo(x: -1.05, y: 0, z: 0.35, duration: 0.6))
        rig.rightArm.runAction(.sequence([raise, .wait(duration: 0.9), lower]), forKey: Self.stateKey)
        // Tip the mug a little while sipping.
        rig.mug.runAction(.sequence([ease(.rotateTo(x: 1.45, y: 0, z: -0.55, duration: 0.6)), .wait(duration: 0.9),
                                     ease(.rotateTo(x: 1.05, y: 0, z: -0.35, duration: 0.6))]), forKey: "sip")
        rig.headPivot.runAction(.sequence([.wait(duration: 0.4), ease(.rotateTo(x: -0.12, y: 0, z: 0, duration: 0.4)),
                                           .wait(duration: 0.7), ease(.rotateTo(x: 0, y: 0, z: 0, duration: 0.5))]),
                                forKey: Self.stateKey)
        after(0.5) { [weak self] in self?.flash(.happy, for: 1.2) }
    }

    private func runCurious(after delay: TimeInterval) {
        let side: CGFloat = Bool.random() ? 1 : -1
        look(at: CGPoint(x: 0.7 * side, y: 0.1), duration: 0.25)
        rig.headPivot.runAction(.sequence([
            .wait(duration: delay * 0.5),
            ease(.rotateTo(x: 0, y: 0, z: -0.26 * side, duration: 0.35)),
            .wait(duration: 0.9),
            ease(.rotateTo(x: 0, y: 0, z: 0.18 * side, duration: 0.45)),
        ]), forKey: Self.stateKey)
        rig.root.runAction(ease(.rotateTo(x: 0, y: RobotRig.restYaw + 0.25 * side, z: 0, duration: 0.4)),
                           forKey: Self.stateKey)
        after(1.1) { [weak self] in self?.look(at: CGPoint(x: -0.3 * side, y: 0), duration: 0.3) }
    }

    private func runEncouraging() {
        rig.blush.runAction(.fadeIn(duration: 0.2))
        wave(arm: rig.rightArm, side: 1, times: 3)
        let bounce = SCNAction.repeatForever(.sequence([
            ease(.moveBy(x: 0, y: 0.08, z: 0, duration: 0.25)), ease(.moveBy(x: 0, y: -0.08, z: 0, duration: 0.25)),
        ]))
        rig.root.runAction(bounce, forKey: Self.stateKey)
        repeatEvery(0.45, initialDelay: 0.1) { [weak self] in
            guard let self else { return }
            SceneEffects.floatHeart(in: self.rig.effects, from: SCNVector3(0, 1.4, 0.6))
        }
        after(1.4) { [weak self] in self?.flash(.love, for: 1.2) }
    }

    // MARK: Building blocks

    private func breathe(depth: CGFloat, period: TimeInterval, after delay: TimeInterval) {
        let loop = SCNAction.repeatForever(.sequence([ease(.scale(to: depth, duration: period / 2)),
                                                      ease(.scale(to: 1, duration: period / 2))]))
        rig.torso.runAction(.sequence([.wait(duration: delay), loop]), forKey: Self.stateKey)
    }

    private func pulseAntenna(low: CGFloat, period: TimeInterval) {
        rig.antennaTip.runAction(.repeatForever(.sequence([.fadeOpacity(to: low, duration: period / 2),
                                                           .fadeOpacity(to: 1, duration: period / 2)])),
                                 forKey: Self.stateKey)
    }

    private func hop(height: CGFloat) {
        guard animationsEnabled else { return }
        rig.root.runAction(.sequence([ease(.moveBy(x: 0, y: height, z: 0, duration: 0.16), mode: .easeOut),
                                      ease(.moveBy(x: 0, y: -height, z: 0, duration: 0.16), mode: .easeIn)]),
                           forKey: "hop")
    }

    private func wave(arm: SCNNode, side: CGFloat, times: Int, high: CGFloat = 2.5) {
        guard animationsEnabled else { return }
        var steps: [SCNAction] = [ease(.rotateTo(x: 0, y: 0, z: high * side, duration: 0.25))]
        for _ in 0..<times {
            steps.append(ease(.rotateTo(x: 0, y: 0, z: (high - 0.4) * side, duration: 0.18)))
            steps.append(ease(.rotateTo(x: 0, y: 0, z: high * side, duration: 0.18)))
        }
        steps.append(ease(.rotateTo(x: 0, y: 0, z: RobotRig.restArmAngle * side, duration: 0.35)))
        arm.runAction(.sequence(steps), forKey: "wave")
    }

    // MARK: Face

    private func setExpression(_ new: Expression) {
        guard new != expression || rig.leftEye.geometry == nil else { return }
        expression = new
        let s = RobotRig.eyeScale
        rig.leftEye.geometry = rig.eyeGeometry(new.leftEye)
        rig.rightEye.geometry = rig.eyeGeometry(new.rightEye)
        // A quick squash-and-pop makes expression changes feel alive.
        for (eye, sign, factor) in [(rig.leftEye, CGFloat(1), new.leftScale), (rig.rightEye, -1, new.rightScale)] {
            eye.removeAction(forKey: "blink")
            eye.scale = SCNVector3(s * sign, s * 0.4 * factor, 1)
            eye.runAction(ease(.customScale(x: s * sign, y: s * factor, duration: 0.12)), forKey: "expr")
        }
        rig.blush.runAction(.fadeOpacity(to: new.showsBlush ? 1 : 0, duration: 0.25), forKey: "blush")
    }

    private func blink() {
        guard expression.canBlink, !isPaused else { return }
        let s = RobotRig.eyeScale
        for (eye, sign, factor) in [(rig.leftEye, CGFloat(1), expression.leftScale),
                                    (rig.rightEye, -1, expression.rightScale)] {
            let close = SCNAction.customScale(x: s * sign, y: s * 0.08, duration: 0.06)
            let open = SCNAction.customScale(x: s * sign, y: s * factor, duration: 0.09)
            var steps = [close, open]
            if Int.random(in: 0..<5) == 0 { steps += [.wait(duration: 0.08), close, open] }  // double blink
            eye.runAction(.sequence(steps), forKey: "blink")
        }
    }

    private func scheduleBlink() {
        blinkTimer?.invalidate()
        blinkTimer = after(TimeInterval.random(in: 2.2...5.5)) { [weak self] in
            self?.blink()
            self?.scheduleBlink()
        }
    }

    private func look(at point: CGPoint, duration: TimeInterval) {
        let x = max(-1, min(1, point.x)), y = max(-1, min(1, point.y))
        SCNTransaction.begin()
        SCNTransaction.animationDuration = duration
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        rig.eyesLook.position = SCNVector3(x * 0.08, 0.63 + y * 0.05, 0.795)
        rig.headLook.eulerAngles = SCNVector3(-y * 0.18, x * 0.38, 0)
        SCNTransaction.commit()
    }

    private func scheduleLookAround(every range: ClosedRange<TimeInterval>) {
        repeatRandomly(every: range) { [weak self] in
            guard let self, Date() > self.gazeFollowUntil else { return }
            let target = Int.random(in: 0..<4) == 0
                ? CGPoint.zero
                : CGPoint(x: CGFloat.random(in: -0.8...0.8), y: CGFloat.random(in: -0.3...0.5))
            self.look(at: target, duration: Double.random(in: 0.25...0.5))
        }
    }

    // MARK: Timers

    @discardableResult
    private func after(_ delay: TimeInterval, _ block: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in MainActor.assumeIsolated { block() } }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func repeatEvery(_ interval: TimeInterval, initialDelay: TimeInterval,
                             _ block: @escaping @MainActor () -> Void) {
        let timer = Timer(fire: Date().addingTimeInterval(initialDelay), interval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { block() }
        }
        RunLoop.main.add(timer, forMode: .common)
        stateTimers.append(timer)
    }

    /// Runs `block` repeatedly at random intervals until the state changes.
    private func repeatRandomly(every range: ClosedRange<TimeInterval>, _ block: @escaping @MainActor () -> Void) {
        let currentState = state
        func schedule() {
            let timer = after(TimeInterval.random(in: range)) { [weak self] in
                guard let self, self.state == currentState, !self.isPaused else { return }
                block()
                schedule()
            }
            stateTimers.append(timer)
        }
        schedule()
    }

    private func ease(_ action: SCNAction, mode: SCNActionTimingMode = .easeInEaseOut) -> SCNAction {
        action.timingMode = mode
        return action
    }
}

private extension SCNAction {
    /// Non-uniform scale on x/y (SceneKit only ships a uniform scale action).
    static func customScale(x: CGFloat, y: CGFloat, duration: TimeInterval) -> SCNAction {
        ScaleAction.make(x: x, y: y, duration: duration)
    }
}

/// Built outside the main actor: SceneKit runs custom actions on its render thread, and this
/// closure only touches the node it is handed.
nonisolated enum ScaleAction {
    private final class Start: @unchecked Sendable {
        var scale: SCNVector3?
    }

    static func make(x: CGFloat, y: CGFloat, duration: TimeInterval) -> SCNAction {
        let start = Start()
        let action = SCNAction.customAction(duration: duration) { node, elapsed in
            let from = start.scale ?? node.scale
            if start.scale == nil { start.scale = from }
            let t = duration > 0 ? min(1, elapsed / CGFloat(duration)) : 1
            node.scale = SCNVector3(from.x + (x - from.x) * t, from.y + (y - from.y) * t, from.z)
            if t >= 1 { start.scale = nil }
        }
        return action
    }
}
