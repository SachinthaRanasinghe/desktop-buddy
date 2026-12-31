import AppKit
import SwiftUI

/// The task window: Bimo's to-do list for agent work.
final class AgentWindowController {
    private let window: NSWindow
    private let focus = ComposerFocus()

    init(controller: AgentController, engine: AgentEngine) {
        let root = AgentView(controller: controller, engine: engine, focus: focus)
        let hosting = NSHostingController(rootView: root)
        window = NSWindow(contentViewController: hosting)
        window.title = "Bimo's Tasks"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 1000, height: 660))
        window.minSize = NSSize(width: 820, height: 520)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("BimoAgentWindow")
        window.center()
    }

    func show(focusComposer: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if focusComposer { focus.request += 1 }
    }

    func close() { window.close() }
}

/// Lets the hot key move keyboard focus into the request box.
@Observable
final class ComposerFocus {
    var request = 0
}

enum AgentTab: String, CaseIterable, Identifiable {
    case tasks = "Tasks", schedule = "Schedule", outputs = "Outputs", activity = "Activity", permissions = "Permissions"
    var id: String { rawValue }
}

struct AgentView: View {
    let controller: AgentController
    let engine: AgentEngine
    let focus: ComposerFocus
    @State private var tab: AgentTab
    @State private var selection: UUID?
    /// For layout snapshots, where Agent mode is not running.
    private let previewScheduler: Scheduler?

    init(controller: AgentController, engine: AgentEngine, focus: ComposerFocus, initialSelection: UUID? = nil, tab: AgentTab = .tasks,
         previewScheduler: Scheduler? = nil) {
        self.previewScheduler = previewScheduler
        self.controller = controller
        self.engine = engine
        self.focus = focus
        _selection = State(initialValue: initialSelection)
        _tab = State(initialValue: tab)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let problem = controller.setupProblem {
                Banner(symbol: "exclamationmark.triangle.fill", tint: .orange, text: "AI provider: \(problem)") {
                    Button("Open Settings…") { controller.openSettings() }
                }
            }
            ForEach(engine.gate.pending) { prompt in
                PermissionCard(prompt: prompt, paths: engine.paths) { engine.gate.answer(prompt.id, with: $0) }
                    .padding(.horizontal, 14).padding(.top, 10)
            }
            Divider().padding(.top, 10)
            switch tab {
            case .tasks: TasksPane(controller: controller, engine: engine, focus: focus, selection: $selection)
            case .schedule:
                if let scheduler = controller.scheduler ?? previewScheduler {
                    SchedulePane(scheduler: scheduler, settings: controller.settings) { selection = $0; tab = .tasks }
                }
            case .outputs: OutputsPane(engine: engine, selection: $selection, tab: $tab)
            case .activity: ActivityPane(engine: engine)
            case .permissions: PermissionsPane(engine: engine)
            }
        }
        .frame(minWidth: 820, minHeight: 520)
        .onAppear { if selection == nil { selection = engine.activeAndQueued.first?.id ?? engine.history.first?.id } }
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Theme.accent).frame(width: 34, height: 34)
                Image(systemName: engine.isBusy ? "gearshape.2.fill" : "face.smiling")
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("Bimo's Tasks").font(.system(.headline, design: .rounded))
                Text(statusLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Picker("", selection: $tab) {
                ForEach(AgentTab.allCases) { tab in
                    let news = tab == .schedule ? controller.scheduler?.unreadCount ?? 0 : 0
                    Text(news > 0 ? "\(tab.rawValue) (\(news))" : tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 460)
            Spacer()
            Button(role: .destructive) { controller.stopAll() } label: {
                Label("Stop All", systemImage: "stop.fill")
            }
            .disabled(!engine.isBusy && engine.activeAndQueued.allSatisfy { $0.status != .queued })
            .keyboardShortcut(".", modifiers: [.command])
            .help("Stops the running task and pauses the queue (⌃⌥. from anywhere)")
        }
        .padding(.horizontal, 16).padding(.top, 12)
    }

    private var statusLine: String {
        if let id = engine.runningID, let task = engine.task(id) {
            return "\(task.status.title): \(task.title)" + (task.providerName.map { " · \($0)" } ?? "")
        }
        let queued = engine.tasks.filter { $0.status == .queued }.count
        return queued > 0 ? "\(queued) queued" : "Ready. Click Bimo or press ⌃⌥B to give him a task."
    }
}

