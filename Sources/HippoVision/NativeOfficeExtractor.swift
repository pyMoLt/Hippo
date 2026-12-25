import AppKit
import CoreText
import Foundation
import HippoCore

/// Reads presentations and tables without any other software: PowerPoint (`.pptx` with speaker notes), Excel (`.xlsx`) and
/// `.csv` / `.tsv`. The result is a PDF with a text layer; one slide is always one page, so page numbers stay slide numbers.
public enum NativeOfficeExtractor {
    public static let extensions: Set<String> = ["pptx", "ppsx", "xlsx", "csv", "tsv"]

    public struct Paragraph: Equatable, Sendable {
        public var text: String
        /// Indentation of a bullet, 0 = first level.
        public var level: Int
    }

    public struct Slide: Equatable, Sendable {
        public var title = ""
        public var paragraphs: [Paragraph] = []
        public var tables: [[[String]]] = []
        public var notes = ""
    }

    public struct Sheet: Equatable, Sendable {
        public var name: String
        public var rows: [[String]]
    }

    public struct ExtractionError: Error, CustomStringConvertible {
        public let description: String
    }

    public static func canConvert(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    private static func keep(_ pageTexts: [String], of url: URL) throws {
        let target = DocumentFormats.pageTextsURL(forOriginal: url.path)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(pageTexts).write(to: target)
    }

    /// Text of the pages of a table, if this file is one that Hippo has converted itself.
    static func pageTexts(of path: String) -> [String]? {
        guard !DocumentFormats.isPDF(path), let data = try? Data(contentsOf: DocumentFormats.pageTextsURL(forOriginal: path)) else { return nil }
        return try? JSONDecoder().decode([String].self, from: data)
    }

    public static func convert(_ url: URL, to target: URL) throws {
        switch url.pathExtension.lowercased() {
        case "pptx", "ppsx":
            let slides = try slides(of: url)
            guard slides.contains(where: { !$0.title.isEmpty || !$0.paragraphs.isEmpty || !$0.tables.isEmpty || !$0.notes.isEmpty }) else {
                throw ExtractionError(description: "In „%@“ wurde kein Text gefunden.".localizedText(url.lastPathComponent))
            }
            try OfficePDFRenderer.render(slides: slides, to: target)
        case "xlsx":
            try keep(OfficePDFRenderer.render(sheets: try sheets(of: url), to: target), of: url)
        default:
            let name = url.deletingPathExtension().lastPathComponent
            try keep(OfficePDFRenderer.render(sheets: [Sheet(name: name, rows: delimitedRows(try text(of: url)))], to: target), of: url)
        }
    }

    // MARK: PowerPoint

    /// All slides in the order of the presentation (the file names do not follow it).
    public static func slides(of url: URL) throws -> [Slide] {
        try withArchive(url) { root in
            let relations = relationships(root.appendingPathComponent("ppt/_rels/presentation.xml.rels"))
            let order = XMLNode.parse(root.appendingPathComponent("ppt/presentation.xml"))?.all("sldId").compactMap { $0.attributes["r:id"] } ?? []
            guard !order.isEmpty else { throw ExtractionError(description: "„%@“ ist keine lesbare Präsentation.".localizedText(url.lastPathComponent)) }
            return order.map { id in
                guard let target = relations[id]?.target else { return Slide() }
                let file = resolve(target, relativeTo: root.appendingPathComponent("ppt"), root: root)
                var slide = XMLNode.parse(file).map(slide) ?? Slide()
                let own = relationships(file.deletingLastPathComponent().appendingPathComponent("_rels/\(file.lastPathComponent).rels"))
                if let notes = own.values.first(where: { $0.type.hasSuffix("/notesSlide") })?.target {
                    slide.notes = notesText(resolve(notes, relativeTo: file.deletingLastPathComponent(), root: root))
                }
                return slide
            }
        }
    }

    /// Notes per slide number (1-based), for presentations that another program has turned into a PDF.
    public static func speakerNotes(of url: URL) -> [Int: String] {
        guard ["pptx", "ppsx"].contains(url.pathExtension.lowercased()), let slides = try? slides(of: url) else { return [:] }
        return Dictionary(uniqueKeysWithValues: slides.enumerated().filter { !$0.element.notes.isEmpty }.map { ($0.offset + 1, $0.element.notes) })
    }

    private static func slide(_ xml: XMLNode) -> Slide {
        var slide = Slide()
        for shape in xml.all("sp", stopAt: ["AlternateContent"]) + xml.all("AlternateContent").flatMap({ $0.first("Choice")?.all("sp") ?? [] }) {
            let kind = shape.first("ph")?.attributes["type"] ?? ""
            // Footers, dates and slide numbers repeat on every slide.
            guard !["sldNum", "dt", "ftr", "hdr"].contains(kind), let body = shape.first("txBody") else { continue }
            let paragraphs = paragraphs(body)
            if ["title", "ctrTitle"].contains(kind), slide.title.isEmpty {
                slide.title = paragraphs.map(\.text).joined(separator: " ")
            } else {
                slide.paragraphs += paragraphs
            }
        }
        slide.tables = xml.all("tbl").map { table in
            table.all("tr").map { row in row.children.filter { $0.name == "tc" }.map { cell in paragraphs(cell).map(\.text).joined(separator: "\n") } }
        }
        if slide.title.isEmpty, let first = slide.paragraphs.first, first.text.count <= 90 {
            slide.title = first.text
            slide.paragraphs.removeFirst()
        }
        return slide
    }

    private static func paragraphs(_ body: XMLNode) -> [Paragraph] {
        body.all("p").compactMap { p in
            let text = p.children.map { child in
                switch child.name {
                case "r", "fld": return child.all("t").map(\.text).joined()
                case "br": return "\n"
                default: return ""
                }
            }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return Paragraph(text: text, level: p.first("pPr").flatMap { $0.attributes["lvl"] }.flatMap { Int($0) } ?? 0)
        }
    }

    private static func notesText(_ file: URL) -> String {
        guard let xml = XMLNode.parse(file) else { return "" }
        return xml.all("sp").filter { $0.first("ph")?.attributes["type"] == "body" }
            .flatMap { $0.first("txBody").map(paragraphs) ?? [] }
            .map(\.text).joined(separator: "\n")
    }

    // MARK: Excel

    public static func sheets(of url: URL) throws -> [Sheet] {
        try withArchive(url) { root in
            let base = root.appendingPathComponent("xl")
            guard let workbook = XMLNode.parse(base.appendingPathComponent("workbook.xml")) else {
                throw ExtractionError(description: "„%@“ ist keine lesbare Tabelle.".localizedText(url.lastPathComponent))
            }
            let relations = relationships(base.appendingPathComponent("_rels/workbook.xml.rels"))
            // Phonetic hints (rPh) are not part of the text.
            let shared = XMLNode.parse(base.appendingPathComponent("sharedStrings.xml"))?.all("si")
                .map { $0.all("t", stopAt: ["rPh"]).map(\.text).joined() } ?? []
            let dateStyles = dateStyles(XMLNode.parse(base.appendingPathComponent("styles.xml")))
            let uses1904 = workbook.first("workbookPr")?.attributes["date1904"].map { ["1", "true"].contains($0) } ?? false
            return workbook.all("sheet").compactMap { sheet in
                guard sheet.attributes["state"] == nil || sheet.attributes["state"] == "visible",
                      let id = sheet.attributes["r:id"], let target = relations[id]?.target,
                      let xml = XMLNode.parse(resolve(target, relativeTo: base, root: root)) else { return nil }
                let rows = xml.all("row").map { row in
                    var cells: [String] = []
                    for cell in row.children where cell.name == "c" {
                        let column = cell.attributes["r"].map(columnIndex) ?? cells.count
                        while cells.count < min(column, 200) { cells.append("") }
                        cells.append(value(of: cell, shared: shared, dateStyles: dateStyles, uses1904: uses1904))
                    }
                    return cells
                }
                return Sheet(name: sheet.attributes["name"] ?? "", rows: trimmed(rows))
            }
            .filter { !$0.rows.isEmpty }
        }
    }

    private static func value(of cell: XMLNode, shared: [String], dateStyles: Set<Int>, uses1904: Bool) -> String {
        let raw = cell.first("v")?.text ?? ""
        switch cell.attributes["t"] ?? "n" {
        case "s": return Int(raw).flatMap { shared.indices.contains($0) ? shared[$0] : nil } ?? ""
        case "inlineStr": return cell.first("is")?.all("t").map(\.text).joined() ?? ""
        case "b": return raw == "1" ? "✓" : "–"
        case "str", "e", "d": return raw
        default:
            guard let number = Double(raw) else { return raw }
            if let style = cell.attributes["s"].flatMap({ Int($0) }), dateStyles.contains(style) { return dateText(number, uses1904: uses1904) }
            return number.formatted(.number.grouping(.never).precision(.significantDigits(1...12)))
        }
    }

    /// Indices of cell styles that show a date.
    private static func dateStyles(_ styles: XMLNode?) -> Set<Int> {
        guard let styles else { return [] }
        var dateFormats = Set((14...22).map { $0 } + (45...47).map { $0 })
        for format in styles.all("numFmt") {
            guard let id = format.attributes["numFmtId"].flatMap({ Int($0) }), let code = format.attributes["formatCode"] else { continue }
            let bare = code.replacingOccurrences(of: #""[^"]*"|\[[^\]]*\]|\\."#, with: "", options: .regularExpression).lowercased()
            if bare.contains("yy") || bare.contains("dd") || bare.contains("mmm") || bare.contains("h:mm") { dateFormats.insert(id) }
        }
        let formats = styles.first("cellXfs")?.children.filter { $0.name == "xf" } ?? []
        return Set(formats.enumerated().filter { dateFormats.contains($0.element.attributes["numFmtId"].flatMap { Int($0) } ?? 0) }.map(\.offset))
    }

    private static func dateText(_ serial: Double, uses1904: Bool) -> String {
        // Excel counts days from 1899-12-30 (or 1904-01-01); the fraction is the time of day.
        let base = uses1904 ? -2_082_844_800.0 : -2_209_161_600.0
        let date = Date(timeIntervalSince1970: base + serial * 86_400)
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateStyle = serial < 1 ? .none : .medium
        formatter.timeStyle = serial.truncatingRemainder(dividingBy: 1) == 0 ? .none : .short
        return formatter.string(from: date)
    }

    /// "C7" → 2
    static func columnIndex(_ reference: String) -> Int {
        reference.uppercased().unicodeScalars.prefix { CharacterSet.uppercaseLetters.contains($0) }
            .reduce(0) { $0 * 26 + Int($1.value) - 64 } - 1
    }

    // MARK: CSV

    /// Text in the usual encodings of exported tables: UTF-8, UTF-16 with byte order mark, Windows-1252.
    static func text(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        let decoded: String?
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            decoded = String(data: data, encoding: .utf16)
        } else {
            decoded = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)
        }
        guard let decoded else { throw ExtractionError(description: "„%@“ ist keine lesbare Tabelle.".localizedText(url.lastPathComponent)) }
        return decoded.hasPrefix("\u{FEFF}") ? String(decoded.dropFirst()) : decoded
    }

