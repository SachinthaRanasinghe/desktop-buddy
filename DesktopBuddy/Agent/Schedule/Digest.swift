import Foundation

/// A summary of what Bimo did, put together from the task journal and the watch history. No AI: every line is a recorded fact.
enum Digest {
    struct Result { var headline: String; var markdown: String }

    static func make(since: Date, until: Date, tasks: [AgentTask], routines: [Routine], display: (String) -> String) -> Result {
        func oneLine(_ text: String, _ limit: Int = 300) -> String {
            let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
        }
        let ended = tasks.filter { $0.status.isFinished && $0.updatedAt > since && $0.updatedAt <= until }
        let open = tasks.filter { !$0.status.isFinished }
        let done = ended.filter { $0.status == .completed }
        let events = routines.flatMap { r in r.events.filter { $0.date > since && $0.date <= until }.map { (r, $0) } }.sorted { $0.1.date < $1.1.date }
        let changes = events.filter { $0.1.kind == .changed }
        let problems = events.filter { $0.1.kind == .problem || $0.1.kind == .skipped }

        var parts = ["\(done.count) task\(done.count == 1 ? "" : "s") done"]
        if ended.count > done.count { parts.append("\(ended.count - done.count) not fully done") }
        if !changes.isEmpty { parts.append("\(changes.count) change\(changes.count == 1 ? "" : "s") noticed") }
        if !open.isEmpty { parts.append("\(open.count) still open") }
        let headline = parts.joined(separator: ", ")

        let range = "\(since.formatted(date: .abbreviated, time: .shortened)) to \(until.formatted(date: .abbreviated, time: .shortened))"
        var md = "# What Bimo did\n\n\(range)\n\n**\(headline)**\n\n"
        if !open.isEmpty {
            md += "## Waiting or unfinished\n\n" + open.map { "- **\(oneLine($0.title))**: \($0.status.title)" + ($0.statusDetail.map { ". \(oneLine($0))" } ?? "") }.joined(separator: "\n") + "\n\n"
        }
        if !ended.isEmpty {
            md += "## Tasks\n\n"
            for task in ended {
                md += "- **\(oneLine(task.title))**: \(task.status.title), \(task.updatedAt.formatted(date: .abbreviated, time: .shortened))\n"
                if let report = task.report {
                    md += "  - \(oneLine(report.summary))\n"
                    if report.needsUserInput { md += "  - Needs you: \(oneLine(report.nextSteps.joined(separator: "; ")))\n" }
                }
                for output in task.outputs.filter({ $0.kind != .report }).prefix(10) { md += "  - \(output.verified ? "File" : "File (not confirmed)"): `\(display(output.path))`\n" }
            }
            md += "\n"
        }
        func list(_ title: String, _ items: [(Routine, RoutineEvent)]) {
            guard !items.isEmpty else { return }
            md += "## \(title)\n\n"
            for (routine, event) in items {
                md += "- **\(oneLine(routine.name))**, \(event.date.formatted(date: .abbreviated, time: .shortened)): \(oneLine(event.text))\n"
                if let path = event.reportPath { md += "  - Details: `\(display(path))`\n" }
            }
            md += "\n"
        }
        list("Changes noticed", changes)
        list("Problems and skipped runs", problems)
        if ended.isEmpty && open.isEmpty && events.isEmpty { md += "Nothing happened in this time.\n" }
        return Result(headline: headline, markdown: Redactor.redact(md))
    }
}
