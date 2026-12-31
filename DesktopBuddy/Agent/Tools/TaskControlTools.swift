import Foundation

/// Records Bimo's understanding of the request and the plan. Called first.
struct SetPlanTool: AgentTool {
    let name = "set_plan"
    let description = """
    Record what you understood the user wants and your step-by-step plan. Call this first, before any other tool, \
    and call it again if the plan changes substantially. Steps are short, plain sentences.
    """
    var schema: JSONValue {
        Schema.object([
            "understanding": Schema.string("One or two sentences restating the goal and any constraints."),
            "steps": Schema.array(["type": "string"], "Ordered plan steps, 2 to 12 items."),
        ], required: ["understanding", "steps"])
    }
    func summary(_ input: ToolInput, _ context: ToolContext) -> String { "Plan the task" }
    func run(_ input: ToolInput, _ context: ToolContext) async throws -> ToolResult {
        let understanding = try input.string("understanding")
        let steps = input.strings("steps")
        guard !steps.isEmpty else { throw ToolError.invalidInput("'steps' needs at least one step") }
        return ToolResult(forModel: "Plan recorded with \(steps.count) steps.",
                          control: .setPlan(understanding: understanding, steps: steps))
    }
}

/// A short progress note for the user. May be shown in Bimo's speech bubble.
struct ReportProgressTool: AgentTool {
    let name = "report_progress"
    let description = """
    Tell the user how the task is going, in one short friendly sentence written as Bimo ("I've sorted 12 of 30 files…"). \
    Use it at real milestones only (not after every step). Mark finished plan steps with their 1-based numbers.
    """
    var schema: JSONValue {
        Schema.object([
            "message": Schema.string("One sentence, under 140 characters."),
            "completed_steps": Schema.array(["type": "integer"], "1-based numbers of plan steps that are now done."),
            "speak": Schema.boolean("Show it in Bimo's speech bubble. Use for milestones the user would care about."),
        ], required: ["message"])
    }
    func summary(_ input: ToolInput, _ context: ToolContext) -> String { "Progress update" }
    func run(_ input: ToolInput, _ context: ToolContext) async throws -> ToolResult {
        let message = try input.string("message")
        let done = (input.raw["completed_steps"]?.arrayValue ?? []).compactMap(\.intValue)
        return ToolResult(forModel: "Noted.", control: .progress(message: String(message.prefix(200)), completedSteps: done,
                                                                  speak: input.bool("speak", default: false)))
    }
}

/// Ends the task with Bimo's account of it. The engine verifies the claims before writing the report.
struct FinishTaskTool: AgentTool {
    let name = "finish_task"
    let description = """
    End the task and hand over your account of it. Call exactly once, as your last action. Be honest: \
    use "completed" only if everything asked for was done and checked; "partial" if some of it was done; "failed" if \
    nothing useful was achieved. List every file you produced, and every file the user asked you to find or give them, in 'outputs': that is how they \
    receive it, also on their iPhone. Bimo will check each one on disk; claims \
    that do not check out downgrade the result.
    """
    var schema: JSONValue {
        Schema.object([
            "outcome": Schema.enumeration(["completed", "partial", "failed"], "How the task went."),
            "summary": Schema.string("Shown to the user as the result. If they asked a question, the answer itself, complete, as short lines. Otherwise what you did and found, in 2 to 5 sentences."),
            "decisions": Schema.array(["type": "string"], "Important choices you made and why."),
            "next_steps": Schema.array(["type": "string"], "What remains, or what the user could do next."),
            "needs_user_input": Schema.boolean("True if you need an answer or a decision from the user."),
            "outputs": Schema.array(["type": "string"], "Absolute or ~/ paths of every file or folder you produced or the user asked to get."),
        ], required: ["outcome", "summary"])
    }
    func summary(_ input: ToolInput, _ context: ToolContext) -> String { "Finish and report" }
    func run(_ input: ToolInput, _ context: ToolContext) async throws -> ToolResult {
        let outcome: TaskStatus = switch input.optionalString("outcome") {
        case "completed": .completed
        case "failed": .failed
        default: .partial
        }
        let claim = FinishClaim(outcome: outcome, summary: try input.string("summary"),
                                decisions: input.strings("decisions"), nextSteps: input.strings("next_steps"),
                                needsUserInput: input.bool("needs_user_input", default: false),
                                outputs: input.strings("outputs"))
        return ToolResult(forModel: "Task finished.", control: .finish(claim))
    }
}
