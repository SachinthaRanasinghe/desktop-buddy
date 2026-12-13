import AppKit
import SceneKit

/// The shape drawn by one LED eye.
enum EyeShape: Hashable, CaseIterable {
    case open          // tall rounded pill
    case happy         // ∩ arc
    case sleeping      // ∪ arc
    case determined    // pill with a slanted top
    case wide          // big round
    case heart
    case relaxed       // soft, half-lidded

    /// Path in eye-local units (scene metres). Origin is the eye centre.
    var path: NSBezierPath {
        let p: CGPath
        switch self {
        case .open:
            p = CGPath(roundedRect: CGRect(x: -0.085, y: -0.13, width: 0.17, height: 0.26),
                       cornerWidth: 0.085, cornerHeight: 0.085, transform: nil)
        case .happy:
            p = Self.arc(center: CGPoint(x: 0, y: -0.05), radius: 0.085, from: 15, to: 165, width: 0.06)
        case .sleeping:
            p = Self.arc(center: CGPoint(x: 0, y: 0.06), radius: 0.085, from: 195, to: 345, width: 0.045)
        case .determined:
            let m = CGMutablePath()
            m.move(to: CGPoint(x: -0.085, y: 0.09))
            m.addLine(to: CGPoint(x: 0.085, y: 0.025))
            m.addLine(to: CGPoint(x: 0.085, y: -0.05))
            m.addArc(center: CGPoint(x: 0, y: -0.05), radius: 0.085, startAngle: 0, endAngle: .pi, clockwise: true)
            m.closeSubpath()
            p = m
        case .wide:
            p = CGPath(ellipseIn: CGRect(x: -0.11, y: -0.12, width: 0.22, height: 0.24), transform: nil)
        case .heart:
            p = Self.heartPath(size: 0.24)
        case .relaxed:
            p = CGPath(roundedRect: CGRect(x: -0.095, y: -0.07, width: 0.19, height: 0.09),
                       cornerWidth: 0.045, cornerHeight: 0.045, transform: nil)
        }
        let path = NSBezierPath(cgPath: p)
        path.flatness = 0.002
        return path
    }

    static func arc(center: CGPoint, radius: CGFloat, from: CGFloat, to: CGFloat, width: CGFloat) -> CGPath {
        let m = CGMutablePath()
        m.addArc(center: center, radius: radius, startAngle: from * .pi / 180, endAngle: to * .pi / 180,
                 clockwise: false)
        return m.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 4)
    }

    /// A heart centred on the origin, `size` wide.
    static func heartPath(size s: CGFloat) -> CGPath {
        let m = CGMutablePath()
        let h = s * 0.9
        m.move(to: CGPoint(x: 0, y: -h * 0.5))
        m.addCurve(to: CGPoint(x: -s * 0.5, y: h * 0.12),
                   control1: CGPoint(x: -s * 0.12, y: -h * 0.28), control2: CGPoint(x: -s * 0.5, y: -h * 0.12))
        m.addArc(center: CGPoint(x: -s * 0.25, y: h * 0.16), radius: s * 0.25,
                 startAngle: .pi * 1.06, endAngle: 0, clockwise: true)
        m.addArc(center: CGPoint(x: s * 0.25, y: h * 0.16), radius: s * 0.25,
                 startAngle: .pi, endAngle: -.pi * 0.06, clockwise: true)
        m.addCurve(to: CGPoint(x: 0, y: -h * 0.5),
                   control1: CGPoint(x: s * 0.5, y: -h * 0.12), control2: CGPoint(x: s * 0.12, y: -h * 0.28))
        m.closeSubpath()
        return m
    }
}

/// A full facial expression: what each eye shows, plus extras.
enum Expression: Hashable, CaseIterable {
    case neutral, happy, sleeping, determined, surprised, love, relaxed, curious, wink

    var leftEye: EyeShape {
        switch self {
        case .neutral, .curious, .wink: .open
        case .happy: .happy
        case .sleeping: .sleeping
        case .determined: .determined
        case .surprised: .wide
        case .love: .heart
        case .relaxed: .relaxed
        }
    }

    var rightEye: EyeShape {
        switch self {
        case .wink: .happy
        default: leftEye
        }
    }

    /// Per-eye vertical squash, used for the curious "one eyebrow up" look.
    var leftScale: CGFloat { self == .curious ? 1.15 : 1 }
    var rightScale: CGFloat { self == .curious ? 0.55 : 1 }

    var showsBlush: Bool { self == .happy || self == .love || self == .wink }
    /// Blinking looks wrong on closed or arc-shaped eyes.
    var canBlink: Bool { [.neutral, .determined, .surprised, .curious].contains(self) }
}
