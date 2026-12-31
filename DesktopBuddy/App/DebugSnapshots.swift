#if DEBUG
import AppKit
import SwiftUI

/// Development aid: `BUDDY_SNAPSHOT_UI=/some/dir` renders the dashboard tabs and settings
/// to PNG files, then quits. Used to check layouts without clicking through the UI.
enum DebugSnapshots {
    static func runIfRequested(coordinator: BuddyCoordinator) -> Bool {
        guard let dir = ProcessInfo.processInfo.environment["BUDDY_SNAPSHOT_UI"] else { return false }
        let url = URL(fileURLWithPath: dir)
        for tab in DashboardTab.allCases {
            let view = DashboardView(coordinator: coordinator, initialTab: tab, openSettings: {})
                .background(Color(nsColor: .windowBackgroundColor))
            write(view, size: CGSize(width: 340, height: 520), to: url.appendingPathComponent("dashboard-\(tab.rawValue).png"))
        }
        let settings = SettingsView(coordinator: coordinator).background(Color(nsColor: .windowBackgroundColor))
        write(settings, size: CGSize(width: 500, height: 500), to: url.appendingPathComponent("settings.png"))
        writeAgent(coordinator: coordinator, to: url)
        return true
    }

    /// Agent window with sample tasks (a finished one with a report, a waiting one with a permission question).
    private static func writeAgent(coordinator: BuddyCoordinator, to url: URL) {
        let state = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("bimo-snapshot-\(UUID().uuidString)")
        let paths = PathPolicy()
        let workspace = AgentWorkspace(root: state.appendingPathComponent("workspace"))
        let store = TaskStore(root: state.appendingPathComponent("tasks"))
        let folder = paths.home.appendingPathComponent("Documents/Bimo/Tasks/2026-12-14 1030 Organize invoices")
        var done = AgentTask(request: "Find the PDF invoices in Downloads, put them in an Invoices folder and list them in a spreadsheet.",
                             title: "Find the PDF invoices in Downloads", createdAt: .now.addingTimeInterval(-900), updatedAt: .now.addingTimeInterval(-600),
                             status: .completed, outputFolder: folder.path, budget: TaskBudget(maxToolCalls: 80, maxTokens: 1_500_000))
        done.understanding = "Move every PDF invoice from ~/Downloads into ~/Downloads/Invoices and create a spreadsheet listing file names and dates."
        done.plan = ["Find PDF files in Downloads", "Create the Invoices folder", "Move the invoices", "Create the spreadsheet", "Check and report"]
            .map { PlanItem(text: $0, state: .done) }
        let xlsx = folder.appendingPathComponent("Invoices.xlsx").path
        done.outputs = [TaskOutput(path: xlsx, kind: .spreadsheet, verified: true, verification: "Opened and read back: 1 sheet, 7 rows including headers.", createdAt: .now),
                        TaskOutput(path: folder.appendingPathComponent("Report.md").path, kind: .report, verified: true, verification: "Report written and read back", createdAt: .now)]
        done.steps = [TaskStep(toolCallID: "1", tool: "find_files", summary: "Search ~/Downloads for .pdf files", input: [:], mutating: false, state: .succeeded, startedAt: .now),
                      TaskStep(toolCallID: "2", tool: "move_items", summary: "Move 6 items", input: [:], mutating: true, state: .succeeded, startedAt: .now, verification: "6/6 moves confirmed on disk"),
                      TaskStep(toolCallID: "3", tool: "create_spreadsheet", summary: "Create spreadsheet Invoices.xlsx", input: [:], mutating: true, state: .succeeded, startedAt: .now, verification: "Opened and read back: 1 sheet, 7 rows including headers.")]
        done.toolCallCount = 7
        done.usage = AIUsage(inputTokens: 41_200, outputTokens: 3_100)
        done.report = TaskReport(outcome: .completed, requested: done.request, understood: done.understanding!,
                                 summary: "Found 6 PDF invoices in Downloads, moved them into a new Invoices folder and listed them with their dates in Invoices.xlsx. Two other PDFs (a manual and a boarding pass) were not invoices and were left in place.",
                                 stepsCompleted: done.steps.map(\.summary), appsUsed: [], websites: [], filesCreated: [xlsx], filesModified: [],
                                 decisions: ["Left manual.pdf and boarding-pass.pdf in Downloads because they are not invoices."],
                                 successes: ["Move 6 items — 6/6 moves confirmed on disk", "Create spreadsheet Invoices.xlsx — read back"], failures: [], incomplete: [],
                                 verification: [], outputs: done.outputs, nextSteps: [], needsUserInput: false, engineNotes: [], generatedAt: .now)
        var waiting = AgentTask(request: "Clean up my desktop and organize my files.", title: "Clean up my desktop and organize my files",
                                createdAt: .now.addingTimeInterval(-60), updatedAt: .now, status: .waitingForPermission,
                                outputFolder: folder.path, budget: TaskBudget(maxToolCalls: 80, maxTokens: 1_500_000))
        waiting.understanding = "Sort the loose files on the Desktop into folders by type without deleting anything."
        waiting.plan = [PlanItem(text: "Look at what is on the Desktop", state: .done), PlanItem(text: "Group files by type", state: .active),
                        PlanItem(text: "Move them into folders"), PlanItem(text: "Check and report")]
        store.save(done); store.save(waiting)
        let gate = PermissionGate(grants: PermissionGrantStore(fileURL: nil, builtIn: [
            PermissionGrant(category: .fileWrite, scope: paths.home.appendingPathComponent("Documents/Bimo").path, duration: .always, grantedAt: .now)]))
        let engine = AgentEngine(store: store, gate: gate, log: ActivityLog(fileURL: nil), memory: AgentMemory(fileURL: nil),
                                 workspace: workspace, paths: paths, makeProvider: { throw AIError.notConfigured("snapshot") },
                                 currentBudget: { TaskBudget(maxToolCalls: 80, maxTokens: 1) })
        engine.log.add(.task, "New task: Clean up my desktop", task: waiting.id)
        engine.log.add(.permission, "Asked: Move 14 item(s) into ~/Desktop/Screenshots, ~/Desktop/Documents", task: waiting.id)
        let desktop = paths.home.appendingPathComponent("Desktop").path
        Task { _ = await gate.authorize([PermissionRequest(category: .fileWrite, scope: desktop, action: "Move 14 item(s) into ~/Desktop/Screenshots, ~/Desktop/Documents")],
                                        taskID: waiting.id, taskTitle: waiting.title) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let agent = AgentController(coordinator: nil)
        let view = AgentView(controller: agent, engine: engine, focus: ComposerFocus()).background(Color(nsColor: .windowBackgroundColor))
        write(view, size: CGSize(width: 1000, height: 760), to: url.appendingPathComponent("agent-tasks.png"))
        let report = AgentView(controller: agent, engine: engine, focus: ComposerFocus(), initialSelection: done.id).background(Color(nsColor: .windowBackgroundColor))
        write(report, size: CGSize(width: 1000, height: 1100), to: url.appendingPathComponent("agent-report.png"))
        let changes = CodeChanges(files: [.init(path: "index.html", added: 5, removed: 1), .init(path: "clock.png", isNew: true)], earlier: ["1a2b3c4 My own work"], diff: "")
        let push = PermissionPrompt(taskID: waiting.id, taskTitle: "Update my portfolio", requests: [
            PermissionRequest(category: .publishCode, scope: paths.home.appendingPathComponent("projects/portfolio").path, action: "Commit and push 2 changed files to sam-example/portfolio on GitHub, branch main. Message: “Add Weather Clock”", changes: changes)], createdAt: .now)
        write(PermissionCard(prompt: push, paths: paths, compact: true) { _ in }.padding().frame(width: 420, height: 380).background(Color(nsColor: .windowBackgroundColor)), size: CGSize(width: 420, height: 380), to: url.appendingPathComponent("agent-push.png"))
        let scheduler = Scheduler(engine: engine, fileURL: nil)
        try? scheduler.save(Routine(name: "Swift jobs in Dubai", kind: .task, request: "Find new Swift jobs in Dubai."))
        try? scheduler.save(Routine(name: "Careers page", kind: .page, target: "https://example.com/careers", unread: true, events: [
            RoutineEvent(date: .now, kind: .changed, text: "2 new, 1 gone: Senior Swift Engineer (Dubai)")]))
        try? scheduler.save(Routine(name: "Morning summary", kind: .summary))
        let schedule = AgentView(controller: agent, engine: engine, focus: ComposerFocus(), tab: .schedule, previewScheduler: scheduler).background(Color(nsColor: .windowBackgroundColor))
        write(schedule, size: CGSize(width: 1000, height: 600), to: url.appendingPathComponent("agent-Schedule.png"))
        for kind in Routine.Kind.allCases {
            let editor = RoutineEditor(draft: Routine(kind: kind), scheduler: scheduler, settings: agent.settings).background(Color(nsColor: .windowBackgroundColor))
            write(editor, size: CGSize(width: 520, height: 560), to: url.appendingPathComponent("schedule-edit-\(kind.rawValue).png"))
        }
        for tab in [AgentTab.outputs, .activity, .permissions] {
            let other = AgentView(controller: agent, engine: engine, focus: ComposerFocus(), tab: tab).background(Color(nsColor: .windowBackgroundColor))
            write(other, size: CGSize(width: 1000, height: 600), to: url.appendingPathComponent("agent-\(tab.rawValue).png"))
        }
        let settings = SettingsView(coordinator: coordinator, agent: agent, section: .agent).background(Color(nsColor: .windowBackgroundColor))
        write(settings, size: CGSize(width: 560, height: 1250), to: url.appendingPathComponent("agent-settings.png"))
        let host = RemoteHost(engine: engine, devices: RemoteDevices(fileURL: nil, readKeys: { nil }, saveKeys: { _ in true }), port: 0)
        _ = host.devices.add(.init(id: UUID(), name: "iPhone (iPhone12,5)", pairedAt: .now, lastSeen: .now.addingTimeInterval(-7200)), key: Remote.newKey())
        host.start(); host.startPairing()
        let remote = RemoteSettingsView(controller: agent, preview: host)
        write(remote.frame(width: 520, height: 600).background(Color(nsColor: .windowBackgroundColor)), size: CGSize(width: 520, height: 600), to: url.appendingPathComponent("iphone.png"))
        write(remote.pairingSheet.background(Color(nsColor: .windowBackgroundColor)), size: CGSize(width: 380, height: 520), to: url.appendingPathComponent("iphone-pair.png"))
        host.stop()
        let agentSettings = AgentSettingsView(controller: agent).frame(width: 520, height: 1500).background(Color(nsColor: .windowBackgroundColor))
        write(agentSettings, size: CGSize(width: 520, height: 1500), to: url.appendingPathComponent("agent-settings-full.png"))
        func quick(_ name: String, _ prepare: (QuickTaskModel) -> Void) {
            let model = QuickTaskModel(engine: engine) { _ in nil }
            prepare(model)
            let view = QuickTaskView(model: model, close: {}, openAll: {}, openSettings: {}, resized: { print("quick-\(name) height \($0)") })
            write(view, size: CGSize(width: QuickTaskController.width, height: 460), to: url.appendingPathComponent("quick-\(name).png"))
        }
        quick("question") { $0.show(waiting.id) }
        gate.denyAll(taskID: waiting.id)
        quick("ask") { _ in }
        quick("progress") { $0.show(waiting.id) }
        quick("result") { $0.show(done.id) }
    }

    private static func write<V: View>(_ view: V, size: CGSize, to url: URL) {
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif
