import AppKit
import SceneKit

/// Where a character's face and head are, so eyes and accessories sit in the right place.
struct CostumeLook {
    /// Eye height and depth (front of the face), relative to the body centre.
    var faceY: CGFloat = 0.1
    var faceZ: CGFloat = 0.58
    var eyeSpacing: CGFloat = 0.21
    /// Top of the head, where hats sit.
    var topY: CGFloat = 0.6
    /// Front of the body at chest height, for the bow tie.
    var chestZ: CGFloat = 0.5
    /// Half the head width, for headphones.
    var sideX: CGFloat = 0.66
}

/// The shapes for each character and accessory. Everything is centred on the body centre
/// (`headLook`), and nothing reaches above `RobotRig.topLimit`.
extension RobotRig {
    func buildCostume(_ kind: CharacterKind) -> CostumeLook {
        switch kind {
        case .bimo: buildRobot()
        case .cat: buildCat()
        case .bunny: buildBunny()
        case .fox: buildFox()
        case .penguin: buildPenguin()
        case .alien: buildAlien()
        case .astroBear: buildAstroBear()
        case .dumpling: buildDumpling()
        case .boba: buildBoba()
        case .strawberry: buildStrawberry()
        case .dragon: buildDragon()
        case .ghost: buildGhost()
        case .slime: buildSlime()
        }
    }

    // MARK: Robot

    private func buildRobot() -> CostumeLook {
        roundBody()
        let face = ball(1, RobotMaterials.visorGlass(), at: SCNVector3(0, 0.08, 0.36), scale: SCNVector3(0.58, 0.43, 0.3))
        _ = face
        let glintPath = NSBezierPath(cgPath: EyeShape.arc(center: .zero, radius: 0.5, from: 112, to: 140, width: 0.04))
        glintPath.flatness = 0.002
        let glint = SCNNode(geometry: SCNShape(path: glintPath, extrusionDepth: 0.001))
        let glintMaterial = RobotMaterials.glow(.white, intensity: 0.4)
        glintMaterial.transparency = 0.5
        glint.geometry?.materials = [glintMaterial]
        glint.scale = SCNVector3(0.9, 0.62, 1)
        glint.position = SCNVector3(0, 0.08, 0.655)
        costume.addChildNode(glint)
        for side in [CGFloat(-1), 1] {
            ball(0.12, accentMaterial, at: SCNVector3(0.66 * side, 0.02, 0), scale: SCNVector3(0.55, 1, 1))
        }
        cylinder(0.022, 0.2, RobotMaterials.joint(), at: SCNVector3(0, 0.68, 0))
        antennaTip.geometry = SCNSphere(radius: 0.065)
        antennaTip.geometry?.materials = [accentGlowMaterials[0]]
        antennaTip.position = SCNVector3(0, 0.8, 0)
        limbs(hand: accentMaterial, foot: accentMaterial)
        return CostumeLook(faceY: 0.1, faceZ: 0.66, topY: 0.6, chestZ: 0.52)
    }

    // MARK: Animals

    private func buildCat() -> CostumeLook {
        roundBody()
        for side in [CGFloat(-1), 1] {
            cone(0.17, 0.3, shellMaterial, at: SCNVector3(0.34 * side, 0.6, 0), euler: SCNVector3(0, 0, -0.38 * side))
            cone(0.1, 0.18, accentMaterial, at: SCNVector3(0.33 * side, 0.58, 0.07), euler: SCNVector3(0, 0, -0.38 * side))
            for tilt in [CGFloat(-0.12), 0.1] {
                cylinder(0.007, 0.22, ink(), at: SCNVector3(0.36 * side, -0.07 + tilt * 0.3, 0.5),
                         euler: SCNVector3(0, 0, .pi / 2 + tilt * side))
            }
        }
        ball(0.045, accentMaterial, at: SCNVector3(0, -0.06, 0.6), scale: SCNVector3(1.2, 0.8, 0.8))
        ball(1, bellyMaterial, at: SCNVector3(0, -0.3, 0.38), scale: SCNVector3(0.38, 0.26, 0.2))
        // Tail curling up behind.
        let tail = capsule(0.065, 0.6, shellMaterial, at: SCNVector3(0.3, -0.15, -0.5), euler: SCNVector3(-0.5, 0, -0.5))
        ball(0.08, accentMaterial, at: SCNVector3(0, 0.3, 0), in: tail)
        limbs(hand: bellyMaterial, foot: bellyMaterial)
        return CostumeLook(topY: 0.58)
    }

