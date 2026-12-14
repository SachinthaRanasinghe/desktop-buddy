import CoreGraphics

/// Things Bimo does when he is idle on the menu bar.
enum WanderActivity: Equatable, Sendable {
    case walk(to: CGFloat)
    case run(to: CGFloat)
    case lookAround
    case hop
    case wave
    case spin
    case dance
    case sit(seconds: Double)
    case stretch
    case visitLogo

    var isMove: Bool {
        switch self {
        case .walk, .run, .visitLogo: true
        default: false
        }
    }
}

/// Chooses Bimo's next idle activity. Pure, with injected randomness, so it is unit-tested.
struct WanderPlanner {
    /// Walkable stretches in scene units.
    var segments: [ClosedRange<CGFloat>]
    /// Shortest worthwhile walk, in scene units.
    var minimumStep: CGFloat = 3
    /// Longest single walk, in scene units.
    var maximumStep: CGFloat = 40
    /// Logo position in scene units, or nil if it is not on a reachable segment.
    var logoX: CGFloat?

    func segment(containing x: CGFloat) -> ClosedRange<CGFloat>? {
        segments.first { $0.contains(x) } ?? segments.min { distance(x, $0) < distance(x, $1) }
    }

    /// Clamp a position onto the nearest walkable stretch.
    func clamp(_ x: CGFloat) -> CGFloat {
        guard let seg = segment(containing: x) else { return x }
        return min(max(x, seg.lowerBound), seg.upperBound)
    }

    func next<G: RandomNumberGenerator>(from x: CGFloat, previous: WanderActivity?,
                                        using g: inout G) -> WanderActivity {
        // Weighted menu. Moving is the most common thing, and two "stand still" bits in a row are rare.
        var options: [(WanderActivity, Int)] = [
            (.walk(to: target(from: x, using: &g)), 30),
            (.run(to: target(from: x, using: &g)), 10),
            (.lookAround, 14),
            (.hop, 8),
            (.wave, 6),
            (.spin, 6),
            (.dance, 6),
            (.sit(seconds: Double.random(in: 5...10, using: &g)), 7),
            (.stretch, 5),
        ]
        if logoX != nil { options.append((.visitLogo, 5)) }
        if let previous, !previous.isMove {
            options = options.map { $0.0.isMove ? ($0.0, $0.1 * 2) : $0 }
        }
        let total = options.reduce(0) { $0 + $1.1 }
        var roll = Int.random(in: 0..<total, using: &g)
        for (activity, weight) in options {
            if roll < weight { return activity }
            roll -= weight
        }
        return .lookAround
    }

    /// A destination on the same stretch, at least `minimumStep` away when there is room.
    func target<G: RandomNumberGenerator>(from x: CGFloat, using g: inout G) -> CGFloat {
        guard let seg = segment(containing: x) else { return x }
        let lo = max(seg.lowerBound, x - maximumStep), hi = min(seg.upperBound, x + maximumStep)
        var candidates: [ClosedRange<CGFloat>] = []
        if x - minimumStep > lo { candidates.append(lo...(x - minimumStep)) }
        if x + minimumStep < hi { candidates.append((x + minimumStep)...hi) }
        guard !candidates.isEmpty else { return clamp(x) }
        let pick = candidates[Int.random(in: 0..<candidates.count, using: &g)]
        return CGFloat.random(in: pick, using: &g)
    }

    private func distance(_ x: CGFloat, _ r: ClosedRange<CGFloat>) -> CGFloat {
        r.contains(x) ? 0 : min(abs(x - r.lowerBound), abs(x - r.upperBound))
    }
}
