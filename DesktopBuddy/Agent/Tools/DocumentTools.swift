import Foundation

private let blockSchema: JSONValue = [
    "type": "object",
    "properties": [
        "type": Schema.enumeration(["heading", "paragraph", "bullets", "numbered", "table", "quote", "divider"], "Block type."),
        "text": Schema.string("Text for heading, paragraph or quote. **bold** is supported."),
        "level": Schema.integer("Heading level 1-3."),
        "items": Schema.array(["type": "string"], "List items for bullets/numbered."),
        "columns": Schema.array(["type": "string"], "Table header cells."),
        "rows": Schema.array(["type": "array", "items": ["type": "string"]], "Table rows (lists of cell text)."),
    ],
    "required": ["type"],
]

/// Turns the AI's JSON into DocContent, rejecting malformed blocks with a useful message.
func parseDocContent(_ input: ToolInput) throws -> DocContent {
    let title = try input.string("title")
    var blocks: [DocContent.Block] = []
    for (index, raw) in try input.array("blocks").enumerated() {
        guard let kindText = raw["type"]?.stringValue, let kind = DocContent.Block.Kind(rawValue: kindText) else {
            throw ToolError.invalidInput("block \(index + 1) has an unknown type \"\(raw["type"]?.stringValue ?? "")\". "
                + "Use one of: heading, paragraph, bullets, numbered, table, quote, divider.")
        }
        var block = DocContent.Block(kind: kind)
        block.text = raw["text"]?.stringValue ?? ""
        block.level = raw["level"]?.intValue ?? 1
        block.items = (raw["items"]?.arrayValue ?? []).map(CreateSpreadsheetTool.cellText).filter { !$0.isEmpty }
        block.columns = (raw["columns"]?.arrayValue ?? []).map(CreateSpreadsheetTool.cellText)
        block.rows = try (raw["rows"]?.arrayValue ?? []).enumerated().map { r, row in
            guard let cells = row.arrayValue else {
                throw ToolError.invalidInput("block \(index + 1) (table): row \(r + 1) is not a list. 'rows' must be a list of rows, each a list of cells, e.g. [[\"a\", \"1\"], [\"b\", \"2\"]]. Nothing was saved.")
            }
            return cells.map(CreateSpreadsheetTool.cellText)
        }
        switch kind {
        case .heading, .paragraph, .quote:
            guard !block.text.isEmpty else { throw ToolError.invalidInput("block \(index + 1) (\(kindText)) needs 'text'") }
        case .bullets, .numbered:
            guard !block.items.isEmpty else { throw ToolError.invalidInput("block \(index + 1) (\(kindText)) needs 'items'") }
        case .table:
            guard !block.rows.isEmpty || !block.columns.isEmpty else { throw ToolError.invalidInput("block \(index + 1) (table) needs 'rows'") }
        case .divider: break
        }
        if kind == .paragraph, let split = splitPipeTable(block.text) { blocks += split } else { blocks.append(block) }
    }
    return DocContent(title: title, subtitle: input.optionalString("subtitle"), blocks: blocks)
}

/// Small models often write a Markdown table ("| a | b |") inside a paragraph. Turn it into a real table block,
/// keeping any text before and after it as paragraphs. `nil` when the text has no such table.
func splitPipeTable(_ text: String) -> [DocContent.Block]? {
    let lines = text.components(separatedBy: .newlines)
    func isRow(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("|") && t.hasSuffix("|") && t.count > 2
    }
    func isRule(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return isRow(t) && t.allSatisfy { "|-: ".contains($0) }
    }
    func cells(_ line: String) -> [String] {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.dropFirst().dropLast().components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }
    guard let start = lines.firstIndex(where: isRow) else { return nil }
    var end = start
    while end + 1 < lines.count, isRow(lines[end + 1]) { end += 1 }
    let tableLines = Array(lines[start...end])
    guard tableLines.count >= 2, tableLines.contains(where: isRule) else { return nil }
    var table = DocContent.Block(kind: .table)
    let dataLines = tableLines.filter { !isRule($0) }
    guard let header = dataLines.first else { return nil }
    table.columns = cells(header)
    table.rows = dataLines.dropFirst().map(cells)
    var out: [DocContent.Block] = []
    let before = lines[..<start].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    let after = lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    if !before.isEmpty { var b = DocContent.Block(kind: .paragraph); b.text = before; out.append(b) }
    out.append(table)
    if !after.isEmpty {
        if let more = splitPipeTable(after) { out += more } else { var b = DocContent.Block(kind: .paragraph); b.text = after; out.append(b) }
    }
    return out
}

