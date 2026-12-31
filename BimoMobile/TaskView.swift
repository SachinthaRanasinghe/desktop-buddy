import SwiftUI

struct TaskView: View {
    let id: UUID
    let client: BimoClient
    @State private var confirmCancel = false

    private var task: RemoteTask? { client.task(id) }
    private var detail: RemoteDetail? { client.details[id] }

    var body: some View {
        ScrollView {
            if let task {
                VStack(alignment: .leading, spacing: 16) {
                    header(task)
                    ForEach(client.prompts.filter { $0.task == id }) { PromptCard(prompt: $0, client: client, showsTask: false) }
                    if !task.status.isFinished { now(task) }
                    if let detail { content(detail) } else if client.status == .connected { ProgressView().frame(maxWidth: .infinity).padding() } else {
                        Card(nil) { Text(ResultText.formatted(task.line)) }
                    }
                }
                .padding(16)
            } else {
                ContentUnavailableView("This task is not on the Mac any more", systemImage: "questionmark.folder")
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Task").navigationBarTitleDisplayMode(.inline)
        .onAppear { client.watch(id) }
        .onDisappear { client.watch(nil) }
        .confirmationDialog("Cancel this task?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Cancel Task", role: .destructive) { client.cancel(id) }
            Button("Keep Working", role: .cancel) {}
        } message: { Text("What Bimo has already done stays as it is.") }
    }

    private func header(_ task: RemoteTask) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(task.title).font(.system(.title2, design: .rounded).weight(.semibold)).textSelection(.enabled)
            HStack(spacing: 4) {
                StatusIcon(status: task.status)
                Text(task.status.title + (detail?.duration.map { " in \($0)" } ?? "")).foregroundStyle(.secondary)
            }
        }
    }

    private func now(_ task: RemoteTask) -> some View {
        Card(nil) {
            if task.status == .running {
                HStack(spacing: 10) { ProgressView(); Text(task.line) }
                if let plan = detail?.plan, !plan.isEmpty {
                    ProgressView(value: Double(plan.filter { $0.state == .done }.count), total: Double(plan.count))
                }
            } else if task.status != .waitingForPermission {
                Text(task.line).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                if task.status.canResume { Button { client.resume(id) } label: { Label("Resume", systemImage: "play.fill").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent) }
                else { Button { client.pause(id) } label: { Label("Pause", systemImage: "pause.fill").frame(maxWidth: .infinity) }.buttonStyle(.bordered) }
                Button(role: .destructive) { confirmCancel = true } label: { Label("Cancel", systemImage: "xmark").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
            }
            .controlSize(.large).disabled(client.status != .connected)
        }
    }

    @ViewBuilder private func content(_ detail: RemoteDetail) -> some View {
        if let result = detail.result {
            Card("Result") {
                Text(ResultText.formatted(result)).textSelection(.enabled)
                ForEach(detail.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(.orange) }
            }
        }
        if !detail.nextSteps.isEmpty { Card("Next steps") { ForEach(detail.nextSteps, id: \.self) { Text("• \($0)").textSelection(.enabled) } } }
        if !detail.outputs.isEmpty {
            Card("Files") {
                ForEach(detail.outputs) { file in
                    let note = file.place + (file.verified ? "" : " · not checked")
                    if file.isFolder {
                        NavigationLink { FolderView(path: file.path, title: file.name, client: client) } label: { FileLabel(name: file.name, note: note, isFolder: true) }.buttonStyle(.plain)
                    } else if let size = file.size {
                        if FileKind(file.name) == .image, size < 12_000_000 { InlineImage(path: file.path, name: file.name, client: client) }
                        FileRow(path: file.path, name: file.name, note: "\(size.formatted(.byteCount(style: .file))) · \(note)", client: client)
                    } else {
                        FileLabel(name: file.name, note: "Not on the Mac any more, or not allowed", isFolder: false).opacity(0.5)
                    }
                }
            }
        }
        Card("You asked") { Text(detail.request).textSelection(.enabled) }
        if !detail.plan.isEmpty { Card("Plan") { ForEach(detail.plan) { StepRow(step: $0) } } }
        if !detail.steps.isEmpty {
            Card(detail.stepCount > detail.steps.count ? "Last \(detail.steps.count) of \(detail.stepCount) steps" : "Steps") { ForEach(detail.steps.reversed()) { StepRow(step: $0) } }
        }
    }
}

private struct StepRow: View {
    let step: RemoteDetail.Step
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.text).font(.subheadline)
                if let note = step.note { Text(note).font(.caption).foregroundStyle(step.state == .failed ? Color.red : .secondary).lineLimit(4) }
            }
        }
    }
    private var symbol: String {
        switch step.state {
        case .active: "arrow.right.circle.fill"
        case .done: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .waiting: "circle"
        case .skipped: "minus.circle"
        }
    }
    private var color: Color {
        switch step.state {
        case .active: Look.blue
        case .done: .green
        case .failed: .red
        default: .secondary
        }
    }
}

struct Card<Content: View>: View {
    let title: String?
    @ViewBuilder let content: Content
    init(_ title: String?, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title).font(.system(.subheadline, design: .rounded).weight(.semibold)).foregroundStyle(.secondary) }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
