import AppKit
import SceneKit

/// Drives Bimo on the menu bar: walking and running along it, playing, and acting out each
/// `BuddyState`. Clicks never land on Bimo. When the cursor rests on him he stops and says hi.
///
/// Motion is SceneKit actions. Choices (what to do next, when to blink) come from timers at
/// irregular intervals, and from `WanderPlanner`, so he never repeats a fixed loop.
final class RobotAnimator {
    let rig: RobotRig
    private(set) var state: BuddyState = .idle
    private(set) var expression: Expression = .neutral

    /// When false, Bimo stays put: no walking, no effects. Blinks and expressions remain.
    var animationsEnabled = true {
        didSet { if oldValue != animationsEnabled { enter(state, force: true) } }
    }
    /// Where Bimo can walk, in scene units. Set by the window controller.
    var planner = WanderPlanner(segments: [0.5...10])
    /// Scene-unit x of the spot next to the focus timer in the menu bar, if known.
    var focusSpotX: (() -> CGFloat?)?
    /// Ground height in scene units.
    var groundY: CGFloat = 0.08 { didSet { rig.root.position.y = groundY } }
    /// Size multiplier for effects so they stay visible at Bimo's tiny size.
    var effectSize: CGFloat = 2.5

    /// Bimo's current x in scene units.
    var currentX: CGFloat { rig.root.presentation.position.x }

    private var baseExpression: Expression = .neutral
    private var expressionRestore: Timer?
    private var stateTimers: [Timer] = []
    private var blinkTimer: Timer?
    private var gazeFollowUntil = Date.distantPast
    private(set) var isHovered = false
    private var isPaused = false
    private var token = 0                      // invalidates stale activity completions
    private var previousActivity: WanderActivity?
    private var rng = SystemRandomNumberGenerator()

    private static let stateKey = "state"
    private static let gaitKey = "gait"
    private static let moveKey = "move"
    private let walkSpeed: CGFloat = 2.6      // scene units per second (~35 pt/s at size 1)
    private let runSpeed: CGFloat = 7

    private var rest: CGFloat { RobotRig.restArmAngle }
    private var torsoY: CGFloat { RobotRig.standTorsoY }

    init(rig: RobotRig) {
        self.rig = rig
        scheduleBlink()
    }

    // MARK: Public API

    func start() { enter(state, force: true) }

    func apply(_ newState: BuddyState) { enter(newState, force: false) }

    func flash(_ expression: Expression, for duration: TimeInterval) {
        setExpression(expression)
        expressionRestore?.invalidate()
        expressionRestore = after(duration) { [weak self] in
            guard let self else { return }
            self.setExpression(self.baseExpression)
        }
    }

    /// Point the eyes toward a normalised direction (-1...1, y up).
    func follow(_ point: CGPoint) {
        guard state != .sleeping else { return }
        gazeFollowUntil = Date().addingTimeInterval(1.0)
        look(at: point, duration: 0.2)
    }

    /// The cursor is resting on Bimo: he stops whatever he is doing, looks up and says hi.
    func hoverBegan() {
        guard !isHovered, !isPaused else { return }
        isHovered = true
        if state == .sleeping {
            flash(.surprised, for: 0.6)
            return
        }
        guard state == .idle else {
            flash(.happy, for: 1.2)
            return
        }
        cancelActivity()
        returnToRest(duration: 0.2, keepMug: false)
        breathe(depth: 1.02, period: 3)
        look(at: CGPoint(x: 0, y: 0.8), duration: 0.2)
        setExpression(.happy)
        expressionRestore?.invalidate()
        rig.blush.runAction(.fadeIn(duration: 0.2), forKey: "blush")
        hop(height: 0.18)
        after(0.35) { [weak self] in
            guard let self, self.isHovered else { return }
            self.wave(times: 2, keepFace: true)
        }
        // Little happy bounces while the cursor stays.
        repeatEvery(1.6, initialDelay: 1.8) { [weak self] in
            guard let self, self.isHovered else { return }
            if Bool.random() { self.hop(height: 0.12) } else { self.flash(.love, for: 0.9) }
        }
    }