    private func buildBunny() -> CostumeLook {
        roundBody()
        for side in [CGFloat(-1), 1] {
            let ear = capsule(0.1, 0.5, shellMaterial, at: SCNVector3(0.18 * side, 0.64, -0.04),
                              euler: SCNVector3(0, 0, -0.16 * side))
            capsule(0.05, 0.36, accentMaterial, at: SCNVector3(0, 0, 0.06), in: ear)
        }
        ball(0.045, accentMaterial, at: SCNVector3(0, -0.06, 0.6), scale: SCNVector3(1.2, 0.8, 0.8))
        ball(0.15, bellyMaterial, at: SCNVector3(0, -0.35, -0.55))
        limbs(hand: shellMaterial, foot: bellyMaterial)
        return CostumeLook(topY: 0.58)
    }

    private func buildFox() -> CostumeLook {
        roundBody()
        for side in [CGFloat(-1), 1] {
            let ear = cone(0.19, 0.34, shellMaterial, at: SCNVector3(0.33 * side, 0.6, 0),
                           euler: SCNVector3(0, 0, -0.32 * side))
            cone(0.08, 0.12, accentMaterial, at: SCNVector3(0, 0.12, 0.002), in: ear)
            cone(0.11, 0.2, bellyMaterial, at: SCNVector3(0, -0.03, 0.07), in: ear)
        }
        ball(1, bellyMaterial, at: SCNVector3(0, -0.14, 0.4), scale: SCNVector3(0.42, 0.26, 0.22))
        ball(0.05, ink(), at: SCNVector3(0, -0.06, 0.62))
        // Big fluffy tail with a white tip.
        let tail = ball(1, shellMaterial, at: SCNVector3(0.32, -0.25, -0.6), scale: SCNVector3(0.22, 0.22, 0.42),
                        euler: SCNVector3(0.5, 0.4, 0))
        ball(0.9, bellyMaterial, at: SCNVector3(0, 0, -0.8), scale: SCNVector3(0.6, 0.6, 0.35), in: tail)
        limbs(hand: accentMaterial, foot: accentMaterial)
        return CostumeLook(topY: 0.58)
    }

    private func buildPenguin() -> CostumeLook {
        roundBody(scaleY: 1.05)
        // White face and tummy, so the eyes stand out.
        ball(1, bellyMaterial, at: SCNVector3(0, -0.04, 0.24), scale: SCNVector3(0.54, 0.6, 0.4))
        cone(0.075, 0.14, accentMaterial, at: SCNVector3(0, -0.04, 0.68), euler: SCNVector3(CGFloat.pi / 2, 0, 0))
        // Flippers instead of arms.
        for arm in [leftArm, rightArm] {
            let flipper = capsule(0.09, 0.5, shellMaterial, at: SCNVector3(0, 0.22, 0), in: arm)
            flipper.scale = SCNVector3(1, 1, 0.45)
        }
        legs(foot: accentMaterial, footScale: SCNVector3(1.3, 0.6, 1.5))
        return CostumeLook(faceY: 0.14, faceZ: 0.62, topY: 0.62, chestZ: 0.62)
    }

    // MARK: Space friends

    private func buildAlien() -> CostumeLook {
        roundBody()
        antennaTip.position = SCNVector3(0, 0, 0)
        for side in [CGFloat(-1), 1] {
            cylinder(0.02, 0.26, shellMaterial, at: SCNVector3(0.22 * side, 0.68, 0), euler: SCNVector3(0, 0, -0.35 * side))
            let tip = SCNNode(geometry: SCNSphere(radius: 0.07))
            tip.geometry?.materials = [accentGlowMaterials[0]]
            tip.position = SCNVector3(0.27 * side, 0.81, 0)
            antennaTip.addChildNode(tip)
        }
        ball(1, bellyMaterial, at: SCNVector3(0, -0.32, 0.36), scale: SCNVector3(0.36, 0.22, 0.22))
        // Little spots.
        for (x, y) in [(-0.45, 0.3), (0.5, 0.18), (-0.3, 0.45)] {
            ball(0.06, bellyMaterial, at: surface(x, y), scale: SCNVector3(1, 1, 0.4))
        }
        limbs(hand: accentMaterial, foot: accentMaterial)
        return CostumeLook(faceY: 0.12, eyeSpacing: 0.23, topY: 0.6)
    }

