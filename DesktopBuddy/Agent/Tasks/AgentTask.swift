import Foundation

enum TaskStatus: String, Codable, Sendable, CaseIterable {
    case queued, running, waitingForPermission, paused, interrupted
    case completed, partial, failed, cancelled

    var isFinished: Bool { [.completed, .partial, .failed, .cancelled].contains(self) }
    var isActive: Bool { self == .running || self == .waitingForPermission }
    var canResume: Bool { self == .paused || self == .interrupted }

    var title: String {
        switch self {
        case .queued: "Queued"
        case .running: "Working"
        case .waitingForPermission: "Waiting for your OK"
        case .paused: "Paused"
        case .interrupted: "Interrupted"
        case .completed: "Completed"
        case .partial: "Partly done"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }

    var symbol: String {
        switch self {
        case .queued: "clock"
        case .running: "gearshape.2"
        case .waitingForPermission: "hand.raised"
        case .paused: "pause.circle"
        case .interrupted: "exclamationmark.arrow.circlepath"
        case .completed: "checkmark.circle.fill"
        case .partial: "circle.lefthalf.filled"
        case .failed: "xmark.octagon.fill"
        case .cancelled: "stop.circle"
        }
    }
}

struct PlanItem: Codable, Equatable, Identifiable, Sendable {
    enum State: String, Codable, Sendable { case pending, active, done, skipped }
    var id = UUID()
    var text: String
    var state: State = .pending
}

/// One tool call, journaled before and after it runs so interrupted work can be checked
/// instead of repeated.
struct TaskStep: Codable, Equatable, Identifiable, Sendable {
    enum State: String, Codable, Sendable {
        case started, succeeded, failed, denied, alreadyDone, notRunInterrupted
        var title: String {
            switch self {
            case .started: "Running"
            case .succeeded: "Done"
            case .failed: "Failed"
            case .denied: "Not allowed"
            case .alreadyDone: "Already done"
            case .notRunInterrupted: "Interrupted"
            }
        }
    }

    var id = UUID()
    var toolCallID: String
    var tool: String
    /// Plain sentence of what the step does ("Move 4 files into Invoices").
    var summary: String
    /// Tool input as JSON (redacted), so the step can be checked or explained later.
    var input: JSONValue
    var mutating: Bool
    var state: State
    var startedAt: Date
    var endedAt: Date?
    /// What the model was told. Kept so a resumed task can answer the model without re-running.
    var resultForModel: String?
    /// What a long step is doing right now ("Writing index.html").
    var activity: String?
    var error: String?
    var verification: String?
}

enum OutputKind: String, Codable, Sendable, CaseIterable {
    case report, document, pdf, spreadsheet, text, code, folder, other

    var title: String {
        switch self {
        case .report: "Reports"
        case .document: "Word documents"
        case .pdf: "PDFs"
        case .spreadsheet: "Spreadsheets"
        case .text: "Text and Markdown"
        case .code: "Code"
        case .folder: "Folders"
        case .other: "Other files"
        }
    }

    var symbol: String {
        switch self {
        case .report: "doc.richtext"
        case .document: "doc.text"
        case .pdf: "doc.fill"
        case .spreadsheet: "tablecells"
        case .text: "text.alignleft"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .folder: "folder"
        case .other: "doc"
        }
    }

    static func forFile(_ url: URL) -> OutputKind {
        if url.hasDirectoryPath { return .folder }
        switch url.pathExtension.lowercased() {
        case "docx", "doc", "rtf", "odt": return .document
        case "pdf": return .pdf
        case "xlsx", "xls", "csv", "tsv", "numbers": return .spreadsheet
        case "md", "txt", "markdown": return .text
        case "swift", "js", "ts", "tsx", "jsx", "py", "html", "css", "json", "java", "go", "rb", "rs", "c", "cpp", "h", "sh":
            return .code
        default: return .other
        }
    }
}

/// A file Bimo produced. `verified` is set only by an actual check of the file on disk.
struct TaskOutput: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var path: String
    var kind: OutputKind
    var verified: Bool
    var verification: String
    var createdAt: Date
}

struct AgentTask: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var request: String
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var status: TaskStatus = .queued
    /// Bimo's own restatement of the request.
    var understanding: String?
    var plan: [PlanItem] = []
    var steps: [TaskStep] = []
    var outputs: [TaskOutput] = []
    /// Files changed in place or moved (not new outputs).
    var modifiedPaths: [String] = []
    var progressNotes: [String] = []
    /// Why the task is paused/interrupted/waiting, in plain words.
    var statusDetail: String?
    var outputFolder: String
    var usage = AIUsage()
    var toolCallCount = 0
    var budget: TaskBudget
    var report: TaskReport?
    var providerName: String?
    /// Web addresses visited (optional so tasks saved before Phase 2 still load).
    var visitedSites: [String]?
    /// Apps operated (optional so tasks saved before Phase 3 still load).
    var usedApps: [String]?
    /// The routine that started this task, and what the AI is told about it (Phase 5).
    var routineID: UUID?
    var scheduleNote: String?
    /// Paused because no AI provider was ready, not by the user.
    var couldNotStart: Bool?
    /// After a connection problem: when Bimo tries again by itself, and how often it has since the last answer.
    var retryAt: Date?
    var retries: Int?

    var lastSuccessfulStep: TaskStep? { steps.last { $0.state == .succeeded || $0.state == .alreadyDone } }

    static func makeTitle(from request: String) -> String {
        let firstLine = request.split(whereSeparator: \.isNewline).first.map(String.init) ?? request
        var text = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["bimo,", "bimo", "hey bimo,", "please"] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let first = text.first { text = first.uppercased() + text.dropFirst() }
        return text.count > 60 ? String(text.prefix(57)).trimmingCharacters(in: .whitespaces) + "…" : text
    }
}
