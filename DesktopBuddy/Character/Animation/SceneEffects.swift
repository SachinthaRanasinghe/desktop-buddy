import AppKit
import SceneKit

/// Lightweight floating symbols and particle bursts. Each effect removes itself when done.
enum SceneEffects {
    private static let roundedFont: NSFont = {
        let base = NSFont.systemFont(ofSize: 0.34, weight: .heavy)
        let descriptor = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        return NSFont(descriptor: descriptor, size: 0.34) ?? base
    }()

    private static let zGeometry: SCNGeometry = {
        let text = SCNText(string: "z", extrusionDepth: 0.04)
        text.font = roundedFont
        text.flatness = 0.005
        text.chamferRadius = 0.01
        text.materials = [RobotMaterials.glow(NSColor(calibratedRed: 0.75, green: 0.93, blue: 1, alpha: 1), intensity: 0.9)]
        return text
    }()

    private static let heartGeometry: SCNGeometry = {
        let path = NSBezierPath(cgPath: EyeShape.heartPath(size: 0.26))
        path.flatness = 0.003
        let shape = SCNShape(path: path, extrusionDepth: 0.07)
        shape.chamferRadius = 0.025
        shape.materials = [RobotMaterials.glossyColor(NSColor(calibratedRed: 1, green: 0.36, blue: 0.62, alpha: 1))]
        return shape
    }()

    private static let confettiImage: NSImage = NSImage(size: NSSize(width: 16, height: 10), flipped: false) { rect in
        NSColor.white.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
        return true
    }

    private static let sparkleImage: NSImage = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
        let c = NSPoint(x: rect.midX, y: rect.midY)
        let star = NSBezierPath()
        for i in 0..<8 {
            let r: CGFloat = i % 2 == 0 ? 15 : 3.5
            let a = CGFloat(i) * .pi / 4 + .pi / 2
            let p = NSPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
            i == 0 ? star.move(to: p) : star.line(to: p)
        }
        star.close()
        NSColor.white.setFill()
        star.fill()
        return true
    }

    /// A little burst of twinkling stars, used when Bimo taps the Apple logo.
    static func sparkle(in parent: SCNNode, at origin: SCNVector3, color: NSColor, size k: CGFloat = 1) {
        let system = SCNParticleSystem()
        system.loops = false
        system.emissionDuration = 0.05
        system.birthRate = 240
        system.particleLifeSpan = 0.7
        system.particleLifeSpanVariation = 0.25
        system.particleVelocity = 1.3 * k
        system.particleVelocityVariation = 0.6 * k
        system.spreadingAngle = 180
        system.particleSize = 0.07 * k
        system.particleSizeVariation = 0.03 * k
        system.particleImage = sparkleImage
        system.particleColor = color
        system.particleColorVariation = SCNVector4(40, 0.2, 0, 0)
        system.particleAngularVelocity = 200
        system.blendMode = .additive
        system.isLightingEnabled = false
        let fade = CAKeyframeAnimation()
        fade.values = [0, 1, 0]
        fade.keyTimes = [0, 0.2, 1]
        system.propertyControllers = [.opacity: SCNParticlePropertyController(animation: fade)]
        let emitter = SCNNode()
        emitter.position = origin
        parent.addChildNode(emitter)
        emitter.addParticleSystem(system)
        emitter.runAction(.sequence([.wait(duration: 1.2), .removeFromParentNode()]))
    }

    /// A sleepy "z" drifting up from the robot's head.
    static func floatZ(in parent: SCNNode, from origin: SCNVector3, size k: CGFloat = 1) {
        let node = SCNNode(geometry: zGeometry)
        let (minB, maxB) = node.boundingBox
        node.pivot = SCNMatrix4MakeTranslation((minB.x + maxB.x) / 2, (minB.y + maxB.y) / 2, 0)
        node.position = origin
        node.scale = SCNVector3(0.4 * k, 0.4 * k, 0.4 * k)
        node.opacity = 0
        parent.addChildNode(node)
        let drift = SCNAction.moveBy(x: 0.5 * k, y: 0.55 * k, z: 0, duration: 2.6)
        drift.timingMode = .easeOut
        let wobble = SCNAction.sequence([.rotateTo(x: 0, y: 0, z: 0.25, duration: 1.3),
                                         .rotateTo(x: 0, y: 0, z: -0.15, duration: 1.3)])
        node.runAction(.sequence([
            .group([drift, wobble, .scale(to: 0.9 * k, duration: 2.6),
                    .sequence([.fadeIn(duration: 0.4), .wait(duration: 1.4), .fadeOut(duration: 0.8)])]),
            .removeFromParentNode(),
        ]))
    }

    /// A glossy heart floating up and swaying.
    static func floatHeart(in parent: SCNNode, from origin: SCNVector3, size k: CGFloat = 1) {
        let node = SCNNode(geometry: heartGeometry)
        node.position = SCNVector3(origin.x + CGFloat.random(in: -0.35...0.35) * k, origin.y, origin.z)
        node.scale = SCNVector3(0.3 * k, 0.3 * k, 0.3 * k)
        node.opacity = 0
        parent.addChildNode(node)
        let rise = SCNAction.moveBy(x: CGFloat.random(in: -0.6...0.6) * k, y: 0.35 * k, z: 0, duration: 2.0)
        rise.timingMode = .easeOut
        let sway = SCNAction.sequence([.rotateTo(x: 0, y: 0.4, z: 0.2, duration: 1.0),
                                       .rotateTo(x: 0, y: -0.4, z: -0.2, duration: 1.0)])
        let pop = SCNAction.scale(to: 0.6 * k, duration: 0.35)
        pop.timingMode = .easeOut
        node.runAction(.sequence([
            .group([rise, sway, pop,
                    .sequence([.fadeIn(duration: 0.25), .wait(duration: 1.2), .fadeOut(duration: 0.55)])]),
            .removeFromParentNode(),
        ]))
    }

    /// A burst of confetti from above the robot.
    static func confettiBurst(in parent: SCNNode, at origin: SCNVector3, size k: CGFloat = 1) {
        let system = SCNParticleSystem()
        system.loops = false
        system.emissionDuration = 0.08
        system.birthRate = 160
        system.particleLifeSpan = 1.5
        system.particleLifeSpanVariation = 0.4
        system.particleVelocity = 1.6 * k
        system.particleVelocityVariation = 1.2 * k
        system.emittingDirection = SCNVector3(0, 1, 0)
        system.spreadingAngle = 40
        system.acceleration = SCNVector3(0, -6 * k, 0)
        system.dampingFactor = 1.2
        system.particleSize = 0.022 * k
        system.particleSizeVariation = 0.008 * k
        system.particleImage = confettiImage
        system.particleColor = NSColor(calibratedRed: 0.4, green: 0.85, blue: 1, alpha: 1)
        system.particleColorVariation = SCNVector4(180, 0.4, 0.1, 0)
        system.particleAngularVelocity = 360
        system.particleAngularVelocityVariation = 300
        system.particleAngleVariation = 180
        system.blendMode = .alpha
        system.isLightingEnabled = false
        system.fresnelExponent = 0

        let fade = CAKeyframeAnimation()
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.7, 1]
        system.propertyControllers = [.opacity: SCNParticlePropertyController(animation: fade)]

        let emitter = SCNNode()
        emitter.position = origin
        parent.addChildNode(emitter)
        emitter.addParticleSystem(system)
        emitter.runAction(.sequence([.wait(duration: 2.5), .removeFromParentNode()]))
    }
}