    /// Separator that splits the first lines most evenly.
    static func delimiter(of text: String) -> Character {
        if text.hasPrefix("sep="), let explicit = text.dropFirst(4).first { return explicit }
        let sample = String(text.prefix(20_000))
        func score(_ candidate: Character) -> (consistent: Int, columns: Int) {
            let counts = parse(sample, delimiter: candidate).prefix(20).map(\.count)
            guard let first = counts.first, first > 1 else { return (0, 0) }
            return (counts.filter { $0 == first }.count, first)
        }
        return [";", ",", "\t", "|"].max { score($0) < score($1) } ?? ","
    }

    static func delimitedRows(_ text: String) -> [[String]] {
        let delimiter = delimiter(of: text)
        var body = text
        if text.hasPrefix("sep="), let end = text.firstIndex(where: \.isNewline) { body = String(text[text.index(after: end)...]) }
        return trimmed(parse(body, delimiter: delimiter))
    }

    /// Quoted fields may contain separators, line breaks and doubled quotes.
    static func parse(_ text: String, delimiter: Character) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var previousWasQuote = false
        for ch in text {
            if quoted {
                if ch == "\"" { quoted = false; previousWasQuote = true } else { field.append(ch) }
                continue
            }
            if ch == "\"" {
                if previousWasQuote { field.append("\"") }
                if previousWasQuote || field.isEmpty { quoted = true } else { field.append(ch) }
                previousWasQuote = false
            } else if ch == delimiter {
                row.append(field)
                field = ""
                previousWasQuote = false
            } else if ch.isNewline {
                row.append(field)
                rows.append(row)
                row = []
                field = ""
                previousWasQuote = false
            } else {
                field.append(ch)
                previousWasQuote = false
            }
        }
        if !field.isEmpty || !row.isEmpty { rows.append(row + [field]) }
        return rows
    }

    /// Without empty rows and empty columns at the right; all rows equally wide.
    private static func trimmed(_ rows: [[String]]) -> [[String]] {
        let clean = rows.map { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }.filter { $0.contains { !$0.isEmpty } }
        let width = clean.map { row in (row.lastIndex { !$0.isEmpty } ?? -1) + 1 }.max() ?? 0
        return clean.map { row in Array(row.prefix(width)) + Array(repeating: "", count: max(0, width - row.count)) }
    }

    // MARK: Archive

    private static func withArchive<T>(_ url: URL, _ body: (URL) throws -> T) throws -> T {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-office-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        // Only the text parts; pictures and films of a lecture can be hundreds of megabytes.
        p.arguments = ["-q", "-o", url.path, "*.xml", "*.rels", "-d", work.path]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        // 1 = warnings, 11 = a pattern without match.
        guard [0, 1, 11].contains(p.terminationStatus) else {
            throw ExtractionError(description: "„%@“ ist beschädigt oder kennwortgeschützt.".localizedText(url.lastPathComponent))
        }
        return try body(work)
    }

    private static func relationships(_ file: URL) -> [String: (type: String, target: String)] {
        var out: [String: (String, String)] = [:]
        for r in XMLNode.parse(file)?.all("Relationship") ?? [] {
            if let id = r.attributes["Id"], let target = r.attributes["Target"] { out[id] = (r.attributes["Type"] ?? "", target) }
        }
        return out
    }

    private static func resolve(_ target: String, relativeTo base: URL, root: URL) -> URL {
        let url = target.hasPrefix("/") ? root.appendingPathComponent(String(target.dropFirst())) : base.appendingPathComponent(target)
        let resolved = url.standardizedFileURL
        // A manipulated file must not point outside of its own archive.
        return resolved.path.hasPrefix(root.standardizedFileURL.path + "/") ? resolved : root.appendingPathComponent("missing")
    }
}