    /// The cursor moved off Bimo: back to what he was doing.
    func hoverEnded() {
        guard isHovered else { return }
        isHovered = false
        guard state == .idle, !isPaused else { return }
        enter(.idle, force: true)
    }

    func pause() {
        isPaused = true
        cancelActivity()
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

    /// Moves Bimo onto the nearest walkable spot (after a screen change).
    func snapToStage() {
        rig.root.removeAction(forKey: Self.moveKey)
        rig.root.position = SCNVector3(planner.clamp(rig.root.position.x), groundY, 0)
    }

    // MARK: States

    private func enter(_ newState: BuddyState, force: Bool, travel: Bool = true) {
        guard force || newState != state else { return }
        state = newState
        cancelActivity()
        guard !isPaused else { return }

        baseExpression = expression(for: newState)
        setExpression(baseExpression)
        expressionRestore?.invalidate()
        returnToRest(duration: 0.3, keepMug: newState == .onBreak)

        guard animationsEnabled else {
            if newState == .onBreak || newState == .sleeping { sitDown(animated: false) }
            if newState == .onBreak { holdMug(animated: false) }
            if newState == .sleeping { rig.antennaTip.opacity = 0.35 }
            return
        }

        switch newState {
        case .idle:
            if isHovered { isHovered = false; hoverBegan(); return }
            breathe(depth: 1.02, period: 3)
            pulseAntenna()
            scheduleNextActivity(after: 0.6...1.5)
        case .sleeping: runSleeping()
        case .focused: runFocused(travel: travel)
        case .celebrating: runCelebrating()
        case .onBreak: runBreak()
        case .curious: runCurious()
        case .encouraging: runEncouraging()
        case .working: runFocused(travel: false)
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
        case .working: .determined
        }
    }

    private func cancelActivity() {
        token += 1
        stateTimers.forEach { $0.invalidate() }
        stateTimers.removeAll()
        rig.root.removeAction(forKey: Self.moveKey)
        stopGait()
    }

    private func returnToRest(duration d: TimeInterval, keepMug: Bool) {
        for node in [rig.root, rig.torso, rig.headPivot, rig.leftArm, rig.rightArm, rig.leftLeg, rig.rightLeg,
                     rig.antennaTip] {
            node.removeAction(forKey: Self.stateKey)
        }
        rig.root.runAction(ease(.rotateTo(x: 0, y: 0, z: 0, duration: d, usesShortestUnitArc: true)),
                           forKey: Self.stateKey)
        rig.root.position.y = groundY
        rig.torso.runAction(ease(.group([.move(to: SCNVector3(0, torsoY, 0), duration: d),
                                         .rotateTo(x: 0, y: 0, z: 0, duration: d)])), forKey: Self.stateKey)
        rig.headPivot.runAction(ease(.group([.rotateTo(x: 0, y: 0, z: 0, duration: d), .scale(to: 1, duration: d)])),
                                forKey: Self.stateKey)
        restArms(duration: d)
        rig.leftLeg.runAction(ease(.rotateTo(x: 0, y: 0, z: 0, duration: d)), forKey: Self.stateKey)
        rig.rightLeg.runAction(ease(.rotateTo(x: 0, y: 0, z: 0, duration: d)), forKey: Self.stateKey)
        rig.antennaTip.runAction(.fadeOpacity(to: 1, duration: d), forKey: Self.stateKey)
        if !keepMug { rig.mug.runAction(.fadeOut(duration: 0.2), forKey: Self.stateKey) }
        rig.blush.runAction(.fadeOpacity(to: baseExpression.showsBlush ? 1 : 0, duration: 0.3))
    }

    private func restArms(duration d: TimeInterval) {
        for (arm, side) in [(rig.leftArm, CGFloat(-1)), (rig.rightArm, 1)] {
            arm.runAction(ease(.rotateTo(x: 0, y: 0, z: rest * side, duration: d)), forKey: Self.stateKey)
        }
    }

    // MARK: Idle wandering

    private func scheduleNextActivity(after range: ClosedRange<TimeInterval>) {
        let current = token
        let timer = after(TimeInterval.random(in: range)) { [weak self] in
            guard let self, self.token == current, self.state == .idle, !self.isPaused, !self.isHovered else { return }
            let activity = self.planner.next(from: self.rig.root.position.x, previous: self.previousActivity,
                                             using: &self.rng)
            self.previousActivity = activity
            self.perform(activity) { [weak self] in
                guard let self, self.token == current else { return }
                self.scheduleNextActivity(after: 0.4...2.6)
            }
        }
        stateTimers.append(timer)
    }

    private func perform(_ activity: WanderActivity, then done: @escaping @MainActor () -> Void) {
        switch activity {
        case .walk(let x): move(to: x, speed: walkSpeed, running: false, then: done)
        case .run(let x):
            flash(.happy, for: 1.0)
            move(to: x, speed: runSpeed, running: true, then: done)
        case .lookAround: lookAround(then: done)
        case .hop: hop(height: 0.3); finish(after: 0.6, done)
        case .wave: wave(times: 3); finish(after: 1.6, done)
        case .spin: spin(); finish(after: 1.0, done)
        case .dance: dance(then: done)
        case .sit(let seconds): sitAWhile(seconds, then: done)
        case .stretch: stretch(); finish(after: 1.9, done)
        case .kickBall(let x): kickBall(to: x, then: done)
        }
    }

    private func finish(after delay: TimeInterval, _ done: @escaping @MainActor () -> Void) {
        let current = token
        stateTimers.append(after(delay) { [weak self] in
            guard let self, self.token == current else { return }
            done()
        })
    }

    // MARK: Locomotion

    private func move(to target: CGFloat, speed: CGFloat, running: Bool,
                      then done: @escaping @MainActor () -> Void) {
        let x = rig.root.position.x
        let distance = abs(target - x)
        guard distance > 0.2, animationsEnabled else { done(); return }
        let direction: CGFloat = target > x ? 1 : -1
        let duration = Double(distance / speed)
        rig.root.runAction(ease(.rotateTo(x: 0, y: 0.95 * direction, z: 0, duration: 0.15)), forKey: Self.stateKey)
        rig.root.runAction(.moveBy(x: target - x, y: 0, z: 0, duration: duration), forKey: Self.moveKey)
        startGait(running: running)
        let current = token
        stateTimers.append(after(duration + 0.05) { [weak self] in
            guard let self, self.token == current else { return }
            self.stopGait()
            self.rig.root.runAction(ease(.rotateTo(x: 0, y: 0, z: 0, duration: 0.2)), forKey: Self.stateKey)
            done()
        })
    }

    private func startGait(running: Bool) {
        let period = running ? 0.22 : 0.36
        let swingAmount: CGFloat = running ? 0.85 : 0.55
        let half = period / 2
        for (leg, sign) in [(rig.leftLeg, CGFloat(1)), (rig.rightLeg, -1)] {
            leg.runAction(.repeatForever(.sequence([
                ease(.rotateTo(x: swingAmount * sign, y: 0, z: 0, duration: half)),
                ease(.rotateTo(x: -swingAmount * sign, y: 0, z: 0, duration: half)),
            ])), forKey: Self.gaitKey)
        }
        for (arm, side, sign) in [(rig.leftArm, CGFloat(-1), CGFloat(-1)), (rig.rightArm, 1, 1)] {
            arm.runAction(.repeatForever(.sequence([
                ease(.rotateTo(x: 0.6 * sign, y: 0, z: rest * side, duration: half)),
                ease(.rotateTo(x: -0.6 * sign, y: 0, z: rest * side, duration: half)),
            ])), forKey: Self.gaitKey)
        }
        let bob: CGFloat = running ? 0.12 : 0.07
        rig.torso.runAction(.repeatForever(.sequence([
            ease(.move(to: SCNVector3(0, torsoY + bob, 0), duration: half / 2), mode: .easeOut),
            ease(.move(to: SCNVector3(0, torsoY, 0), duration: half / 2), mode: .easeIn),
        ])), forKey: Self.gaitKey)
    }

    private func stopGait() {
        for node in [rig.leftLeg, rig.rightLeg, rig.leftArm, rig.rightArm, rig.torso] {
            node.removeAction(forKey: Self.gaitKey)
        }
        rig.leftLeg.runAction(ease(.rotateTo(x: 0, y: 0, z: 0, duration: 0.15)), forKey: Self.stateKey)
        rig.rightLeg.runAction(ease(.rotateTo(x: 0, y: 0, z: 0, duration: 0.15)), forKey: Self.stateKey)
        rig.torso.runAction(ease(.move(to: SCNVector3(0, torsoY, 0), duration: 0.15)), forKey: Self.stateKey)
        restArms(duration: 0.15)
    }

    // MARK: Activities

    private func lookAround(then done: @escaping @MainActor () -> Void) {
        let side: CGFloat = Bool.random() ? 1 : -1
        look(at: CGPoint(x: 0.9 * side, y: 0), duration: 0.3)
        after(0.8) { [weak self] in self?.look(at: CGPoint(x: -0.9 * side, y: 0.2), duration: 0.4) }
        after(1.7) { [weak self] in self?.look(at: .zero, duration: 0.3) }
        finish(after: 2.2, done)
    }

    private func hop(height: CGFloat) {
        guard animationsEnabled else { return }
        rig.root.runAction(.sequence([ease(.moveBy(x: 0, y: height, z: 0, duration: 0.16), mode: .easeOut),
                                      ease(.moveBy(x: 0, y: -height, z: 0, duration: 0.16), mode: .easeIn)]),
                           forKey: "hop")
        for leg in [rig.leftLeg, rig.rightLeg] {
            leg.runAction(.sequence([ease(.rotateTo(x: -0.5, y: 0, z: 0, duration: 0.12)),
                                     ease(.rotateTo(x: 0, y: 0, z: 0, duration: 0.2))]), forKey: "hop")
        }
    }

    private func wave(times: Int, keepFace: Bool = false) {
        guard animationsEnabled else { return }
        if !keepFace {
            look(at: CGPoint(x: 0, y: -0.3), duration: 0.2)
            flash(.happy, for: 1.4)
        }
        var steps: [SCNAction] = [ease(.rotateTo(x: 0, y: 0, z: -0.7, duration: 0.2))]
        for _ in 0..<times {
            steps.append(ease(.rotateTo(x: 0, y: 0, z: -0.3, duration: 0.15)))
            steps.append(ease(.rotateTo(x: 0, y: 0, z: -0.8, duration: 0.15)))
        }
        steps.append(ease(.rotateTo(x: 0, y: 0, z: rest, duration: 0.25)))
        rig.rightArm.runAction(.sequence(steps), forKey: Self.stateKey)
    }

    private func spin() {
        rig.root.runAction(ease(.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 0.7)), forKey: Self.stateKey)
        hop(height: 0.25)
        after(0.7) { [weak self] in self?.flash(.happy, for: 0.9) }
    }