    private func buildAstroBear() -> CostumeLook {
        roundBody(scaleX: 0.9, scaleY: 0.9, scaleZ: 0.9)
        for side in [CGFloat(-1), 1] {
            ball(0.14, shellMaterial, at: SCNVector3(0.38 * side, 0.46, 0))
            ball(0.08, accentMaterial, at: SCNVector3(0.38 * side, 0.46, 0.08), scale: SCNVector3(1, 1, 0.5))
        }
        ball(1, accentMaterial, at: SCNVector3(0, -0.12, 0.38), scale: SCNVector3(0.26, 0.18, 0.16))
        ball(0.05, ink(), at: SCNVector3(0, -0.06, 0.54), scale: SCNVector3(1.2, 0.8, 0.8))
        // Space helmet and its collar.
        ball(1, RobotMaterials.clearGlass(), at: SCNVector3(0, 0.05, 0), scale: SCNVector3(0.8, 0.78, 0.74))
        // Bright rim and a glint, so the bubble reads as glass.
        let rim = SCNNode(geometry: SCNTorus(ringRadius: 1, pipeRadius: 0.025))
        let rimMaterial = RobotMaterials.glow(NSColor(calibratedRed: 0.75, green: 0.9, blue: 1, alpha: 1), intensity: 0.5)
        rimMaterial.transparency = 0.55
        rim.geometry?.materials = [rimMaterial]
        rim.eulerAngles.x = CGFloat.pi / 2
        rim.scale = SCNVector3(0.79, 1, 0.77)
        rim.position = SCNVector3(0, 0.05, 0)
        costume.addChildNode(rim)
        let glintPath = NSBezierPath(cgPath: EyeShape.arc(center: .zero, radius: 0.62, from: 115, to: 150, width: 0.05))
        let glint = SCNNode(geometry: SCNShape(path: glintPath, extrusionDepth: 0.001))
        let glintMaterial = RobotMaterials.glow(.white, intensity: 0.5)
        glintMaterial.transparency = 0.6
        glint.geometry?.materials = [glintMaterial]
        glint.position = SCNVector3(0, 0.05, 0.6)
        costume.addChildNode(glint)
        let collar = SCNNode(geometry: SCNTorus(ringRadius: 0.56, pipeRadius: 0.07))
        collar.geometry?.materials = [RobotMaterials.glossyColor(NSColor(calibratedWhite: 0.95, alpha: 1))]
        collar.position = SCNVector3(0, -0.5, 0)
        collar.scale = SCNVector3(1, 1, 0.9)
        costume.addChildNode(collar)
        antennaTip.geometry = SCNSphere(radius: 0.05)
        antennaTip.geometry?.materials = [accentGlowMaterials[0]]
        antennaTip.position = SCNVector3(0.3, 0.75, 0)
        limbs(hand: RobotMaterials.glossyColor(NSColor(calibratedWhite: 0.95, alpha: 1)),
              foot: RobotMaterials.glossyColor(NSColor(calibratedWhite: 0.95, alpha: 1)))
        return CostumeLook(faceY: 0.08, faceZ: 0.52, eyeSpacing: 0.18, topY: 0.76, chestZ: 0.6, sideX: 0.8)
    }

    // MARK: Food buddies

    private func buildDumpling() -> CostumeLook {
        ball(1, shellMaterial, at: SCNVector3(0, -0.05, 0), scale: SCNVector3(0.76, 0.5, 0.62))
        ball(1, shellMaterial, at: SCNVector3(0, -0.3, 0), scale: SCNVector3(0.74, 0.32, 0.6))
        // Pinched pleats on top.
        for i in -2...2 {
            let x = CGFloat(i) * 0.1
            ball(0.11, shellMaterial, at: SCNVector3(x, 0.44 - abs(x) * 0.5, 0), scale: SCNVector3(0.55, 1, 0.8),
                 euler: SCNVector3(0, 0, -x * 1.5))
        }
        ball(0.06, shellMaterial, at: SCNVector3(0, 0.56, 0))
        for side in [CGFloat(-1), 1] {
            ball(0.06, accentGlowMaterials[1], at: SCNVector3(0.36 * side, -0.08, 0.52), scale: SCNVector3(1.4, 0.7, 0.3))
        }
        limbs(hand: shellMaterial, foot: shellMaterial)
        return CostumeLook(faceY: 0.06, faceZ: 0.6, topY: 0.48, chestZ: 0.52, sideX: 0.74)
    }

