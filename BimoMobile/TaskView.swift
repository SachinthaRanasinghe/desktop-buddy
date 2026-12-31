import SwiftUI

/// A task and the replies to it, as a conversation: what you asked, then Bimo's answer. While he works, the answer is
/// what he is doing now. Everything technical is folded away after it.
struct TaskView: View {
    /// Any task of the conversation.
    let id: UUID
    let client: BimoClient
    @Environment(\.dismiss) private var dismiss
    @State private var confirmStop = false
    @State private var confirmAgain = false
    @State private var confirmDelete = false
    @State private var opened: Set<UUID> = []

    private var thread: RemoteThread? { client.thread(with: id) }
    private var isConnected: Bool { client.status == .connected }
    /// Replies on their way to the Mac.
    private var waiting: [BimoClient.Waiting] {
        let ids = Set(thread?.tasks.map(\.id) ?? [])
        return client.waiting.filter { $0.follows.map(ids.contains) ?? false }
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                if let thread {
                    VStack(alignment: .leading, spacing: 28) {
                        ForEach(thread.tasks) { task in
                            VStack(alignment: .leading, spacing: 20) {
                                request(task)
                                HStack(alignment: .top, spacing: 10) {
                                    BimoFace(size: 34)
                                    VStack(alignment: .leading, spacing: 12) { answer(task) }
                                }
                                if let detail = client.details[task.id] { work(task, detail) }
                            }
                            .id(task.id)
                        }
                        ForEach(waiting) { sending($0) }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .animation(.default, value: thread)
                } else {
                    ContentUnavailableView("This task is not on the Mac any more", systemImage: "questionmark.folder").padding(.top, 80)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear { if let thread, thread.tasks.count > 1 { scroll.scrollTo(thread.last.id, anchor: .top) } }
            .onChange(of: thread?.last.id) { _, last in withAnimation { scroll.scrollTo(last, anchor: .top) } }
            .onChange(of: waiting.last?.id) { _, last in if let last { withAnimation { scroll.scrollTo(last, anchor: .bottom) } } }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .safeAreaInset(edge: .bottom) { if let thread { bottom(thread) } }
        .navigationTitle(thread.map { title($0.last) } ?? "Task").navigationBarTitleDisplayMode(.inline)
        .onAppear {
            #if DEBUG
            if ProcessInfo.processInfo.environment["BIMO_OPEN"] != nil { opened = Set(thread?.tasks.map(\.id) ?? []) }
            #endif
        }
        .onChange(of: thread?.tasks.map(\.id) ?? [], initial: true) { _, ids in client.watch(ids) }
        .onDisappear { client.watch([]) }
        .sensoryFeedback(.success, trigger: thread?.last.status) { $0?.isFinished == false && $1 == .completed }
        .confirmationDialog("Stop this task?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop Task", role: .destructive) { if let thread { client.cancel(thread.last.id) } }
            Button("Keep Working", role: .cancel) {}
        } message: { Text("What Bimo has already done stays as it is.") }
        .confirmationDialog("Do this task again?", isPresented: $confirmAgain, titleVisibility: .visible) {
            Button("Do It Again") {
                if let first = thread?.first, let request = client.details[first.id]?.request { client.give(request) }
                dismiss()   // the new task is at the top of the list
            }
        } message: { Text("Bimo starts a new task with your first request. This one stays in your list.") }
        .toolbar {
            if let thread, thread.isFinished {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Copy Answer", systemImage: "doc.on.doc") { copy(thread.last) }
                        Button("Do It Again…", systemImage: "arrow.clockwise") { confirmAgain = true }.disabled(client.details[thread.id] == nil)
                        Button("Delete…", systemImage: "trash", role: .destructive) { confirmDelete = true }.disabled(!isConnected)
                    } label: { Label("More", systemImage: "ellipsis") }
                        .confirmationDialog("Delete this task?", isPresented: $confirmDelete, titleVisibility: .visible) {
                            Button("Delete Task", role: .destructive) { client.delete(thread); dismiss() }
                        } message: { Text((thread.tasks.count > 1 ? "The whole conversation is" : "It is") + " deleted on this iPhone and on your Mac, and can't be brought back. Files Bimo made stay on your Mac.") }
                }
            }
        }
        .toolbar(.hidden, for: .tabBar)
    }

    private func copy(_ task: RemoteTask) {
        UIPasteboard.general.string = String(ResultText.formatted(client.details[task.id]?.result ?? task.line).characters)
    }

    private func sending(_ item: BimoClient.Waiting) -> some View {
        VStack(alignment: .trailing, spacing: 5) {
            Text(item.text).foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 11)
                .background(Look.blue.opacity(0.6), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            HStack {
                Text(item.problem ?? (isConnected ? "Sending…" : "Sent when your Mac can be reached")).foregroundStyle(item.problem == nil ? Color.secondary : .red)
                Button("Remove") { client.removeWaiting(item.id) }
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 44).id(item.id)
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
            Text(client.details[task.id]?.request ?? task.title).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 11)
                .background(Look.blue.gradient, in: UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20, style: .continuous))
            Text(task.createdAt.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 44)
        .accessibilityElement(children: .combine).accessibilityLabel("You asked: \(client.details[task.id]?.request ?? task.title)")
    }

    // MARK: Bimo

    @ViewBuilder private func answer(_ task: RemoteTask) -> some View {
        let prompts = client.prompts.filter { $0.task == task.id }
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
        let plan = client.details[task.id]?.plan ?? [], done = plan.filter { $0.state == .done }.count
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
        let detail = client.details[task.id]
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

    @ViewBuilder private func work(_ task: RemoteTask, _ detail: RemoteDetail) -> some View {
        let showWork = opened.contains(task.id)
        // Bimo's own bookkeeping says nothing to people.
        let steps = detail.steps.filter { !["Plan the task", "Progress update", "Finish and report"].contains($0.text) }
        let report = detail.outputs.first(where: \.isReport)
        if !steps.isEmpty || report != nil {
            VStack(alignment: .leading, spacing: 0) {
                Button { withAnimation { if showWork { opened.remove(task.id) } else { opened.insert(task.id) } } } label: {
                    HStack {
                        Label(!task.status.isFinished ? "What Bimo has done so far" : "What Bimo did", systemImage: "list.bullet").font(.subheadline.weight(.medium))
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

    // MARK: Bottom

    @ViewBuilder private func bottom(_ thread: RemoteThread) -> some View {
        let task = thread.last
        if task.status.isFinished {
            Composer(placeholder: "Reply to Bimo") { client.give($0, follows: task.id) }
        } else {
            HStack(spacing: 12) {
                button("Stop", "stop.fill", role: .destructive) { confirmStop = true }.disabled(!isConnected)
                if task.status.canResume {
                    button("Continue", "play.fill", strong: true) { client.resume(task.id) }.disabled(!isConnected)
                } else {
                    button("Pause", "pause.fill") { client.pause(task.id) }.disabled(!isConnected)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.bar)
        }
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
