import AppKit
import SwiftUI

/// What the small task popup shows: the request being typed, then the task it follows.
@Observable
final class QuickTaskModel {
    let engine: AgentEngine
    var draft = ""
    var problem: String?
    /// The task shown in the popup; nil while it only asks for one.
    private(set) var taskID: UUID?
    /// Raised to move keyboard focus into the text field.
    var focusRequest = 0
    @ObservationIgnored private let give: (String) -> String?

    init(engine: AgentEngine, give: @escaping (String) -> String?) {
        self.engine = engine
        self.give = give
    }

    var task: AgentTask? { taskID.flatMap(engine.task) }
    /// Any open question, so a task waiting in line is not stuck behind one the user cannot see here.
    var question: PermissionPrompt? { engine.gate.pending.first }
    /// Nothing to lose when the user clicks elsewhere.
    var isIdle: Bool { taskID == nil && question == nil && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func show(_ id: UUID) { taskID = id }

    func opened() {
        if taskID == nil { taskID = engine.runningID }
        focusRequest += 1
    }

    /// A result that was seen makes room for the next request.
    func closed() {
        problem = nil
        if task?.status.isFinished ?? true { taskID = nil }
    }

    func submit() {
        let request = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        problem = give(request)
        guard problem == nil else { return }
        draft = ""
        taskID = engine.tasks.last?.id
    }

    /// Whether a closed popup should come back for this: a question or the end of the task it follows.
    func shouldReturn(for event: AgentEvent) -> Bool {
        switch event {
        case .needsPermission(let task, _), .finished(let task): task.id == taskID
        // Not for a task the user stopped, or one that goes on by itself later.
        case .stopped(let task): task.id == taskID && task.status != .cancelled && task.retryAt == nil && task.statusDetail != "Paused by you."
        case .started, .progress: false
        }
    }
}

/// Shows the popup under Bimo. It takes typing without bringing the whole app to the front.
final class QuickTaskController: NSObject, NSWindowDelegate {
    private final class Panel: NSPanel {
        var onCancel: () -> Void = {}
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { onCancel() }
        override func performClose(_ sender: Any?) { onCancel() }
    }

    static let width: CGFloat = 460
    let model: QuickTaskModel
    private let panel: Panel
    private let anchor: () -> CGPoint?
    private var top = CGPoint.zero
    private var hiddenAt = Date.distantPast
    var onVisibility: (Bool) -> Void = { _ in }

    /// - Parameter anchor: the point just below Bimo's feet, or nil when he is hidden.
    init(controller: AgentController, engine: AgentEngine, anchor: @escaping () -> CGPoint?) {
        model = QuickTaskModel(engine: engine) { [weak controller] in controller?.submit($0) ?? nil }
        self.anchor = anchor
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 60),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.title = "Give Bimo a task"
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.hide() }
        let host = NSHostingView(rootView: QuickTaskView(
            model: model,
            close: { [weak self] in self?.hide() },
            openAll: { [weak self, weak controller] in self?.hide(); controller?.showWindow() },
            openSettings: { [weak self, weak controller] in self?.hide(); controller?.openSettings() },
            resized: { [weak self] in self?.fit($0) }))
        host.sizingOptions = []
        panel.contentView = host
    }

    var isVisible: Bool { panel.isVisible }
    var frame: CGRect { panel.frame }

    func toggle() {
        // The click that closed the popup (by moving the keyboard elsewhere) must not open it again.
        guard !isVisible, Date.now.timeIntervalSince(hiddenAt) > 0.3 else { hide(); return }
        show(takingFocus: true)
    }

    /// - Parameter takingFocus: false when the popup comes back by itself, so it never catches what you are typing.
    func show(takingFocus: Bool) {
        if !isVisible {
            let screen = NSScreen.screens.first?.visibleFrame ?? .zero
            let point = anchor() ?? CGPoint(x: screen.midX, y: screen.maxY - 6)
            top = CGPoint(x: min(max(screen.minX + 8, point.x - Self.width / 2), screen.maxX - Self.width - 8), y: point.y)
            fit(panel.frame.height)
        }
        if takingFocus {
            model.opened()
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
        onVisibility(true)
    }

    func hide() {
        guard isVisible else { return }
        hiddenAt = .now
        panel.orderOut(nil)
        model.closed()
        onVisibility(false)
    }

    /// Brings the popup back for a question or a result.
    func handle(_ event: AgentEvent) {
        if !isVisible, model.shouldReturn(for: event) { show(takingFocus: false) }
    }

    /// Grows downwards from Bimo.
    private func fit(_ height: CGFloat) {
        panel.setFrame(NSRect(x: top.x, y: top.y - height, width: Self.width, height: height), display: true)
        panel.invalidateShadow()
    }

    func windowDidResignKey(_ notification: Notification) {
        if model.isIdle { hide() }
    }
}