// MARK: - Tasks

private struct TasksPane: View {
    let controller: AgentController
    let engine: AgentEngine
    let focus: ComposerFocus
    @Binding var selection: UUID?
    @State private var draft = ""
    @State private var submitError: String?
    @State private var confirmClear = false
    /// Tasks still open when the user was asked: their results are not deleted unseen.
    @State private var open: Set<UUID> = []
    @FocusState private var composerFocused: Bool

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                composer
                Divider()
                List(selection: $selection) {
                    let active = engine.activeAndQueued
                    if !active.isEmpty {
                        Section("Now and next") { ForEach(active) { TaskRow(task: $0).tag($0.id) } }
                    }
                    Section {
                        if engine.history.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) }
                        ForEach(engine.history) { task in
                            TaskRow(task: task).tag(task.id)
                                .contextMenu { Button("Delete from History", systemImage: "trash", role: .destructive) { engine.remove(task.id) } }
                        }
                    } header: {
                        HStack {
                            Text("Finished")
                            Spacer()
                            if !engine.history.isEmpty {
                                Button("Delete All…") { open = Set(engine.activeAndQueued.map(\.id)); confirmClear = true }
                                    .buttonStyle(.borderless).font(.caption).help("Deletes all finished tasks from the history (files are kept)")
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .confirmationDialog("Delete all finished tasks?", isPresented: $confirmClear) {
                    Button("Delete All", role: .destructive) { engine.removeFinished(keep: open) }
                } message: { Text("They can't be brought back. Files Bimo made are kept.") }
            }
            .frame(minWidth: 280, idealWidth: 320, maxWidth: 420)

            Group {
                if let id = selection, let task = engine.task(id) {
                    TaskDetail(task: task, engine: engine)
                } else {
                    ContentUnavailableView("No task selected", systemImage: "checklist",
                                           description: Text("Describe something for Bimo to do, or pick a task on the left."))
                }
            }
            .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: focus.request) { _, _ in composerFocused = true }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What should Bimo do?").font(.system(.subheadline, design: .rounded).weight(.semibold))
            TextEditor(text: $draft)
                .font(.body)
                .focused($composerFocused)
                .frame(height: 74)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
                .overlay(alignment: .topLeading) {
                    if draft.isEmpty {
                        Text("e.g. Find the PDF invoices in Downloads, put them in an Invoices folder and list them in a spreadsheet.")
                            .foregroundStyle(.tertiary).padding(11).allowsHitTesting(false)
                    }
                }
            HStack {
                if let submitError { Text(submitError).font(.caption).foregroundStyle(.red).lineLimit(2) }
                Spacer()
                Button("Give to Bimo") { submit() }
                    .buttonStyle(AccentButtonStyle())
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
    }

    private func submit() {
        submitError = controller.submit(draft)
        if submitError == nil {
            draft = ""
            selection = engine.tasks.last?.id
        }
    }
}

