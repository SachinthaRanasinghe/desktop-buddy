import Foundation

/// Keeps a conversation inside a model's context window. Used for local models with small windows:
/// older tool results (page text, file contents) are shortened first, newest last. The stored
/// conversation is never changed; only the copy sent to the model is.
///
/// Any change to text the model has already read makes a local model read everything again (about 45 seconds on an 8 GB
/// M1, instead of 1). So once something has to go, enough goes at once to leave room for the next steps.
enum ContextFitter {
    static let shortenedNote = " … [older result shortened to fit the model's memory; run the tool again if you need it]"

    /// Rough token count (about 3.2 characters per token for mixed English, JSON and page text).
    static func estimate(_ text: String) -> Int { text.utf8.count * 10 / 32 + 1 }

    static func estimate(_ message: AIMessage) -> Int {
        var n = 8 + estimate(message.text ?? "")
        for call in message.toolCalls { n += 12 + estimate(call.name) + estimate(call.input.jsonString) }
        for result in message.toolResults { n += 8 + estimate(result.content) }
        return n
    }

    static func fit(_ messages: [AIMessage], contextTokens: Int, system: String, tools: [AIToolSpec],
                    reserveForReply: Int = 4096) -> [AIMessage] {
        let fixed = estimate(system) + tools.reduce(0) { $0 + estimate($1.name + $1.description + $1.inputSchema.jsonString) + 10 }
        let budget = Int(Double(contextTokens) * 0.9) - fixed - reserveForReply
        var out = messages
        var total = out.reduce(0) { $0 + estimate($1) }
        guard total > budget else { return out }
        let roomy = budget * 7 / 10

        // Pass 1: shorten tool results, oldest first, keeping the last four messages whole.
        // Pass 2: also the recent ones (but less hard). The first message (the task itself) is never touched.
        for (keepRecent, keepChars, goal) in [(4, 300, roomy), (0, 1200, budget)] {
            let lastIndex = out.count - keepRecent
            guard lastIndex > 1 else { continue }
            for i in 1..<lastIndex where total > goal {
                for j in out[i].toolResults.indices where out[i].toolResults[j].content.count > keepChars + shortenedNote.count {
                    let before = estimate(out[i])
                    out[i].toolResults[j].content = String(out[i].toolResults[j].content.prefix(keepChars)) + shortenedNote
                    total -= before - estimate(out[i])
                }
                if let text = out[i].text, text.count > keepChars * 2 {
                    let before = estimate(out[i])
                    out[i].text = String(text.prefix(keepChars * 2)) + " …"
                    total -= before - estimate(out[i])
                }
            }
        }
        // Pass 3: drop the oldest complete exchanges (an assistant turn and its results) after the first message.
        let goal = total > budget ? roomy : budget
        while total > goal, out.count > 4 {
            let removeEnd = out[1].role == .assistant && out.count > 2 && !out[2].toolResults.isEmpty ? 3 : 2
            total -= out[1..<removeEnd].reduce(0) { $0 + estimate($1) }
            out.removeSubrange(1..<removeEnd)
            if !out[1].toolResults.isEmpty && out[1].role == .user {
                // Never start with results whose calls were removed.
                total -= estimate(out[1])
                out.remove(at: 1)
            }
        }
        return out
    }
}