    private func buildBoba() -> CostumeLook {
        let cup = SCNNode(geometry: SCNCone(topRadius: 0.56, bottomRadius: 0.44, height: 1.0))
        cup.geometry?.materials = [shellMaterial]
        cup.position = SCNVector3(0, -0.08, 0)
        costume.addChildNode(cup)
        // Tapioca pearls showing through at the bottom.
        for i in 0..<9 {
            let a = -1.2 + CGFloat(i) * 0.3
            ball(0.075, bellyMaterial, at: SCNVector3(sin(a) * 0.46, -0.46 + CGFloat(i % 2) * 0.1, cos(a) * 0.46))
        }
        ball(1, RobotMaterials.clearGlass(strength: 0.3), at: SCNVector3(0, 0.42, 0), scale: SCNVector3(0.57, 0.22, 0.57))
        let rim = SCNNode(geometry: SCNTorus(ringRadius: 0.56, pipeRadius: 0.035))
        rim.geometry?.materials = [RobotMaterials.glossyColor(NSColor(calibratedWhite: 0.96, alpha: 1))]
        rim.position = SCNVector3(0, 0.42, 0)
        costume.addChildNode(rim)
        cylinder(0.055, 0.42, accentMaterial, at: SCNVector3(0.15, 0.62, 0.05), euler: SCNVector3(0, 0, -0.3))
        limbs(hand: shellMaterial, foot: shellMaterial)
        return CostumeLook(faceY: 0.08, faceZ: 0.5, topY: 0.6, chestZ: 0.5, sideX: 0.6)
    }

    private func buildStrawberry() -> CostumeLook {
        ball(1, shellMaterial, at: SCNVector3(0, 0.02, 0), scale: SCNVector3(0.68, 0.58, 0.6))
        ball(1, shellMaterial, at: SCNVector3(0, -0.28, 0), scale: SCNVector3(0.5, 0.42, 0.46))
        // Seeds, kept away from the face.
        for (x, y) in [(-0.5, 0.1), (0.5, 0.12), (-0.38, -0.3), (0.38, -0.3), (0, -0.5), (-0.18, -0.42), (0.2, -0.44),
                       (-0.55, -0.12), (0.56, -0.1), (-0.3, 0.42), (0.32, 0.4)] {
            let seed = ball(0.03, bellyMaterial, at: surface(x, y), scale: SCNVector3(0.7, 1.1, 0.5))
            seed.position.z *= y < -0.2 ? 0.86 : 1
        }
        // Leafy crown.
        for i in 0..<6 {
            let a = CGFloat(i) / 6 * CGFloat.pi * 2
            ball(1, accentMaterial, at: SCNVector3(cos(a) * 0.2, 0.55, sin(a) * 0.2), scale: SCNVector3(0.2, 0.05, 0.1),
                 euler: SCNVector3(0, -a, 0.35))
        }
        cylinder(0.035, 0.18, accentMaterial, at: SCNVector3(0, 0.66, 0))
        limbs(hand: accentMaterial, foot: accentMaterial)
        return CostumeLook(faceY: 0.12, topY: 0.58)
    }

    // MARK: Fantasy