private struct TaskRow: View {
    let task: AgentTask
    var body: some View {
        HStack(spacing: 8) {
            StatusIcon(status: task.status)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title).lineLimit(1)
                Text((task.routineID == nil ? "" : "Scheduled · ") + task.status.title + " · " + task.updatedAt.formatted(.relative(presentation: .named)))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

struct StatusIcon: View {
    let status: TaskStatus
    var body: some View {
        Image(systemName: status.symbol)
            .foregroundStyle(color)
            .symbolEffect(.pulse, isActive: status == .running || status == .waitingForPermission)
            .frame(width: 18)
    }
    private var color: Color {
        switch status {
        case .completed: .green
        case .partial, .waitingForPermission, .interrupted: .orange
        case .failed: .red
        case .running: .blue
        default: .secondary
        }
    }
}

private struct TaskDetail: View {
    let task: AgentTask
    let engine: AgentEngine

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                titleBlock
                controls
                if let detail = task.statusDetail, !task.status.isFinished || task.status == .cancelled {
                    Banner(symbol: "info.circle", tint: .secondary, text: detail) { EmptyView() }
                }
                Card("You asked") { Text(task.request).textSelection(.enabled) }
                if let understanding = task.understanding {
                    Card("Bimo understood") { Text(understanding).textSelection(.enabled) }
                }
                if !task.plan.isEmpty { Card("Plan") { PlanList(plan: task.plan) } }
                if let report = task.report { ReportView(report: report, paths: engine.paths) }
                else if let note = task.progressNotes.last { Card("Latest update") { Text("“\(note)”").italic() } }
                if !task.outputs.isEmpty && task.report == nil {
                    Card("Files so far") { OutputList(outputs: task.outputs, paths: engine.paths) }
                }
                Card("Steps (\(task.steps.count))") { StepList(steps: task.steps) }
                Text(footer).font(.caption).foregroundStyle(.tertiary)
            }
            .padding(18)
        }
    }

    private var titleBlock: some View {
        HStack(alignment: .firstTextBaseline) {
            StatusIcon(status: task.status).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title).font(.system(.title2, design: .rounded).weight(.semibold)).textSelection(.enabled)
                Text(task.status.title).foregroundStyle(.secondary)
            }
        }
    }

    private var controls: some View {
        HStack {
            if task.status.isActive || task.status == .queued {
                Button { engine.pause(task.id) } label: { Label("Pause", systemImage: "pause.fill") }
            }
            if task.status.canResume {
                Button { engine.resume(task.id) } label: { Label("Resume", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent)
            }
            if !task.status.isFinished {
                Button(role: .destructive) { engine.cancel(task.id) } label: { Label("Cancel", systemImage: "xmark") }
            }
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: task.outputFolder)]) } label: {
                Label("Output Folder", systemImage: "folder")
            }
            if let path = task.report?.reportPath {
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: path)) } label: { Label("Open Report", systemImage: "doc.richtext") }
            }
            Spacer()
            if task.status.isFinished {
                Button(role: .destructive) { engine.remove(task.id) } label: { Image(systemName: "trash") }
                    .help("Remove from history (files are kept)")
            }
        }
        .controlSize(.regular)
    }

    private var footer: String {
        var parts = ["Started \(task.createdAt.formatted(date: .abbreviated, time: .shortened))",
                     "\(task.toolCallCount) tool calls", "\(task.usage.total.formatted()) AI tokens"]
        if let provider = task.providerName { parts.append(provider) }
        return parts.joined(separator: " · ")
    }
}

private struct PlanList: View {
    let plan: [PlanItem]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(plan.enumerated()), id: \.element.id) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: symbol(item.state)).foregroundStyle(item.state == .done ? .green : item.state == .active ? .blue : .secondary)
                    Text("\(index + 1). \(item.text)").foregroundStyle(item.state == .skipped ? .secondary : .primary)
                }
            }
        }
    }
    private func symbol(_ s: PlanItem.State) -> String {
        switch s {
        case .done: "checkmark.circle.fill"
        case .active: "arrow.right.circle.fill"
        case .skipped: "minus.circle"
        case .pending: "circle"
        }
    }
}

private struct StepList: View {
    let steps: [TaskStep]
    var body: some View {
        if steps.isEmpty { Text("No steps yet.").foregroundStyle(.secondary) }
        VStack(alignment: .leading, spacing: 7) {
            ForEach(steps.reversed()) { step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: symbol(step.state)).foregroundStyle(color(step.state)).frame(width: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(step.summary)
                        if let note = step.error ?? step.verification ?? (step.state == .started ? step.activity : nil) {
                            Text(note).font(.caption).foregroundStyle(step.error != nil ? .red : .secondary).lineLimit(3)
                        }
                    }
                    Spacer()
                    Text(step.startedAt.formatted(date: .omitted, time: .standard)).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                }
            }
        }
    }
    private func symbol(_ s: TaskStep.State) -> String {
        switch s {
        case .started: "circle.dotted"
        case .succeeded: "checkmark.circle"
        case .failed: "xmark.circle"
        case .denied: "hand.raised"
        case .alreadyDone: "checkmark.circle.badge.questionmark"
        case .notRunInterrupted: "exclamationmark.circle"
        }
    }
    private func color(_ s: TaskStep.State) -> Color {
        switch s {
        case .succeeded, .alreadyDone: .green
        case .failed: .red
        case .denied, .notRunInterrupted: .orange
        case .started: .blue
        }
    }
}

