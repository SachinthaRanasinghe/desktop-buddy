import AppKit
import SceneKit

/// Materials for the robot. Physically based shading gives the soft "collectible toy" look.
enum RobotMaterials {
    static let ledCyan = NSColor(calibratedRed: 0.38, green: 0.92, blue: 1.0, alpha: 1)
    static let accentBlue = NSColor(calibratedRed: 0.22, green: 0.55, blue: 1.0, alpha: 1)

    static func shell() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(calibratedWhite: 0.97, alpha: 1)
        m.roughness.contents = 0.32
        m.metalness.contents = 0.0
        m.clearCoat.contents = 0.9
        m.clearCoatRoughness.contents = 0.08
        return m
    }

    /// Glossy coloured shell (a pastel candy finish).
    static func tintedShell(_ color: NSColor) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = color
        m.roughness.contents = 0.38
        m.metalness.contents = 0.0
        m.clearCoat.contents = 0.6
        m.clearCoatRoughness.contents = 0.06
        return m
    }

    /// Soft, satin "plush toy" finish for the animal and creature characters.
    static func plush(_ color: NSColor) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = color
        m.roughness.contents = 0.55
        m.metalness.contents = 0.0
        m.clearCoat.contents = 0.25
        m.clearCoatRoughness.contents = 0.3
        return m
    }

    /// See-through, jelly-like finish (ghost and slime).
    static func jelly(_ color: NSColor, transparency: CGFloat) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = color
        m.roughness.contents = 0.15
        m.clearCoat.contents = 1
        m.clearCoatRoughness.contents = 0.05
        m.emission.contents = color.blended(withFraction: 0.75, of: .black)
        m.transparency = transparency
        m.transparencyMode = .dualLayer
        return m
    }

    /// Clear glass, for the astro bear's helmet and the boba lid: a faint additive sheen, so
    /// whatever is inside stays easy to see.
    static func clearGlass(strength: CGFloat = 0.14) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = NSColor(calibratedRed: 0.7 * strength, green: 0.85 * strength, blue: strength, alpha: 1)
        m.blendMode = .add
        m.writesToDepthBuffer = false
        m.isDoubleSided = false
        return m
    }

    /// Polished gold, for the crown.
    static func gold() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.3, alpha: 1)
        m.roughness.contents = 0.25
        m.metalness.contents = 0.85
        m.emission.contents = NSColor(calibratedRed: 0.35, green: 0.22, blue: 0.0, alpha: 1)
        return m
    }

    static func visorGlass() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(calibratedRed: 0.015, green: 0.02, blue: 0.035, alpha: 1)
        m.roughness.contents = 0.06
        m.metalness.contents = 0.15
        m.clearCoat.contents = 1.0
        m.clearCoatRoughness.contents = 0.02
        return m
    }

    static func joint() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(calibratedRed: 0.62, green: 0.66, blue: 0.74, alpha: 1)
        m.roughness.contents = 0.3
        m.metalness.contents = 0.7
        return m
    }

    /// Self-lit material for LEDs and accent lights. Brightness above 1 feeds the bloom.
    static func glow(_ color: NSColor, intensity: CGFloat = 1) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = color
        m.emission.contents = color
        m.emission.intensity = intensity
        m.isDoubleSided = true
        return m
    }

    static func glossyColor(_ color: NSColor) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = color
        m.roughness.contents = 0.25
        m.clearCoat.contents = 0.8
        m.emission.contents = color.withAlphaComponent(1).blended(withFraction: 0.6, of: .black)
        return m
    }

    /// A soft studio environment for reflections: bright top, cool blue/purple horizon.
    static func environmentImage() -> NSImage {
        let size = NSSize(width: 512, height: 256)
        return NSImage(size: size, flipped: false) { rect in
            let gradient = NSGradient(colors: [
                NSColor(calibratedRed: 0.10, green: 0.10, blue: 0.16, alpha: 1),
                NSColor(calibratedRed: 0.30, green: 0.30, blue: 0.55, alpha: 1),
                NSColor(calibratedRed: 0.55, green: 0.75, blue: 1.00, alpha: 1),
                NSColor(calibratedWhite: 0.95, alpha: 1),
                NSColor(calibratedWhite: 1.0, alpha: 1),
            ], atLocations: [0, 0.35, 0.5, 0.7, 1], colorSpace: .deviceRGB)!
            gradient.draw(in: rect, angle: 90)
            // Two soft "softbox" highlights that show up as reflections on the glass and shell.
            NSColor(calibratedWhite: 1, alpha: 0.9).setFill()
            NSBezierPath(roundedRect: NSRect(x: 150, y: 170, width: 90, height: 50), xRadius: 20, yRadius: 20).fill()
            NSColor(calibratedRed: 0.6, green: 0.5, blue: 1, alpha: 0.7).setFill()
            NSBezierPath(roundedRect: NSRect(x: 360, y: 140, width: 60, height: 40), xRadius: 16, yRadius: 16).fill()
            return true
        }
    }
}
