import AppKit
import SceneKit

/// Drives Bimo's body, face and effects for each `BuddyState`.
///
/// Bimo hangs from the menu bar by both hands, so every mood is acted out while hanging:
/// swinging, kicking, pull-ups to peek at the Apple logo, tapping it for sparkles, spinning,
/// and sipping coffee one-handed on a break.
///
/// Motion loops are SceneKit actions. Randomised "life" (blinks, glances, play) is scheduled
/// with main-run-loop timers at irregular intervals so Bimo never looks like a fixed loop.
final class RobotAnimator {
    let rig: RobotRig
    private(set) var state: BuddyState = .idle
    private(set) var expression: Expression = .neutral

    /// When false, body motion and particles stop. Blinks and expressions remain.
    var animationsEnabled = true {
        didSet { if oldValue != animationsEnabled { enter(state, force: true) } }
    }
    /// Normalised direction (-1...1) from Bimo toward the middle of the screen.
    var workDirection = CGPoint(x: 0.6, y: -0.5)

    private var baseExpression: Expression = .neutral
    private var expressionRestore: Timer?
    private var stateTimers: [Timer] = []
    private var blinkTimer: Timer?
    private var gazeFollowUntil = Date.distantPast
    private var isDragging = false
    private var isPaused = false
    private var isPlaying = false   // a one-off play routine is running

    private static let stateKey = "state"
    private static let playKey = "play"
    private var grip: CGFloat { RobotRig.gripArmAngle }
    /// Where sparkles appear: on the Apple logo, just above the hands.
    private var logoPoint: SCNVector3 { SCNVector3(0, 0.2, 0.3) }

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

    func apply(_ newState: BuddyState) { enter(newState, force: false) }

    /// Shows an expression briefly, then returns to the state's own expression.
    func flash(_ expression: Expression, for duration: TimeInterval) {
        setExpression(expression)
        expressionRestore?.invalidate()
        expressionRestore = after(duration) { [weak self] in
            guard let self else { return }
            self.setExpression(self.baseExpression)
        }
    }

    /// Point the eyes and body toward a normalised position (-1...1, y up).
    func follow(_ point: CGPoint) {
        guard state != .sleeping else { return }
        gazeFollowUntil = Date().addingTimeInterval(1.2)
        look(at: point, duration: 0.2)
    }

    func poke() {
        guard !isDragging else { return }
        flash(.wink, for: 1.3)
        guard animationsEnabled else { return }
        // A poke sets Bimo swinging.
        rig.root.runAction(.sequence([ease(.rotateTo(x: 0, y: 0, z: 0.32, duration: 0.18), mode: .easeOut),
                                      ease(.rotateTo(x: 0, y: 0, z: -0.22, duration: 0.4)),
                                      ease(.rotateTo(x: 0, y: 0, z: 0.12, duration: 0.35)),
                                      ease(.rotateTo(x: 0, y: 0, z: 0, duration: 0.3))]), forKey: Self.stateKey)
        kick(times: 2)
        after(1.3) { [weak self] in self?.restartStateLoop() }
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
        let dangle = SCNAction.repeatForever(.sequence([
            ease(.rotateTo(x: 0.5, y: 0, z: 0, duration: 0.18)), ease(.rotateTo(x: -0.35, y: 0, z: 0, duration: 0.18)),
        ]))
        rig.leftLeg.runAction(dangle, forKey: Self.stateKey)
        rig.rightLeg.runAction(.sequence([.wait(duration: 0.09), dangle]), forKey: Self.stateKey)
        rig.root.runAction(.repeatForever(.sequence([ease(.rotateTo(x: 0, y: 0, z: 0.12, duration: 0.3)),
                                                     ease(.rotateTo(x: 0, y: 0, z: -0.12, duration: 0.3))])),
                           forKey: Self.stateKey)
    }