    private func buildDragon() -> CostumeLook {
        roundBody()
        for side in [CGFloat(-1), 1] {
            cone(0.07, 0.24, accentMaterial, at: SCNVector3(0.26 * side, 0.64, -0.05), euler: SCNVector3(-0.35, 0, -0.3 * side))
            // Little wings on the back.
            ball(1, accentMaterial, at: SCNVector3(0.5 * side, 0.12, -0.4), scale: SCNVector3(0.05, 0.24, 0.3),
                 euler: SCNVector3(0.3, 0.5 * side, -0.5 * side))
        }
        ball(1, bellyMaterial, at: SCNVector3(0, -0.28, 0.36), scale: SCNVector3(0.4, 0.3, 0.24))
        for (y, z) in [(0.55, -0.32), (0.4, -0.5), (0.15, -0.6)] {
            cone(0.06, 0.13, accentMaterial, at: SCNVector3(0, y, z), euler: SCNVector3(-0.7, 0, 0))
        }
        cone(0.13, 0.5, shellMaterial, at: SCNVector3(0, -0.4, -0.66), euler: SCNVector3(-1.25, 0, 0))
        limbs(hand: shellMaterial, foot: accentMaterial)
        return CostumeLook(topY: 0.6)
    }

    private func buildGhost() -> CostumeLook {
        ball(1, shellMaterial, at: SCNVector3(0, 0.08, 0), scale: SCNVector3(0.62, 0.6, 0.56))
        let skirt = SCNNode(geometry: SCNCylinder(radius: 0.62, height: 0.5))
        skirt.geometry?.materials = [shellMaterial]
        skirt.position = SCNVector3(0, -0.2, 0)
        skirt.scale = SCNVector3(1, 1, 0.9)
        costume.addChildNode(skirt)
        for i in 0..<8 {
            let a = CGFloat(i) / 8 * CGFloat.pi * 2
            ball(0.14, shellMaterial, at: SCNVector3(cos(a) * 0.5, -0.45, sin(a) * 0.45))
        }
        for arm in [leftArm, rightArm] {
            capsule(0.08, 0.28, shellMaterial, at: SCNVector3(0, 0.16, 0), in: arm)
        }
        return CostumeLook(faceY: 0.12, faceZ: 0.56, eyeSpacing: 0.2, topY: 0.6, chestZ: 0.58, sideX: 0.62)
    }

    private func buildSlime() -> CostumeLook {
        ball(1, shellMaterial, at: SCNVector3(0, -0.2, 0), scale: SCNVector3(0.74, 0.52, 0.64))
        ball(1, shellMaterial, at: SCNVector3(0, -0.56, 0), scale: SCNVector3(0.84, 0.26, 0.72))
        ball(0.06, shellMaterial, at: SCNVector3(0, 0.34, 0), scale: SCNVector3(1, 1.6, 1))
        let shine = RobotMaterials.glow(.white, intensity: 0.6)
        shine.transparency = 0.7
        ball(1, shine, at: SCNVector3(-0.3, 0.08, 0.46), scale: SCNVector3(0.1, 0.06, 0.03), euler: SCNVector3(0, 0, 0.5))
        return CostumeLook(faceY: -0.1, faceZ: 0.6, eyeSpacing: 0.22, topY: 0.34, chestZ: 0.66, sideX: 0.74)
    }

    // MARK: Accessories

