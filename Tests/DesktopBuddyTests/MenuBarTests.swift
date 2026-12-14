import CoreGraphics
import Testing
@testable import Desktop_Buddy

@Suite struct MenuBarLayoutTests {
    let screen = CGRect(x: 0, y: 0, width: 1680, height: 1050)
    let visible = CGRect(x: 0, y: 74, width: 1680, height: 946)   // 30 pt menu bar, Dock at the bottom

    @Test func windowCoversExactlyTheMenuBar() throws {
        let bar = MenuBarLayout.menuBarHeight(screenFrame: screen, visibleFrame: visible)
        #expect(bar == 30)
        let frame = try #require(MenuBarLayout.windowFrame(screenFrame: screen, menuBarHeight: bar))
        #expect(frame == CGRect(x: 0, y: 1020, width: 1680, height: 30))
        // Nothing below the menu bar is covered, so window buttons stay reachable.
        #expect(frame.minY >= visible.maxY)
    }

    @Test func noWindowWhenMenuBarIsHidden() {
        #expect(MenuBarLayout.windowFrame(screenFrame: screen, menuBarHeight: 0) == nil)
    }

    @Test func bimoFitsInsideTheMenuBar() {
        for scale in stride(from: 0.7, through: 1.3, by: 0.1) {
            let ppu = MenuBarLayout.pointsPerUnit(menuBarHeight: 24, scale: scale)
            let top = MenuBarLayout.groundInset + RobotRig.height * ppu
            #expect(top <= 24, "too tall at scale \(scale)")
        }
    }

    @Test func defaultSizeFillsTheBar() {
        let ppu = MenuBarLayout.pointsPerUnit(menuBarHeight: 30, scale: 1)
        let height = RobotRig.height * ppu
        #expect(height >= 26)
        #expect(height + MenuBarLayout.groundInset <= 30)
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
        let left = MenuBarLayout.bubbleOrigin(bimoX: 10, panelSize: size, screenFrame: screen, menuBarHeight: 30)
        #expect(left.x >= 0)
        #expect(left.y + size.height <= 1020)
        let right = MenuBarLayout.bubbleOrigin(bimoX: 1675, panelSize: size, screenFrame: screen, menuBarHeight: 30)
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