/// Web addresses cited in a document that this task never opened. Only checked once the task has used the web.
func unopenedSources(in doc: DocContent, visited: [String]) -> [String] {
    guard !visited.isEmpty else { return [] }
    func key(_ address: String) -> String {
        var a = address.lowercased()
        if let hash = a.firstIndex(of: "#") { a = String(a[..<hash]) }
        for prefix in ["https://", "http://"] where a.hasPrefix(prefix) { a.removeFirst(prefix.count) }
        if a.hasPrefix("www.") { a.removeFirst(4) }
        while a.hasSuffix("/") { a.removeLast() }
        return a.removingPercentEncoding ?? a
    }
    let seen = Set(visited.map(key))
    guard let regex = try? NSRegularExpression(pattern: #"https?://[^\s<>()\[\]"'|]+"#) else { return [] }
    var out: [String] = []
    for text in doc.allText {
        let ns = text as NSString
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var address = ns.substring(with: match.range)
            while let last = address.last, ".,;:".contains(last) { address.removeLast() }
            if !seen.contains(key(address)), !out.contains(address) { out.append(address) }
        }
    }
    return out
}

/// Picks the output URL and makes sure the extension matches the format.
private func documentURL(_ input: ToolInput, _ context: ToolContext, format: String) throws -> URL {
    var url = try context.resolve(try input.string("path"))
    if url.pathExtension.lowercased() != format { url = url.deletingPathExtension().appendingPathExtension(format) }
    try context.paths.check(url)
    try context.checkWrite(url)
    return url
}

private func checkOverwrite(_ url: URL, _ input: ToolInput, _ context: ToolContext) throws -> Bool {
    let exists = FileManager.default.fileExists(atPath: url.path)
    // Earlier attempts of this same task live in its own output folder; replacing those is not overwriting the user's files.
    let ownDraft = PathPolicy.isInside(PathPolicy.canonical(url), folder: PathPolicy.canonical(context.outputFolder))
    if exists && !ownDraft && !input.bool("overwrite", default: false) {
        throw ToolError.failed("\(context.display(url)) already exists. Use a different file name, or set overwrite to true if replacing it is intended.")
    }
    return exists
}