struct OutputList: View {
    let outputs: [TaskOutput]
    let paths: PathPolicy
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(outputs) { output in
                let url = URL(fileURLWithPath: output.path)
                HStack(spacing: 8) {
                    Image(systemName: output.kind.symbol).frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(url.lastPathComponent).lineLimit(1)
                        Text((output.verified ? "✓ " : "⚠︎ ") + output.verification).font(.caption)
                            .foregroundStyle(output.verified ? Color.secondary : Color.orange).lineLimit(2)
                    }
                    Spacer()
                    Button("Open") { NSWorkspace.shared.open(url) }.disabled(!FileManager.default.fileExists(atPath: output.path))
                    Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "magnifyingglass") }
                        .help("Show in Finder")
                }
                .help(paths.display(url))
            }
        }
    }
}

private struct ReportView: View {
    let report: TaskReport
    let paths: PathPolicy

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(report.engineNotes, id: \.self) { note in
                Banner(symbol: "checkmark.shield", tint: .orange, text: note) { EmptyView() }
            }
            Card("Report: what Bimo did") { Text(report.summary).textSelection(.enabled) }
            if !report.outputs.isEmpty { Card("Output") { OutputList(outputs: report.outputs, paths: paths) } }
            HStack(alignment: .top, spacing: 12) {
                list("Succeeded", report.successes, symbol: "checkmark", tint: .green)
                list("Failed", report.failures, symbol: "xmark", tint: .red)
                list("Not finished", report.incomplete, symbol: "circle.dashed", tint: .orange)
            }
            if !report.decisions.isEmpty { Card("Decisions") { bullets(report.decisions) } }
            if !report.filesModified.isEmpty { Card("Files changed or moved") { bullets(report.filesModified.map { paths.display(URL(fileURLWithPath: $0)) }) } }
            Card(report.needsUserInput ? "Next steps — Bimo needs your input" : "Next steps") {
                report.nextSteps.isEmpty ? AnyView(Text("Nothing else is needed.").foregroundStyle(.secondary)) : AnyView(bullets(report.nextSteps))
            }
        }
    }

    @ViewBuilder private func list(_ title: String, _ items: [String], symbol: String, tint: Color) -> some View {
        Card("\(title) (\(items.count))") {
            if items.isEmpty { Text("None").foregroundStyle(.secondary) }
            ForEach(items.prefix(12), id: \.self) { item in
                Label { Text(item).font(.callout).lineLimit(3) } icon: { Image(systemName: symbol).foregroundStyle(tint) }
            }
            if items.count > 12 { Text("and \(items.count - 12) more").font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func bullets(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) { ForEach(items, id: \.self) { Text("• \($0)").textSelection(.enabled) } }
    }
}

// MARK: - Permission prompt

struct PermissionCard: View {
    let prompt: PermissionPrompt
    let paths: PathPolicy
    /// For the small popup: the title is already above it, and the buttons need two rows.
    var compact = false
    let answer: (PermissionDecision) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                Text("Bimo needs your OK").font(.headline)
                Text("· \(prompt.taskTitle)").foregroundStyle(.secondary).lineLimit(1)
                Spacer()
            }
            ForEach(Array(prompt.requests.enumerated()), id: \.offset) { _, request in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: request.category.symbol).frame(width: 20).foregroundStyle(request.category.isHardGate ? .red : .accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        // Never cut off: this is what the user says yes to.
                        Text(request.action).fontWeight(.medium).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        Text("\(request.category.title) · \(displayScope(request.scope, paths: paths))")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(request.category.explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if let changes = request.changes { CodeChangesView(changes: changes).padding(.top, 6) }
                    }
                }
            }
            if compact && !prompt.hasHardGate {
                HStack {
                    Button("Allow for This Task") { answer(.allowForTask) }.buttonStyle(.borderedProminent)
                    Button("Allow Once") { answer(.allowOnce) }
                    Spacer()
                }
                HStack {
                    Button("Always Allow Here") { answer(.allowAlways) }
                        .help("Remember this for these folders. You can take it back in the Permissions tab.")
                    Spacer()
                    Button("Don't Allow", role: .destructive) { answer(.deny) }
                }
            } else { HStack {
                Button("Don't Allow", role: .destructive) { answer(.deny) }
                Spacer()
                if prompt.hasHardGate {
                    Text("Asked every time").font(.caption).foregroundStyle(.secondary)
                    Button("Allow Once") { answer(.allowOnce) }.buttonStyle(.borderedProminent)
                } else {
                    Button("Allow Once") { answer(.allowOnce) }
                    Button("Allow for This Task") { answer(.allowForTask) }.buttonStyle(.borderedProminent)
                    Button("Always Allow Here") { answer(.allowAlways) }
                        .help("Remember this for these folders. You can take it back in the Permissions tab.")
                }
            } }
        }
        .padding(14)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.orange.opacity(0.35)))
    }
}