// MARK: - XML

/// Minimal element tree; prefixes are dropped ("a:t" → "t"), attributes keep theirs ("r:id").
final class XMLNode {
    let name: String
    let attributes: [String: String]
    private(set) var children: [XMLNode] = []
    fileprivate(set) var text = ""

    init(name: String, attributes: [String: String]) {
        self.name = name
        self.attributes = attributes
    }

    static func parse(_ file: URL) -> XMLNode? { (try? Data(contentsOf: file)).flatMap(parse) }

    static func parse(_ data: Data) -> XMLNode? {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        return parser.parse() ? builder.root : nil
    }

    /// All descendants with this name in document order, not descending into elements named in `stopAt`.
    func all(_ name: String, stopAt: Set<String> = []) -> [XMLNode] {
        children.flatMap { child -> [XMLNode] in
            if stopAt.contains(child.name) { return [] }
            return (child.name == name ? [child] : []) + child.all(name, stopAt: stopAt)
        }
    }

    func first(_ name: String) -> XMLNode? {
        for child in children {
            if child.name == name { return child }
            if let found = child.first(name) { return found }
        }
        return nil
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: XMLNode?
        private var stack: [XMLNode] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            let node = XMLNode(name: elementName.split(separator: ":").last.map(String.init) ?? elementName, attributes: attributes)
            if let parent = stack.last { parent.children.append(node) } else { root = node }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) { _ = stack.popLast() }
    }
}
