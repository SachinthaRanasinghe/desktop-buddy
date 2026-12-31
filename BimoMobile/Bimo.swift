import SwiftUI

/// What Bimo is doing. Each has a picture of the Mac's 3D Bimo, made by scripts/render-bimo.sh.
enum BimoMood: String {
    case ready, working, asking, done, sleeping, hello

    init(_ status: TaskStatus) {
        self = switch status {
        case .completed: .done
        case .running: .working
        case .waitingForPermission: .asking
        case .paused, .interrupted: .sleeping
        default: .ready
        }
    }

    fileprivate var blinks: Bool { [.ready, .working, .asking].contains(self) }
}

/// Bimo in a small circle, next to what he says.
struct BimoAvatar: View {
    var size: CGFloat = 46
    let mood: BimoMood
    var body: some View {
        Image("bimo-head-\(mood == .hello ? "done" : mood.rawValue)").resizable().scaledToFit().padding(size * 0.05)
            .frame(width: size, height: size).background(Look.sky, in: Circle())
            .accessibilityHidden(true)
    }
}

/// All of Bimo. He blinks, breathes a little, waves when he says hello, and cheers when tapped.
struct BimoFigure: View {
    var size: CGFloat = 140
    let mood: BimoMood
    /// Off where a tap on him should do what the card around him does.
    var isPlayful = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var blinks = false
    @State private var isUp = false
    @State private var otherArm = false
    @State private var taps = 0
    @State private var cheers = false

    private var name: String {
        if cheers { return "done" }
        if mood == .hello { return otherArm ? "hello-2" : "hello" }
        return mood.rawValue + (blinks && mood.blinks ? "-blink" : "")
    }

    var body: some View {
        Image("bimo-\(name)").resizable().scaledToFit().frame(width: size, height: size)
            .scaleEffect(x: 1, y: isUp ? 1.018 : 1, anchor: .bottom)
            .offset(y: cheers ? -size * 0.09 : 0)
            .geometryGroup()
            .background(alignment: .bottom) {
                Ellipse().fill(.black.opacity(0.16)).frame(width: size * (cheers ? 0.36 : 0.46), height: size * 0.055).blur(radius: 3).offset(y: -size * 0.015)
            }
            .contentShape(Rectangle())
            .gesture(TapGesture().onEnded { taps += 1 }, isEnabled: isPlayful)
            .sensoryFeedback(.impact(flexibility: .soft), trigger: taps)
            .task(id: taps) {
                guard taps > 0 else { return }
                withAnimation(.spring(duration: 0.3, bounce: 0.5)) { cheers = true }
                try? await Task.sleep(for: .seconds(0.9))
                if !Task.isCancelled { withAnimation(.spring(duration: 0.35, bounce: 0.4)) { cheers = false } }
            }
            .task(id: mood) { await blink() }
            .task(id: reduceMotion) { await breathe() }
            .accessibilityHidden(true)
    }

    // Step by step with pauses: it costs little, and an animation that repeats by itself would also catch layout changes.

    private func blink() async {
        blinks = false
        guard !reduceMotion else { return }
        if mood == .hello {
            for _ in 0..<6 where !Task.isCancelled { try? await Task.sleep(for: .seconds(0.28)); otherArm.toggle() }
        }
        while mood.blinks, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(.random(in: 2.4...5)))
            if Task.isCancelled { break }
            blinks = true
            try? await Task.sleep(for: .milliseconds(120))
            blinks = false
        }
    }

    private func breathe() async {
        while !reduceMotion, !Task.isCancelled {
            withAnimation(.easeInOut(duration: 1.7)) { isUp.toggle() }
            try? await Task.sleep(for: .seconds(1.7))
        }
    }
}

/// The scene at the top of a screen: words on the left, Bimo standing on the right. Its color goes with his mood.
struct BimoScene<Words: View>: View {
    let mood: BimoMood
    var size: CGFloat = 138
    var isPlayful = true
    @ViewBuilder let words: Words

    var body: some View {
        HStack(spacing: 4) {
            words.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 20)
            BimoFigure(size: size, mood: mood, isPlayful: isPlayful).padding(.top, 8).padding(.bottom, 12)
        }
        .padding(.leading, 20).padding(.trailing, 8)
        .background { SceneBackground(mood: mood) }
        .clipShape(Look.rounded(26))
        .animation(.easeInOut(duration: 0.35), value: mood)
    }
}

/// A soft color with a light behind Bimo.
struct SceneBackground: View {
    let mood: BimoMood
    var body: some View {
        color.overlay(alignment: .trailing) { Circle().fill(Look.shine).frame(width: 200, height: 200).offset(x: 30) }
    }
    private var color: Color {
        switch mood {
        case .asking: Look.sun
        case .done: Look.mint
        case .sleeping: Look.mist
        default: Look.sky
        }
    }
}