// MARK: - Outputs, activity, permissions

private struct OutputsPane: View {
    let engine: AgentEngine
    @Binding var selection: UUID?
    @Binding var tab: AgentTab

    var body: some View {
        let all = engine.tasks.flatMap { task in task.outputs.map { (task, $0) } }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Everything Bimo has made lives in \(engine.paths.display(engine.workspace.root)), one folder per task.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Bimo Folder") { NSWorkspace.shared.open(engine.workspace.root) }
                }
                if all.isEmpty { ContentUnavailableView("No outputs yet", systemImage: "tray") }
                ForEach(OutputKind.allCases, id: \.self) { kind in
                    let items = all.filter { $0.1.kind == kind }.reversed()
                    if !items.isEmpty {
                        Card("\(kind.title) (\(items.count))") {
                            ForEach(Array(items), id: \.1.id) { task, output in
                                HStack {
                                    OutputList(outputs: [output], paths: engine.paths)
                                    Button(task.title) { selection = task.id; tab = .tasks }
                                        .buttonStyle(.link).lineLimit(1).frame(maxWidth: 200, alignment: .trailing)
                                }
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
    }
}

private struct ActivityPane: View {
    let engine: AgentEngine
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Every action, question and answer, newest first. File contents and secrets are never logged.")
                    .foregroundStyle(.secondary)
                Spacer()
                if let file = engine.log.fileLocation {
                    Button("Show Log File") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }
            }
            .padding(14)
            Table(engine.log.recent.reversed()) {
                TableColumn("Time") { Text($0.time.formatted(date: .abbreviated, time: .standard)).monospacedDigit() }.width(150)
                TableColumn("Kind") { Text($0.kind.rawValue) }.width(80)
                TableColumn("Task") { entry in Text(entry.taskID.flatMap { engine.task($0)?.title } ?? "—").lineLimit(1) }.width(170)
                TableColumn("What happened") { Text($0.message).lineLimit(2).textSelection(.enabled) }
            }
        }
    }
}

private struct PermissionsPane: View {
    let engine: AgentEngine
    var body: some View {
        Form {
            Section {
                ForEach(engine.gate.grants.builtIn) { grant in row(grant, removable: false) }
                ForEach(engine.gate.grants.permanentGrants) { grant in row(grant, removable: true) }
            } header: { Text("Remembered permissions") } footer: {
                Text("“Always Allow Here” answers appear here. Bimo's own folder is always allowed.")
            }
            Section("Always asked, every time") {
                ForEach(PermissionCategory.allCases.filter(\.isHardGate)) { category in
                    Label(category.title, systemImage: category.symbol)
                }
            }
            Section("Never allowed") {
                Text("Anything outside your home folder; ~/Library; .ssh, .aws, .gnupg and similar; .env files, keys and certificates.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ grant: PermissionGrant, removable: Bool) -> some View {
        HStack {
            Label(grant.category.title, systemImage: grant.category.symbol).frame(width: 240, alignment: .leading)
            Text(displayScope(grant.scope, paths: engine.paths)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if removable { Button("Revoke", role: .destructive) { engine.gate.grants.revoke(grant.id) } }
            else { Text("Built in").font(.caption).foregroundStyle(.tertiary) }
        }
    }
}

// MARK: - Small building blocks

struct Card<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(.subheadline, design: .rounded).weight(.semibold)).foregroundStyle(.secondary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct Banner<Trailing: View>: View {
    let symbol: String
    let tint: Color
    let text: String
    @ViewBuilder let trailing: Trailing
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer()
            trailing
        }
        .padding(10)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 14).padding(.top, 8)
    }
}