struct CreateDocumentTool: AgentTool {
    let name = "create_document"
    let description = """
    Create a formatted document: Word (docx), PDF, Markdown (md) or web page (html), from a title and a list of \
    blocks (headings, paragraphs, bullet lists, tables, quotes). The file is opened and read back to check it. \
    Relative paths go into this task's output folder.
    """
    var schema: JSONValue {
        Schema.object([
            "path": Schema.string("Where to save, e.g. 'Report.docx' or '~/Documents/Report.pdf'."),
            "format": Schema.enumeration(["docx", "pdf", "md", "html"], "File format."),
            "title": Schema.string("Document title."),
            "subtitle": Schema.string("Optional line under the title (date, author, scope)."),
            "blocks": Schema.array(blockSchema, "Document content, in order."),
            "overwrite": Schema.boolean("Replace an existing file. Default false."),
        ], required: ["path", "format", "title", "blocks"])
    }
    var isMutating: Bool { true }
    func summary(_ input: ToolInput, _ context: ToolContext) -> String {
        "Create \((input.optionalString("format") ?? "").uppercased()) “\(input.optionalString("title") ?? "document")”"
    }
    func permissions(_ input: ToolInput, _ context: ToolContext) throws -> [PermissionRequest] {
        let url = try documentURL(input, context, format: try input.string("format").lowercased())
        return [PermissionRequest(category: .fileWrite, scope: nearestExistingFolder(url).path, action: "Create \(context.display(url))")]
    }
    func alreadyDone(_ input: ToolInput, _ context: ToolContext) -> Bool? {
        guard let format = input.optionalString("format")?.lowercased(), let url = try? documentURL(input, context, format: format),
              let doc = try? parseDocContent(input) else { return nil }
        return DocumentReader.check(document: url, expecting: doc).ok
    }
    func run(_ input: ToolInput, _ context: ToolContext) async throws -> ToolResult {
        let format = try input.string("format").lowercased()
        guard ["docx", "pdf", "md", "html"].contains(format) else { throw ToolError.invalidInput("format must be docx, pdf, md or html") }
        let doc = try parseDocContent(input)
        let url = try documentURL(input, context, format: format)
        let existed = try checkOverwrite(url, input, context)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        switch format {
        case "docx": try DocxWriter.make(doc).write(to: url, options: .atomic)
        case "pdf":
            if existed { try FileManager.default.removeItem(at: url) }
            try RichDocumentWriter.writePDF(doc, to: url)
        case "md": try Data(RichDocumentWriter.markdown(doc).utf8).write(to: url, options: .atomic)
        default: try Data(RichDocumentWriter.html(doc).utf8).write(to: url, options: .atomic)
        }
        var check = DocumentReader.check(document: url, expecting: doc)
        let unopened = unopenedSources(in: doc, visited: context.visitedPages)
        if check.ok, !unopened.isEmpty {
            check = FileCheck(ok: false, note: "it cites \(unopened.count) web address(es) that were never opened in this task ("
                + unopened.prefix(3).joined(separator: ", ")
                + "). Search snippets are not verified facts: open each source with open_page, confirm the facts, then create "
                + "the document again (same file name), or leave out what you could not confirm")
        }
        let output = TaskOutput(path: url.path, kind: .forFile(url), verified: check.ok, verification: check.note, createdAt: .now)
        guard check.ok else {
            return ToolResult(forModel: "Wrote \(context.display(url)) but the check FAILED: \(check.note)", isError: true,
                              outputs: [output], verification: check.note)
        }
        return ToolResult(forModel: "Created \(context.display(url)). Check passed: \(check.note)", outputs: [output],
                          modifiedPaths: existed ? [url.path] : [], verification: check.note)
    }
}