    private func dance(then done: @escaping @MainActor () -> Void) {
        flash(.happy, for: 2.6)
        let beat = 0.3
        rig.torso.runAction(.repeat(.sequence([ease(.rotateTo(x: 0, y: 0, z: 0.22, duration: beat)),
                                               ease(.rotateTo(x: 0, y: 0, z: -0.22, duration: beat))]), count: 4),
                            forKey: Self.stateKey)
        for (arm, side, delay) in [(rig.leftArm, CGFloat(-1), 0.0), (rig.rightArm, 1, beat)] {
            arm.runAction(.sequence([.wait(duration: delay), .repeat(.sequence([
                ease(.rotateTo(x: 0, y: 0, z: 0.4 * -side, duration: beat)),
                ease(.rotateTo(x: 0, y: 0, z: rest * side, duration: beat)),
            ]), count: 2)]), forKey: Self.stateKey)
        }
        for i in 0..<4 { after(Double(i) * beat * 2) { [weak self] in self?.hop(height: 0.15) } }
        finish(after: beat * 8 + 0.2) { [weak self] in
            self?.returnToRest(duration: 0.2, keepMug: false)
            self?.breathe(depth: 1.02, period: 3)
            done()
        }
    }

    private func sitAWhile(_ seconds: Double, then done: @escaping @MainActor () -> Void) {
        sitDown(animated: true)
        flash(.relaxed, for: seconds)
        finish(after: seconds) { [weak self] in
            self?.standUp()
            self?.finish(after: 0.4, done)
        }
    }