    func endDrag() {
        isDragging = false
        enter(state, force: true)
        flash(.happy, for: 1.2)
        if animationsEnabled {
            // Spring back onto the logo with a wobble.
            rig.torso.runAction(.sequence([ease(.moveBy(x: 0, y: -0.12, z: 0, duration: 0.12), mode: .easeOut),
                                           ease(.moveBy(x: 0, y: 0.12, z: 0, duration: 0.25))]), forKey: "spring")
            after(0.35) { [weak self] in self?.tapLogo() }
        }
    }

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
        state = newState
        isPlaying = false
        stateTimers.forEach { $0.invalidate() }
        stateTimers.removeAll()
        guard !isPaused else { return }

        baseExpression = expression(for: newState)
        setExpression(baseExpression)
        expressionRestore?.invalidate()

        returnToRest(duration: 0.35, keepMug: newState == .onBreak)

        switch newState {
        case .sleeping: look(at: .zero, duration: 0.8)
        case .focused: look(at: workDirection, duration: 0.5)
        default: break
        }

        guard animationsEnabled else {
            if newState == .onBreak { holdMug(animated: false) }
            if newState == .sleeping { rig.antennaTip.opacity = 0.35 }
            return
        }

        switch newState {
        case .idle: runIdle()
        case .sleeping: runSleeping()
        case .focused: runFocused()
        case .celebrating: runCelebrating()
        case .onBreak: runBreak()
        case .curious: runCurious()
        case .encouraging: runEncouraging()
        }
    }

    /// Restarts the current state's loop after a one-off move (poke, play).
    private func restartStateLoop() {
        guard !isDragging, !isPaused else { return }
        enter(state, force: true)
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

    private func returnToRest(duration d: TimeInterval, keepMug: Bool) {
        for node in animatedNodes {
            node.removeAction(forKey: Self.stateKey)
            node.removeAction(forKey: Self.playKey)
        }
        rig.root.runAction(ease(.rotateTo(x: 0, y: 0, z: 0, duration: d)), forKey: Self.stateKey)
        rig.torso.runAction(ease(.group([.move(to: SCNVector3(0, 0, 0), duration: d), .scale(to: 1, duration: d)])),
                            forKey: Self.stateKey)
        rig.headPivot.runAction(ease(.group([.rotateTo(x: 0, y: 0, z: 0, duration: d), .scale(to: 1, duration: d)])),
                                forKey: Self.stateKey)
        for (arm, side) in [(rig.leftArm, CGFloat(-1)), (rig.rightArm, 1)] {
            arm.runAction(ease(.group([.rotateTo(x: 0, y: 0, z: grip * side, duration: d),
                                       .customScale(x: 1, y: 1, duration: d)])), forKey: Self.stateKey)
        }
        rig.leftLeg.runAction(ease(.rotateTo(x: 0, y: 0, z: 0, duration: d)), forKey: Self.stateKey)
        rig.rightLeg.runAction(ease(.rotateTo(x: 0, y: 0, z: 0, duration: d)), forKey: Self.stateKey)
        rig.antennaTip.runAction(.fadeOpacity(to: 1, duration: d), forKey: Self.stateKey)
        if !keepMug { rig.mug.runAction(.fadeOut(duration: 0.2), forKey: Self.stateKey) }
        rig.blush.runAction(.fadeOpacity(to: baseExpression.showsBlush ? 1 : 0, duration: 0.3))
    }

    private func runIdle() {
        swing(amplitude: 0.07, period: 3.4)
        breathe(depth: 1.025, period: 3.0)
        dangleLegs(amount: 0.18, period: 2.4)
        pulseAntenna(low: 0.6, period: 2.6)
        scheduleLookAround(every: 2.5...6)
        repeatRandomly(every: 7...15) { [weak self] in self?.play() }
    }

    /// Bimo plays with the Apple logo.
    private func play() {
        guard !isPlaying, !isDragging else { return }
        switch Int.random(in: 0..<6) {
        case 0: peekAtLogo()
        case 1: tapLogo()
        case 2: spin()
        case 3: waveOneHand()
        case 4: wiggleLogo()
        default: flash(.happy, for: 1.6)
        }
    }

    private func runSleeping() {
        swing(amplitude: 0.025, period: 5.5)
        breathe(depth: 1.04, period: 5)
        rig.headPivot.runAction(ease(.rotateTo(x: 0.15, y: 0, z: 0.16, duration: 1.4)), forKey: Self.stateKey)
        for leg in [rig.leftLeg, rig.rightLeg] {
            leg.runAction(ease(.rotateTo(x: 0.15, y: 0, z: 0, duration: 1.2)), forKey: Self.stateKey)
        }
        rig.antennaTip.runAction(.fadeOpacity(to: 0.3, duration: 1.5), forKey: Self.stateKey)
        repeatEvery(1.9, initialDelay: 1.0) { [weak self] in
            guard let self else { return }
            SceneEffects.floatZ(in: self.rig.effects, from: SCNVector3(0.5, -0.55, 0.5))
        }
    }

    private func runFocused() {
        swing(amplitude: 0.02, period: 4)
        breathe(depth: 1.015, period: 3)
        // Small encouragements: a determined nod or a quick kick now and then.
        repeatRandomly(every: 9...16) { [weak self] in
            guard let self else { return }
            if Bool.random() {
                self.rig.headPivot.runAction(.sequence([ease(.rotateTo(x: 0.2, y: 0, z: 0, duration: 0.18)),
                                                        ease(.rotateTo(x: 0, y: 0, z: 0, duration: 0.25))]),
                                             forKey: Self.playKey)
            } else {
                self.kick(times: 1)
            }
            self.look(at: self.workDirection, duration: 0.4)
        }
        repeatRandomly(every: 6...12) { [weak self] in
            guard let self, Date() > self.gazeFollowUntil else { return }
            self.look(at: CGPoint(x: CGFloat.random(in: -0.3...0.3), y: 0.2), duration: 0.3)
            self.after(0.9) { [weak self] in
                guard let self, self.state == .focused else { return }
                self.look(at: self.workDirection, duration: 0.35)
            }
        }
    }

    private func runCelebrating() {
        look(at: .zero, duration: 0.2)
        swing(amplitude: 0.3, period: 0.9)
        dangleLegs(amount: 0.6, period: 0.5)
        rig.headLook.runAction(.repeatForever(.sequence([.wait(duration: 0.6),
                                                         ease(.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 0.6)),
                                                         .wait(duration: 0.6)])), forKey: Self.playKey)
        rig.torso.runAction(.repeatForever(.sequence([
            ease(.moveBy(x: 0, y: 0.12, z: 0, duration: 0.18), mode: .easeOut),
            ease(.moveBy(x: 0, y: -0.12, z: 0, duration: 0.18), mode: .easeIn),
        ])), forKey: Self.stateKey)
        SceneEffects.confettiBurst(in: rig.effects, at: logoPoint)
        SceneEffects.sparkle(in: rig.effects, at: logoPoint, color: rig.palette.accent)
        repeatEvery(1.6, initialDelay: 1.6) { [weak self] in
            guard let self else { return }
            SceneEffects.confettiBurst(in: self.rig.effects, at: self.logoPoint)
        }
    }

    private func runBreak() {
        holdMug(animated: true)
        swing(amplitude: 0.03, period: 4.5)
        breathe(depth: 1.02, period: 4)
        rig.mug.runAction(.sequence([.wait(duration: 0.4), .fadeIn(duration: 0.3)]), forKey: Self.stateKey)
        repeatRandomly(every: 4.5...7.5) { [weak self] in self?.sip() }
    }

    /// Hang by the left hand, hold a coffee out with the right.
    private func holdMug(animated: Bool) {
        let d = animated ? 0.5 : 0
        rig.rightArm.runAction(ease(.rotateTo(x: 0, y: 0, z: -2.1, duration: d)), forKey: Self.stateKey)
        rig.mug.eulerAngles = SCNVector3(0, 0, 2.1)
        rig.root.runAction(ease(.rotateTo(x: 0, y: 0, z: -0.1, duration: d)), forKey: Self.stateKey)
        rig.leftLeg.runAction(ease(.rotateTo(x: -0.5, y: 0, z: 0.2, duration: d)), forKey: Self.stateKey)
        rig.rightLeg.runAction(ease(.rotateTo(x: -0.3, y: 0, z: -0.15, duration: d)), forKey: Self.stateKey)
        if !animated { rig.mug.opacity = 1 }
    }

    private func sip() {
        guard state == .onBreak else { return }
        let raise = ease(.rotateTo(x: 0, y: 0, z: -1.45, duration: 0.6))
        let lower = ease(.rotateTo(x: 0, y: 0, z: -2.1, duration: 0.6))
        rig.rightArm.runAction(.sequence([raise, .wait(duration: 0.9), lower]), forKey: Self.stateKey)
        rig.mug.runAction(.sequence([ease(.rotateTo(x: 0, y: 0, z: 2.0, duration: 0.6)), .wait(duration: 0.9),
                                     ease(.rotateTo(x: 0, y: 0, z: 2.1, duration: 0.6))]), forKey: "sip")
        look(at: CGPoint(x: 0.7, y: 0.1), duration: 0.5)
        after(0.5) { [weak self] in self?.flash(.happy, for: 1.2) }
        after(1.8) { [weak self] in self?.look(at: CGPoint(x: 0.1, y: 0), duration: 0.5) }
    }

    private func runCurious() {
        let side: CGFloat = Bool.random() ? 1 : -1
        look(at: CGPoint(x: 0.7 * side, y: -0.1), duration: 0.25)
        rig.headPivot.runAction(.sequence([
            ease(.rotateTo(x: 0, y: 0, z: -0.3 * side, duration: 0.35)),
            .wait(duration: 0.9),
            ease(.rotateTo(x: 0, y: 0, z: 0.2 * side, duration: 0.45)),
        ]), forKey: Self.stateKey)
        swing(amplitude: 0.05, period: 2.2)
        after(1.1) { [weak self] in self?.look(at: CGPoint(x: -0.3 * side, y: 0), duration: 0.3) }
    }

    private func runEncouraging() {
        rig.blush.runAction(.fadeIn(duration: 0.2))
        waveOneHand()
        rig.torso.runAction(.repeatForever(.sequence([
            ease(.moveBy(x: 0, y: 0.06, z: 0, duration: 0.25)), ease(.moveBy(x: 0, y: -0.06, z: 0, duration: 0.25)),
        ])), forKey: Self.stateKey)
        repeatEvery(0.5, initialDelay: 0.1) { [weak self] in
            guard let self else { return }
            SceneEffects.floatHeart(in: self.rig.effects, from: SCNVector3(0.1, -0.9, 0.6))
        }
        after(1.4) { [weak self] in self?.flash(.love, for: 1.2) }
    }

    // MARK: Play routines

    /// Pull-up to peek at the logo.
    private func peekAtLogo() {
        guard animationsEnabled else { return }
        isPlaying = true
        let up: CGFloat = 0.24
        let shoulder = RobotRig.shoulder
        let raisedAngle = atan2(shoulder.x - RobotRig.handSpread, -(shoulder.y + up))
        let raisedScale = hypot(shoulder.x - RobotRig.handSpread, shoulder.y + up) / RobotRig.armLength
        rig.torso.runAction(.sequence([ease(.moveBy(x: 0, y: up, z: 0, duration: 0.45)), .wait(duration: 1.2),
                                       ease(.moveBy(x: 0, y: -up, z: 0, duration: 0.45))]), forKey: Self.playKey)
        for (arm, side) in [(rig.leftArm, CGFloat(-1)), (rig.rightArm, 1)] {
            arm.runAction(.sequence([
                ease(.group([.rotateTo(x: 0, y: 0, z: raisedAngle * side, duration: 0.45),
                             .customScale(x: 1, y: raisedScale, duration: 0.45)])),
                .wait(duration: 1.2),
                ease(.group([.rotateTo(x: 0, y: 0, z: grip * side, duration: 0.45),
                             .customScale(x: 1, y: 1, duration: 0.45)])),
            ]), forKey: Self.playKey)
        }
        look(at: CGPoint(x: 0, y: 1), duration: 0.4)
        after(0.5) { [weak self] in self?.flash(.happy, for: 1.0) }
        after(2.1) { [weak self] in
            self?.look(at: .zero, duration: 0.4)
            self?.isPlaying = false
        }
    }

    /// Let go with one hand and boop the logo. Sparkles!
    private func tapLogo() {
        guard animationsEnabled, !isPlaying else { return }
        isPlaying = true
        let arm = rig.rightArm
        let reach = grip + 0.25
        arm.runAction(.sequence([
            ease(.rotateTo(x: 0, y: 0, z: -0.6, duration: 0.25)),
            ease(.rotateTo(x: 0, y: 0, z: reach, duration: 0.18), mode: .easeIn),
            ease(.rotateTo(x: 0, y: 0, z: -0.3, duration: 0.2), mode: .easeOut),
            ease(.rotateTo(x: 0, y: 0, z: reach, duration: 0.18), mode: .easeIn),
            ease(.rotateTo(x: 0, y: 0, z: grip, duration: 0.3)),
        ]), forKey: Self.playKey)
        look(at: CGPoint(x: 0, y: 1), duration: 0.3)
        for delay in [0.43, 0.81] {
            after(delay) { [weak self] in
                guard let self else { return }
                SceneEffects.sparkle(in: self.rig.effects, at: self.logoPoint, color: self.rig.palette.accent)
            }
        }
        after(0.9) { [weak self] in self?.flash(.happy, for: 1.2) }
        after(1.3) { [weak self] in
            self?.look(at: .zero, duration: 0.4)
            self?.isPlaying = false
        }
    }

    private func spin() {
        guard animationsEnabled else { return }
        rig.headLook.runAction(ease(.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 0.8)), forKey: Self.playKey)
        kick(times: 2)
        after(0.8) { [weak self] in self?.flash(.happy, for: 1.0) }
    }

    /// Hang by one hand and wave.
    private func waveOneHand() {
        guard animationsEnabled else { return }
        rig.root.runAction(.sequence([ease(.rotateTo(x: 0, y: 0, z: -0.1, duration: 0.3)), .wait(duration: 1.6),
                                      ease(.rotateTo(x: 0, y: 0, z: 0, duration: 0.4))]), forKey: Self.playKey)
        var steps: [SCNAction] = [ease(.rotateTo(x: 0, y: 0, z: -0.9, duration: 0.3))]
        for _ in 0..<3 {
            steps.append(ease(.rotateTo(x: 0, y: 0, z: -1.4, duration: 0.18)))
            steps.append(ease(.rotateTo(x: 0, y: 0, z: -0.9, duration: 0.18)))
        }
        steps.append(ease(.rotateTo(x: 0, y: 0, z: grip, duration: 0.35)))
        rig.rightArm.runAction(.sequence(steps), forKey: Self.playKey)
    }

    /// Shake the logo like a jungle gym.
    private func wiggleLogo() {
        guard animationsEnabled else { return }
        var steps: [SCNAction] = []
        for _ in 0..<4 {
            steps.append(ease(.rotateTo(x: 0, y: 0, z: 0.14, duration: 0.09)))
            steps.append(ease(.rotateTo(x: 0, y: 0, z: -0.14, duration: 0.09)))
        }
        steps.append(ease(.rotateTo(x: 0, y: 0, z: 0, duration: 0.15)))
        rig.root.runAction(.sequence(steps), forKey: Self.playKey)
        SceneEffects.sparkle(in: rig.effects, at: logoPoint, color: rig.palette.accent)
        flash(.wink, for: 1.0)
    }

    // MARK: Building blocks

    private func swing(amplitude: CGFloat, period: TimeInterval) {
        let loop = SCNAction.repeatForever(.sequence([
            ease(.rotateTo(x: 0, y: 0, z: amplitude, duration: period / 2)),
            ease(.rotateTo(x: 0, y: 0, z: -amplitude, duration: period / 2)),
        ]))
        rig.root.runAction(.sequence([.wait(duration: 0.35), loop]), forKey: Self.stateKey)
    }

    private func breathe(depth: CGFloat, period: TimeInterval) {
        let loop = SCNAction.repeatForever(.sequence([ease(.scale(to: depth, duration: period / 2)),
                                                      ease(.scale(to: 1, duration: period / 2))]))
        rig.headPivot.runAction(.sequence([.wait(duration: 0.35), loop]), forKey: Self.stateKey)
    }

    private func dangleLegs(amount: CGFloat, period: TimeInterval) {
        for (leg, phase) in [(rig.leftLeg, 0.0), (rig.rightLeg, period / 2)] {
            let loop = SCNAction.repeatForever(.sequence([
                ease(.rotateTo(x: -amount, y: 0, z: 0, duration: period / 2)),
                ease(.rotateTo(x: amount * 0.5, y: 0, z: 0, duration: period / 2)),
            ]))
            leg.runAction(.sequence([.wait(duration: 0.35 + phase), loop]), forKey: Self.stateKey)
        }
    }

    private func kick(times: Int) {
        guard animationsEnabled else { return }
        for (leg, delay) in [(rig.leftLeg, 0.0), (rig.rightLeg, 0.12)] {
            var steps: [SCNAction] = [.wait(duration: delay)]
            for _ in 0..<times {
                steps.append(ease(.rotateTo(x: -0.8, y: 0, z: 0, duration: 0.14)))
                steps.append(ease(.rotateTo(x: 0.2, y: 0, z: 0, duration: 0.14)))
            }
            steps.append(ease(.rotateTo(x: 0, y: 0, z: 0, duration: 0.15)))
            leg.runAction(.sequence(steps), forKey: Self.playKey)
        }
    }

    private func pulseAntenna(low: CGFloat, period: TimeInterval) {
        rig.antennaTip.runAction(.repeatForever(.sequence([.fadeOpacity(to: low, duration: period / 2),
                                                           .fadeOpacity(to: 1, duration: period / 2)])),
                                 forKey: Self.stateKey)
    }

    // MARK: Face

    private func setExpression(_ new: Expression) {
        guard new != expression || rig.leftEye.geometry == nil else { return }
        expression = new
        let s = RobotRig.eyeScale
        rig.leftEye.geometry = rig.eyeGeometry(new.leftEye)
        rig.rightEye.geometry = rig.eyeGeometry(new.rightEye)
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
            if Int.random(in: 0..<5) == 0 { steps += [.wait(duration: 0.08), close, open] }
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
        rig.eyesLook.position = SCNVector3(x * 0.07, 0.1 + y * 0.05, 0.66)
        let yaw = rig.headLook.eulerAngles.y
        // Keep any completed spins (multiples of 2π) so the body does not unwind.
        let turns = (yaw / (.pi * 2)).rounded() * .pi * 2
        rig.headLook.eulerAngles = SCNVector3(-y * 0.2, turns + x * 0.35, 0)
        SCNTransaction.commit()
    }

    private func scheduleLookAround(every range: ClosedRange<TimeInterval>) {
        repeatRandomly(every: range) { [weak self] in
            guard let self, Date() > self.gazeFollowUntil, !self.isPlaying else { return }
            let target = Int.random(in: 0..<4) == 0
                ? CGPoint.zero
                : CGPoint(x: CGFloat.random(in: -0.8...0.8), y: CGFloat.random(in: -0.4...0.6))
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
        return SCNAction.customAction(duration: duration) { node, elapsed in
            let from = start.scale ?? node.scale
            if start.scale == nil { start.scale = from }
            let t = duration > 0 ? min(1, elapsed / CGFloat(duration)) : 1
            node.scale = SCNVector3(from.x + (x - from.x) * t, from.y + (y - from.y) * t, from.z)
            if t >= 1 { start.scale = nil }
        }
    }
}
