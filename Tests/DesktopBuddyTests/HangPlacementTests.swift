import CoreGraphics
import Testing
@testable import Desktop_Buddy

@Suite struct HangPlacementTests {
    // A 1680×1050 screen with a 30 pt menu bar and a 74 pt Dock.
    let screen = CGRect(x: 0, y: 0, width: 1680, height: 1050)
    let visible = CGRect(x: 0, y: 74, width: 1680, height: 946)

    @Test func menuBarHeight() {
        #expect(HangPlacement.menuBarHeight(screenFrame: screen, visibleFrame: visible) == 30)
        #expect(HangPlacement.menuBarHeight(screenFrame: screen, visibleFrame: screen) == 0)
    }

    @Test func windowHugsTopLeftCorner() {
        let l = HangPlacement.layout(screenFrame: screen, visibleFrame: visible, scale: 1)
        #expect(l.windowFrame.minX == 0)
        #expect(l.windowFrame.maxY == 1050)
    }

    @Test func handsGripTheAppleLogo() {
        let l = HangPlacement.layout(screenFrame: screen, visibleFrame: visible, scale: 1)
        let gripOnScreen = CGPoint(x: l.windowFrame.minX + l.gripInWindow.x, y: l.windowFrame.minY + l.gripInWindow.y)
        // The hands (±8 pt from the grip) stay on the ~13 pt wide logo.
        #expect(abs(gripOnScreen.x - HangPlacement.logoCenterX) <= 6)
        // Bottom of the logo: 70% down a 30 pt menu bar.
        #expect(abs(gripOnScreen.y - (1050 - 21)) < 0.001)
    }

    @Test func hiddenMenuBarHangsFromTopEdge() {
        let l = HangPlacement.layout(screenFrame: screen, visibleFrame: screen, scale: 1)
        #expect(l.windowFrame.maxY - (l.windowFrame.minY + l.gripInWindow.y) == 4)
    }

    @Test func scaleMakesBimoBigger() {
        let small = HangPlacement.layout(screenFrame: screen, visibleFrame: visible, scale: 0.8)
        let big = HangPlacement.layout(screenFrame: screen, visibleFrame: visible, scale: 1.5)
        #expect(big.pointsPerUnit > small.pointsPerUnit)
        #expect(big.windowFrame.height > small.windowFrame.height)
        // The hands stay on the logo whatever the size.
        #expect(big.gripInWindow.x == small.gripInWindow.x)
    }

    @Test func bubbleSitsToTheRightInsideTheWindow() {
        let l = HangPlacement.layout(screenFrame: screen, visibleFrame: visible, scale: 1)
        #expect(l.bubbleArea.minX > l.gripInWindow.x)
        #expect(l.bubbleArea.maxX <= l.windowFrame.width + 0.001)
        #expect(l.bubbleArea.minY >= 0)
        #expect(l.bubbleArea.maxY <= l.windowFrame.height + 0.001)
    }

    @Test func screenCenterIsDownAndRight() {
        let d = HangPlacement.directionToScreenCenter(from: CGPoint(x: 27, y: 1000), screen: visible)
        #expect(d.x > 0)
        #expect(d.y < 0)
    }
}
