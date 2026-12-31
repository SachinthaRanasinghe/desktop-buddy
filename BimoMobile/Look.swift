import SwiftUI

/// White surfaces, one clear blue for what can be tapped, and soft colors for the scenes with Bimo.
enum Look {
    /// Links, icons and small text.
    static let tint = color(light: 0x2457D6, dark: 0x8DB2FF)
    /// Behind white text, so dark enough for it.
    static let accent = color(light: 0x2B5FE3, dark: 0x3565E0)
    static let green = color(light: 0x18794A, dark: 0x6FD3A0)
    static let amber = color(light: 0x9A5700, dark: 0xF3BD6B)
    static let red = color(light: 0xC22F3E, dark: 0xFF8F97)
    static let plum = color(light: 0x9B3F86, dark: 0xEBA0D6)
    static let background = color(light: 0xF5F7FB, dark: 0x0F1218)
    static let card = color(light: 0xFFFFFF, dark: 0x1A1F29)
    /// Behind quiet buttons.
    static let fill = color(light: 0xE9EDF5, dark: 0x2A313E)
    static let edge = color(light: 0xE3E8F1, dark: 0x2A313D)
    // The scenes
    static let sky = color(light: 0xCFE2FF, dark: 0x24406F)
    static let sun = color(light: 0xFFE2AE, dark: 0x6A4A1C)
    static let mint = color(light: 0xC9F0DC, dark: 0x1F5442)
    /// The round light behind Bimo.
    static let shine = Color(uiColor: UIColor { UIColor(white: 1, alpha: $0.userInterfaceStyle == .dark ? 0.07 : 0.35) })
    static let mist = color(light: 0xDDE2EA, dark: 0x343B47)

    static func color(light: Int, dark: Int) -> Color {
        func color(_ hex: Int) -> UIColor { UIColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) }
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? color(dark) : color(light) })
    }

    static func rounded(_ radius: CGFloat = 18) -> RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }
}

extension View {
    func card<S: InsettableShape>(_ shape: S, edge: some ShapeStyle = Look.edge) -> some View {
        background { shape.fill(Look.card).shadow(color: .black.opacity(0.08), radius: 3, y: 1.5) }.overlay(shape.strokeBorder(edge))
    }
    func card() -> some View { card(Look.rounded()) }

    /// Lists on the app's own background.
    func onBackdrop() -> some View { scrollContentBackground(.hidden).background(Look.background) }
}

extension TaskStatus {
    var color: Color {
        switch self {
        case .completed: Look.green
        case .partial, .waitingForPermission, .interrupted: Look.amber
        case .failed: Look.red
        case .running: Look.tint
        default: .secondary
        }
    }
}

/// A symbol on a small tile in a light shade of its color.
struct Tile: View {
    let symbol: String
    var color = Color.secondary
    var size: CGFloat = 38
    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.43, weight: .medium)).foregroundStyle(color)
            .frame(width: size, height: size).background(color.opacity(0.13), in: Look.rounded(size * 0.28))
    }
}

struct StatusIcon: View {
    let status: TaskStatus
    var body: some View {
        Tile(symbol: status.symbol, color: status.color, size: 40)
            .symbolEffect(.pulse, isActive: status == .running)
            .accessibilityHidden(true)   // the label next to it says it
    }
}

/// The status in a word.
struct StatusLabel: View {
    let status: TaskStatus
    private var text: String {
        switch status {
        case .waitingForPermission: "Needs approval"
        case .running: "In progress"
        case .completed: "Done"
        default: status.title
        }
    }
    var body: some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(status.color)
            .padding(.horizontal, 8).padding(.vertical, 3).background(status.color.opacity(0.13), in: Capsule())
    }
}

/// How far a task is.
struct TaskProgress: View {
    let value: Double
    var body: some View {
        Capsule().fill(Look.tint.opacity(0.16)).frame(height: 6)
            .overlay { GeometryReader { space in Capsule().fill(Look.tint).frame(width: max(6, space.size.width * min(1, max(0, value)))) } }
            .animation(.default, value: value)
            .accessibilityElement().accessibilityLabel("Progress").accessibilityValue(value.formatted(.percent.precision(.fractionLength(0))))
    }
}

/// A whole card that can be tapped.
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.98 : 1).opacity(configuration.isPressed ? 0.85 : 1).animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// The main thing to do on a screen.
struct BigButtonStyle: ButtonStyle {
    var padding: CGFloat = 15
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold)).foregroundStyle(.white)
            .frame(maxWidth: .infinity).padding(.vertical, padding)
            .background(Look.accent, in: Look.rounded(14))
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.8 : 1)
    }
}

/// The other choices next to it.
struct SoftButtonStyle: ButtonStyle {
    var color = Color.primary
    var wide = true
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(wide ? .body.weight(.medium) : .subheadline.weight(.medium)).foregroundStyle(color)
            .frame(maxWidth: wide ? .infinity : nil).padding(.vertical, wide ? 13 : 8).padding(.horizontal, wide ? 8 : 14)
            .background(Look.fill, in: Look.rounded(wide ? 14 : 10))
            .contentShape(Rectangle())
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.6 : 1)
    }
}

/// A question from Bimo with its answers.
struct PromptCard: View {
    let prompt: RemotePrompt
    let client: BimoClient
    var showsTask = true
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Label("Approval needed", systemImage: "hand.raised.fill").font(.subheadline.weight(.semibold)).foregroundStyle(Look.amber)
                if showsTask { Text(prompt.taskTitle).font(.headline).lineLimit(2) }
            }
            .accessibilityElement(children: .combine)
            ForEach(Array(prompt.items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: item.symbol).frame(width: 22).foregroundStyle(prompt.risky ? Look.red : .secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.action).fontWeight(.medium).textSelection(.enabled)
                        Text("\(item.kind) · \(item.place)").font(.caption).foregroundStyle(.secondary)
                        Text(item.why).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let changes = item.changes { CodeChangesView(changes: changes) }
            }
            VStack(spacing: 10) {
                if prompt.risky {
                    Button { confirm() } label: { Label("Allow Once", systemImage: "faceid") }.buttonStyle(BigButtonStyle(padding: 13))
                    Button("Don't Allow", role: .destructive) { reply(.deny) }.buttonStyle(SoftButtonStyle(color: Look.red))
                } else {
                    Button("Allow for This Task") { reply(.allowForTask) }.buttonStyle(BigButtonStyle(padding: 13))
                    HStack(spacing: 10) {
                        Button("Don't Allow", role: .destructive) { reply(.deny) }.buttonStyle(SoftButtonStyle(color: Look.red))
                        Button("Allow Once") { reply(.allowOnce) }.buttonStyle(SoftButtonStyle())
                    }
                }
            }
            .padding(.top, 2)
        }
        .disabled(busy || client.status != .connected)
        .padding(16)
        .card(Look.rounded(), edge: Look.amber.opacity(0.55))
    }

    private func reply(_ answer: RemoteAnswer) { client.answer(prompt, answer) }

    private func confirm() {
        busy = true
        Task {
            if let problem = await Owner.confirm("Allow: \(prompt.items.map(\.action).joined(separator: ", ").prefix(120))") { client.problem = problem } else { reply(.allowOnce) }
            busy = false
        }
    }
}
