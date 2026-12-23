import AppKit
import SwiftUI

/// Everything Bimo does by itself: scheduled tasks, watches and summaries.
struct SchedulePane: View {
    let scheduler: Scheduler
    let settings: AgentSettings
    let openTask: (UUID) -> Void
    @State private var editing: Routine?
    @State private var removing: Routine?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Bimo does these by itself while Agent mode is on and your Mac is awake. A missed time is made up for once.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle("Pause all", isOn: Binding(get: { scheduler.paused }, set: { scheduler.setPaused($0) })).toggleStyle(.switch).controlSize(.small)
                    Menu("Add") {
                        ForEach(Routine.Kind.allCases) { kind in
                            Button { editing = Routine(kind: kind) } label: { Label(kind.title + "…", systemImage: kind.symbol) }
                        }
                    }
                    .fixedSize()
                }
                if scheduler.routines.isEmpty {
                    ContentUnavailableView("Nothing scheduled", systemImage: "calendar.badge.clock",
                                           description: Text("Add a task for every morning, or let Bimo watch a page or a folder and tell you when it changes."))
                }
                ForEach(scheduler.routines) { routine in
                    RoutineRow(routine: routine, scheduler: scheduler, openTask: openTask, edit: { editing = routine }, remove: { removing = routine })
                }
            }
            .padding(18)
        }
        .sheet(item: $editing) { RoutineEditor(draft: $0, scheduler: scheduler, settings: settings) }
        .confirmationDialog("Remove “\(removing?.name ?? "")” from the schedule?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { if let removing { scheduler.remove(removing.id) }; removing = nil }
        } message: { Text("Its reports and files are kept.") }
    }
}

private struct RoutineRow: View {
    let routine: Routine
    let scheduler: Scheduler
    let openTask: (UUID) -> Void
    let edit: () -> Void
    let remove: () -> Void
    @State private var showAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: routine.kind.symbol).frame(width: 20).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(routine.name).fontWeight(.semibold).lineLimit(1)
                        if routine.unread { Circle().fill(.orange).frame(width: 7, height: 7).accessibilityLabel("New") }
                    }
                    Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if scheduler.checkingID == routine.id { ProgressView().controlSize(.small) }
                if routine.unread { Button("Mark as Read") { scheduler.markRead(routine.id) } }
                Button("Run Now") { scheduler.run(routine.id) }.disabled(routine.isWatch && scheduler.checkingID != nil)
                Button("Edit…", action: edit)
                Button(role: .destructive, action: remove) { Image(systemName: "trash") }.help("Remove from the schedule")
                Toggle("On", isOn: Binding(get: { routine.enabled }, set: { scheduler.setEnabled(routine.id, $0) }))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
            ForEach(routine.events.suffix(showAll ? 60 : 2).reversed()) { event in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(event.date.formatted(date: .abbreviated, time: .shortened)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 140, alignment: .leading)
                    Text(event.text).font(.callout).lineLimit(2).textSelection(.enabled)
                        .foregroundStyle(event.kind == .problem || event.kind == .skipped ? Color.orange : .primary)
                    Spacer()
                    if let path = event.reportPath, FileManager.default.fileExists(atPath: path) {
                        Button("Details") { scheduler.markRead(routine.id); NSWorkspace.shared.open(URL(fileURLWithPath: path)) }.buttonStyle(.link)
                    }
                    if let id = event.taskID, scheduler.engine.task(id) != nil {
                        Button("Task") { scheduler.markRead(routine.id); openTask(id) }.buttonStyle(.link)
                    }
                }
            }
            if routine.events.count > 2 {
                Button(showAll ? "Show less" : "Show all \(routine.events.count)") { showAll.toggle() }.buttonStyle(.link).font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    private var status: String {
        var parts = [routine.timing.text()]
        if !routine.enabled { parts.append("off") } else if scheduler.paused { parts.append("paused") }
        else if let next = routine.nextRun { parts.append("next \(next.formatted(.relative(presentation: .named)))") }
        if routine.isWatch, let seen = routine.baseline?.takenAt { parts.append("last looked \(seen.formatted(.relative(presentation: .named)))") }
        if routine.kind == .page { parts.append(WebPolicy.site(routine.target)) }
        if routine.kind == .folder { parts.append(scheduler.engine.paths.display(URL(fileURLWithPath: routine.target))) }
        return parts.joined(separator: " · ")
    }
}

