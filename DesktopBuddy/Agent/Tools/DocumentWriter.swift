import AppKit
import PDFKit

/// Document content in a neutral shape the AI fills in; rendered to DOCX, PDF, Markdown or HTML.
struct DocContent: Equatable {
    struct Block: Equatable {
        enum Kind: String { case heading, paragraph, bullets, numbered, table, quote, divider }
        var kind: Kind
        var text = ""
        var level = 1
        var items: [String] = []
        var columns: [String] = []
        var rows: [[String]] = []
    }
    var title: String
    var subtitle: String?
    var blocks: [Block]

    /// Every piece of text, in order. Used for verification.
    var allText: [String] {
        var out = [title]
        if let subtitle { out.append(subtitle) }
        for block in blocks {
            if !block.text.isEmpty { out.append(block.text) }
            out += block.items + block.columns + block.rows.flatMap { $0 }
        }
        return out.map(DocText.plain).filter { !$0.isEmpty }
    }
}

struct SheetContent: Equatable {
    var name: String
    var columns: [String]
    var rows: [[String]]
}

/// Result of checking a written file on disk.
struct FileCheck: Equatable {
    var ok: Bool
    var note: String
}

/// Text helpers shared by writers and checks.
enum DocText {
    /// Removes the `**bold**` markers the AI may use.
    static func plain(_ text: String) -> String { text.replacingOccurrences(of: "**", with: "") }

    /// Splits `**bold**` markup into (text, isBold) runs.
    static func runs(_ text: String) -> [(String, Bool)] {
        let parts = text.components(separatedBy: "**")
        return parts.enumerated().compactMap { index, part in part.isEmpty ? nil : (part, index % 2 == 1) }
    }

    static func xmlEscape(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t", "\n", "\r": out.unicodeScalars.append(scalar)
            default:
                // XML 1.0 forbids most control characters.
                if scalar.value >= 0x20 && !(0xFFFE...0xFFFF).contains(scalar.value) { out.unicodeScalars.append(scalar) }
            }
        }
        return out
    }

    static func xmlUnescape(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// Lowercased, without spaces, underscores or hyphens (PDF line breaks lose them), with runs of the same
    /// character reduced to one.
    static func squash(_ text: String) -> String {
        var out = ""
        for ch in text.lowercased() where !ch.isWhitespace && !"_-\u{00AD}".contains(ch) && ch != out.last { out.append(ch) }
        return out
    }

    static func normalizeSpace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
}

// MARK: - Word (DOCX)

