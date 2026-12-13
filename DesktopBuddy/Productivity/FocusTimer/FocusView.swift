import SwiftUI

struct FocusView: View {
    let coordinator: BuddyCoordinator
    private var timer: FocusTimer { coordinator.timer }

    var body: some View {
        VStack(spacing: 14) {
            ring
            controls
            durations
            history
        }
    }

    private var ring: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 10)
            Circle()
                .trim(from: 0, to: timer.progress)
                .stroke(timer.phase == .focus ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Color.green.gradient),
                        style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.9), value: timer.progress)
            VStack(spacing: 2) {
                Text(timer.remaining.clockText)
                    .font(.system(size: 38, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(phaseLabel)
                    .font(.system(.callout, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 168, height: 168)
        .padding(.top, 4)
    }

    private var phaseLabel: String {
        switch (timer.phase, timer.status) {
        case (.focus, .idle): "Ready to focus"
        case (.focus, .running): "Focusing"
        case (.focus, .paused): "Paused"
        case (.shortBreak, .idle): "Break next"
        case (.shortBreak, .running): "Break time"
        case (.shortBreak, .paused): "Break paused"
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            switch timer.status {
            case .idle:
                Button(timer.phase == .focus ? "Start focus" : "Start break") { timer.start() }
                    .buttonStyle(AccentButtonStyle())
                    .keyboardShortcut(.defaultAction)
            case .running:
                Button("Pause") { timer.pause() }.buttonStyle(AccentButtonStyle())
            case .paused:
                Button("Resume") { timer.resume() }.buttonStyle(AccentButtonStyle())
            }
            if timer.status != .idle || timer.phase == .shortBreak {
                Button(timer.phase == .focus ? "Stop" : "Skip break") {
                    timer.phase == .focus ? timer.reset() : timer.skipBreak()
                }
                .buttonStyle(SoftButtonStyle())
            }
        }
    }

    private var durations: some View {
        HStack(spacing: 12) {
            durationStepper("Focus", value: Bindable(coordinator.settings).focusMinutes, range: 5...120, step: 5)
            durationStepper("Break", value: Bindable(coordinator.settings).breakMinutes, range: 1...30, step: 1)
        }
        .disabled(timer.status != .idle)
        .opacity(timer.status != .idle ? 0.5 : 1)
    }

    private func durationStepper(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                                 step: Double) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Stepper("\(Int(value.wrappedValue)) min", value: value, in: range, step: step)
                .monospacedDigit()
        }
        .font(.system(.callout, design: .rounded))
        .glassCard(padding: 8)
    }

    private var history: some View {
        let recent = coordinator.store.data.sessions.suffix(4).reversed()
        return VStack(alignment: .leading, spacing: 6) {
            Text("Recent sessions")
                .font(.system(.caption, design: .rounded).weight(.semibold))
                .foregroundStyle(.secondary)
            if recent.isEmpty {
                Text("Your finished sessions will show up here.")
                    .font(.system(.callout, design: .rounded))
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(Array(recent)) { session in
                    HStack {
                        Image(systemName: session.completed ? "checkmark.circle.fill" : "circle.lefthalf.filled")
                            .foregroundStyle(session.completed ? Theme.cyan : .secondary)
                        Text((session.focusedSeconds / 60).minutesText)
                            .monospacedDigit()
                        Spacer()
                        Text(session.endedAt, format: .dateTime.weekday(.abbreviated).hour().minute())
                            .foregroundStyle(.secondary)
                    }
                    .font(.system(.callout, design: .rounded))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }
}
