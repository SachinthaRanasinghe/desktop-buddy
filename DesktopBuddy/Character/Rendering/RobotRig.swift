import AppKit
import SceneKit

/// Bimo's colour schemes, chosen in Settings.
enum BimoColor: String, CaseIterable, Codable, Identifiable, Sendable {
    case lilac, pearl, peach, sky
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// Colour scheme for Bimo.
struct BimoPalette {
    var shell: NSColor
    var accent: NSColor
    var eyes: NSColor

    static let standard = palette(for: .lilac)

    static func palette(for color: BimoColor) -> BimoPalette {
        let eyes = NSColor(calibratedRed: 0.38, green: 0.95, blue: 1.0, alpha: 1)
        switch color {
        case .lilac:
            return BimoPalette(shell: NSColor(calibratedRed: 0.62, green: 0.56, blue: 1.0, alpha: 1),
                               accent: NSColor(calibratedRed: 1.0, green: 0.55, blue: 0.75, alpha: 1), eyes: eyes)
        case .pearl:
            return BimoPalette(shell: NSColor(calibratedWhite: 0.97, alpha: 1),
                               accent: NSColor(calibratedRed: 0.55, green: 0.5, blue: 1.0, alpha: 1), eyes: eyes)
        case .peach:
            return BimoPalette(shell: NSColor(calibratedRed: 1.0, green: 0.7, blue: 0.55, alpha: 1),
                               accent: NSColor(calibratedRed: 1.0, green: 0.45, blue: 0.4, alpha: 1), eyes: eyes)
        case .sky:
            return BimoPalette(shell: NSColor(calibratedRed: 0.45, green: 0.72, blue: 1.0, alpha: 1),
                               accent: NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.3, alpha: 1), eyes: eyes)
        }
    }
}

/// Bimo: a small round "gumdrop" robot that hangs from the menu bar.
///
/// The scene origin is the grip point (where both hands hold on). Hierarchy:
///
///     root = grip (swings like a pendulum)
///     └─ torso (the hanging body: pull-ups, bounces)
///        ├─ arms (pivots at the shoulders, reaching up to the grip)
///        ├─ legs (dangling stubs)
///        └─ headLook (gaze: turns the round body a little)
///           ├─ shell, face screen, antenna, ear nubs
///           └─ eyesLook → left/right eye, blush
final class RobotRig {
    let scene = SCNScene()
    let root = SCNNode()
    let torso = SCNNode()
    let headPivot = SCNNode()   // kept for state tilts
    let headLook = SCNNode()
    let eyesLook = SCNNode()
    let leftEye = SCNNode()
    let rightEye = SCNNode()
    let leftArm = SCNNode()
    let rightArm = SCNNode()
    let leftLeg = SCNNode()
    let rightLeg = SCNNode()
    let mug = SCNNode()
    let blush = SCNNode()
    let antennaTip = SCNNode()
    let effects = SCNNode()
    let cameraNode = SCNNode()

    // Geometry, in scene units (1 unit is 40 pt at size 1.0).
    static let bodyCenterY: CGFloat = -0.84
    static let shoulder = CGPoint(x: 0.47, y: -0.6)   // relative to grip; mirrored for the left arm
    static let handSpread: CGFloat = 0.2                // hands sit at x = ±handSpread, y = 0
    static var armLength: CGFloat { hypot(shoulder.x - handSpread, shoulder.y) }
    /// Arm angle (around z) that points from the shoulder to the hand on the grip.
    static var gripArmAngle: CGFloat { atan2(shoulder.x - handSpread, -shoulder.y) }
    static let eyeScale: CGFloat = 1.2
    static let restYaw: CGFloat = 0
    static let restArmAngle: CGFloat = gripArmAngle
    /// Bounds of everything that can be drawn, used for camera framing.
    static let pointsPerUnit: CGFloat = 40

