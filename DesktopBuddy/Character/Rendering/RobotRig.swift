import AppKit
import SceneKit

/// Colour choices in Settings. "Natural" keeps each character's own colours.
enum BimoColor: String, CaseIterable, Codable, Identifiable, Sendable {
    case natural, lilac, pearl, peach, sky
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// Colour scheme for a character.
struct BimoPalette {
    var shell: NSColor
    var accent: NSColor
    var eyes: NSColor
    /// Belly, muzzle and other light patches.
    var belly: NSColor = .white

    static let standard = palette(for: .lilac)

    /// Bimo the robot's colours.
    static func palette(for color: BimoColor) -> BimoPalette {
        let eyes = NSColor(calibratedRed: 0.38, green: 0.95, blue: 1.0, alpha: 1)
        switch color {
        case .natural, .lilac:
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

/// The buddy in the menu bar: one shared skeleton, dressed as any `CharacterKind`.
///
/// `root` stands on the ground (its origin is between the feet). Hierarchy:
///
///     root (walks along the bar, turns, hops)
///     └─ torso (body: bobs, sits down)
///        ├─ arms (pivots at the shoulders)
///        ├─ legs
///        └─ headPivot → headLook (gaze: turns the round body a little)
///           ├─ costume (the character's body, ears, tail... rebuilt on change)
///           ├─ accessory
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

    // Geometry, in scene units.
    static let bodyCenterY: CGFloat = -0.84
    static let shoulder = CGPoint(x: 0.47, y: -0.6)   // relative to the torso origin; mirrored for the left arm
    static let armLength: CGFloat = 0.5
    static let eyeScale: CGFloat = 1.55
    /// Torso height that puts the feet on the ground.
    static let standTorsoY: CGFloat = 1.66
    /// Total height from feet to the top of the head (antenna, ears, hats), in scene units.
    static let height: CGFloat = 1.72
    /// The most any part may reach above the body centre, so nothing sticks out of the window.
    static let topLimit: CGFloat = height - (standTorsoY + bodyCenterY)
    /// Arm angle (around z) for arms hanging relaxed at the sides (right arm; the left is negated).
    static let restArmAngle: CGFloat = -(.pi - 0.28)

    private(set) var palette: BimoPalette
    private(set) var kind: CharacterKind = .bimo
    private(set) var accessory: Accessory = .none
    let ledMaterial: SCNMaterial
    var shellMaterial: SCNMaterial
    let accentMaterial: SCNMaterial
    let bellyMaterial: SCNMaterial
    let accentGlowMaterials: [SCNMaterial]
    private var eyeGeometryCache: [EyeShape: SCNGeometry] = [:]
    var costume = SCNNode()
    var accessoryNode = SCNNode()

    init(palette: BimoPalette = .standard, kind: CharacterKind = .bimo, accessory: Accessory = .none) {
        self.palette = palette
        ledMaterial = RobotMaterials.glow(palette.eyes, intensity: 1.4)
        shellMaterial = RobotMaterials.tintedShell(palette.shell)
        accentMaterial = RobotMaterials.glossyColor(palette.accent)
        bellyMaterial = RobotMaterials.plush(palette.belly)
        accentGlowMaterials = [RobotMaterials.glow(palette.accent, intensity: 1.3),
                               RobotMaterials.glow(palette.accent, intensity: 0.9),
                               RobotMaterials.glow(palette.accent, intensity: 1)]
        buildLighting()
        buildSkeleton()
        dress(kind, accessory: accessory, palette: palette)
        scene.rootNode.addChildNode(root)
        scene.rootNode.addChildNode(effects)
    }

    /// Recolours the character in place.
    func apply(_ palette: BimoPalette) {
        self.palette = palette
        shellMaterial.diffuse.contents = palette.shell
        if kind.floats {
            shellMaterial.emission.contents = palette.shell.blended(withFraction: 0.75, of: .black)
        }
        accentMaterial.diffuse.contents = palette.accent
        accentMaterial.emission.contents = palette.accent.blended(withFraction: 0.6, of: .black)
        bellyMaterial.diffuse.contents = palette.belly
        for m in accentGlowMaterials {
            m.diffuse.contents = palette.accent
            m.emission.contents = palette.accent
        }
        ledMaterial.diffuse.contents = palette.eyes
        ledMaterial.emission.contents = palette.eyes
        ledMaterial.emission.intensity = kind.hasScreenFace ? 1.4 : 0.6
        // Pink cheeks for everyone but the robot, whose cheeks glow in its accent colour.
        if !kind.hasScreenFace {
            accentGlowMaterials[1].diffuse.contents = NSColor(calibratedRed: 1, green: 0.5, blue: 0.62, alpha: 1)
            accentGlowMaterials[1].emission.contents = NSColor(calibratedRed: 1, green: 0.5, blue: 0.62, alpha: 1)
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

    /// Frames an orthographic camera so scene (0, 0) is the view's bottom-left corner and one
    /// scene unit is `pointsPerUnit` points.
    func frameCamera(viewSize: CGSize, pointsPerUnit: CGFloat) {
        guard let camera = cameraNode.camera, viewSize.height > 0, pointsPerUnit > 0 else { return }
        camera.orthographicScale = Double(viewSize.height / pointsPerUnit / 2)
        cameraNode.position = SCNVector3(viewSize.width / pointsPerUnit / 2, viewSize.height / pointsPerUnit / 2, 10)
    }

    // MARK: Dressing

    /// Rebuilds the body as `kind`, wearing `accessory`. The skeleton and running animations stay.
    func dress(_ kind: CharacterKind, accessory: Accessory, palette: BimoPalette) {
        self.kind = kind
        self.accessory = accessory
        costume.removeFromParentNode()
        accessoryNode.removeFromParentNode()
        costume = SCNNode()
        accessoryNode = SCNNode()
        headLook.addChildNode(costume)
        headLook.addChildNode(accessoryNode)
        for limb in [leftArm, rightArm, leftLeg, rightLeg] {
            limb.childNodes.filter { $0.name == "costume" }.forEach { $0.removeFromParentNode() }
        }
        antennaTip.geometry = nil
        antennaTip.childNodes.forEach { $0.removeFromParentNode() }
        blush.childNodes.forEach { $0.removeFromParentNode() }

        shellMaterial = switch kind {
        case .bimo: RobotMaterials.tintedShell(palette.shell)
        case .ghost: RobotMaterials.jelly(palette.shell, transparency: 0.86)
        case .slime: RobotMaterials.jelly(palette.shell, transparency: 0.8)
        case .boba, .strawberry: RobotMaterials.tintedShell(palette.shell)
        default: RobotMaterials.plush(palette.shell)
        }
        ledMaterial.lightingModel = .constant
        apply(palette)

        let look = buildCostume(kind)
        eyesLook.position = SCNVector3(0, look.faceY, look.faceZ)
        for (eye, side) in [(leftEye, CGFloat(-1)), (rightEye, 1)] {
            eye.position = SCNVector3(look.eyeSpacing * side, 0, 0)
        }
        for side in [CGFloat(-1), 1] {
            let cheek = SCNNode(geometry: SCNSphere(radius: 0.05))
            cheek.geometry?.materials = [accentGlowMaterials[1]]
            cheek.scale = SCNVector3(1.4, 0.6, 0.3)
            cheek.position = SCNVector3((look.eyeSpacing + 0.13) * side, -0.15, -0.04)
            blush.addChildNode(cheek)
        }
        leftLeg.isHidden = kind.floats
        rightLeg.isHidden = kind.floats
        buildAccessory(accessory, look: look)
    }

    // MARK: Building

    private func buildSkeleton() {
        torso.position = SCNVector3(0, Self.standTorsoY, 0)
        root.addChildNode(torso)
        headPivot.position = SCNVector3(0, Self.bodyCenterY, 0)
        torso.addChildNode(headPivot)
        headPivot.addChildNode(headLook)
        headLook.addChildNode(antennaTip)

        headLook.addChildNode(eyesLook)
        for (eye, side) in [(leftEye, CGFloat(-1)), (rightEye, 1)] {
            eye.eulerAngles.y = 0.25 * side
            eye.geometry = eyeGeometry(.open)
            eyesLook.addChildNode(eye)
        }
        leftEye.scale = SCNVector3(Self.eyeScale, Self.eyeScale, 1)
        rightEye.scale = SCNVector3(-Self.eyeScale, Self.eyeScale, 1)
        blush.opacity = 0
        eyesLook.addChildNode(blush)

        for (arm, side) in [(leftArm, CGFloat(-1)), (rightArm, 1)] {
            arm.position = SCNVector3(Self.shoulder.x * side, Self.shoulder.y, 0.05)
            arm.eulerAngles.z = Self.restArmAngle * side
            torso.addChildNode(arm)
        }
        buildMug(in: rightArm)
        for (leg, side) in [(leftLeg, CGFloat(-1)), (rightLeg, 1)] {
            leg.position = SCNVector3(0.22 * side, Self.bodyCenterY - 0.5, 0)
            torso.addChildNode(leg)
        }
    }

    private func buildLighting() {
        scene.lightingEnvironment.contents = RobotMaterials.environmentImage()
        scene.lightingEnvironment.intensity = 0.7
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
        rim.intensity = 260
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
        // Fixed exposure: with auto exposure the mostly empty, transparent frame made the
        // camera brighten itself until Bimo looked washed out white.
        camera.wantsExposureAdaptation = false
        camera.bloomIntensity = 0.45
        camera.bloomThreshold = 1.0
        camera.bloomBlurRadius = 2
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0.9, 10)
        scene.rootNode.addChildNode(cameraNode)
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
