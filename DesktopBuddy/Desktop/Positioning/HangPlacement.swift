import CoreGraphics

/// Geometry for hanging Bimo from the Apple logo. Pure maths, unit-tested.
///
/// All rects are in screen points with the origin at the bottom-left (AppKit convention).
enum HangPlacement {
    /// Horizontal centre of the Apple logo, measured from the left edge of the screen.
    static let logoCenterX: CGFloat = 27
    /// The grip sits a little right of the logo's centre so Bimo's round body is not cut off by
    /// the screen edge. His left hand still holds the logo.
    static let gripOffsetX: CGFloat = 4
    /// How far down the menu bar Bimo's hands grip (the bottom of the logo), as a fraction of its height.
    static let gripDepthRatio: CGFloat = 0.7
    /// Scene units → points at size 1.0.
    static let basePointsPerUnit: CGFloat = 40
    static let baseBubbleWidth: CGFloat = 210

    struct Layout: Equatable {
        var windowFrame: CGRect
        /// Grip point inside the window (origin bottom-left).
        var gripInWindow: CGPoint
        /// Where the 3D view goes inside the window.
        var robotArea: CGRect
        /// Where the speech bubble goes inside the window.
        var bubbleArea: CGRect
        var pointsPerUnit: CGFloat
    }

    /// Height of the menu bar on this screen (0 when it is hidden).
    static func menuBarHeight(screenFrame: CGRect, visibleFrame: CGRect) -> CGFloat {
        max(0, screenFrame.maxY - visibleFrame.maxY)
    }

    static func layout(screenFrame: CGRect, visibleFrame: CGRect, scale: CGFloat) -> Layout {
        let ppu = basePointsPerUnit * scale
        let menuBar = menuBarHeight(screenFrame: screenFrame, visibleFrame: visibleFrame)
        let gripDepth = menuBar > 0 ? menuBar * gripDepthRatio : 4

        // Room below the grip for the body, swinging, Z's and hearts.
        let robotHeight = gripDepth + 2.3 * ppu
        let robotWidth = logoCenterX + 1.6 * ppu
        let bubbleWidth = baseBubbleWidth * min(max(scale, 0.8), 1.3)
        let size = CGSize(width: robotWidth + bubbleWidth, height: robotHeight)

        let frame = CGRect(x: screenFrame.minX, y: screenFrame.maxY - size.height, width: size.width, height: size.height)
        let grip = CGPoint(x: logoCenterX + gripOffsetX, y: robotHeight - gripDepth)
        let robotArea = CGRect(x: 0, y: 0, width: robotWidth, height: robotHeight)

        // The bubble sits to Bimo's right, level with his face.
        let faceY = grip.y + RobotRig.bodyCenterY * ppu
        let bubbleHeight: CGFloat = 90 * min(max(scale, 0.8), 1.3)
        let bubbleY = min(max(0, faceY - bubbleHeight / 2), robotHeight - bubbleHeight)
        let bubbleArea = CGRect(x: logoCenterX + 1.25 * ppu, y: bubbleY, width: bubbleWidth, height: bubbleHeight)

        return Layout(windowFrame: frame, gripInWindow: grip, robotArea: robotArea, bubbleArea: bubbleArea,
                      pointsPerUnit: ppu)
    }

    /// Direction (-1...1, y up) from Bimo toward the middle of the screen.
    static func directionToScreenCenter(from point: CGPoint, screen: CGRect) -> CGPoint {
        guard screen.width > 0, screen.height > 0 else { return .zero }
        let dx = (screen.midX - point.x) / (screen.width / 2)
        let dy = (screen.midY - point.y) / (screen.height / 2)
        return CGPoint(x: max(-1, min(1, dx)) * 0.8, y: max(-1, min(1, dy)) * 0.5)
    }
}