struct CreateSpreadsheetTool: AgentTool {
    let name = "create_spreadsheet"
    let description = """
    Create an Excel workbook (xlsx, one or more sheets, bold frozen header row) or a CSV file (first sheet only). \
    Numbers are stored as numbers. The file is read back to check every sheet's row count.
    """
    var schema: JSONValue {
        let sheet = Schema.object([
            "name": Schema.string("Sheet name (max 31 characters)."),
            "columns": Schema.array(["type": "string"], "Header row."),
            "rows": Schema.array(["type": "array", "items": ["type": "string"]], "Data rows; cell values as text."),
        ], required: ["name", "columns", "rows"])
        return Schema.object([
            "path": Schema.string("Where to save, e.g. 'Invoices.xlsx'."),
            "format": Schema.enumeration(["xlsx", "csv"], "File format."),
            "sheets": Schema.array(sheet, "Sheets in order."),
            "overwrite": Schema.boolean("Replace an existing file. Default false."),
        ], required: ["path", "format", "sheets"])
    }
    var isMutating: Bool { true }
    func summary(_ input: ToolInput, _ context: ToolContext) -> String {
        "Create spreadsheet \(URL(fileURLWithPath: input.optionalString("path") ?? "").lastPathComponent)"
    }
    func permissions(_ input: ToolInput, _ context: ToolContext) throws -> [PermissionRequest] {
        let url = try documentURL(input, context, format: try input.string("format").lowercased())
        return [PermissionRequest(category: .fileWrite, scope: nearestExistingFolder(url).path, action: "Create \(context.display(url))")]
    }
    private func sheets(_ input: ToolInput) throws -> [SheetContent] {
        let raw = try input.array("sheets")
        guard !raw.isEmpty else { throw ToolError.invalidInput("at least one sheet is needed") }
        return try raw.enumerated().map { index, s in
            let name = s["name"]?.stringValue ?? "Sheet\(index + 1)"
            let columns = (s["columns"]?.arrayValue ?? []).map(Self.cellText)
            guard let rawRows = s["rows"]?.arrayValue else { throw ToolError.invalidInput("sheet “\(name)”: 'rows' must be a list of rows") }
            // Each row must itself be a list. A flat list of values is refused rather than guessed at.
            let rows: [[String]] = try rawRows.enumerated().map { r, row in
                guard let cells = row.arrayValue else {
                    throw ToolError.invalidInput("""
                    sheet “\(name)”: row \(r + 1) is not a list. 'rows' must be a list of rows, each row a list of cells, \
                    e.g. [["a.pdf", "1001"], ["b.pdf", "1002"]]. Nothing was saved; send it again in that shape.
                    """)
                }
                return cells.map(Self.cellText)
            }
            if let blank = rows.firstIndex(where: { $0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }) {
                throw ToolError.invalidInput("sheet “\(name)”: row \(blank + 1) is empty. Nothing was saved; leave out empty rows.")
            }
            return SheetContent(name: name, columns: columns, rows: rows)
        }
    }

    /// Cell values as text; numbers and true/false are kept, not dropped.
    static func cellText(_ value: JSONValue) -> String {
        switch value {
        case .string(let s): s
        case .number(let n): n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)
        case .bool(let b): b ? "true" : "false"
        case .null: ""
        default: value.jsonString
        }
    }
    func alreadyDone(_ input: ToolInput, _ context: ToolContext) -> Bool? {
        guard let format = input.optionalString("format")?.lowercased(), let url = try? documentURL(input, context, format: format),
              var sheets = try? sheets(input) else { return nil }
        if format == "csv" { sheets = Array(sheets.prefix(1)) }
        return DocumentReader.check(spreadsheet: url, expecting: sheets).ok
    }
    func run(_ input: ToolInput, _ context: ToolContext) async throws -> ToolResult {
        let format = try input.string("format").lowercased()
        guard ["xlsx", "csv"].contains(format) else { throw ToolError.invalidInput("format must be xlsx or csv") }
        var sheets = try sheets(input)
        let url = try documentURL(input, context, format: format)
        let existed = try checkOverwrite(url, input, context)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var note = ""
        if format == "csv" {
            if sheets.count > 1 { note = " Only the first sheet was saved (CSV holds one table)." }
            sheets = Array(sheets.prefix(1))
            try SpreadsheetWriter.csv(sheets[0]).write(to: url, options: .atomic)
        } else {
            try SpreadsheetWriter.xlsx(sheets).write(to: url, options: .atomic)
        }
        let check = DocumentReader.check(spreadsheet: url, expecting: sheets)
        let output = TaskOutput(path: url.path, kind: .spreadsheet, verified: check.ok, verification: check.note, createdAt: .now)
        guard check.ok else {
            return ToolResult(forModel: "Wrote \(context.display(url)) but the check FAILED: \(check.note)", isError: true,
                              outputs: [output], verification: check.note)
        }
        return ToolResult(forModel: "Created \(context.display(url)). Check passed: \(check.note)\(note)", outputs: [output],
                          modifiedPaths: existed ? [url.path] : [], verification: check.note)
    }
}