struct RoutineEditor: View {
    @State var draft: Routine
    let scheduler: Scheduler
    let settings: AgentSettings
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    private var time: Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: draft.timing.hour, minute: draft.timing.minute, second: 0, of: .now) ?? .now },
                set: { draft.timing.hour = Calendar.current.component(.hour, from: $0); draft.timing.minute = Calendar.current.component(.minute, from: $0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(draft.kind.title) {
                    TextField("Name", text: $draft.name, prompt: Text("Optional"))
                    switch draft.kind {
                    case .task:
                        TextField("What should Bimo do?", text: $draft.request, axis: .vertical).lineLimit(3...8)
                    case .page:
                        TextField("Web address", text: $draft.target, prompt: Text("https://…"))
                        TextField("Only lines with", text: $draft.keywords, prompt: Text("Optional words, separated by commas"))
                    case .folder:
                        LabeledContent("Folder") {
                            Text(draft.target.isEmpty ? "None" : scheduler.engine.paths.display(URL(fileURLWithPath: draft.target))).lineLimit(1)
                            Button("Choose…") { chooseFolder() }
                        }
                    case .summary: EmptyView()
                    }
                    if draft.isWatch {
                        TextField("When it changes, also", text: $draft.request, prompt: Text("Optional task, e.g. Summarize what is new"), axis: .vertical).lineLimit(2...6)
                    }
                }
                Section("When") {
                    if draft.kind != .summary {
                        Picker("Repeat", selection: $draft.timing.repeats) {
                            Text("At a time of day").tag(RoutineTiming.Repeats.daily)
                            Text("Every so often").tag(RoutineTiming.Repeats.interval)
                        }
                    }
                    if draft.timing.repeats == .interval {
                        Picker("Every", selection: $draft.timing.minutes) {
                            if draft.kind == .folder { Text("15 minutes").tag(15) }
                            Text("hour").tag(60)
                            ForEach([3, 6, 12], id: \.self) { Text("\($0) hours").tag($0 * 60) }
                        }
                    } else {
                        DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
                        LabeledContent("Days") {
                            HStack(spacing: 4) {
                                ForEach(1...7, id: \.self) { day in
                                    Toggle(Calendar.current.veryShortWeekdaySymbols[day - 1], isOn: Binding(
                                        get: { draft.timing.weekdays.contains(day) },
                                        set: { if $0 { draft.timing.weekdays.insert(day) } else { draft.timing.weekdays.remove(day) } }))
                                        .toggleStyle(.button).help(Calendar.current.weekdaySymbols[day - 1])
                                        .accessibilityLabel(Calendar.current.weekdaySymbols[day - 1])
                                }
                            }
                        }
                    }
                }
                Section { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            .formStyle(.grouped)
            HStack {
                if let problem { Text(problem).font(.caption).foregroundStyle(.red).lineLimit(2) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do { try scheduler.save(draft); dismiss() } catch { problem = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 520, height: 560)
    }

    private var note: String {
        var text = switch draft.kind {
        case .task: ""
        case .page: "Bimo opens the page in its own browser and compares the text. It only reads: nothing is clicked. No AI is used for this. "
        case .folder: "Bimo compares file names, sizes and dates, including subfolders. Files are not opened. No AI is used for this. "
        case .summary: "Tasks, changes and problems since the last summary, taken from Bimo's records. No AI is used for this."
        }
        if draft.kind == .task || (draft.isWatch && !draft.request.isEmpty) {
            text += "The task asks for permission like any other, and waits until you answer. “Always Allow Here” lets the next runs go on alone; deleting, sending and running commands are asked every time."
            if settings.providerKind != .ollama { text += " Every run uses your online AI provider, which may cost money." }
        }
        return text
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url { draft.target = url.path }
    }
}
