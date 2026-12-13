import SwiftUI

struct TasksView: View {
    let coordinator: BuddyCoordinator
    @State private var newTitle = ""
    @FocusState private var fieldFocused: Bool

    private var tasks: [BuddyTask] {
        DailyTaskList.tasks(from: coordinator.store.data.tasks, now: .now)
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                TextField("Add a task…", text: $newTitle)
                    .textFieldStyle(.plain)
                    .focused($fieldFocused)
                    .onSubmit(add)
                Button(action: add) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                .disabled(newTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                .help("Add task")
            }
            .font(.system(.body, design: .rounded))
            .glassCard(padding: 10)

            if tasks.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "checklist")
                        .font(.system(size: 30))
                        .foregroundStyle(Theme.accent)
                    Text("No tasks yet")
                        .font(.system(.headline, design: .rounded))
                    Text("Add what you want to get done today.\nI'll celebrate each one with you.")
                        .font(.system(.callout, design: .rounded))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(tasks) { task in
                            TaskRow(task: task,
                                    toggle: { coordinator.toggleTask(task.id) },
                                    delete: { coordinator.store.deleteTask(id: task.id) })
                        }
                    }
                }
                .frame(maxHeight: 300)
                summary
            }
        }
        .onAppear { fieldFocused = true }
    }

    private var summary: some View {
        let done = tasks.filter(\.isCompleted).count
        return HStack {
            ProgressView(value: Double(done), total: Double(max(1, tasks.count)))
                .tint(Theme.cyan)
            Text("\(done) of \(tasks.count) done")
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private func add() {
        coordinator.addTask(newTitle)
        newTitle = ""
    }
}

private struct TaskRow: View {
    let task: BuddyTask
    let toggle: () -> Void
    let delete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: toggle) {
                Image(systemName: task.isCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(task.isCompleted ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .help(task.isCompleted ? "Mark as not done" : "Mark as done")

            Text(task.title)
                .strikethrough(task.isCompleted)
                .foregroundStyle(task.isCompleted ? .secondary : .primary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            if hovering {
                Button(action: delete) {
                    Image(systemName: "trash").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Delete task")
            }
        }
        .font(.system(.body, design: .rounded))
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}
