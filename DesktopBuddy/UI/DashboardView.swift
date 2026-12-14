import SwiftUI

enum DashboardTab: String, CaseIterable, Identifiable {
    case focus = "Focus", tasks = "Tasks", stats = "Stats"
    var id: String { rawValue }
}

/// The small menu bar panel. Secondary to the robot: quick controls only.
struct DashboardView: View {
    let coordinator: BuddyCoordinator
    var openSettings: () -> Void
    var openAgent: (() -> Void)?
    @State private var tab: DashboardTab

    init(coordinator: BuddyCoordinator, initialTab: DashboardTab, openSettings: @escaping () -> Void,
         openAgent: (() -> Void)? = nil) {
        self.coordinator = coordinator
        self.openSettings = openSettings
        self.openAgent = openAgent
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        VStack(spacing: 12) {
            header
            Picker("", selection: $tab) {
                ForEach(DashboardTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Group {
                switch tab {
                case .focus: FocusView(coordinator: coordinator)
                case .tasks: TasksView(coordinator: coordinator)
                case .stats: StatsView(coordinator: coordinator)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)

            footer
        }
        .padding(16)
        .frame(width: 340, height: 520)
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(Theme.accent).frame(width: 34, height: 34)
                Image(systemName: "face.smiling")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(coordinator.settings.character.name)
                    .font(.system(.headline, design: .rounded))
                Text(coordinator.buddyVisible ? coordinator.state.moodText : "Hidden")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                coordinator.setBuddyVisible(!coordinator.buddyVisible)
            } label: {
                Image(systemName: coordinator.buddyVisible ? "eye" : "eye.slash")
                    .font(.system(size: 15))
                    .frame(width: 28, height: 28)
                    .background(.quaternary, in: Circle())
            }
            .buttonStyle(.plain)
            .help(coordinator.buddyVisible ? "Hide Bimo" : "Show Bimo")
        }
    }

    private var footer: some View {
        HStack {
            Text("Bimo never blocks your clicks")
                .foregroundStyle(.tertiary)
            Spacer()
            if let openAgent {
                Button("Tasks…", action: openAgent)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Bimo's agent tasks (⌃⌥B)")
            }
            Button("Settings…", action: openSettings)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .font(.system(.caption, design: .rounded))
    }
}