enum DocxWriter {
    static func make(_ doc: DocContent) -> Data {
        var body = ""
        body += paragraph(doc.title, style: "Title")
        if let subtitle = doc.subtitle, !subtitle.isEmpty { body += paragraph(subtitle, style: "Subtitle") }
        var numbering: [Int] = [] // abstractNum id per w:num (index + 1)
        for block in doc.blocks {
            switch block.kind {
            case .heading: body += paragraph(block.text, style: "Heading\(min(max(block.level, 1), 3))")
            case .paragraph: body += paragraph(block.text, style: nil)
            case .quote: body += paragraph(block.text, style: "Quote")
            case .divider: body += "<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"BFBFBF\"/></w:pBdr></w:pPr></w:p>"
            case .bullets, .numbered:
                numbering.append(block.kind == .bullets ? 0 : 1)
                let numID = numbering.count
                for item in block.items {
                    body += paragraph(item, style: "ListParagraph",
                                      extra: "<w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"\(numID)\"/></w:numPr>")
                }
            case .table: body += table(columns: block.columns, rows: block.rows)
            }
        }
        let document = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>\(body)<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1300" w:right="1300" w:bottom="1300" w:left="1300" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr></w:body></w:document>
        """
        let nums = numbering.enumerated().map { index, abstract in
            "<w:num w:numId=\"\(index + 1)\"><w:abstractNumId w:val=\"\(abstract)\"/>"
                + (abstract == 1 ? "<w:lvlOverride w:ilvl=\"0\"><w:startOverride w:val=\"1\"/></w:lvlOverride>" : "")
                + "</w:num>"
        }.joined()
        let numberingXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:abstractNum w:abstractNumId="0"><w:multiLevelType w:val="singleLevel"/><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="bullet"/><w:lvlText w:val="•"/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="720" w:hanging="360"/></w:pPr></w:lvl></w:abstractNum><w:abstractNum w:abstractNumId="1"><w:multiLevelType w:val="singleLevel"/><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="720" w:hanging="360"/></w:pPr></w:lvl></w:abstractNum>\(nums)</w:numbering>
        """
        let created = ISO8601DateFormatter().string(from: .now)
        let core = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><dc:title>\(DocText.xmlEscape(DocText.plain(doc.title)))</dc:title><dc:creator>Bimo (Desktop Buddy)</dc:creator><dcterms:created xsi:type="dcterms:W3CDTF">\(created)</dcterms:created></cp:coreProperties>
        """
        return ZipArchive.make([
            .init(path: "[Content_Types].xml", data: Data(contentTypes.utf8)),
            .init(path: "_rels/.rels", data: Data(rootRels.utf8)),
            .init(path: "docProps/core.xml", data: Data(core.utf8)),
            .init(path: "word/document.xml", data: Data(document.utf8)),
            .init(path: "word/styles.xml", data: Data(styles.utf8)),
            .init(path: "word/numbering.xml", data: Data(numberingXML.utf8)),
            .init(path: "word/_rels/document.xml.rels", data: Data(documentRels.utf8)),
        ])
    }

    private static func paragraph(_ text: String, style: String?, extra: String = "") -> String {
        let pPr = (style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? "") + extra
        return "<w:p>" + (pPr.isEmpty ? "" : "<w:pPr>\(pPr)</w:pPr>") + runs(text) + "</w:p>"
    }

    private static func runs(_ text: String, forceBold: Bool = false) -> String {
        DocText.runs(text).map { part, bold in
            let lines = part.components(separatedBy: "\n")
            let content = lines.map { "<w:t xml:space=\"preserve\">\(DocText.xmlEscape($0))</w:t>" }.joined(separator: "<w:br/>")
            return "<w:r>" + (bold || forceBold ? "<w:rPr><w:b/></w:rPr>" : "") + content + "</w:r>"
        }.joined()
    }

    private static func table(columns: [String], rows: [[String]]) -> String {
        let width = max(columns.count, rows.map(\.count).max() ?? 0)
        guard width > 0 else { return "" }
        let cellWidth = 9300 / width
        func cell(_ text: String, header: Bool) -> String {
            "<w:tc><w:tcPr><w:tcW w:w=\"\(cellWidth)\" w:type=\"dxa\"/>"
                + (header ? "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"EAE6F7\"/>" : "")
                + "</w:tcPr><w:p><w:pPr><w:spacing w:after=\"0\"/></w:pPr>\(runs(text, forceBold: header))</w:p></w:tc>"
        }
        func row(_ cells: [String], header: Bool) -> String {
            let padded = cells + Array(repeating: "", count: max(0, width - cells.count))
            return "<w:tr>" + (header ? "<w:trPr><w:tblHeader/></w:trPr>" : "")
                + padded.prefix(width).map { cell($0, header: header) }.joined() + "</w:tr>"
        }
        // Borders are set on the table itself (not only through the style) so every reader draws them.
        let border = "w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"BFBFBF\""
        var xml = "<w:tbl><w:tblPr><w:tblStyle w:val=\"TableGrid\"/><w:tblW w:w=\"5000\" w:type=\"pct\"/><w:tblBorders>"
            + ["top", "left", "bottom", "right", "insideH", "insideV"].map { "<w:\($0) \(border)/>" }.joined()
            + "</w:tblBorders><w:tblLayout w:type=\"fixed\"/><w:tblCellMar><w:top w:w=\"60\" w:type=\"dxa\"/><w:left w:w=\"100\" w:type=\"dxa\"/><w:bottom w:w=\"60\" w:type=\"dxa\"/><w:right w:w=\"100\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr><w:tblGrid>"
        xml += String(repeating: "<w:gridCol w:w=\"\(cellWidth)\"/>", count: width) + "</w:tblGrid>"
        if !columns.isEmpty { xml += row(columns, header: true) }
        for r in rows { xml += row(r, header: false) }
        xml += "</w:tbl><w:p/>"
        return xml
    }

    private static let contentTypes = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/><Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/><Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/></Types>
    """
    private static let rootRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/></Relationships>
    """
    private static let documentRels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/></Relationships>
    """
    private static let styles = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="Calibri" w:cs="Calibri"/><w:sz w:val="22"/><w:szCs w:val="22"/><w:lang w:val="en-US"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="140" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style><w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:spacing w:after="120"/></w:pPr><w:rPr><w:b/><w:color w:val="3B2F6B"/><w:sz w:val="48"/><w:szCs w:val="48"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Subtitle"><w:name w:val="Subtitle"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:spacing w:after="280"/></w:pPr><w:rPr><w:color w:val="6B6B6B"/><w:sz w:val="26"/><w:szCs w:val="26"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:before="320" w:after="120"/><w:outlineLvl w:val="0"/></w:pPr><w:rPr><w:b/><w:color w:val="3B2F6B"/><w:sz w:val="32"/><w:szCs w:val="32"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:before="240" w:after="80"/><w:outlineLvl w:val="1"/></w:pPr><w:rPr><w:b/><w:color w:val="4A3D80"/><w:sz w:val="27"/><w:szCs w:val="27"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading3"><w:name w:val="heading 3"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:before="200" w:after="60"/><w:outlineLvl w:val="2"/></w:pPr><w:rPr><w:b/><w:sz w:val="24"/><w:szCs w:val="24"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/><w:basedOn w:val="Normal"/><w:qFormat/><w:pPr><w:spacing w:after="60"/><w:ind w:left="720"/></w:pPr></w:style><w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/><w:qFormat/><w:pPr><w:ind w:left="567" w:right="567"/></w:pPr><w:rPr><w:i/><w:color w:val="595959"/></w:rPr></w:style><w:style w:type="table" w:styleId="TableGrid"><w:name w:val="Table Grid"/><w:tblPr><w:tblBorders><w:top w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/><w:left w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/><w:bottom w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/><w:right w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/><w:insideH w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/><w:insideV w:val="single" w:sz="4" w:space="0" w:color="BFBFBF"/></w:tblBorders><w:tblCellMar><w:top w:w="60" w:type="dxa"/><w:left w:w="100" w:type="dxa"/><w:bottom w:w="60" w:type="dxa"/><w:right w:w="100" w:type="dxa"/></w:tblCellMar></w:tblPr></w:style></w:styles>
    """
}

// MARK: - Excel (XLSX) and CSV

enum SpreadsheetWriter {
    static func xlsx(_ sheets: [SheetContent]) -> Data {
        let names = uniqueSheetNames(sheets.map(\.name))
        var entries: [ZipArchive.Entry] = []
        var sheetRefs = "", rels = "", overrides = ""
        for (index, sheet) in sheets.enumerated() {
            let n = index + 1
            sheetRefs += "<sheet name=\"\(DocText.xmlEscape(names[index]))\" sheetId=\"\(n)\" r:id=\"rId\(n)\"/>"
            rels += "<Relationship Id=\"rId\(n)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\(n).xml\"/>"
            overrides += "<Override PartName=\"/xl/worksheets/sheet\(n).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
            entries.append(.init(path: "xl/worksheets/sheet\(n).xml", data: Data(sheetXML(sheet).utf8)))
        }
        rels += "<Relationship Id=\"rId\(sheets.count + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>"
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>\(overrides)</Types>
        """
        let workbook = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>\(sheetRefs)</sheets></workbook>
        """
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """
        let styles = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts><fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FFEAE6F7"/><bgColor indexed="64"/></patternFill></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
        """
        let workbookRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(rels)</Relationships>
        """
        return ZipArchive.make([
            .init(path: "[Content_Types].xml", data: Data(contentTypes.utf8)),
            .init(path: "_rels/.rels", data: Data(rootRels.utf8)),
            .init(path: "xl/workbook.xml", data: Data(workbook.utf8)),
            .init(path: "xl/_rels/workbook.xml.rels", data: Data(workbookRels.utf8)),
            .init(path: "xl/styles.xml", data: Data(styles.utf8)),
        ] + entries)
    }

