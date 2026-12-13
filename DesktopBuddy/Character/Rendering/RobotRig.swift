import AppKit
import SceneKit

/// Builds the robot from simple rounded shapes and keeps references to the nodes
/// that animations move. Hierarchy:
///
///     root (jumps, bobs)
///     ├─ legs (left/right pivots at the hips)
///     └─ torso (pivot at the bottom of the body: breathing, leaning)
///        ├─ body, chest light
///        ├─ arms (pivots at the shoulders)
///        └─ headPivot (state animations)
///           └─ headLook (gaze rotation)
///              ├─ head shell, visor, ears, antenna
///              └─ eyesLook (gaze offset) → left/right eye
final class RobotRig {
    let scene = SCNScene()
    let root = SCNNode()
    let torso = SCNNode()
    let headPivot = SCNNode()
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
    let chestLight = SCNNode()
    let effects = SCNNode()   // particles and floating symbols
    let cameraNode = SCNNode()

    static let restArmAngle: CGFloat = 0.12
    static let eyeScale: CGFloat = 1.3
    /// Slight 3/4 turn so the robot reads as a 3D object, not a flat sticker.
    static let restYaw: CGFloat = -0.18
    let ledMaterial = RobotMaterials.glow(RobotMaterials.ledCyan, intensity: 1.4)
    private var eyeGeometryCache: [EyeShape: SCNGeometry] = [:]

    init() {
        buildLighting()
        buildRobot()
        root.eulerAngles.y = Self.restYaw
        scene.rootNode.addChildNode(root)
        scene.rootNode.addChildNode(effects)
    }

    // MARK: Eyes

    func eyeGeometry(_ shape: EyeShape) -> SCNGeometry {
        if let cached = eyeGeometryCache[shape] { return cached }
        let geometry = SCNShape(path: shape.path, extrusionDepth: 0.02)
        geometry.chamferRadius = 0.004
        geometry.materials = [ledMaterial]
        eyeGeometryCache[shape] = geometry
        return geometry
    }

    // MARK: Building