struct QuickTaskView: View {
    @Bindable var model: QuickTaskModel
    let close: () -> Void
    let openAll: () -> Void
    let openSettings: () -> Void
    let resized: (CGFloat) -> Void
    @FocusState private var typing: Bool

    private var engine: AgentEngine { model.engine }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let prompt = model.question {
                PermissionCard(prompt: prompt, paths: engine.paths, compact: true) { engine.gate.answer(prompt.id, with: $0) }
            }
            if let task = model.task {
                if task.status.isFinished { result(task) } else if model.question == nil { progress(task) }
            }
            if model.task?.status.isFinished ?? true { composer }
        }
        .padding(14)
        .frame(width: QuickTaskController.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.accent.opacity(0.6)))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resized($0) }
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: model.focusRequest, initial: true) { _, _ in typing = true }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let task = model.task {
                StatusIcon(status: task.status)
                Text(task.title).font(.system(.headline, design: .rounded)).lineLimit(1)
            } else {
                Image(systemName: "face.smiling").foregroundStyle(Theme.accent)
                Text("What should I do?").font(.system(.headline, design: .rounded))
            }
            Spacer()
            Button(action: openAll) { Image(systemName: "list.bullet.rectangle") }.help("All tasks")
            Button(action: close) { Image(systemName: "xmark") }.help("Close (Esc)")
        }
        .buttonStyle(.borderless)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField(model.task == nil ? "e.g. Find the invoices in Downloads and list them" : "Something else?", text: $model.draft, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...5).focused($typing).onSubmit(model.submit)
                Button(action: model.submit) { Image(systemName: "arrow.up.circle.fill").font(.title2).foregroundStyle(Theme.accent) }
                    .buttonStyle(.plain).disabled(model.draft.isEmpty).help("Give to Bimo (Return)")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.background.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
            if let problem = model.problem { Text(problem).font(.caption).foregroundStyle(.red) }
        }
    }

    private func progress(_ task: AgentTask) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if task.status.isActive {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(Self.now(task)).foregroundStyle(.secondary).lineLimit(2)
                }
                if !task.plan.isEmpty {
                    ProgressView(value: Double(task.plan.filter { $0.state == .done }.count), total: Double(task.plan.count))
                }
            } else {
                Text(task.statusDetail ?? "Waiting for the current task to finish.").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if task.status.canResume {
                    Button("Resume") { engine.resume(task.id) }.buttonStyle(.borderedProminent)
                    Button("Settings…", action: openSettings)
                }
                Spacer()
                Button("Stop", role: .destructive) { engine.cancel(task.id) }
            }
        }
    }

    /// What Bimo is doing at this moment, in one line.
    static func now(_ task: AgentTask) -> String {
        guard let step = task.steps.last else { return "Thinking…" }
        if step.state == .started { return (step.activity ?? step.summary) + "…" }
        return "Thinking… (last: \(step.summary))"
    }

    private func result(_ task: AgentTask) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(Self.formatted(task.report?.summary ?? task.statusDetail ?? task.status.title))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    // The checks can disagree with Bimo's own account; that must be visible here too.
                    ForEach(task.report?.engineNotes ?? [], id: \.self) { note in
                        Label(note, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    }
                    if task.status != .completed, let next = task.report?.nextSteps, !next.isEmpty {
                        Text(next.map { "• \($0)" }.joined(separator: "\n")).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    let files = task.outputs.filter { $0.kind != .report }
                    if !files.isEmpty { OutputList(outputs: files, paths: engine.paths) }
                }
            }
            .frame(maxHeight: 320)
            HStack {
                Text(task.status.title + (task.report == nil ? "" : " in \(Self.duration(task))")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let path = task.report?.reportPath {
                    Button("Full Report") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }.controlSize(.small)
                }
            }
        }
    }

    static func duration(_ task: AgentTask) -> String {
        Duration.seconds(max(1, (task.report?.generatedAt ?? task.updatedAt).timeIntervalSince(task.createdAt).rounded()))
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
    }

    /// Bold, code and links as Markdown. Text the AI wrote may quote web pages, so links are shown but not clickable.
    static func formatted(_ text: String) -> AttributedString {
        var out = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        out.link = nil
        return out
    }
}
