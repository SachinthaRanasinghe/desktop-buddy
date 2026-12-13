import SwiftUI
import Observation

/// Queue of lines for the speech bubble. Shows one at a time.
@Observable
final class SpeechBubbleModel {
    private(set) var current: String?
    /// Bubble frame in the bubble view's coordinates (top-left origin), for hit-testing.
    @ObservationIgnored var bubbleFrame: CGRect = .zero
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

struct SpeechBubbleView: View {
    let model: SpeechBubbleModel
    var scale: CGFloat = 1

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if let text = model.current {
                bubble(text)
                    .transition(.scale(scale: 0.6, anchor: .bottom).combined(with: .opacity))
                    .id(text)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .coordinateSpace(.named("bubbleSpace"))
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: model.current)
    }

    private func bubble(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13 * scale, weight: .semibold, design: .rounded))
            .multilineTextAlignment(.center)
            .foregroundStyle(.primary)
            .padding(.horizontal, 14 * scale)
            .padding(.vertical, 9 * scale)
            .background {
                BubbleShape(tail: 9 * scale)
                    .fill(.regularMaterial)
                    .overlay(BubbleShape(tail: 9 * scale)
                        .stroke(LinearGradient(colors: [.cyan.opacity(0.7), .purple.opacity(0.5)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                lineWidth: 1))
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
            }
            .padding(.bottom, 9 * scale)
            .padding(.horizontal, 6)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("bubbleSpace")) } action: { frame in
                model.bubbleFrame = frame
            }
            .onTapGesture { model.dismiss() }
    }
}

/// Rounded rectangle with a small centred tail pointing down at the robot, as one outline.
nonisolated struct BubbleShape: Shape {
    var tail: CGFloat

    func path(in rect: CGRect) -> Path {
        let radius = min(16, rect.height / 2)
        let body = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let t = CGMutablePath()
        t.move(to: CGPoint(x: rect.midX - tail, y: rect.maxY - 2))
        t.addQuadCurve(to: CGPoint(x: rect.midX, y: rect.maxY + tail),
                       control: CGPoint(x: rect.midX - tail * 0.2, y: rect.maxY + tail * 0.3))
        t.addQuadCurve(to: CGPoint(x: rect.midX + tail, y: rect.maxY - 2),
                       control: CGPoint(x: rect.midX + tail * 0.2, y: rect.maxY + tail * 0.3))
        t.closeSubpath()
        return Path(body.union(t))
    }
}
