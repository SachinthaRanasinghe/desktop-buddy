import SwiftUI
import Observation

/// Queue of lines for the speech bubble. Shows one at a time.
@Observable
final class SpeechBubbleModel {
    private(set) var current: String? {
        didSet { if oldValue != current { onChange?(current) } }
    }
    /// Called when a line appears or the bubble empties.
    @ObservationIgnored var onChange: ((String?) -> Void)?
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var hideTimer: Timer?

    func say(_ text: String) {
        if current == nil {
            show(text)
        } else if !queue.contains(text) && text != current {
            queue.append(text)
            if queue.count > 2 { queue.removeFirst() }
            // Shorten the current line so the queue does not lag far behind.
            schedule(after: 1.8)
        }
    }

    func dismiss() {
        hideTimer?.invalidate()
        current = nil
        if !queue.isEmpty {
            let next = queue.removeFirst()
            Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.show(next) }
            }
        }
    }

    func clear() {
        queue.removeAll()
        hideTimer?.invalidate()
        current = nil
    }

    private func show(_ text: String) {
        current = text
        schedule(after: max(3.5, min(7, Double(text.count) * 0.12)))
    }

    private func schedule(after seconds: TimeInterval) {
        hideTimer?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        RunLoop.main.add(timer, forMode: .common)
        hideTimer = timer
    }
}

/// The bubble under the menu bar. Its tail points up at Bimo, at `tailX` within the view.
struct SpeechBubbleView: View {
    let model: SpeechBubbleModel
    var scale: CGFloat = 1
    var tailX: CGFloat = 40
    @State private var bubbleWidth: CGFloat = 120

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.clear
                if let text = model.current {
                    let left = min(max(4, tailX - bubbleWidth / 2), max(4, geo.size.width - bubbleWidth - 4))
                    bubble(text, tail: min(max(14, tailX - left), bubbleWidth - 14))
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { bubbleWidth = $0 }
                        .offset(x: left)
                        .transition(.scale(scale: 0.5, anchor: .top).combined(with: .opacity))
                        .id(text)
                }
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: model.current)
    }

    private func bubble(_ text: String, tail: CGFloat) -> some View {
        Text(text)
            .font(.system(size: 12 * scale, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(.primary)
            .padding(.horizontal, 11 * scale)
            .padding(.vertical, 6 * scale)
            .background {
                BubbleShape(tail: 6 * scale, tailX: tail)
                    .fill(.regularMaterial)
                    .overlay(BubbleShape(tail: 6 * scale, tailX: tail)
                        .stroke(LinearGradient(colors: [.cyan.opacity(0.7), .purple.opacity(0.5)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                lineWidth: 1))
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
            }
            .padding(.top, 7 * scale)
    }
}

/// Rounded rectangle with a small tail on top at `tailX`, pointing up at Bimo, as one outline.
nonisolated struct BubbleShape: Shape {
    var tail: CGFloat
    var tailX: CGFloat

    func path(in rect: CGRect) -> Path {
        let radius = min(14, rect.height / 2)
        let body = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let x = rect.minX + tailX
        let t = CGMutablePath()
        t.move(to: CGPoint(x: x - tail, y: rect.minY + 2))
        t.addQuadCurve(to: CGPoint(x: x, y: rect.minY - tail),
                       control: CGPoint(x: x - tail * 0.2, y: rect.minY - tail * 0.3))
        t.addQuadCurve(to: CGPoint(x: x + tail, y: rect.minY + 2),
                       control: CGPoint(x: x + tail * 0.2, y: rect.minY - tail * 0.3))
        t.closeSubpath()
        return Path(body.union(t))
    }
}