    private func stretch() {
        flash(.relaxed, for: 1.6)
        for (arm, side) in [(rig.leftArm, CGFloat(-1)), (rig.rightArm, 1)] {
            arm.runAction(.sequence([ease(.rotateTo(x: 0, y: 0, z: -0.2 * side, duration: 0.45)), .wait(duration: 0.7),
                                     ease(.rotateTo(x: 0, y: 0, z: rest * side, duration: 0.45))]),
                          forKey: Self.stateKey)
        }
        rig.torso.runAction(.sequence([ease(.scale(to: 1.07, duration: 0.45)), .wait(duration: 0.7),
                                       ease(.scale(to: 1, duration: 0.45))]), forKey: Self.stateKey)
    }

    /// Kick a little glowing ball along the bar and chase it.
    private func kickBall(to target: CGFloat, then done: @escaping @MainActor () -> Void) {
        let x = rig.root.position.x
        let direction: CGFloat = target >= x ? 1 : -1
        let radius: CGFloat = 0.2
        let ball = SCNNode(geometry: SCNSphere(radius: radius))
        ball.geometry?.materials = [RobotMaterials.glow(rig.palette.accent, intensity: 1.2)]
        ball.position = SCNVector3(x + direction * 0.75, groundY + radius, 0.4)
        ball.opacity = 0
        rig.effects.addChildNode(ball)
        ball.runAction(.fadeIn(duration: 0.2))

        // Wind up and kick.
        rig.root.runAction(ease(.rotateTo(x: 0, y: 0.95 * direction, z: 0, duration: 0.15)), forKey: Self.stateKey)
        look(at: CGPoint(x: direction, y: -0.3), duration: 0.2)
        let kickLeg = direction > 0 ? rig.rightLeg : rig.leftLeg
        kickLeg.runAction(.sequence([.wait(duration: 0.25), ease(.rotateTo(x: 0.5, y: 0, z: 0, duration: 0.12)),
                                     ease(.rotateTo(x: -0.9, y: 0, z: 0, duration: 0.08)),
                                     ease(.rotateTo(x: 0, y: 0, z: 0, duration: 0.2))]), forKey: Self.stateKey)

        // The ball bounces along, then Bimo chases it.
        let distance = abs(target - ball.position.x)
        let travel = 0.9 + Double(distance) * 0.06
        let bounces = 3
        var hops: [SCNAction] = []
        for i in 0..<bounces {
            let h = 0.5 / CGFloat(i + 1)
            let d = travel / Double(bounces) / 2
            hops.append(ease(.moveBy(x: 0, y: h, z: 0, duration: d), mode: .easeOut))
            hops.append(ease(.moveBy(x: 0, y: -h, z: 0, duration: d), mode: .easeIn))
        }
        ball.runAction(.sequence([
            .wait(duration: 0.45),
            .group([ease(.moveBy(x: target - ball.position.x, y: 0, z: 0, duration: travel), mode: .easeOut),
                    .sequence(hops),
                    .rotateBy(x: 0, y: 0, z: -direction * distance / radius * 0.5, duration: travel)]),
            .wait(duration: 1.2),
            .fadeOut(duration: 0.3),
            .removeFromParentNode(),
        ]))
        after(0.45) { [weak self] in self?.flash(.happy, for: 1.2) }
        let current = token
        stateTimers.append(after(0.6) { [weak self] in
            guard let self, self.token == current else { ball.removeFromParentNode(); return }
            self.move(to: self.planner.clamp(target - direction * 0.9), speed: self.runSpeed * 0.8, running: true) {
                [weak self] in
                guard let self else { return }
                self.hop(height: 0.2)
                self.finish(after: 0.5, done)
            }
        })
    }

