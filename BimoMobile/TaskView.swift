import SwiftUI

/// One task as a conversation: what you asked, then Bimo's answer. While he works, the answer is what he is doing now.
/// Everything technical is folded away at the end.
struct TaskView: View {
    let id: UUID
    let client: BimoClient
    @Environment(\.dismiss) private var dismiss
    @State private var confirmStop = false
    @State private var confirmAgain = false
    @State private var confirmDelete = false
    @State private var showWork = false
    @State private var copied = false

    private var task: RemoteTask? { client.task(id) }
    private var detail: RemoteDetail? { client.details[id] }
    private var prompts: [RemotePrompt] { client.prompts.filter { $0.task == id } }
    private var isConnected: Bool { client.status == .connected }

    var body: some View {
        ScrollView {
            if let task {
                VStack(alignment: .leading, spacing: 20) {
                    request(task)
                    HStack(alignment: .top, spacing: 10) {
                        BimoFace(size: 34)
                        VStack(alignment: .leading, spacing: 12) { answer(task) }
                    }
                    if let detail { work(detail) }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .animation(.default, value: task.status)
            } else {
                ContentUnavailableView("This task is not on the Mac any more", systemImage: "questionmark.folder").padding(.top, 80)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .safeAreaInset(edge: .bottom) { if let task { buttons(task) } }
        .navigationTitle(task.map(title) ?? "Task").navigationBarTitleDisplayMode(.inline)
        .onAppear {
            client.watch(id)
            #if DEBUG
            if ProcessInfo.processInfo.environment["BIMO_OPEN"] != nil { showWork = true }
            #endif
        }
        .onDisappear { client.watch(nil) }
        .sensoryFeedback(.success, trigger: task?.status) { $0?.isFinished == false && $1 == .completed }
        .confirmationDialog("Stop this task?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop Task", role: .destructive) { client.cancel(id) }
            Button("Keep Working", role: .cancel) {}
        } message: { Text("What Bimo has already done stays as it is.") }
        .confirmationDialog("Do this task again?", isPresented: $confirmAgain, titleVisibility: .visible) {
            Button("Do It Again") {
                if let request = detail?.request { client.give(request) }
                dismiss()   // the new task is at the top of the list
            }
        } message: { Text("Bimo starts a new task with the same request. This one stays in your list.") }
        .toolbar {
            if task?.status.isFinished == true {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { confirmDelete = true } label: { Label("Delete Task", systemImage: "trash") }.disabled(!isConnected)
                        .confirmationDialog("Delete this task?", isPresented: $confirmDelete, titleVisibility: .visible) {
                            Button("Delete Task", role: .destructive) { client.delete(id); dismiss() }
                        } message: { Text("It is deleted on this iPhone and on your Mac, and can't be brought back. Files Bimo made stay on your Mac.") }
                }
            }
        }
        .toolbar(.hidden, for: .tabBar)
    }

    private func title(_ task: RemoteTask) -> String {
        switch task.status {
        case .queued: "Waiting"
        case .running: "Working"
        case .waitingForPermission: "Needs your OK"
        case .paused: "Paused"
        case .interrupted: "Stopped for now"
        case .completed: "Done"
        case .partial: "Partly done"
        case .failed: "Didn't work"
        case .cancelled: "Stopped"
        }
    }

    // MARK: You

    private func request(_ task: RemoteTask) -> some View {
        VStack(alignment: .trailing, spacing: 5) {
            Text(detail?.request ?? task.title).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 11)
                .background(Look.blue.gradient, in: UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20, style: .continuous))
            Text(task.createdAt.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 44)
        .accessibilityElement(children: .combine).accessibilityLabel("You asked: \(detail?.request ?? task.title)")
    }

    // MARK: Bimo

    @ViewBuilder private func answer(_ task: RemoteTask) -> some View {
        switch task.status {
        case .running: Bubble { working(task) }
        case .waitingForPermission:
            if prompts.isEmpty { Bubble { Text(isConnected ? "Going on…" : "Bimo has a question. It appears when your Mac is connected.").foregroundStyle(.secondary) } }
            ForEach(prompts) { PromptCard(prompt: $0, client: client, showsTask: false) }
        case .queued: Bubble { Label("I'll start when my current task is finished.", systemImage: "clock") }
        case .paused, .interrupted:
            Bubble {
                Label(task.status == .paused ? "I'm paused" : "I had to stop for now", systemImage: "pause.circle.fill").font(.system(.headline, design: .rounded)).foregroundStyle(.orange)
                Text(task.line == "Paused by you." ? "Tap Continue when you want me to go on." : task.line)
            }
        case .completed, .partial, .failed, .cancelled: finished(task)
        }
        if !isConnected, !task.status.isFinished { Label("Not connected. This is the last I heard.", systemImage: "wifi.slash").font(.caption).foregroundStyle(.secondary) }
    }

