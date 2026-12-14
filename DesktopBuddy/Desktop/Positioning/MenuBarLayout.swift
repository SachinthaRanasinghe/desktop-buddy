import CoreGraphics

/// Geometry for Bimo's home: the menu bar strip of the main screen. Pure maths, unit-tested.
/// Rects are in screen points, origin bottom-left (AppKit convention).
enum MenuBarLayout {
    /// Horizontal centre of the Apple logo, from the left edge of the screen.
    static let logoCenterX: CGFloat = 27
    /// Bimo's height in points at size 1.0: as tall as fits inside a standard menu bar.
    static let baseHeight: CGFloat = 28
    /// Bimo plays in the middle of the bar, away from app menus (left) and status icons (right).
    static let stageFraction: ClosedRange<CGFloat> = 0.3...0.7
    /// Bimo stands this far above the bottom edge of the menu bar.
    static let groundInset: CGFloat = 1
    /// Keep this much space between Bimo and the screen edges.
    static let edgeMargin: CGFloat = 14

    /// Height of the menu bar (0 when hidden).
    static func menuBarHeight(screenFrame: CGRect, visibleFrame: CGRect) -> CGFloat {
        max(0, screenFrame.maxY - visibleFrame.maxY)
    }

    /// The window covering the menu bar, or nil when there is no visible menu bar to live in.
    static func windowFrame(screenFrame: CGRect, menuBarHeight: CGFloat) -> CGRect? {
        guard menuBarHeight >= 16 else { return nil }
        return CGRect(x: screenFrame.minX, y: screenFrame.maxY - menuBarHeight,
                      width: screenFrame.width, height: menuBarHeight)
    }

    /// Points per scene unit. Bimo is sized by `scale`, but never taller than the menu bar allows.
    static func pointsPerUnit(menuBarHeight: CGFloat, scale: CGFloat) -> CGFloat {
        let wanted = baseHeight * scale
        let fits = max(10, menuBarHeight - groundInset - 2)
        return min(wanted, fits) / RobotRig.height
    }

    /// Stretches of the bar Bimo can walk on, in window points: the middle of the bar, minus
    /// the camera notch (if any) and the status icons on the right.
    /// - Parameters:
    ///   - notch: the notch's horizontal span in window points, if the screen has one.
    ///   - statusItemsMinX: left edge of the status icons, in window points, if known.
    static func walkableSegments(width: CGFloat, notch: ClosedRange<CGFloat>?,
                                 statusItemsMinX: CGFloat? = nil) -> [ClosedRange<CGFloat>] {
        let pad: CGFloat = 16
        let lower = width * stageFraction.lowerBound
        var upper = width * stageFraction.upperBound
        if let statusItemsMinX { upper = min(upper, statusItemsMinX - pad) }
        guard upper - lower > 40 else {
            // Very crowded bar: use whatever room is left of the status icons.
            let fallbackUpper = max(edgeMargin + 40, (statusItemsMinX ?? width) - pad)
            return [max(edgeMargin, fallbackUpper - 120)...fallbackUpper]
        }
        var segments = [lower...upper]
        if let notch, notch.upperBound > lower, notch.lowerBound < upper {
            segments = [lower...(notch.lowerBound - pad), (notch.upperBound + pad)...upper]
        }
        return segments.filter { $0.upperBound - $0.lowerBound > 40 }
    }

    /// Where the speech-bubble panel goes: centred under Bimo, kept on screen.
    static func bubbleOrigin(bimoX: CGFloat, panelSize: CGSize, screenFrame: CGRect, menuBarHeight: CGFloat) -> CGPoint {
        let x = min(max(screenFrame.minX + 4, bimoX - panelSize.width / 2), screenFrame.maxX - panelSize.width - 4)
        return CGPoint(x: x, y: screenFrame.maxY - menuBarHeight - panelSize.height - 2)
    }
}