    // MARK: Other states

    private func runSleeping() {
        look(at: .zero, duration: 0.8)
        sitDown(animated: true)
        breathe(depth: 1.04, period: 5)
        rig.headPivot.runAction(ease(.rotateTo(x: 0.25, y: 0, z: 0.18, duration: 1.4)), forKey: Self.stateKey)
        rig.antennaTip.runAction(.fadeOpacity(to: 0.3, duration: 1.5), forKey: Self.stateKey)
        repeatEvery(2.2, initialDelay: 1.0) { [weak self] in
            guard let self else { return }
            let p = self.rig.root.position
            SceneEffects.floatZ(in: self.rig.effects, from: SCNVector3(p.x + 0.7, p.y + 1.2, 0.5),
                                size: self.effectSize * 0.8)
        }
    }

    private func runFocused(travel: Bool) {
        let settle: @MainActor () -> Void = { [weak self] in
            guard let self, self.state == .focused else { return }
            self.look(at: CGPoint(x: 0, y: -0.4), duration: 0.4)
            self.breathe(depth: 1.015, period: 3)
            self.repeatRandomly(every: 9...16) { [weak self] in
                guard let self else { return }
                self.rig.headPivot.runAction(.sequence([ease(.rotateTo(x: 0.25, y: 0, z: 0, duration: 0.18)),
                                                        ease(.rotateTo(x: 0, y: 0, z: 0, duration: 0.25))]),
                                             forKey: Self.stateKey)
            }
        }
        if travel, let spot = focusSpotX?() {
            move(to: planner.clamp(spot), speed: walkSpeed * 1.5, running: false, then: settle)
        } else {
            settle()
        }
    }