    @ViewBuilder private func working(_ task: RemoteTask) -> some View {
        let plan = detail?.plan ?? [], done = plan.filter { $0.state == .done }.count
        HStack(spacing: 10) {
            ProgressView()
            Text("Working on it").font(.system(.headline, design: .rounded))
            Spacer()
            if !plan.isEmpty { Text("\(done) of \(plan.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary) }
        }
        if !plan.isEmpty {
            ProgressView(value: Double(done), total: Double(plan.count))
            VStack(alignment: .leading, spacing: 11) {
                ForEach(plan) { step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        StepMark(state: step.state)
                        Text(step.text).fontWeight(step.state == .active ? .semibold : .regular)
                            .foregroundStyle(step.state == .waiting ? .secondary : .primary)
                    }
                }
            }
            .padding(.top, 2)
        }
        Divider()
        Text(task.line).font(.subheadline).foregroundStyle(.secondary).contentTransition(.opacity)
    }

    @ViewBuilder private func finished(_ task: RemoteTask) -> some View {
        Bubble {
            HStack(spacing: 7) {
                Image(systemName: mark(task.status))
                Text(title(task))
                if let time = detail?.duration { Text("in \(time)").fontWeight(.regular).foregroundStyle(.secondary) }
            }
            .font(.system(.headline, design: .rounded)).foregroundStyle(task.status.color)
            Text(ResultText.formatted(detail?.result ?? task.line)).textSelection(.enabled)
            ForEach(detail?.warnings ?? [], id: \.self) { warning in
                Label { Text(warning).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .font(.subheadline).foregroundStyle(.orange)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        if let detail {
            ForEach(detail.outputs.filter { !$0.isReport }) { FileCard(file: $0, client: client) }
            if !detail.nextSteps.isEmpty {
                Bubble {
                    Text(task.status == .completed ? "Good to know" : "What you can do").font(.system(.headline, design: .rounded))
                    ForEach(detail.nextSteps, id: \.self) { step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) { Text("•").foregroundStyle(Look.blue); Text(ResultText.formatted(step)).textSelection(.enabled) }
                    }
                }
            }
        } else if isConnected { ProgressView().padding(.leading, 8) }
    }

    private func mark(_ status: TaskStatus) -> String {
        switch status {
        case .completed: "checkmark.circle.fill"
        case .partial: "circle.lefthalf.filled"
        case .cancelled: "stop.circle.fill"
        default: "xmark.circle.fill"
        }
    }

    // MARK: Details, for the curious

    @ViewBuilder private func work(_ detail: RemoteDetail) -> some View {
        // Bimo's own bookkeeping says nothing to people.
        let steps = detail.steps.filter { !["Plan the task", "Progress update", "Finish and report"].contains($0.text) }
        let report = detail.outputs.first(where: \.isReport)
        if !steps.isEmpty || report != nil {
            VStack(alignment: .leading, spacing: 0) {
                Button { withAnimation { showWork.toggle() } } label: {
                    HStack {
                        Label(task?.status.isFinished == false ? "What Bimo has done so far" : "What Bimo did", systemImage: "list.bullet").font(.subheadline.weight(.medium))
                        Spacer()
                        if !steps.isEmpty { Text(steps.count == 1 ? "1 step" : "\(steps.count) steps").font(.subheadline).foregroundStyle(.secondary) }
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary).rotationEffect(.degrees(showWork ? 180 : 0))
                    }
                    .padding(14).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint(showWork ? "Hides the steps" : "Shows the steps")
                if showWork {
                    VStack(alignment: .leading, spacing: 13) {
                        ForEach(steps) { step in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                StepMark(state: step.state)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(step.text).font(.subheadline)
                                    if let note = step.note { Text(note).font(.caption).foregroundStyle(step.state == .failed ? Color.red : .secondary).lineLimit(4) }
                                }
                            }
                        }
                        if let report, report.size != nil {
                            Divider()
                            FileRow(path: report.path, name: "Full report", note: "Everything about this task, in one page", client: client)
                        }
                    }
                    .padding([.horizontal, .bottom], 14)
                }
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    // MARK: Buttons

    @ViewBuilder private func buttons(_ task: RemoteTask) -> some View {
        HStack(spacing: 12) {
            if task.status.isFinished {
                button("Do It Again", "arrow.clockwise") { confirmAgain = true }.disabled(detail == nil)
                button(copied ? "Copied" : "Copy Answer", copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = String(ResultText.formatted(detail?.result ?? task.line).characters)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                }
            } else {
                button("Stop", "stop.fill", role: .destructive) { confirmStop = true }.disabled(!isConnected)
                if task.status.canResume {
                    button("Continue", "play.fill", strong: true) { client.resume(id) }.disabled(!isConnected)
                } else {
                    button("Pause", "pause.fill") { client.pause(id) }.disabled(!isConnected)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }

    @ViewBuilder private func button(_ title: String, _ symbol: String, role: ButtonRole? = nil, strong: Bool = false, _ action: @escaping () -> Void) -> some View {
        let label = Button(role: role, action: action) { Label(title, systemImage: symbol).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity) }
            .controlSize(.large).tint(role == .destructive ? .red : Look.blue)
        if strong { label.buttonStyle(.borderedProminent) } else { label.buttonStyle(.bordered) }
    }
}

extension RemoteDetail.Output {
    /// Bimo's own page about the task, not something the user asked for.
    var isReport: Bool { symbol == "doc.richtext" }
}

/// Something Bimo says.
struct Bubble<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .fixedSize(horizontal: false, vertical: true)   // never cut an answer short
            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 20, bottomTrailingRadius: 20, topTrailingRadius: 20, style: .continuous))
    }
}

private struct StepMark: View {
    let state: RemoteDetail.Step.State
    var body: some View {
        Image(systemName: symbol).foregroundStyle(color).frame(width: 20).symbolEffect(.pulse, isActive: state == .active)
            .accessibilityLabel(label)
    }
    private var symbol: String {
        switch state {
        case .active: "arrow.right.circle.fill"
        case .done: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .waiting: "circle"
        case .skipped: "minus.circle"
        }
    }
    private var color: Color {
        switch state {
        case .active: Look.blue
        case .done: .green
        case .failed: .red
        default: .secondary
        }
    }
    private var label: String {
        switch state {
        case .active: "Now"
        case .done: "Done"
        case .failed: "Failed"
        case .waiting: "Later"
        case .skipped: "Skipped"
        }
    }
}