    func buildAccessory(_ accessory: Accessory, look: CostumeLook) {
        let parent = accessoryNode
        func m(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> SCNMaterial {
            RobotMaterials.glossyColor(NSColor(calibratedRed: r, green: g, blue: b, alpha: 1))
        }
        let top = min(look.topY, Self.topLimit - 0.22)
        switch accessory {
        case .none:
            break
        case .bow:
            let red = m(1, 0.32, 0.5)
            let bow = SCNNode()
            bow.position = SCNVector3(0.3, top - 0.02, 0.2)
            bow.eulerAngles.z = -0.35
            bow.scale = SCNVector3(1.5, 1.5, 1.5)
            parent.addChildNode(bow)
            for side in [CGFloat(-1), 1] {
                ball(1, red, at: SCNVector3(0.1 * side, 0, 0), scale: SCNVector3(0.12, 0.09, 0.05),
                     euler: SCNVector3(0, 0, 0.3 * side), in: bow)
            }
            ball(0.045, red, at: .init(0, 0, 0.02), in: bow)
        case .cap:
            let blue = m(0.25, 0.45, 0.95)
            ball(1, blue, at: SCNVector3(0, top + 0.02, 0), scale: SCNVector3(0.44, 0.22, 0.42), in: parent)
            let brim = SCNNode(geometry: SCNCylinder(radius: 0.26, height: 0.03))
            brim.geometry?.materials = [blue]
            brim.position = SCNVector3(0, top - 0.02, 0.36)
            brim.scale = SCNVector3(1, 1, 0.7)
            brim.eulerAngles.x = 0.15
            parent.addChildNode(brim)
            ball(0.04, m(1, 1, 1), at: SCNVector3(0, top + 0.22, 0), in: parent)
        case .flower:
            let flower = SCNNode()
            flower.position = SCNVector3(-0.32, top - 0.02, 0.24)
            flower.eulerAngles = SCNVector3(-0.3, -0.3, 0)
            flower.scale = SCNVector3(1.4, 1.4, 1.4)
            parent.addChildNode(flower)
            for i in 0..<5 {
                let a = CGFloat(i) / 5 * CGFloat.pi * 2
                ball(0.065, m(1, 0.7, 0.82), at: SCNVector3(cos(a) * 0.08, sin(a) * 0.08, 0),
                     scale: SCNVector3(1, 1, 0.4), in: flower)
            }
            ball(0.045, m(1, 0.85, 0.3), at: SCNVector3(0, 0, 0.02), in: flower)
        case .glasses:
            let frame = m(0.12, 0.12, 0.16)
            let glasses = SCNNode()
            glasses.position = SCNVector3(0, look.faceY, look.faceZ + 0.05)
            parent.addChildNode(glasses)
            for side in [CGFloat(-1), 1] {
                let ring = SCNNode(geometry: SCNTorus(ringRadius: 0.13, pipeRadius: 0.018))
                ring.geometry?.materials = [frame]
                ring.eulerAngles.x = .pi / 2
                ring.position = SCNVector3(look.eyeSpacing * side, 0, 0)
                glasses.addChildNode(ring)
            }
            cylinder(0.014, max(0.04, look.eyeSpacing * 2 - 0.26), frame, at: .init(0, 0.03, 0),
                     euler: SCNVector3(0, 0, CGFloat.pi / 2), in: glasses)
        case .headphones:
            let band = SCNNode(geometry: SCNTorus(ringRadius: look.sideX, pipeRadius: 0.035))
            band.geometry?.materials = [m(0.2, 0.2, 0.24)]
            band.eulerAngles.x = .pi / 2
            band.position = SCNVector3(0, min(0.08, Self.topLimit - look.sideX - 0.04), 0)
            parent.addChildNode(band)
            for side in [CGFloat(-1), 1] {
                cylinder(0.15, 0.1, accentGlowMaterials[2], at: SCNVector3(look.sideX * side, 0.02, 0),
                         euler: SCNVector3(0, 0, CGFloat.pi / 2), in: parent)
            }
        case .crown:
            let gold = RobotMaterials.gold()
            let crown = SCNNode()
            crown.position = SCNVector3(0, top + 0.02, 0)
            crown.eulerAngles.z = 0.12
            crown.scale = SCNVector3(1.35, 1.35, 1.35)
            parent.addChildNode(crown)
            let band = SCNNode(geometry: SCNTube(innerRadius: 0.17, outerRadius: 0.19, height: 0.1))
            band.geometry?.materials = [gold]
            crown.addChildNode(band)
            for i in 0..<5 {
                let a = CGFloat(i) / 5 * CGFloat.pi * 2
                cone(0.045, 0.1, gold, at: SCNVector3(cos(a) * 0.18, 0.09, sin(a) * 0.18), in: crown)
            }
            ball(0.035, m(1, 0.3, 0.45), at: SCNVector3(0, 0, 0.19), in: crown)
        case .bowTie:
            let red = m(0.95, 0.2, 0.3)
            let tie = SCNNode()
            tie.position = SCNVector3(0, -0.3, look.chestZ)
            tie.scale = SCNVector3(1.4, 1.4, 1.4)
            parent.addChildNode(tie)
            for side in [CGFloat(-1), 1] {
                cone(0.08, 0.15, red, at: SCNVector3(0.07 * side, 0, 0), euler: SCNVector3(0, 0, CGFloat.pi / 2 * side), in: tie)
            }
            ball(0.04, red, at: .init(0, 0, 0.02), in: tie)
        }
    }

    // MARK: Helpers

    /// The standard round "gumdrop" body most characters share.
    private func roundBody(scaleX: CGFloat = 1, scaleY: CGFloat = 1, scaleZ: CGFloat = 1) {
        ball(1, shellMaterial, at: .init(0, 0, 0), scale: SCNVector3(0.68 * scaleX, 0.62 * scaleY, 0.6 * scaleZ))
        ball(1, shellMaterial, at: SCNVector3(0, -0.22, 0), scale: SCNVector3(0.66 * scaleX, 0.36 * scaleY, 0.58 * scaleZ))
    }

    /// A point on the front of the standard body.
    private func surface(_ x: CGFloat, _ y: CGFloat) -> SCNVector3 {
        let r = 1 - (x / 0.68) * (x / 0.68) - (y / 0.62) * (y / 0.62)
        return SCNVector3(x, y, 0.6 * sqrt(max(0.02, r)))
    }

    /// Arms and legs with the given hand and foot materials.
    private func limbs(hand: SCNMaterial, foot: SCNMaterial) {
        for arm in [leftArm, rightArm] {
            capsule(0.08, Self.armLength, shellMaterial, at: SCNVector3(0, Self.armLength / 2, 0), in: arm)
            ball(0.1, hand, at: SCNVector3(0, Self.armLength, 0), in: arm)
        }
        legs(foot: foot)
    }

    private func legs(foot: SCNMaterial, footScale: SCNVector3 = SCNVector3(1, 0.75, 1.2)) {
        for leg in [leftLeg, rightLeg] {
            capsule(0.08, 0.26, shellMaterial, at: SCNVector3(0, -0.1, 0), in: leg)
            ball(0.1, foot, at: SCNVector3(0, -0.24, 0.03), scale: footScale, in: leg)
        }
    }

    private func ink() -> SCNMaterial {
        RobotMaterials.glossyColor(NSColor(calibratedRed: 0.12, green: 0.1, blue: 0.14, alpha: 1))
    }

    /// Adds a part to `parent` (the costume by default). Parts added to limbs are tagged so a
    /// later change of character can remove them.
    @discardableResult
    private func place(_ geometry: SCNGeometry, _ material: SCNMaterial, at position: SCNVector3,
                       scale: SCNVector3?, euler: SCNVector3?, in parent: SCNNode?) -> SCNNode {
        let node = SCNNode(geometry: geometry)
        node.geometry?.materials = [material]
        node.position = position
        if let scale { node.scale = scale }
        if let euler { node.eulerAngles = euler }
        let target = parent ?? costume
        if [leftArm, rightArm, leftLeg, rightLeg].contains(target) { node.name = "costume" }
        target.addChildNode(node)
        return node
    }

    @discardableResult
    private func ball(_ radius: CGFloat, _ material: SCNMaterial, at p: SCNVector3, scale: SCNVector3? = nil,
                      euler: SCNVector3? = nil, in parent: SCNNode? = nil) -> SCNNode {
        let sphere = SCNSphere(radius: radius)
        sphere.segmentCount = radius >= 0.5 ? 64 : 24
        return place(sphere, material, at: p, scale: scale, euler: euler, in: parent)
    }

    @discardableResult
    private func cone(_ radius: CGFloat, _ height: CGFloat, _ material: SCNMaterial, at p: SCNVector3,
                      euler: SCNVector3? = nil, in parent: SCNNode? = nil) -> SCNNode {
        place(SCNCone(topRadius: 0.012, bottomRadius: radius, height: height), material, at: p, scale: nil,
              euler: euler, in: parent)
    }

    @discardableResult
    private func capsule(_ radius: CGFloat, _ height: CGFloat, _ material: SCNMaterial, at p: SCNVector3,
                         euler: SCNVector3? = nil, in parent: SCNNode? = nil) -> SCNNode {
        place(SCNCapsule(capRadius: radius, height: height), material, at: p, scale: nil, euler: euler, in: parent)
    }

    @discardableResult
    private func cylinder(_ radius: CGFloat, _ height: CGFloat, _ material: SCNMaterial, at p: SCNVector3,
                          euler: SCNVector3? = nil, in parent: SCNNode? = nil) -> SCNNode {
        place(SCNCylinder(radius: radius, height: height), material, at: p, scale: nil, euler: euler, in: parent)
    }
}
