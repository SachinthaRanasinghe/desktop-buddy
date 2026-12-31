import Foundation

/// What an iPhone sees of a task: text for people, no file contents and no tool input.
enum RemoteView {
    static func task(_ task: AgentTask) -> RemoteTask {
        let line = switch task.status {
        case .running: QuickTaskView.now(task)
        case .waitingForPermission: "Needs your OK"
        case .queued: "Waiting for the current task to finish"
        case .completed, .partial, .failed, .cancelled: task.report?.summary ?? task.statusDetail ?? task.status.title
        case .paused, .interrupted: task.statusDetail ?? task.status.title
        }
        return RemoteTask(id: task.id, title: task.title, status: task.status, line: String(line.prefix(200)),
                          createdAt: task.createdAt, updatedAt: task.updatedAt, scheduled: task.routineID != nil, follows: task.follows)
    }

    static func prompt(_ prompt: PermissionPrompt, paths: PathPolicy) -> RemotePrompt {
        RemotePrompt(id: prompt.id, task: prompt.taskID, taskTitle: prompt.taskTitle, items: prompt.requests.map {
            .init(symbol: $0.category.symbol, action: $0.action, kind: $0.category.title, place: displayScope($0.scope, paths: paths), why: $0.category.explanation, changes: $0.changes)
        }, risky: prompt.hasHardGate)
    }

    static func detail(_ task: AgentTask, paths: PathPolicy) -> RemoteDetail {
        RemoteDetail(
            id: task.id, request: task.request, understanding: task.understanding,
            plan: task.plan.map { .init(id: $0.id, text: $0.text, note: nil, state: state($0.state)) },
            steps: task.steps.suffix(40).map {
                .init(id: $0.id, text: $0.summary, note: ($0.error ?? $0.verification ?? ($0.state == .started ? $0.activity : nil)).map { String($0.prefix(300)) }, state: state($0.state))
            },
            stepCount: task.steps.count,
            result: task.status.isFinished ? task.report?.summary ?? task.statusDetail ?? task.status.title : nil,
            warnings: task.report?.engineNotes ?? [], nextSteps: task.report?.nextSteps ?? [],
            outputs: task.outputs.map {
                let url = URL(fileURLWithPath: $0.path)
                return .init(id: $0.id, name: url.lastPathComponent, place: paths.display(url.deletingLastPathComponent()), symbol: $0.kind.symbol, verified: $0.verified, path: $0.path,
                             isFolder: RemoteFiles.isFolder(url), size: RemoteFiles.size(url, paths))
            },
            duration: task.report == nil ? nil : QuickTaskView.duration(task))
    }

    private static func state(_ state: PlanItem.State) -> RemoteDetail.Step.State {
        switch state {
        case .active: .active
        case .done: .done
        case .skipped: .skipped
        case .pending: .waiting
        }
    }

    private static func state(_ state: TaskStep.State) -> RemoteDetail.Step.State {
        switch state {
        case .started: .active
        case .succeeded, .alreadyDone: .done
        case .failed: .failed
        case .denied, .notRunInterrupted: .skipped
        }
    }
}