    private(set) var palette: BimoPalette
    let ledMaterial: SCNMaterial
    private let shellMaterial: SCNMaterial
    private let accentMaterial: SCNMaterial
    private let accentGlowMaterials: [SCNMaterial]
    private var eyeGeometryCache: [EyeShape: SCNGeometry] = [:]

    init(palette: BimoPalette = .standard) {
        self.palette = palette
        ledMaterial = RobotMaterials.glow(palette.eyes, intensity: 1.4)
        shellMaterial = RobotMaterials.tintedShell(palette.shell)
        accentMaterial = RobotMaterials.glossyColor(palette.accent)
        accentGlowMaterials = [RobotMaterials.glow(palette.accent, intensity: 1.3),
                               RobotMaterials.glow(palette.accent, intensity: 0.9),
                               RobotMaterials.glow(palette.accent, intensity: 1)]
        buildLighting()
        buildBimo()
        scene.rootNode.addChildNode(root)
        scene.rootNode.addChildNode(effects)
    }

    /// Recolours Bimo in place.
    func apply(_ palette: BimoPalette) {
        self.palette = palette
        shellMaterial.diffuse.contents = palette.shell
        accentMaterial.diffuse.contents = palette.accent
        accentMaterial.emission.contents = palette.accent.blended(withFraction: 0.6, of: .black)
        for m in accentGlowMaterials {
            m.diffuse.contents = palette.accent
            m.emission.contents = palette.accent
        }
    }

    func eyeGeometry(_ shape: EyeShape) -> SCNGeometry {
        if let cached = eyeGeometryCache[shape] { return cached }
        let geometry = SCNShape(path: shape.path, extrusionDepth: 0.02)
        geometry.chamferRadius = 0.004
        geometry.materials = [ledMaterial]
        eyeGeometryCache[shape] = geometry
        return geometry
    }

    /// Frames an orthographic camera so the grip lands on `gripPoint` (view points, origin bottom-left).
    func frameCamera(viewSize: CGSize, gripPoint: CGPoint, pointsPerUnit: CGFloat) {
        guard let camera = cameraNode.camera, viewSize.height > 0 else { return }
        let unitsPerPoint = 1 / pointsPerUnit
        camera.orthographicScale = Double(viewSize.height * unitsPerPoint / 2)
        let cx = (viewSize.width / 2 - gripPoint.x) * unitsPerPoint
        let cy = (viewSize.height / 2 - gripPoint.y) * unitsPerPoint
        cameraNode.position = SCNVector3(cx, cy, 10)
    }

    // MARK: Building

    private func buildLighting() {
        scene.lightingEnvironment.contents = RobotMaterials.environmentImage()
        scene.lightingEnvironment.intensity = 0.9
        scene.background.contents = NSColor.clear

        let key = SCNLight()
        key.type = .directional
        key.intensity = 800
        let keyNode = SCNNode()
        keyNode.light = key
        keyNode.eulerAngles = SCNVector3(-0.7, -0.45, 0)
        scene.rootNode.addChildNode(keyNode)

        let rim = SCNLight()
        rim.type = .directional
        rim.intensity = 550
        rim.color = NSColor(calibratedRed: 0.55, green: 0.6, blue: 1.0, alpha: 1)
        let rimNode = SCNNode()
        rimNode.light = rim
        rimNode.eulerAngles = SCNVector3(-0.1, 2.5, 0)
        scene.rootNode.addChildNode(rimNode)

        let fill = SCNLight()
        fill.type = .ambient
        fill.intensity = 140
        fill.color = NSColor(calibratedRed: 0.8, green: 0.75, blue: 1.0, alpha: 1)
        let fillNode = SCNNode()
        fillNode.light = fill
        scene.rootNode.addChildNode(fillNode)

        let camera = SCNCamera()
        camera.usesOrthographicProjection = true
        camera.orthographicScale = 2
        camera.zNear = 1
        camera.zFar = 30
        camera.wantsHDR = true
        camera.bloomIntensity = 0.8
        camera.bloomThreshold = 0.85
        camera.bloomBlurRadius = 4
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, -0.9, 10)
        scene.rootNode.addChildNode(cameraNode)
    }

    private func buildBimo() {
        let shell = shellMaterial
        let accent = accentMaterial
        let joint = RobotMaterials.joint()

        torso.position = SCNVector3(0, 0, 0)
        root.addChildNode(torso)
        headPivot.position = SCNVector3(0, Self.bodyCenterY, 0)
        torso.addChildNode(headPivot)
        headPivot.addChildNode(headLook)

        // Gumdrop body: a soft, slightly squat dome.
        let body = SCNNode(geometry: SCNSphere(radius: 1))
        (body.geometry as? SCNSphere)?.segmentCount = 64
        body.geometry?.materials = [shell]
        body.scale = SCNVector3(0.68, 0.62, 0.6)
        headLook.addChildNode(body)
        // Flatter, wider base so it reads as a gumdrop rather than an egg.
        let base = SCNNode(geometry: SCNSphere(radius: 1))
        (base.geometry as? SCNSphere)?.segmentCount = 64
        base.geometry?.materials = [shell]
        base.scale = SCNVector3(0.66, 0.36, 0.58)
        base.position = SCNVector3(0, -0.22, 0)
        headLook.addChildNode(base)

        // Big glass face screen.
        let face = SCNNode(geometry: SCNSphere(radius: 1))
        (face.geometry as? SCNSphere)?.segmentCount = 64
        face.geometry?.materials = [RobotMaterials.visorGlass()]
        face.scale = SCNVector3(0.52, 0.38, 0.3)
        face.position = SCNVector3(0, 0.08, 0.36)
        headLook.addChildNode(face)

        // Glass glint.
        let glintPath = NSBezierPath(cgPath: EyeShape.arc(center: .zero, radius: 0.5, from: 112, to: 140, width: 0.04))
        glintPath.flatness = 0.002
        let glint = SCNNode(geometry: SCNShape(path: glintPath, extrusionDepth: 0.001))
        let glintMaterial = RobotMaterials.glow(.white, intensity: 0.4)
        glintMaterial.transparency = 0.5
        glint.geometry?.materials = [glintMaterial]
        glint.scale = SCNVector3(0.8, 0.55, 1)
        glint.position = SCNVector3(0, 0.08, 0.655)
        headLook.addChildNode(glint)

        // Ear nubs in the accent colour.
        for side in [CGFloat(-1), 1] {
            let ear = SCNNode(geometry: SCNSphere(radius: 0.12))
            ear.geometry?.materials = [accent]
            ear.scale = SCNVector3(0.55, 1, 1)
            ear.position = SCNVector3(0.66 * side, 0.02, 0)
            headLook.addChildNode(ear)
        }

        // A short antenna sprout reaching up toward the grip.
        let stalk = SCNNode(geometry: SCNCylinder(radius: 0.022, height: 0.2))
        stalk.geometry?.materials = [joint]
        stalk.position = SCNVector3(0, 0.68, 0)
        headLook.addChildNode(stalk)
        antennaTip.geometry = SCNSphere(radius: 0.065)
        antennaTip.geometry?.materials = [accentGlowMaterials[0]]
        antennaTip.position = SCNVector3(0, 0.8, 0)
        headLook.addChildNode(antennaTip)

        // Eyes.
        eyesLook.position = SCNVector3(0, 0.1, 0.66)
        headLook.addChildNode(eyesLook)
        for (eye, side) in [(leftEye, CGFloat(-1)), (rightEye, 1)] {
            eye.position = SCNVector3(0.19 * side, 0, 0)
            eye.eulerAngles.y = 0.25 * side
            eye.geometry = eyeGeometry(.open)
            eyesLook.addChildNode(eye)
        }
        leftEye.scale = SCNVector3(Self.eyeScale, Self.eyeScale, 1)
        rightEye.scale = SCNVector3(-Self.eyeScale, Self.eyeScale, 1)

        for side in [CGFloat(-1), 1] {
            let cheek = SCNNode(geometry: SCNSphere(radius: 0.05))
            cheek.geometry?.materials = [accentGlowMaterials[1]]
            cheek.scale = SCNVector3(1.4, 0.6, 0.3)
            cheek.position = SCNVector3(0.34 * side, -0.15, -0.04)
            blush.addChildNode(cheek)
        }
        blush.opacity = 0
        eyesLook.addChildNode(blush)

        // Arms: pivots at the shoulders, limbs pointing up (+y) toward the grip.
        for (arm, side) in [(leftArm, CGFloat(-1)), (rightArm, 1)] {
            arm.position = SCNVector3(Self.shoulder.x * side, Self.shoulder.y, 0.05)
            arm.eulerAngles.z = Self.gripArmAngle * side
            let limb = SCNNode(geometry: SCNCapsule(capRadius: 0.075, height: Self.armLength))
            limb.geometry?.materials = [shell]
            limb.position = SCNVector3(0, Self.armLength / 2, 0)
            let hand = SCNNode(geometry: SCNSphere(radius: 0.1))
            hand.geometry?.materials = [accent]
            hand.position = SCNVector3(0, Self.armLength, 0)
            arm.addChildNode(limb)
            arm.addChildNode(hand)
            torso.addChildNode(arm)
        }
        buildMug(in: rightArm)

        // Little dangling legs.
        for (leg, side) in [(leftLeg, CGFloat(-1)), (rightLeg, 1)] {
            leg.position = SCNVector3(0.22 * side, Self.bodyCenterY - 0.5, 0)
            let stub = SCNNode(geometry: SCNCapsule(capRadius: 0.08, height: 0.26))
            stub.geometry?.materials = [shell]
            stub.position = SCNVector3(0, -0.1, 0)
            let foot = SCNNode(geometry: SCNSphere(radius: 0.1))
            foot.geometry?.materials = [accent]
            foot.scale = SCNVector3(1, 0.75, 1.2)
            foot.position = SCNVector3(0, -0.24, 0.03)
            leg.addChildNode(stub)
            leg.addChildNode(foot)
            torso.addChildNode(leg)
        }
    }

    private func buildMug(in arm: SCNNode) {
        let ceramic = RobotMaterials.glossyColor(NSColor(calibratedWhite: 0.97, alpha: 1))
        let cup = SCNNode(geometry: SCNTube(innerRadius: 0.075, outerRadius: 0.09, height: 0.17))
        cup.geometry?.materials = [ceramic]
        let bottom = SCNNode(geometry: SCNCylinder(radius: 0.09, height: 0.02))
        bottom.geometry?.materials = [ceramic]
        bottom.position = SCNVector3(0, -0.075, 0)
        let coffee = SCNNode(geometry: SCNCylinder(radius: 0.076, height: 0.01))
        let coffeeMaterial = SCNMaterial()
        coffeeMaterial.lightingModel = .physicallyBased
        coffeeMaterial.diffuse.contents = NSColor(calibratedRed: 0.3, green: 0.17, blue: 0.1, alpha: 1)
        coffeeMaterial.roughness.contents = 0.2
        coffee.geometry?.materials = [coffeeMaterial]
        coffee.position = SCNVector3(0, 0.06, 0)
        let band = SCNNode(geometry: SCNTube(innerRadius: 0.089, outerRadius: 0.094, height: 0.03))
        band.geometry?.materials = [accentGlowMaterials[2]]
        band.position = SCNVector3(0, 0.03, 0)
        let handle = SCNNode(geometry: SCNTorus(ringRadius: 0.045, pipeRadius: 0.014))
        handle.geometry?.materials = [ceramic]
        handle.eulerAngles.x = .pi / 2
        handle.position = SCNVector3(-0.1, 0, 0)
        for part in [cup, bottom, coffee, band, handle] { mug.addChildNode(part) }
        mug.position = SCNVector3(0, Self.armLength + 0.12, 0.08)
        mug.opacity = 0
        arm.addChildNode(mug)
    }
}
