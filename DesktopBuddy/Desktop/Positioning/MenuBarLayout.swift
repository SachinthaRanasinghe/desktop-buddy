import CoreGraphics

/// Geometry for Bimo's home: the menu bar strip of the main screen. Pure maths, unit-tested.
/// Rects are in screen points, origin bottom-left (AppKit convention).
enum MenuBarLayout {
    /// Horizontal centre of the Apple logo, from the left edge of the screen.
    static let logoCenterX: CGFloat = 27
    /// Bimo's height in points at size 1.0. A bit taller than a standard menu bar, so in the
    /// middle of the screen his feet dip a few points below it.
    static let baseHeight: CGFloat = 36
    /// The most Bimo may reach below the menu bar.
    static let maxOverhang: CGFloat = 14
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

    /// Bimo's height in points: `baseHeight × scale`, at most `maxOverhang` below the menu bar.
    static func bimoHeight(menuBarHeight: CGFloat, scale: CGFloat) -> CGFloat {
        let fits = max(10, menuBarHeight + maxOverhang - groundInset - 2)
        return min(baseHeight * scale, fits)
    }

    /// The window: the menu bar strip, reaching just far enough below it for Bimo's feet.
    /// Nil when there is no visible menu bar to live in.
    static func windowFrame(screenFrame: CGRect, menuBarHeight: CGFloat, scale: CGFloat = 1) -> CGRect? {
        guard menuBarHeight >= 16 else { return nil }
        let height = max(menuBarHeight, bimoHeight(menuBarHeight: menuBarHeight, scale: scale) + groundInset + 2)
        return CGRect(x: screenFrame.minX, y: screenFrame.maxY - height, width: screenFrame.width, height: height)
    }

    /// Points per scene unit.
    static func pointsPerUnit(menuBarHeight: CGFloat, scale: CGFloat) -> CGFloat {
        bimoHeight(menuBarHeight: menuBarHeight, scale: scale) / RobotRig.height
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
    /// `topInset` is how far down from the top of the screen Bimo's window reaches.
    static func bubbleOrigin(bimoX: CGFloat, panelSize: CGSize, screenFrame: CGRect, topInset: CGFloat) -> CGPoint {
        let x = min(max(screenFrame.minX + 4, bimoX - panelSize.width / 2), screenFrame.maxX - panelSize.width - 4)
        return CGPoint(x: x, y: screenFrame.maxY - topInset - panelSize.height - 2)
    }
}