    private func runCelebrating() {
        look(at: .zero, duration: 0.2)
        var count = 0
        repeatEvery(0.45, initialDelay: 0) { [weak self] in
            guard let self else { return }
            count += 1
            if count % 3 == 0 { self.spin() } else { self.hop(height: 0.32) }
        }
        for (arm, side) in [(rig.leftArm, CGFloat(-1)), (rig.rightArm, 1)] {
            arm.runAction(.repeatForever(.sequence([
                ease(.rotateTo(x: 0, y: 0, z: -0.25 * side, duration: 0.22)),
                ease(.rotateTo(x: 0, y: 0, z: -0.7 * side, duration: 0.22)),
            ])), forKey: Self.stateKey)
        }
        let burst: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            let p = self.rig.root.position
            SceneEffects.confettiBurst(in: self.rig.effects, at: SCNVector3(p.x, p.y + 1.6, 0.3), size: self.effectSize)
        }
        burst()
        repeatEvery(1.6, initialDelay: 1.6, burst)
    }

    private func runBreak() {
        sitDown(animated: true)
        holdMug(animated: true)
        breathe(depth: 1.02, period: 4)
        rig.mug.runAction(.sequence([.wait(duration: 0.4), .fadeIn(duration: 0.3)]), forKey: Self.stateKey)
        repeatRandomly(every: 4.5...7.5) { [weak self] in self?.sip() }
    }

    private func holdMug(animated: Bool) {
        let d = animated ? 0.5 : 0
        rig.rightArm.runAction(ease(.rotateTo(x: 0, y: 0, z: -1.9, duration: d)), forKey: Self.stateKey)
        rig.mug.eulerAngles = SCNVector3(0, 0, 1.9)
        if !animated { rig.mug.opacity = 1 }
    }

    private func sip() {
        guard state == .onBreak else { return }
        rig.rightArm.runAction(.sequence([ease(.rotateTo(x: 0, y: 0, z: -1.3, duration: 0.6)), .wait(duration: 0.9),
                                          ease(.rotateTo(x: 0, y: 0, z: -1.9, duration: 0.6))]),
                               forKey: Self.stateKey)
        rig.mug.runAction(.sequence([ease(.rotateTo(x: 0, y: 0, z: 1.75, duration: 0.6)), .wait(duration: 0.9),
                                     ease(.rotateTo(x: 0, y: 0, z: 1.9, duration: 0.6))]), forKey: "sip")
        look(at: CGPoint(x: 0.8, y: 0.1), duration: 0.5)
        after(0.5) { [weak self] in self?.flash(.happy, for: 1.2) }
        after(1.8) { [weak self] in self?.look(at: .zero, duration: 0.5) }
    }

    private func runCurious() {
        let side: CGFloat = Bool.random() ? 1 : -1
        look(at: CGPoint(x: 0.8 * side, y: 0), duration: 0.25)
        rig.headPivot.runAction(.sequence([ease(.rotateTo(x: 0, y: 0, z: -0.3 * side, duration: 0.3)),
                                           .wait(duration: 0.9),
                                           ease(.rotateTo(x: 0, y: 0, z: 0.2 * side, duration: 0.4))]),
                                forKey: Self.stateKey)
        after(1.1) { [weak self] in self?.look(at: CGPoint(x: -0.4 * side, y: 0), duration: 0.3) }
    }

    private func runEncouraging() {
        wave(times: 3)
        repeatEvery(0.5, initialDelay: 0.1) { [weak self] in
            guard let self else { return }
            let p = self.rig.root.position
            SceneEffects.floatHeart(in: self.rig.effects, from: SCNVector3(p.x, p.y + 1.0, 0.6),
                                    size: self.effectSize)
        }
        repeatEvery(0.5, initialDelay: 0.25) { [weak self] in self?.hop(height: 0.12) }
        after(1.4) { [weak self] in self?.flash(.love, for: 1.2) }
    }

    // MARK: Poses

    private func sitDown(animated: Bool) {
        let d = animated ? 0.4 : 0
        rig.torso.runAction(ease(.move(to: SCNVector3(0, torsoY - 0.3, 0), duration: d)), forKey: Self.stateKey)
        rig.leftLeg.runAction(ease(.rotateTo(x: -1.4, y: 0, z: -0.15, duration: d)), forKey: Self.stateKey)
        rig.rightLeg.runAction(ease(.rotateTo(x: -1.4, y: 0, z: 0.15, duration: d)), forKey: Self.stateKey)
    }

    private func standUp() {
        rig.torso.runAction(ease(.move(to: SCNVector3(0, torsoY, 0), duration: 0.3)), forKey: Self.stateKey)
        rig.leftLeg.runAction(ease(.rotateTo(x: 0, y: 0, z: 0, duration: 0.3)), forKey: Self.stateKey)
        rig.rightLeg.runAction(ease(.rotateTo(x: 0, y: 0, z: 0, duration: 0.3)), forKey: Self.stateKey)
    }

    private func standUpQuickly() {
        rig.torso.removeAction(forKey: Self.stateKey)
        rig.torso.position = SCNVector3(0, torsoY, 0)
        rig.mug.opacity = 0
    }

    private func breathe(depth: CGFloat, period: TimeInterval) {
        rig.headPivot.runAction(.repeatForever(.sequence([ease(.scale(to: depth, duration: period / 2)),
                                                          ease(.scale(to: 1, duration: period / 2))])),
                                forKey: "breathe")
    }

    private func pulseAntenna() {
        rig.antennaTip.runAction(.repeatForever(.sequence([.fadeOpacity(to: 0.6, duration: 1.3),
                                                           .fadeOpacity(to: 1, duration: 1.3)])),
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
        rig.headLook.eulerAngles = SCNVector3(-y * 0.2, x * 0.35, 0)
        SCNTransaction.commit()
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
        let current = token
        func schedule() {
            let timer = after(TimeInterval.random(in: range)) { [weak self] in
                guard let self, self.token == current, !self.isPaused else { return }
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