    private static func sheetXML(_ sheet: SheetContent) -> String {
        var rows = ""
        var r = 1
        let width = max(sheet.columns.count, sheet.rows.map(\.count).max() ?? 0)
        if !sheet.columns.isEmpty {
            rows += row(sheet.columns, index: r, header: true)
            r += 1
        }
        for values in sheet.rows {
            rows += row(values, index: r, header: false)
            r += 1
        }
        var cols = ""
        if width > 0 {
            cols = "<cols>" + (0..<width).map { c -> String in
                let longest = ([sheet.columns[safe: c] ?? ""] + sheet.rows.map { $0[safe: c] ?? "" }).map(\.count).max() ?? 8
                return "<col min=\"\(c + 1)\" max=\"\(c + 1)\" width=\"\(min(max(longest + 2, 8), 60))\" customWidth=\"1\"/>"
            }.joined() + "</cols>"
        }
        let pane = sheet.columns.isEmpty ? "" :
            "<sheetViews><sheetView workbookViewId=\"0\"><pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/></sheetView></sheetViews>"
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">\(pane)\(cols)<sheetData>\(rows)</sheetData></worksheet>
        """
    }

    private static func row(_ values: [String], index: Int, header: Bool) -> String {
        let cells = values.enumerated().map { c, value -> String in
            let ref = "\(columnName(c))\(index)"
            if !header, isNumber(value) { return "<c r=\"\(ref)\"><v>\(value.trimmingCharacters(in: .whitespaces))</v></c>" }
            return "<c r=\"\(ref)\" t=\"inlineStr\"\(header ? " s=\"1\"" : "")><is><t xml:space=\"preserve\">\(DocText.xmlEscape(value))</t></is></c>"
        }.joined()
        return "<row r=\"\(index)\">\(cells)</row>"
    }

    static func isNumber(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.count <= 15, Double(t) != nil else { return false }
        // Keep leading zeros (IDs, phone numbers) as text.
        if t.count > 1, t.hasPrefix("0"), !t.hasPrefix("0.") { return false }
        return t.allSatisfy { $0.isNumber || $0 == "." || $0 == "-" }
    }

    static func columnName(_ index: Int) -> String {
        var n = index + 1, name = ""
        while n > 0 {
            let r = (n - 1) % 26
            name = String(UnicodeScalar(65 + r)!) + name
            n = (n - 1) / 26
        }
        return name
    }

    static func uniqueSheetNames(_ names: [String]) -> [String] {
        var used = Set<String>()
        return names.enumerated().map { index, raw in
            var name = String(raw.filter { !"[]:*?/\\".contains($0) }.prefix(31)).trimmingCharacters(in: .whitespaces)
            if name.isEmpty { name = "Sheet\(index + 1)" }
            var candidate = name, n = 2
            while used.contains(candidate.lowercased()) { candidate = String(name.prefix(28)) + " \(n)"; n += 1 }
            used.insert(candidate.lowercased())
            return candidate
        }
    }

    static func csv(_ sheet: SheetContent) -> Data {
        func field(_ s: String) -> String {
            s.contains(where: { ",\"\n\r".contains($0) }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
        }
        var lines: [String] = []
        if !sheet.columns.isEmpty { lines.append(sheet.columns.map(field).joined(separator: ",")) }
        lines += sheet.rows.map { $0.map(field).joined(separator: ",") }
        // A byte-order mark makes Excel read UTF-8 correctly.
        return Data([0xEF, 0xBB, 0xBF]) + Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    /// Parses CSV text into records (handles quotes and embedded newlines).
    static func parseCSV(_ text: String) -> [[String]] {
        var records: [[String]] = [], record: [String] = [], field = ""
        var inQuotes = false
        var chars = Array(text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text)
        chars.append("\n")
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" { field.append("\""); i += 1 } else { inQuotes = false }
                } else { field.append(ch) }
            } else if ch == "\"" {
                inQuotes = true
            } else if ch == "," {
                record.append(field); field = ""
            } else if ch == "\n" || ch == "\r\n" || ch == "\r" {
                record.append(field); field = ""
                if !(record.count == 1 && record[0].isEmpty) { records.append(record) }
                record = []
            } else {
                field.append(ch)
            }
            i += 1
        }
        return records
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

// MARK: - PDF, Markdown, HTML

enum RichDocumentWriter {
    /// Lays the document out on A4 pages with AppKit's text system and saves a PDF.
    static func writePDF(_ doc: DocContent, to url: URL) throws {
        let pageSize = NSSize(width: 595, height: 842)
        let margin: CGFloat = 56
        let text = attributed(doc, contentWidth: pageSize.width - margin * 2)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: pageSize.width - margin * 2, height: 100))
        view.textContainerInset = .zero
        view.textStorage?.setAttributedString(text)
        view.isVerticallyResizable = true
        view.sizeToFit()
        if let container = view.textContainer { view.layoutManager?.ensureLayout(for: container) }
        let used = view.layoutManager.flatMap { m in view.textContainer.map { m.usedRect(for: $0) } } ?? .zero
        view.setFrameSize(NSSize(width: view.frame.width, height: max(used.height + 20, 100)))

        let info = NSPrintInfo()
        info.paperSize = pageSize
        info.topMargin = margin; info.bottomMargin = margin; info.leftMargin = margin; info.rightMargin = margin
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        guard operation.run() else { throw ToolError.failed("PDF rendering did not finish") }
    }

    static func attributed(_ doc: DocContent, contentWidth: CGFloat) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let ink = NSColor(calibratedRed: 0.13, green: 0.12, blue: 0.16, alpha: 1)
        let accent = NSColor(calibratedRed: 0.23, green: 0.18, blue: 0.42, alpha: 1)

        func style(spacingBefore: CGFloat = 0, after: CGFloat = 6, indent: CGFloat = 0, head: CGFloat? = nil) -> NSMutableParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.paragraphSpacingBefore = spacingBefore
            p.paragraphSpacing = after
            p.firstLineHeadIndent = indent
            p.headIndent = head ?? indent
            p.lineHeightMultiple = 1.15
            if let head { p.tabStops = [NSTextTab(textAlignment: .left, location: head)] }
            return p
        }
        func add(_ text: String, font: NSFont, color: NSColor = ink, paragraph: NSParagraphStyle) {
            for (part, bold) in DocText.runs(text) {
                let f = bold ? NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) : font
                out.append(NSAttributedString(string: part, attributes: [.font: f, .foregroundColor: color, .paragraphStyle: paragraph]))
            }
            out.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: paragraph]))
        }

        add(doc.title, font: .systemFont(ofSize: 24, weight: .bold), color: accent, paragraph: style(after: 4))
        if let subtitle = doc.subtitle, !subtitle.isEmpty {
            add(subtitle, font: .systemFont(ofSize: 13), color: .darkGray, paragraph: style(after: 14))
        }
        let body = NSFont.systemFont(ofSize: 11)
        for block in doc.blocks {
            switch block.kind {
            case .heading:
                let size: CGFloat = block.level <= 1 ? 16 : block.level == 2 ? 13.5 : 12
                add(block.text, font: .systemFont(ofSize: size, weight: .semibold), color: accent,
                    paragraph: style(spacingBefore: block.level <= 1 ? 14 : 10, after: 5))
            case .paragraph: add(block.text, font: body, paragraph: style(after: 7))
            case .quote: add(block.text, font: NSFontManager.shared.convert(body, toHaveTrait: .italicFontMask),
                             color: .darkGray, paragraph: style(after: 8, indent: 20))
            case .divider: add("—", font: body, color: .lightGray, paragraph: style(after: 6))
            case .bullets, .numbered:
                for (i, item) in block.items.enumerated() {
                    let marker = block.kind == .bullets ? "•" : "\(i + 1)."
                    add("\(marker)\t\(item)", font: body, paragraph: style(after: 3, indent: 6, head: 22))
                }
                out.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 4)]))
            case .table:
                out.append(table(columns: block.columns, rows: block.rows, font: NSFont.systemFont(ofSize: 9.5), ink: ink))
            }
        }
        return out
    }

    private static func table(columns: [String], rows: [[String]], font: NSFont, ink: NSColor) -> NSAttributedString {
        let width = max(columns.count, rows.map(\.count).max() ?? 0)
        guard width > 0 else { return NSAttributedString() }
        let out = NSMutableAttributedString()
        let table = NSTextTable()
        table.numberOfColumns = width
        table.layoutAlgorithm = .automaticLayoutAlgorithm
        table.collapsesBorders = true
        table.setContentWidth(100, type: .percentageValueType)
        let all: [([String], Bool)] = (columns.isEmpty ? [] : [(columns, true)]) + rows.map { ($0, false) }
        for (r, (values, header)) in all.enumerated() {
            for c in 0..<width {
                let block = NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                block.setWidth(0.5, type: .absoluteValueType, for: .border)
                block.setBorderColor(.lightGray)
                block.setWidth(4, type: .absoluteValueType, for: .padding)
                if header { block.backgroundColor = NSColor(calibratedRed: 0.92, green: 0.9, blue: 0.97, alpha: 1) }
                let p = NSMutableParagraphStyle()
                p.textBlocks = [block]
                let f = header ? NSFont.systemFont(ofSize: font.pointSize, weight: .semibold) : font
                let text = DocText.plain(values[safe: c] ?? "")
                out.append(NSAttributedString(string: text + "\n", attributes: [.font: f, .foregroundColor: ink, .paragraphStyle: p]))
            }
        }
        out.append(NSAttributedString(string: "\n", attributes: [.font: font]))
        return out
    }

    static func markdown(_ doc: DocContent) -> String {
        var md = "# \(doc.title)\n\n"
        if let subtitle = doc.subtitle, !subtitle.isEmpty { md += "_\(subtitle)_\n\n" }
        for block in doc.blocks {
            switch block.kind {
            case .heading: md += String(repeating: "#", count: min(max(block.level, 1), 3) + 1) + " \(block.text)\n\n"
            case .paragraph: md += "\(block.text)\n\n"
            case .quote: md += block.text.split(separator: "\n").map { "> \($0)" }.joined(separator: "\n") + "\n\n"
            case .divider: md += "---\n\n"
            case .bullets: md += block.items.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
            case .numbered: md += block.items.enumerated().map { "\($0 + 1). \($1)" }.joined(separator: "\n") + "\n\n"
            case .table:
                let width = max(block.columns.count, block.rows.map(\.count).max() ?? 0)
                guard width > 0 else { continue }
                func line(_ cells: [String]) -> String {
                    "| " + (0..<width).map { (cells[safe: $0] ?? "").replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }.joined(separator: " | ") + " |"
                }
                md += line(block.columns.isEmpty ? Array(repeating: "", count: width) : block.columns) + "\n"
                md += "|" + String(repeating: " --- |", count: width) + "\n"
                md += block.rows.map(line).joined(separator: "\n") + "\n\n"
            }
        }
        return md
    }

    static func html(_ doc: DocContent) -> String {
        func inline(_ s: String) -> String {
            DocText.runs(s).map { $1 ? "<strong>\(DocText.xmlEscape($0))</strong>" : DocText.xmlEscape($0) }.joined()
                .replacingOccurrences(of: "\n", with: "<br>")
        }
        var body = "<h1>\(inline(doc.title))</h1>\n"
        if let subtitle = doc.subtitle, !subtitle.isEmpty { body += "<p class=\"subtitle\">\(inline(subtitle))</p>\n" }
        for block in doc.blocks {
            switch block.kind {
            case .heading: let h = min(max(block.level, 1), 3) + 1; body += "<h\(h)>\(inline(block.text))</h\(h)>\n"
            case .paragraph: body += "<p>\(inline(block.text))</p>\n"
            case .quote: body += "<blockquote>\(inline(block.text))</blockquote>\n"
            case .divider: body += "<hr>\n"
            case .bullets: body += "<ul>" + block.items.map { "<li>\(inline($0))</li>" }.joined() + "</ul>\n"
            case .numbered: body += "<ol>" + block.items.map { "<li>\(inline($0))</li>" }.joined() + "</ol>\n"
            case .table:
                body += "<table>"
                if !block.columns.isEmpty { body += "<thead><tr>" + block.columns.map { "<th>\(inline($0))</th>" }.joined() + "</tr></thead>" }
                body += "<tbody>" + block.rows.map { "<tr>" + $0.map { "<td>\(inline($0))</td>" }.joined() + "</tr>" }.joined() + "</tbody></table>\n"
            }
        }
        return """
        <!DOCTYPE html>
        <html lang="en"><head><meta charset="utf-8"><title>\(DocText.xmlEscape(DocText.plain(doc.title)))</title>
        <style>body{font:15px/1.55 -apple-system,system-ui,sans-serif;max-width:820px;margin:40px auto;padding:0 24px;color:#211f29}h1{color:#3b2f6b;margin-bottom:4px}h2,h3,h4{color:#4a3d80}.subtitle{color:#666;margin-top:0}table{border-collapse:collapse;width:100%;margin:12px 0;font-size:13px}th,td{border:1px solid #ccc;padding:6px 8px;text-align:left;vertical-align:top}th{background:#eae6f7}blockquote{color:#555;font-style:italic;border-left:3px solid #ccc;margin-left:0;padding-left:14px}</style>
        </head><body>
        \(body)</body></html>
        """
    }
}

// MARK: - Reading and checking

enum DocumentReader {
    /// Plain text of a document, or nil when the format cannot be read.
    static func text(of url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        // Larger files would not fit in the AI's view anyway, and could use up the Mac's memory.
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int ?? 0
        guard size <= maxFileSize else { return nil }
        switch ext {
        case "pdf":
            return PDFDocument(url: url)?.string
        case "docx":
            if let data = try? Data(contentsOf: url), let entries = try? ZipArchive.read(data),
               let xml = entries.first(where: { $0.path == "word/document.xml" }) {
                return docxText(String(decoding: xml.data, as: UTF8.self))
            }
            return attributedText(url, .officeOpenXML)
        case "xlsx":
            guard let data = try? Data(contentsOf: url), let entries = try? ZipArchive.read(data) else { return nil }
            return xlsxText(entries)
        case "doc": return attributedText(url, .docFormat)
        case "rtf": return attributedText(url, .rtf)
        case "rtfd": return attributedText(url, .rtfd)
        case "odt": return attributedText(url, .openDocument)
        case "html", "htm": return plainText(url).map(htmlText)
        case "webarchive": return nil
        default:
            return plainText(url)
        }
    }

    static let maxFileSize = 100 * 1_048_576

    private static func plainText(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if data.prefix(8000).contains(0) { return nil } // binary
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    /// The format is fixed: left to guess, macOS would treat a disguised web page as one and load things from the internet.
    private static func attributedText(_ url: URL, _ type: NSAttributedString.DocumentType) -> String? {
        (try? NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil))?.string
    }

    /// The text of a web page file, without loading anything it links to (macOS's own HTML reader fetches images).
    static func htmlText(_ html: String) -> String {
        var s = html
        for (pattern, with) in [("(?is)<!--.*?-->", " "), ("(?is)<(script|style|head|noscript|template)\\b.*?</\\1\\s*>", " "), ("\\s+", " "),
                                ("(?i)<br\\s*/?>|</(p|div|h[1-6]|li|tr|section|article|ul|ol|table|blockquote|pre)\\s*>", "\n"), ("(?i)</t[dh]\\s*>", "\t"), ("<[^>]*>", "")] {
            s = s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        for (entity, char) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&")] {
            s = s.replacingOccurrences(of: entity, with: char)
        }
        return s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    static func docxText(_ xml: String) -> String {
        var s = xml.replacingOccurrences(of: "</w:p>", with: "\n").replacingOccurrences(of: "<w:tab/>", with: "\t")
            .replacingOccurrences(of: "<w:br/>", with: "\n").replacingOccurrences(of: "</w:tc>", with: "\t")
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return DocText.xmlUnescape(s)
    }

    static func xlsxText(_ entries: [ZipArchive.Entry]) -> String {
        var shared: [String] = []
        if let ss = entries.first(where: { $0.path == "xl/sharedStrings.xml" }) {
            let xml = String(decoding: ss.data, as: UTF8.self)
            shared = xml.components(separatedBy: "<si>").dropFirst().map {
                DocText.xmlUnescape($0.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
            }
        }
        let sheets = entries.filter { $0.path.hasPrefix("xl/worksheets/sheet") }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        var out: [String] = []
        for sheet in sheets {
            out.append("## \(sheet.path.split(separator: "/").last ?? "")")
            let xml = String(decoding: sheet.data, as: UTF8.self)
            for row in xml.components(separatedBy: "<row").dropFirst() {
                var cells: [String] = []
                for cell in row.components(separatedBy: "<c ").dropFirst() {
                    let isShared = cell.contains("t=\"s\"")
                    let value: String
                    if let tRange = cell.range(of: "<t[^>]*>([\\s\\S]*?)</t>", options: .regularExpression) {
                        value = String(cell[tRange]).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                    } else if let vRange = cell.range(of: "<v>([\\s\\S]*?)</v>", options: .regularExpression) {
                        let raw = String(cell[vRange]).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                        value = isShared ? (Int(raw).flatMap { shared[safe: $0] } ?? raw) : raw
                    } else { value = "" }
                    cells.append(DocText.xmlUnescape(value))
                }
                out.append(cells.joined(separator: "\t"))
            }
        }
        return out.joined(separator: "\n")
    }

    // MARK: Checks

    /// Checks a written document: it opens, and its text contains what was written.
    static func check(document url: URL, expecting doc: DocContent) -> FileCheck {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int, size > 0 else { return FileCheck(ok: false, note: "The file is missing or empty.") }
        let ext = url.pathExtension.lowercased()
        var extra = ""
        if ext == "pdf" {
            guard let pdf = PDFDocument(url: url), pdf.pageCount > 0 else { return FileCheck(ok: false, note: "The PDF does not open.") }
            extra = "\(pdf.pageCount) page\(pdf.pageCount == 1 ? "" : "s"), "
        }
        if ext == "docx" {
            // A second, independent reader: AppKit's own Word importer must open the file too.
            guard let opened = try? NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
                                                         documentAttributes: nil), !opened.string.isEmpty else {
                return FileCheck(ok: false, note: "The Word file does not open.")
            }
        }
        guard let text = text(of: url) else { return FileCheck(ok: false, note: "The file's text could not be read back.") }
        // Markdown keeps its ** marks in the file; what is looked for has none.
        let haystack = DocText.normalizeSpace(ext == "md" || ext == "markdown" ? DocText.plain(text) : text)
        let expected = doc.allText
        // PDFs break long words such as web addresses across lines, and PDFKit's text sometimes loses one of two
        // equal letters in a row ("https://" reads back as "htps:/"), so also compare in a squashed form.
        let squashed = DocText.squash(haystack)
        let missing = expected.filter {
            !haystack.contains(DocText.normalizeSpace($0)) && !squashed.contains(DocText.squash($0))
        }
        // PDFs can hyphenate or reflow text, so allow a small share of misses there.
        let allowed = ext == "pdf" ? expected.count / 10 : 0
        guard missing.count <= allowed, haystack.contains(DocText.normalizeSpace(DocText.plain(doc.title))) else {
            let sample = missing.prefix(2).map { "\"\($0.prefix(40))\"" }.joined(separator: ", ")
            return FileCheck(ok: false, note: "Read back, but \(missing.count) of \(expected.count) text parts are missing (\(sample)).")
        }
        return FileCheck(ok: true, note: "Opened and read back: \(extra)\(expected.count) text parts present, \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)).")
    }

    static func check(spreadsheet url: URL, expecting sheets: [SheetContent]) -> FileCheck {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return FileCheck(ok: false, note: "The file is missing or empty.") }
        let expectedRows = sheets.map { $0.rows.count + ($0.columns.isEmpty ? 0 : 1) }
        if url.pathExtension.lowercased() == "csv" {
            let records = SpreadsheetWriter.parseCSV(String(decoding: data, as: UTF8.self))
            guard records.count == expectedRows.first ?? 0 else {
                return FileCheck(ok: false, note: "Expected \(expectedRows.first ?? 0) lines, found \(records.count).")
            }
            return FileCheck(ok: true, note: "Read back: \(records.count) lines, \(records.first?.count ?? 0) columns.")
        }
        guard let entries = try? ZipArchive.read(data) else { return FileCheck(ok: false, note: "The spreadsheet package does not open.") }
        for (index, expected) in expectedRows.enumerated() {
            guard let sheet = entries.first(where: { $0.path == "xl/worksheets/sheet\(index + 1).xml" }) else {
                return FileCheck(ok: false, note: "Sheet \(index + 1) is missing.")
            }
            let rows = String(decoding: sheet.data, as: UTF8.self).components(separatedBy: "<row ").count - 1
            guard rows == expected else { return FileCheck(ok: false, note: "Sheet \(index + 1) has \(rows) rows, expected \(expected).") }
        }
        let text = xlsxText(entries)
        let missing = sheets.flatMap(\.columns).filter { !text.contains($0) }
        guard missing.isEmpty else { return FileCheck(ok: false, note: "Missing column headers: \(missing.prefix(3).joined(separator: ", ")).") }
        // The cell text itself must be there, not just the right number of rows.
        let textCells = sheets.flatMap { $0.rows.flatMap { $0 } }.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && Double($0) == nil }
        let lost = textCells.filter { !text.contains($0) }
        guard lost.isEmpty else { return FileCheck(ok: false, note: "\(lost.count) cell value(s) are missing when read back, e.g. “\(lost[0].prefix(40))”.") }
        let total = expectedRows.reduce(0, +)
        return FileCheck(ok: true, note: "Opened and read back: \(sheets.count) sheet\(sheets.count == 1 ? "" : "s"), \(total) rows including headers.")
    }
}
