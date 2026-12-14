import SwiftUI

enum Theme {
    static let cyan = Color(red: 0.30, green: 0.85, blue: 1.0)
    static let blue = Color(red: 0.25, green: 0.52, blue: 1.0)
    static let purple = Color(red: 0.58, green: 0.42, blue: 1.0)
    static let accent = LinearGradient(colors: [cyan, blue, purple], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// Translucent rounded panel used for cards.
struct GlassCard: ViewModifier {
    var padding: CGFloat = 12
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.white.opacity(0.08)))
    }
}

extension View {
    func glassCard(padding: CGFloat = 12) -> some View { modifier(GlassCard(padding: padding)) }
}

/// Pill-shaped gradient button for the main action.
struct AccentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, design: .rounded).weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .background(Theme.accent, in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

/// Quiet rounded button for secondary actions.
struct SoftButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, design: .rounded).weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.quaternary, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

extension BuddyState {
    var moodText: String {
        switch self {
        case .idle: "Hanging out"
        case .sleeping: "Napping"
        case .focused: "Focusing with you"
        case .celebrating: "Celebrating!"
        case .onBreak: "On a coffee break"
        case .curious: "Curious"
        case .encouraging: "Cheering you on"
        case .working: "Working on a task"
        }
    }
}