    private func buildLighting() {
        scene.lightingEnvironment.contents = RobotMaterials.environmentImage()
        scene.lightingEnvironment.intensity = 1.3
        scene.background.contents = NSColor.clear

        let key = SCNLight()
        key.type = .directional
        key.intensity = 750
        key.color = NSColor(calibratedWhite: 1, alpha: 1)
        let keyNode = SCNNode()
        keyNode.light = key
        keyNode.eulerAngles = SCNVector3(-0.6, -0.5, 0)
        scene.rootNode.addChildNode(keyNode)

        let rim = SCNLight()
        rim.type = .directional
        rim.intensity = 650
        rim.color = NSColor(calibratedRed: 0.45, green: 0.6, blue: 1.0, alpha: 1)
        let rimNode = SCNNode()
        rimNode.light = rim
        rimNode.eulerAngles = SCNVector3(-0.2, 2.6, 0)
        scene.rootNode.addChildNode(rimNode)

        let fill = SCNLight()
        fill.type = .ambient
        fill.intensity = 120
        fill.color = NSColor(calibratedRed: 0.75, green: 0.7, blue: 1.0, alpha: 1)
        let fillNode = SCNNode()
        fillNode.light = fill
        scene.rootNode.addChildNode(fillNode)

        let camera = SCNCamera()
        camera.fieldOfView = 25
        camera.zNear = 1
        camera.zFar = 30
        camera.wantsHDR = true
        camera.bloomIntensity = 0.9
        camera.bloomThreshold = 0.85
        camera.bloomBlurRadius = 6
        camera.wantsExposureAdaptation = false
        camera.exposureOffset = 0
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 1.45, 10)
        cameraNode.look(at: SCNVector3(0, 1.35, 0))
        scene.rootNode.addChildNode(cameraNode)
    }

    private func buildRobot() {
        let shell = RobotMaterials.shell()
        let joint = RobotMaterials.joint()
        let accent = RobotMaterials.glow(RobotMaterials.accentBlue, intensity: 1.1)

        // Legs
        for (leg, x) in [(leftLeg, CGFloat(-0.24)), (rightLeg, 0.24)] {
            leg.position = SCNVector3(x, 0.46, 0)
            let thigh = SCNNode(geometry: SCNCapsule(capRadius: 0.12, height: 0.36))
            thigh.geometry?.materials = [joint]
            thigh.position = SCNVector3(0, -0.14, 0)
            let foot = SCNNode(geometry: SCNSphere(radius: 0.17))
            foot.geometry?.materials = [shell]
            foot.scale = SCNVector3(1, 0.62, 1.3)
            foot.position = SCNVector3(0, -0.34, 0.05)
            leg.addChildNode(thigh)
            leg.addChildNode(foot)
            root.addChildNode(leg)
        }

        // Torso
        torso.position = SCNVector3(0, 0.4, 0)
        root.addChildNode(torso)

        let body = SCNNode(geometry: SCNBox(width: 0.98, height: 0.82, length: 0.78, chamferRadius: 0.36))
        body.geometry?.materials = [shell]
        body.position = SCNVector3(0, 0.41, 0)
        torso.addChildNode(body)

        let chestRing = SCNNode(geometry: SCNTorus(ringRadius: 0.11, pipeRadius: 0.018))
        chestRing.geometry?.materials = [accent]
        chestRing.eulerAngles.x = .pi / 2
        chestRing.position = SCNVector3(0, 0.45, 0.385)
        torso.addChildNode(chestRing)
        chestLight.geometry = SCNCylinder(radius: 0.065, height: 0.02)
        chestLight.geometry?.materials = [RobotMaterials.glow(RobotMaterials.ledCyan, intensity: 1.2)]
        chestLight.eulerAngles.x = .pi / 2
        chestLight.position = SCNVector3(0, 0.45, 0.385)
        torso.addChildNode(chestLight)

        // Arms
        for (arm, side) in [(leftArm, CGFloat(-1)), (rightArm, 1)] {
            arm.position = SCNVector3(0.5 * side, 0.62, 0)
            arm.eulerAngles.z = Self.restArmAngle * side
            let shoulder = SCNNode(geometry: SCNSphere(radius: 0.12))
            shoulder.geometry?.materials = [joint]
            let limb = SCNNode(geometry: SCNCapsule(capRadius: 0.1, height: 0.46))
            limb.geometry?.materials = [shell]
            limb.position = SCNVector3(0, -0.2, 0)
            let hand = SCNNode(geometry: SCNSphere(radius: 0.125))
            hand.geometry?.materials = [shell]
            hand.position = SCNVector3(0, -0.44, 0)
            arm.addChildNode(shoulder)
            arm.addChildNode(limb)
            arm.addChildNode(hand)
            torso.addChildNode(arm)
        }
        buildMug(in: rightArm)

        // Neck + head
        let neck = SCNNode(geometry: SCNCylinder(radius: 0.2, height: 0.08))
        neck.geometry?.materials = [joint]
        neck.position = SCNVector3(0, 0.83, 0)
        torso.addChildNode(neck)
        let neckGlow = SCNNode(geometry: SCNTorus(ringRadius: 0.2, pipeRadius: 0.018))
        neckGlow.geometry?.materials = [accent]
        neckGlow.position = SCNVector3(0, 0.83, 0)
        torso.addChildNode(neckGlow)

        headPivot.position = SCNVector3(0, 0.86, 0)
        torso.addChildNode(headPivot)
        headPivot.addChildNode(headLook)

        let head = SCNNode(geometry: SCNSphere(radius: 1))
        head.geometry?.materials = [shell]
        (head.geometry as? SCNSphere)?.segmentCount = 72
        head.scale = SCNVector3(0.86, 0.66, 0.74)
        head.position = SCNVector3(0, 0.62, 0)
        headLook.addChildNode(head)

        let visor = SCNNode(geometry: SCNSphere(radius: 1))
        (visor.geometry as? SCNSphere)?.segmentCount = 72
        visor.geometry?.materials = [RobotMaterials.visorGlass()]
        visor.scale = SCNVector3(0.7, 0.47, 0.5)
        visor.position = SCNVector3(0, 0.6, 0.31)
        headLook.addChildNode(visor)

        // Ears
        for side in [CGFloat(-1), 1] {
            let ear = SCNNode(geometry: SCNCylinder(radius: 0.19, height: 0.12))
            ear.geometry?.materials = [shell]
            ear.eulerAngles.z = .pi / 2
            ear.position = SCNVector3(0.84 * side, 0.62, 0)
            headLook.addChildNode(ear)
            let ring = SCNNode(geometry: SCNTorus(ringRadius: 0.12, pipeRadius: 0.02))
            ring.geometry?.materials = [accent]
            ring.eulerAngles.z = .pi / 2
            ring.position = SCNVector3(0.905 * side, 0.62, 0)
            headLook.addChildNode(ring)
        }

        // Antenna
        let stalk = SCNNode(geometry: SCNCylinder(radius: 0.025, height: 0.26))
        stalk.geometry?.materials = [joint]
        stalk.position = SCNVector3(0, 1.38, 0)
        headLook.addChildNode(stalk)
        antennaTip.geometry = SCNSphere(radius: 0.075)
        antennaTip.geometry?.materials = [RobotMaterials.glow(RobotMaterials.ledCyan, intensity: 1.5)]
        antennaTip.position = SCNVector3(0, 1.53, 0)
        headLook.addChildNode(antennaTip)

        // Eyes sit just in front of the visor.
        eyesLook.position = SCNVector3(0, 0.63, 0.795)
        headLook.addChildNode(eyesLook)
        for (eye, side) in [(leftEye, CGFloat(-1)), (rightEye, 1)] {
            eye.position = SCNVector3(0.24 * side, 0, side == -1 ? -0.0 : 0)
            eye.eulerAngles.y = 0.22 * side
            eye.geometry = eyeGeometry(.open)
            eyesLook.addChildNode(eye)
        }
        leftEye.scale = SCNVector3(Self.eyeScale, Self.eyeScale, 1)
        // Mirror the right eye so asymmetric shapes (determined) point inward on both sides.
        rightEye.scale = SCNVector3(-Self.eyeScale, Self.eyeScale, 1)

        // Glass glint: a soft reflection arc on the upper visor.
        let glintPath = NSBezierPath(cgPath: EyeShape.arc(center: .zero, radius: 0.5, from: 112, to: 138, width: 0.035))
        glintPath.flatness = 0.002
        let glint = SCNNode(geometry: SCNShape(path: glintPath, extrusionDepth: 0.001))
        let glintMaterial = RobotMaterials.glow(NSColor(calibratedWhite: 1, alpha: 1), intensity: 0.4)
        glintMaterial.transparency = 0.45
        glint.geometry?.materials = [glintMaterial]
        glint.scale = SCNVector3(1.05, 0.62, 1)
        glint.position = SCNVector3(0, 0.6, 0.74)
        glint.eulerAngles.x = -0.25
        headLook.addChildNode(glint)

        // Blush, hidden until happy.
        for side in [CGFloat(-1), 1] {
            let cheek = SCNNode(geometry: SCNSphere(radius: 0.06))
            cheek.geometry?.materials = [RobotMaterials.glow(NSColor(calibratedRed: 1, green: 0.45, blue: 0.7, alpha: 1), intensity: 0.9)]
            cheek.scale = SCNVector3(1.4, 0.6, 0.3)
            cheek.position = SCNVector3(0.42 * side, -0.17, -0.06)
            blush.addChildNode(cheek)
        }
        blush.opacity = 0
        eyesLook.addChildNode(blush)
    }

    private func buildMug(in arm: SCNNode) {
        let ceramic = RobotMaterials.glossyColor(NSColor(calibratedRed: 0.42, green: 0.45, blue: 1.0, alpha: 1))
        let cup = SCNNode(geometry: SCNTube(innerRadius: 0.095, outerRadius: 0.115, height: 0.22))
        cup.geometry?.materials = [ceramic]
        let bottom = SCNNode(geometry: SCNCylinder(radius: 0.115, height: 0.02))
        bottom.geometry?.materials = [ceramic]
        bottom.position = SCNVector3(0, -0.1, 0)
        let coffee = SCNNode(geometry: SCNCylinder(radius: 0.096, height: 0.01))
        let coffeeMaterial = SCNMaterial()
        coffeeMaterial.lightingModel = .physicallyBased
        coffeeMaterial.diffuse.contents = NSColor(calibratedRed: 0.28, green: 0.16, blue: 0.09, alpha: 1)
        coffeeMaterial.roughness.contents = 0.2
        coffee.geometry?.materials = [coffeeMaterial]
        coffee.position = SCNVector3(0, 0.08, 0)
        let band = SCNNode(geometry: SCNTube(innerRadius: 0.114, outerRadius: 0.119, height: 0.03))
        band.geometry?.materials = [RobotMaterials.glow(RobotMaterials.ledCyan, intensity: 1)]
        band.position = SCNVector3(0, 0.04, 0)
        let handle = SCNNode(geometry: SCNTorus(ringRadius: 0.055, pipeRadius: 0.018))
        handle.geometry?.materials = [ceramic]
        handle.eulerAngles.x = .pi / 2
        handle.position = SCNVector3(-0.13, 0, 0)
        for part in [cup, bottom, coffee, band, handle] { mug.addChildNode(part) }
        mug.position = SCNVector3(0, -0.5, 0.13)
        mug.opacity = 0
        arm.addChildNode(mug)
    }
}
