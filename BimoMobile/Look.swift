import SwiftUI

enum Look {
    static let cyan = Color(red: 0.30, green: 0.85, blue: 1.0)
    static let blue = Color(red: 0.25, green: 0.52, blue: 1.0)
    static let purple = Color(red: 0.58, green: 0.42, blue: 1.0)
    static let accent = LinearGradient(colors: [cyan, blue, purple], startPoint: .topLeading, endPoint: .bottomTrailing)
}

extension TaskStatus {
    var color: Color {
        switch self {
        case .completed: .green
        case .partial, .waitingForPermission, .interrupted: .orange
        case .failed: .red
        case .running: Look.blue
        default: .secondary
        }
    }
}

struct StatusIcon: View {
    let status: TaskStatus
    var body: some View {
        Image(systemName: status.symbol)
            .foregroundStyle(status.color)
            .symbolEffect(.pulse, isActive: status.isActive)
            .frame(width: 26)
            .accessibilityLabel(status.title)
    }
}

struct BimoFace: View {
    var size: CGFloat = 96
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.32, style: .continuous).fill(Look.accent)
            .frame(width: size, height: size)
            .overlay { Image(systemName: "face.smiling").font(.system(size: size * 0.5, weight: .medium)).foregroundStyle(.white) }
            .shadow(color: Look.blue.opacity(0.35), radius: size * 0.15, y: size * 0.06)
            .accessibilityHidden(true)
    }
}

struct BigButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .rounded)).foregroundStyle(.white)
            .frame(maxWidth: .infinity).padding(.vertical, 15)
            .background(Look.accent, in: Capsule())
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.75 : 1)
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
            VStack(alignment: .leading, spacing: 2) {
                Label("Bimo needs your OK", systemImage: "hand.raised.fill").font(.system(.headline, design: .rounded)).foregroundStyle(.orange)
                if showsTask { Text(prompt.taskTitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
            }
            ForEach(Array(prompt.items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: item.symbol).frame(width: 22).foregroundStyle(prompt.risky ? .red : Look.blue)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.action).fontWeight(.medium).textSelection(.enabled)
                        Text("\(item.kind) · \(item.place)").font(.caption).foregroundStyle(.secondary)
                        Text(item.why).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let changes = item.changes { CodeChangesView(changes: changes) }
            }
            HStack(spacing: 10) {
                Button(role: .destructive) { reply(.deny) } label: { Text("Don't Allow").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
                if prompt.risky {
                    Button { confirm() } label: { Label("Allow Once", systemImage: "faceid").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
                } else {
                    Button { reply(.allowOnce) } label: { Text("Allow Once").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
                }
            }
            if !prompt.risky {
                Button { reply(.allowForTask) } label: { Text("Allow for This Task").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
            }
        }
        .controlSize(.large)
        .disabled(busy || client.status != .connected)
        .padding(16)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.orange.opacity(0.4)))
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
