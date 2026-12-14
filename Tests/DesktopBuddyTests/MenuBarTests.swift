import CoreGraphics
import Testing
@testable import Desktop_Buddy

@Suite struct MenuBarLayoutTests {
    let screen = CGRect(x: 0, y: 0, width: 1680, height: 1050)
    let visible = CGRect(x: 0, y: 74, width: 1680, height: 946)   // 30 pt menu bar, Dock at the bottom

    @Test func windowIsTheMenuBarPlusAFewPoints() throws {
        let bar = MenuBarLayout.menuBarHeight(screenFrame: screen, visibleFrame: visible)
        #expect(bar == 30)
        let frame = try #require(MenuBarLayout.windowFrame(screenFrame: screen, menuBarHeight: bar))
        #expect(frame.maxY == 1050)
        #expect(frame.width == 1680)
        // Feet dip only a little below the menu bar.
        #expect(visible.maxY - frame.minY <= MenuBarLayout.maxOverhang)
    }

    @Test func noWindowWhenMenuBarIsHidden() {
        #expect(MenuBarLayout.windowFrame(screenFrame: screen, menuBarHeight: 0) == nil)
    }

    @Test func bimoFitsInsideHisWindow() throws {
        for scale in stride(from: 0.7, through: 1.2, by: 0.05) {
            let frame = try #require(MenuBarLayout.windowFrame(screenFrame: screen, menuBarHeight: 24, scale: scale))
            let ppu = MenuBarLayout.pointsPerUnit(menuBarHeight: 24, scale: scale)
            #expect(MenuBarLayout.groundInset + RobotRig.height * ppu <= frame.height, "too tall at scale \(scale)")
            #expect(frame.height - 24 <= MenuBarLayout.maxOverhang)
        }
    }

    @Test func defaultSizeIsBiggerThanTheBar() {
        let ppu = MenuBarLayout.pointsPerUnit(menuBarHeight: 30, scale: 1)
        #expect(abs(RobotRig.height * ppu - 36) < 0.01)
    }

    @Test func playsInTheMiddleOfTheBar() {
        let segments = MenuBarLayout.walkableSegments(width: 1680, notch: nil)
        #expect(segments == [504...1176])
    }

    @Test func notchSplitsTheMiddle() {
        let segments = MenuBarLayout.walkableSegments(width: 1512, notch: 660...852)
        #expect(segments.count == 2)
        #expect(segments[0].upperBound < 660)
        #expect(segments[1].lowerBound > 852)
        #expect(segments[0].lowerBound >= 1512 * 0.3 - 0.01)
    }

    @Test func keepsClearOfStatusIcons() {
        let segments = MenuBarLayout.walkableSegments(width: 1680, notch: nil, statusItemsMinX: 1000)
        #expect(segments.last!.upperBound <= 1000 - 16)
        let crowded = MenuBarLayout.walkableSegments(width: 1680, notch: nil, statusItemsMinX: 520)
        #expect(!crowded.isEmpty)
        #expect(crowded.last!.upperBound <= 520 - 16)
    }

    @Test func bubbleStaysOnScreenUnderTheBar() {
        let size = CGSize(width: 340, height: 44)
        let left = MenuBarLayout.bubbleOrigin(bimoX: 10, panelSize: size, screenFrame: screen, topInset: 39)
        #expect(left.x >= 0)
        #expect(left.y + size.height <= 1050 - 39)
        let right = MenuBarLayout.bubbleOrigin(bimoX: 1675, panelSize: size, screenFrame: screen, topInset: 39)
        #expect(right.x + size.width <= 1680)
    }
}

@Suite struct WanderPlannerTests {
    let planner = WanderPlanner(segments: [1...60, 80...120], minimumStep: 3, maximumStep: 40)

    @Test func targetsStayOnTheSameStretch() {
        var g = SeededGenerator(state: 7)
        for start in stride(from: CGFloat(1), through: 60, by: 3) {
            for _ in 0..<20 {
                let t = planner.target(from: start, using: &g)
                #expect((1...60).contains(t), "from \(start) went to \(t)")
                #expect(abs(t - start) >= 3 - 0.0001)
                #expect(abs(t - start) <= 40 + 0.0001)
            }
        }
    }

    @Test func neverWalksThroughTheNotch() {
        var g = SeededGenerator(state: 9)
        for _ in 0..<200 {
            let t = planner.target(from: 100, using: &g)
            #expect((80...120).contains(t))
        }
    }

    @Test func clampSnapsOntoNearestStretch() {
        #expect(planner.clamp(-5) == 1)
        #expect(planner.clamp(65) == 60)
        #expect(planner.clamp(78) == 80)
        #expect(planner.clamp(30) == 30)
    }

    @Test func picksAVarietyOfActivities() {
        var g = SeededGenerator(state: 3)
        var kinds = Set<String>()
        var previous: WanderActivity?
        for _ in 0..<400 {
            let a = planner.next(from: 30, previous: previous, using: &g)
            kinds.insert(String(describing: a).components(separatedBy: "(").first ?? "")
            previous = a
        }
        #expect(kinds.count >= 10, "only saw \(kinds)")
    }
}
