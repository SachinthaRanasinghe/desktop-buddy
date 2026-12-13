import CoreGraphics

/// Where the buddy window goes on screen. Pure geometry, unit-tested.
enum BuddyPlacement {
    static let margin: CGFloat = 24

    /// Origin for the window given the preset, a remembered origin and the available screens.
    /// - Parameters:
    ///   - visibleFrames: visible frames of all screens; the first is the main screen.
    static func origin(preset: StartPosition, size: CGSize, remembered: CGPoint?,
                       visibleFrames: [CGRect]) -> CGPoint {
        guard let main = visibleFrames.first else { return .zero }
        if preset == .remembered, let remembered {
            let frame = CGRect(origin: remembered, size: size)
            // Keep it if at least a good chunk of the robot is on some screen.
            if let screen = visibleFrames.max(by: { overlap($0, frame) < overlap($1, frame) }),
               overlap(screen, frame) >= size.width * size.height * 0.35 {
                return clamp(frame, to: screen).origin
            }
        }
        let corner: StartPosition = preset == .remembered ? .bottomRight : preset
        switch corner {
        case .bottomLeft:
            return CGPoint(x: main.minX + margin, y: main.minY)
        case .topRight:
            return CGPoint(x: main.maxX - size.width - margin, y: main.maxY - size.height)
        case .topLeft:
            return CGPoint(x: main.minX + margin, y: main.maxY - size.height)
        default:
            return CGPoint(x: main.maxX - size.width - margin, y: main.minY)
        }
    }

    static func clamp(_ frame: CGRect, to screen: CGRect) -> CGRect {
        var f = frame
        f.origin.x = min(max(f.minX, screen.minX - f.width * 0.25), screen.maxX - f.width * 0.75)
        f.origin.y = min(max(f.minY, screen.minY - f.height * 0.1), screen.maxY - f.height)
        return f
    }

    /// Direction (-1...1 on each axis, y up) from the robot toward the middle of its screen.
    static func directionToScreenCenter(robotCenter: CGPoint, screen: CGRect) -> CGPoint {
        guard screen.width > 0, screen.height > 0 else { return .zero }
        let dx = (screen.midX - robotCenter.x) / (screen.width / 2)
        let dy = (screen.midY - robotCenter.y) / (screen.height / 2)
        return CGPoint(x: max(-1, min(1, dx)) * 0.8, y: max(-1, min(1, dy)) * 0.4)
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        return i.isNull ? 0 : i.width * i.height
    }
}
