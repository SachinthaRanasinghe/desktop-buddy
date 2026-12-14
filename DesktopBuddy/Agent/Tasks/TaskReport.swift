import Foundation

/// The final report for one task. Facts (steps, files, checks) come from the task journal;
/// only the narrative (summary, decisions, next steps) comes from the AI.
struct TaskReport: Codable, Equatable, Sendable {
    var outcome: TaskStatus
    var requested: String
    var understood: String
    var summary: String
    var stepsCompleted: [String]
    var appsUsed: [String]
    var websites: [String]
    var filesCreated: [String]
    var filesModified: [String]
    var decisions: [String]
    var successes: [String]
    var failures: [String]
    var incomplete: [String]
    var verification: [String]
    var outputs: [TaskOutput]
    var nextSteps: [String]
    var needsUserInput: Bool
    /// Where the engine overrode the AI's own claim, and why.
    var engineNotes: [String]
    var generatedAt: Date
    var reportPath: String?

    func markdown(title: String, display: (String) -> String) -> String {
        var md = "# \(title)\n\n"
        md += "**Status:** \(outcome.title)  \n"
        md += "**Finished:** \(generatedAt.formatted(date: .abbreviated, time: .shortened))\n\n"
        for note in engineNotes { md += "> \(note)\n\n" }

        md += "## Task summary\n\n"
        md += "- **You asked:** \(requested)\n"
        md += "- **Bimo understood:** \(understood)\n"
        md += "- **What Bimo did:** \(summary)\n\n"

        md += "## Execution\n\n"
        md += section("Steps completed", stepsCompleted)
        md += section("Apps used", appsUsed.isEmpty ? ["None (file operations only)"] : appsUsed)
        md += section("Websites visited", websites.isEmpty ? ["None"] : websites)
        md += section("Files created", filesCreated.map(display))
        md += section("Files changed or moved", filesModified.map(display))
        md += section("Decisions", decisions)

        md += "## Results\n\n"
        md += section("Succeeded", successes)
        md += section("Failed", failures)
        md += section("Not finished", incomplete)
        md += section("Checks", verification)

        md += "## Output\n\n"
        if outputs.isEmpty {
            md += "No files were produced.\n\n"
        } else {
            for output in outputs {
                md += "- \(output.verified ? "✅" : "⚠️") `\(display(output.path))` — \(output.verification)\n"
            }
            md += "\n"
        }

        md += "## Next steps\n\n"
        md += nextSteps.isEmpty ? "Nothing else is needed.\n" : nextSteps.map { "- \($0)" }.joined(separator: "\n") + "\n"
        if needsUserInput { md += "\n**Bimo needs your input to continue.**\n" }
        return Redactor.redact(md)
    }

    private func section(_ title: String, _ items: [String]) -> String {
        guard !items.isEmpty else { return "" }
        return "**\(title)**\n\n" + items.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
    }
}
