import Foundation

// MARK: - Typst Toolchain Manager (In-App Support Folder, no admin rights)

public enum TypstToolchain {
    public enum ToolchainError: Error, LocalizedError {
        case notInstalled
        case downloadFailed(String)
        case extractFailed(String)
        case compileFailed(String)

        public var errorDescription: String? {
            switch self {
            case .notInstalled:
                return "Typst ist noch nicht installiert. Lade Typst mit einem Klick im Export-Menü."
            case .downloadFailed(let msg):
                return "Typst-Download fehlgeschlagen: \(msg)"
            case .extractFailed(let msg):
                return "Typst-Archiv konnte nicht entpackt werden: \(msg)"
            case .compileFailed(let msg):
                return "Typst-PDF-Kompilierung fehlgeschlagen: \(msg)"
            }
        }
    }

    /// Managed install location inside Hippo's Application Support folder.
    public static var managedToolsDir: URL {
        HippoPaths.appSupport.appendingPathComponent("Tools", isDirectory: true)
    }

    public static var managedBinaryURL: URL {
        managedToolsDir.appendingPathComponent("typst")
    }

    /// Searches Hippo's managed Tools folder first, then standard macOS Homebrew/local paths.
    public static func binaryURL() -> URL? {
        let candidates = [
            managedBinaryURL,
            URL(fileURLWithPath: "/opt/homebrew/bin/typst"),
            URL(fileURLWithPath: "/usr/local/bin/typst"),
        ]
        let fm = FileManager.default
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    public static var isInstalled: Bool {
        binaryURL() != nil
    }

    /// Official Apache-2.0 Typst GitHub release archive for this Mac's CPU architecture.
    public static var downloadURL: URL {
        #if arch(arm64)
        return URL(string: "https://github.com/typst/typst/releases/latest/download/typst-aarch64-apple-darwin.tar.xz")!
        #else
        return URL(string: "https://github.com/typst/typst/releases/latest/download/typst-x86_64-apple-darwin.tar.xz")!
        #endif
    }

    /// Returns the installed Typst version string (e.g. `"typst 0.15.1"`), or nil if unavailable.
    public static func installedVersion() -> String? {
        guard let bin = binaryURL() else { return nil }
        let proc = Process()
        proc.executableURL = bin
        proc.arguments = ["--version"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return out.isEmpty ? nil : out
        } catch {
            return nil
        }
    }

    /// Downloads and installs the official Typst binary into `~/Library/Application Support/Hippo/Tools/typst`.
    @discardableResult
    public static func installTypst(progress: (@Sendable (String) -> Void)? = nil) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: managedToolsDir, withIntermediateDirectories: true)

        progress?("Lade Typst (~15 MB, Apache-2.0) …".localizedText())
        let (tempFile, response) = try await URLSession.shared.download(from: downloadURL)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ToolchainError.downloadFailed("HTTP \(http.statusCode)")
        }

        let workDir = fm.temporaryDirectory.appendingPathComponent("hippo-typst-install-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let archiveURL = workDir.appendingPathComponent("typst.tar.xz")
        try? fm.removeItem(at: archiveURL)
        try fm.moveItem(at: tempFile, to: archiveURL)

        progress?("Entpacke Typst …".localizedText())
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xJf", archiveURL.path, "-C", workDir.path]
        let errPipe = Pipe()
        tar.standardError = errPipe
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0 else {
            let err = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw ToolchainError.extractFailed(err.isEmpty ? "exit \(tar.terminationStatus)" : err)
        }

        // Locate extracted `typst` binary inside the unpacked version folder (sync helper for Swift 6 async safety)
        guard let sourceBin = findExtractedTypstBinary(in: workDir) else {
            throw ToolchainError.extractFailed("Binärdatei „typst“ im Archiv nicht gefunden")
        }

        let dest = managedBinaryURL
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.copyItem(at: sourceBin, to: dest)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)

        progress?("Typst bereit (%@)".localizedText("\(installedVersion() ?? "installiert")"))
        return dest
    }

    private static func findExtractedTypstBinary(in rootDir: URL) -> URL? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: rootDir, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return nil
        }
        for case let url as URL in enumerator {
            if url.lastPathComponent == "typst" && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                return url
            }
        }
        return nil
    }
}

// MARK: - Study Document Exporter (Typst + Styled HTML A4 + LaTeX 2.0)

public enum StudyDocumentExporter {

    public enum CalloutKind: String, Equatable, Sendable {
        case merke
        case clinic
        case trap
        case guideline
        case background
        case note

        public var displayTitle: String {
            switch self {
            case .merke: return "Merke".localizedText()
            case .clinic: return "Klinik & Fall".localizedText()
            case .trap: return "Prüfungsfalle".localizedText()
            case .guideline: return "Leitlinie".localizedText()
            case .background: return "Hintergrund".localizedText()
            case .note: return "Hinweis".localizedText()
            }
        }
    }

    public enum ParsedBlock: Equatable, Sendable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case list([StudyListItem])
        case table(headers: [String], rows: [[String]])
        case callout(kind: CalloutKind, body: String)
        case figure(tagID: String)
        case codeBlock(language: String, code: String)
        case horizontalRule
    }

    // MARK: - Markdown Block Parser (Shared by Typst, HTML & LaTeX)

    public static func parseBlocks(from markdown: String) -> [ParsedBlock] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [ParsedBlock] = []
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // Horizontal rule
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                blocks.append(.horizontalRule)
                i += 1
                continue
            }

            // Standalone figure reference `[ABB:F1]`
            if let figID = matchStandaloneFigureTag(trimmed) {
                blocks.append(.figure(tagID: figID))
                i += 1
                continue
            }

            // Fenced code block
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 }
                blocks.append(.codeBlock(language: lang, code: codeLines.joined(separator: "\n")))
                continue
            }

            // Headings `#`..`####`
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix { $0 == "#" }
                let level = min(4, hashes.count)
                let rest = String(trimmed.dropFirst(hashes.count)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty {
                    blocks.append(.heading(level: level, text: rest))
                    i += 1
                    continue
                }
            }

            // Markdown table (`| a | b |` followed by `|---|---|`)
            if trimmed.hasPrefix("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                let headers = splitTableRow(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rowLine = lines[i].trimmingCharacters(in: .whitespaces)
                    if !rowLine.hasPrefix("|") { break }
                    let cells = splitTableRow(rowLine)
                    if !cells.isEmpty { rows.append(cells) }
                    i += 1
                }
                if !headers.isEmpty {
                    blocks.append(.table(headers: headers, rows: rows))
                }
                continue
            }

            // Blockquote / Didactic Callout (`> **Merke:** ...`)
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    let q = lines[i].trimmingCharacters(in: .whitespaces)
                    quoteLines.append(String(q.dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                let joined = quoteLines.joined(separator: "\n")
                let (kind, body) = classifyCallout(joined)
                blocks.append(.callout(kind: kind, body: body))
                continue
            }

            if StudyListItem.isItem(trimmed) {
                let list = StudyListItem.parse(lines, from: i)
                blocks.append(.list(list.items))
                i = max(i + 1, list.end)
                continue
            }

            // Regular paragraph
            var paraLines: [String] = []
            while i < lines.count {
                let cur = lines[i].trimmingCharacters(in: .whitespaces)
                if cur.isEmpty || cur.hasPrefix("#") || cur.hasPrefix(">") || cur.hasPrefix("```") ||
                    StudyListItem.isItem(cur) || cur == "---" || cur == "***" || matchStandaloneFigureTag(cur) != nil ||
                    (cur.hasPrefix("|") && i + 1 < lines.count && isTableSeparator(lines[i + 1])) {
                    break
                }
                paraLines.append(cur)
                i += 1
            }
            if !paraLines.isEmpty {
                blocks.append(.paragraph(paraLines.joined(separator: " ")))
            }
        }
        return blocks
    }

    // MARK: - 1. Typst Generator & Compiler (Perfect TOC, Page Numbers, Callouts & Figures)

    public static func renderTypstSource(
        title: String,
        subtitle: String = "",
        markdown: String,
        figures: [StudyFigureManifestEntry] = [],
        qualityReport: StudyQualityReport? = nil,
        imageFilenameByID: [String: String] = [:]
    ) -> String {
        let blocks = parseBlocks(from: markdown)
        let figureByID = buildFigureLookup(figures)
        let headingCount = blocks.filter {
            if case .heading(let lvl, _) = $0 { return lvl >= 2 }
            return false
        }.count
        let dateStr = DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .none)

        let coverageMeta: String = {
            guard let r = qualityReport, r.totalKeyFacts > 0 else { return "" }
            return " · " + "Kernfakt-Abdeckung: %@ (%@)".localizedText("\(r.coveragePercent) %", "\(r.coveredKeyFacts)/\(r.totalKeyFacts)")
        }()

        var out = """
        // Generated by Hippo — Typst A4 Study Guide
        #set document(title: "\(escapeTypstString(title))", author: "Hippo")
        #set page(
          paper: "a4",
          margin: (top: 2.2cm, bottom: 2.1cm, left: 2.0cm, right: 2.0cm),
          header: context {
            if counter(page).get().first() > 1 [
              #set text(size: 8.5pt, fill: rgb("#6b7280"))
              #grid(
                columns: (1fr, auto),
                [\(escapeTypstContent(title))],
                [\(escapeTypstContent(dateStr))]
              )
              #v(-4pt)
              #line(length: 100%, stroke: 0.4pt + rgb("#e5e7eb"))
            ]
          },
          footer: context [
            #line(length: 100%, stroke: 0.4pt + rgb("#e5e7eb"))
            #v(3pt)
            #set text(size: 8.5pt, fill: rgb("#6b7280"))
            #grid(
              columns: (1fr, auto),
              [Hippo Lernstudio\(escapeTypstContent(subtitle.isEmpty ? "" : " · " + subtitle))],
              [\("Seite".localizedText()) #counter(page).display("1 / 1", both: true)]
            )
          ]
        )
        #set text(font: ("Helvetica Neue", "Arial", "Liberation Sans", "Apple Symbols"), size: 10pt, lang: "\(documentLanguage)", fill: rgb("#1f2937"))
        #set par(justify: false, leading: 0.62em, spacing: 0.85em)
        #set heading(numbering: none)
        #show heading.where(level: 1): it => {
          v(12pt)
          text(size: 16pt, weight: "bold", fill: rgb("#111827"), it.body)
          v(4pt)
        }
        #show heading.where(level: 2): it => {
          v(11pt)
          block(above: 10pt, below: 5pt, sticky: true)[
            #text(size: 12.5pt, weight: "bold", fill: rgb("#4f46e5"), it.body)
            #v(-3pt)
            #line(length: 100%, stroke: 0.5pt + rgb("#e0e7ff"))
          ]
        }
        #show heading.where(level: 3): it => {
          v(7pt)
          block(sticky: true, text(size: 10.8pt, weight: "bold", fill: rgb("#1f2937"), it.body))
        }

        #let callout(title, bg, accent, body) = block(
          width: 100%,
          inset: (left: 11pt, right: 11pt, top: 8pt, bottom: 8pt),
          radius: 5pt,
          fill: bg,
          stroke: (left: 3pt + accent, rest: 0.5pt + accent.lighten(55%)),
          breakable: true,
        )[
          #text(weight: "bold", size: 9.5pt, fill: accent)[#title]
          #v(2pt)
          #body
        ]

        // Cover Header
        #block(
          width: 100%,
          inset: 14pt,
          radius: 8pt,
          fill: rgb("#f5f3ff"),
          stroke: 0.6pt + rgb("#ddd6fe"),
        )[
          #text(size: 18pt, weight: "bold", fill: rgb("#1e1b4b"))[\(escapeTypstContent(title))]
          #v(4pt)
          #text(size: 9.5pt, fill: rgb("#4b5563"))[\(escapeTypstContent([subtitle, dateStr].filter { !$0.isEmpty }.joined(separator: " · ")))\(escapeTypstContent(coverageMeta))]
        ]
        #v(8pt)

        """

        if headingCount >= 2 {
            out += """
            #block(
              width: 100%,
              inset: 10pt,
              radius: 6pt,
              fill: rgb("#fafafa"),
              stroke: 0.5pt + rgb("#e5e7eb"),
            )[
              #outline(title: text(size: 10.5pt, weight: "bold", fill: rgb("#374151"))[\("Inhaltsverzeichnis".localizedText())], indent: 1.2em, depth: 3)
            ]
            #v(10pt)

            """
        }

        var skippedFirstH1 = false
        for block in blocks {
            switch block {
            case .heading(let level, let text):
                if level == 1 && !skippedFirstH1 {
                    skippedFirstH1 = true
                    continue // Already rendered in cover block
                }
                let typstLevel = max(2, min(4, level + (skippedFirstH1 ? 0 : 1)))
                let eqs = String(repeating: "=", count: typstLevel)
                out += "\(eqs) \(formatTypstInline(text))\n\n"

            case .paragraph(let text):
                out += "\(formatTypstInline(text))\n\n"

            case .list(let items):
                out += StudyListItem.typst(items, formatTypstInline) + "\n"

            case .horizontalRule:
                out += "#v(4pt)\n#line(length: 100%, stroke: 0.5pt + rgb(\"#e5e7eb\"))\n#v(4pt)\n\n"

            case .codeBlock(_, let code):
                let safeCode = code.replacingOccurrences(of: "```", with: "` ` `")
                out += "```\n\(safeCode)\n```\n\n"

            case .callout(let kind, let body):
                let (bg, accent) = typstCalloutColors(kind)
                out += "#callout(\"\(escapeTypstString(kind.displayTitle))\", rgb(\"\(bg)\"), rgb(\"\(accent)\"))[\n  \(formatTypstInline(body))\n]\n\n"

            case .table(let headers, let rows):
                let cols = max(1, headers.count)
                let colSpec = "(" + columnShares(headers, rows).map { String(format: "%.3ffr", $0) }.joined(separator: ", ") + (cols == 1 ? ",)" : ")")
                out += "#table(\n  columns: \(colSpec),\n  inset: 6pt,\n  stroke: 0.5pt + rgb(\"#d1d5db\"),\n  fill: (_, row) => if row == 0 { rgb(\"#eef2ff\") } else if calc.odd(row) { rgb(\"#ffffff\") } else { rgb(\"#f9fafb\") },\n"
                out += "  table.header(" + headers.map { "[*\(formatTypstInline($0))*]" }.joined(separator: ", ") + "),\n"
                for row in rows {
                    let padded = (0..<cols).map { idx in idx < row.count ? row[idx] : "" }
                    out += "  " + padded.map { "[\(formatTypstInline($0))]" }.joined(separator: ", ") + ",\n"
                }
                out += ")\n\n"

            case .figure(let tagID):
                if let entry = figureByID[tagID] {
                    let caption = "\(entry.label.isEmpty ? "Abbildung %@".localizedText(entry.id) : entry.label) — \(entry.caption) (\(entry.documentTitle), \(SourceAnchor.pageLabel(entry.pageNumber)))"
                    if let localFile = imageFilenameByID[entry.id] ?? imageFilenameByID[entry.figureID] {
                        out += """
                        #figure(
                          image("\(escapeTypstString(localFile))", width: 84%),
                          caption: [\(formatTypstInline(caption))]
                        )

                        """
                    } else {
                        out += "#callout(\"\(escapeTypstString("Abbildung %@".localizedText(entry.id)))\", rgb(\"#f3f4f6\"), rgb(\"#6b7280\"))[\(formatTypstInline(caption))]\n\n"
                    }
                }
            }
        }
        return out
    }

    /// Several sheets in one document all have an "F1", so the file is named by the lasting name of the picture.
    static func imageName(_ figure: StudyFigureManifestEntry) -> String {
        let type = URL(fileURLWithPath: figure.imagePath).pathExtension
        return "fig_\(figure.figureID.isEmpty ? figure.id : figure.figureID).\(type.isEmpty ? "png" : type)"
    }

    /// Compiles a study document to an A4 PDF using the installed `typst` binary.
    @discardableResult
    public static func compileTypstPDF(
        title: String,
        subtitle: String = "",
        markdown: String,
        figures: [StudyFigureManifestEntry] = [],
        qualityReport: StudyQualityReport? = nil,
        to destinationURL: URL
    ) throws -> URL {
        guard let bin = TypstToolchain.binaryURL() else {
            throw TypstToolchain.ToolchainError.notInstalled
        }
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("hippo-typst-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        // Copy referenced figure images into workDir so Typst `--root` sandbox can access them safely
        var imageMap: [String: String] = [:]
        for fig in figures where !fig.imagePath.isEmpty && fm.fileExists(atPath: fig.imagePath) {
            let name = imageName(fig)
            let dest = workDir.appendingPathComponent(name)
            if !fm.fileExists(atPath: dest.path) {
                try? fm.copyItem(at: URL(fileURLWithPath: fig.imagePath), to: dest)
            }
            if fm.fileExists(atPath: dest.path) {
                imageMap[fig.id] = name
                imageMap[fig.figureID] = name
            }
        }

        let typstSource = renderTypstSource(
            title: title,
            subtitle: subtitle,
            markdown: markdown,
            figures: figures,
            qualityReport: qualityReport,
            imageFilenameByID: imageMap
        )
        let inputURL = workDir.appendingPathComponent("study.typ")
        let outputURL = workDir.appendingPathComponent("study.pdf")
        try typstSource.write(to: inputURL, atomically: true, encoding: .utf8)

        let proc = Process()
        proc.executableURL = bin
        proc.arguments = ["compile", "--root", workDir.path, inputURL.path, outputURL.path]
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()

        guard proc.terminationStatus == 0, fm.fileExists(atPath: outputURL.path) else {
            let err = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw TypstToolchain.ToolchainError.compileFailed(err.isEmpty ? "exit \(proc.terminationStatus)" : err)
        }

        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.copyItem(at: outputURL, to: destinationURL)
        return destinationURL
    }

    // MARK: - 2. Styled A4 HTML Document (Fallback PDF Renderer with TOC, Tables, Callouts & Figures)

    public static func renderHTMLDocument(
        title: String,
        subtitle: String = "",
        markdown: String,
        figures: [StudyFigureManifestEntry] = [],
        qualityReport: StudyQualityReport? = nil
    ) -> String {
        let blocks = parseBlocks(from: markdown)
        let figureByID = buildFigureLookup(figures)
        let dateStr = DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .none)

        // Build clickable TOC from H2/H3 headings
        var tocItems: [(id: String, level: Int, title: String)] = []
        var headingIdx = 0
        for b in blocks {
            if case .heading(let lvl, let txt) = b, lvl >= 2 && lvl <= 3 {
                headingIdx += 1
                tocItems.append(("sec-\(headingIdx)", lvl, txt))
            }
        }

        let coverageMeta: String = {
            guard let r = qualityReport, r.totalKeyFacts > 0 else { return "" }
            return " · " + "Kernfakt-Abdeckung: %@ (%@)".localizedText("\(r.coveragePercent) %", "\(r.coveredKeyFacts)/\(r.totalKeyFacts)")
        }()

        var bodyHTML = """
        <header class="cover">
          <h1>\(escapeHTML(title))</h1>
          <p class="meta">\(escapeHTML([subtitle, dateStr].filter { !$0.isEmpty }.joined(separator: " · ")))\(escapeHTML(coverageMeta))</p>
        </header>
        """

        if tocItems.count >= 2 {
            bodyHTML += "<nav class=\"toc\"><h2>\("Inhaltsverzeichnis".localizedText())</h2><ul>"
            for item in tocItems {
                let cls = item.level == 3 ? "sub" : "main"
                bodyHTML += "<li class=\"\(cls)\"><a href=\"#\(item.id)\">\(escapeHTML(item.title))</a></li>"
            }
            bodyHTML += "</ul></nav>"
        }

        var skippedFirstH1 = false
        var currentHeadingIdx = 0
        for block in blocks {
            switch block {
            case .heading(let level, let text):
                if level == 1 && !skippedFirstH1 {
                    skippedFirstH1 = true
                    continue
                }
                let tag = "h\(max(2, min(4, level)))"
                if level >= 2 && level <= 3 {
                    currentHeadingIdx += 1
                    bodyHTML += "<\(tag) id=\"sec-\(currentHeadingIdx)\">\(formatHTMLInline(text))</\(tag)>"
                } else {
                    bodyHTML += "<\(tag)>\(formatHTMLInline(text))</\(tag)>"
                }
            case .paragraph(let text):
                bodyHTML += "<p>\(formatHTMLInline(text))</p>"
            case .list(let items):
                bodyHTML += StudyListItem.html(items, formatHTMLInline)
            case .horizontalRule:
                bodyHTML += "<hr>"
            case .codeBlock(_, let code):
                bodyHTML += "<pre><code>\(escapeHTML(code))</code></pre>"
            case .callout(let kind, let body):
                bodyHTML += """
                <aside class="callout callout-\(kind.rawValue)">
                  <div class="callout-title">\(escapeHTML(kind.displayTitle))</div>
                  <div class="callout-body">\(formatHTMLInline(body))</div>
                </aside>
                """
            case .table(let headers, let rows):
                bodyHTML += "<table><thead><tr>" + headers.map { "<th>\(formatHTMLInline($0))</th>" }.joined() + "</tr></thead><tbody>"
                for row in rows {
                    let padded = (0..<headers.count).map { idx in idx < row.count ? row[idx] : "" }
                    bodyHTML += "<tr>" + padded.map { "<td>\(formatHTMLInline($0))</td>" }.joined() + "</tr>"
                }
                bodyHTML += "</tbody></table>"
            case .figure(let tagID):
                if let fig = figureByID[tagID] {
                    let caption = "\(fig.label.isEmpty ? "Abbildung %@".localizedText(fig.id) : fig.label) — \(fig.caption) (\(fig.documentTitle), \(SourceAnchor.pageLabel(fig.pageNumber)))"
                    if !fig.imagePath.isEmpty, let imgData = try? Data(contentsOf: URL(fileURLWithPath: fig.imagePath)) {
                        let ext = URL(fileURLWithPath: fig.imagePath).pathExtension.lowercased()
                        let mime = ext == "jpg" || ext == "jpeg" ? "image/jpeg" : "image/png"
                        let b64 = imgData.base64EncodedString()
                        bodyHTML += "<figure><img src=\"data:\(mime);base64,\(b64)\" alt=\"\(escapeHTML(fig.label))\"><figcaption>\(escapeHTML(caption))</figcaption></figure>"
                    } else {
                        bodyHTML += "<aside class=\"callout callout-note\"><div class=\"callout-title\">\(escapeHTML("Abbildung %@".localizedText(fig.id)))</div><div class=\"callout-body\">\(escapeHTML(caption))</div></aside>"
                    }
                }
            }
        }

        return """
        <!DOCTYPE html>
        <html lang="\(documentLanguage)">
        <head>
        <meta charset="utf-8">
        <title>\(escapeHTML(title))</title>
        <style>
          @page { size: A4; margin: 18mm 17mm 19mm 17mm; }
          body { font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; font-size: 10.2pt; line-height: 1.52; color: #1f2937; margin: 0; padding: 0 2px 0 0; }
          .cover { background: #f5f3ff; border: 1px solid #ddd6fe; border-radius: 10px; padding: 14px 18px; margin-bottom: 16px; }
          .cover h1 { margin: 0 0 4px 0; font-size: 17pt; color: #1e1b4b; }
          .cover .meta { margin: 0; font-size: 9pt; color: #4b5563; }
          .toc { background: #fafafa; border: 1px solid #e5e7eb; border-radius: 8px; padding: 10px 16px; margin-bottom: 18px; }
          .toc h2 { margin: 0 0 6px 0; font-size: 10.5pt; color: #374151; border: none; padding: 0; }
          .toc ul { list-style: none; padding: 0; margin: 0; }
          .toc li { margin: 2px 0; font-size: 9.2pt; }
          .toc li.sub { padding-left: 14px; color: #4b5563; }
          .toc a { color: #374151; text-decoration: none; }
          h2 { font-size: 12.5pt; color: #4f46e5; border-bottom: 1px solid #e0e7ff; padding-bottom: 3px; margin: 18px 0 8px 0; page-break-after: avoid; }
          h3 { font-size: 10.8pt; color: #111827; margin: 13px 0 5px 0; page-break-after: avoid; }
          h4 { font-size: 10pt; color: #374151; margin: 10px 0 4px 0; }
          p { margin: 0 0 8px 0; }
          ul, ol { margin: 0 0 10px 0; padding-left: 20px; }
          li { margin: 2px 0; }
          table { width: 100%; border-collapse: collapse; margin: 10px 0 14px 0; font-size: 9.2pt; page-break-inside: auto; }
          thead { display: table-header-group; }
          tr { page-break-inside: avoid; }
          th { background: #eef2ff; color: #1e1b4b; text-align: left; font-weight: 600; padding: 6px 8px; border: 1px solid #c7d2fe; }
          td { padding: 5px 8px; border: 1px solid #e5e7eb; vertical-align: top; }
          tbody tr:nth-child(even) { background: #f9fafb; }
          .callout { border-left: 3.5px solid #4f46e5; background: #f5f3ff; border-radius: 6px; padding: 8px 12px; margin: 10px 0; page-break-inside: avoid; }
          .callout-title { font-weight: 700; font-size: 9.2pt; margin-bottom: 2px; color: #4f46e5; }
          .callout-merke { border-left-color: #2563eb; background: #eff6ff; }
          .callout-merke .callout-title { color: #1d4ed8; }
          .callout-clinic { border-left-color: #059669; background: #ecfdf5; }
          .callout-clinic .callout-title { color: #047857; }
          .callout-trap { border-left-color: #dc2626; background: #fef2f2; }
          .callout-trap .callout-title { color: #b91c1c; }
          .callout-guideline { border-left-color: #7c3aed; background: #f5f3ff; }
          .callout-guideline .callout-title { color: #6d28d9; }
          .callout-background { border-left-color: #6b7280; background: #f3f4f6; }
          .callout-background .callout-title { color: #374151; }
          figure { margin: 12px 0; text-align: center; page-break-inside: avoid; }
          figure img { max-width: 88%; max-height: 290px; border-radius: 6px; border: 1px solid #e5e7eb; }
          figcaption { font-size: 8.5pt; color: #6b7280; margin-top: 4px; }
          pre { background: #f3f4f6; padding: 8px 10px; border-radius: 6px; font-size: 8.6pt; overflow-x: auto; }
          code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 9pt; background: #f3f4f6; padding: 1px 3px; border-radius: 3px; }
          hr { border: none; border-top: 1px solid #e5e7eb; margin: 14px 0; }
        </style>
        </head>
        <body>\(bodyHTML)</body>
        </html>
        """
    }

    // MARK: - 3. LaTeX 2.0 Generator (Full Escaping, tcolorbox, longtable, \includegraphics & TOC)

    public static func renderLaTeX(
        title: String,
        subtitle: String = "",
        markdown: String,
        figures: [StudyFigureManifestEntry] = [],
        qualityReport: StudyQualityReport? = nil
    ) -> String {
        let blocks = parseBlocks(from: markdown)
        let figureByID = buildFigureLookup(figures)

        var body = ""
        var skippedFirstH1 = false
        for block in blocks {
            switch block {
            case .heading(let level, let text):
                if level == 1 && !skippedFirstH1 {
                    skippedFirstH1 = true
                    continue
                }
                let cmd = level <= 2 ? "section" : (level == 3 ? "subsection" : "subsubsection")
                body += "\\\(cmd){\(formatLaTeXInline(text))}\n\n"

            case .paragraph(let text):
                body += "\(formatLaTeXInline(text))\n\n"

            case .list(let items):
                body += StudyListItem.latex(items, formatLaTeXInline) + "\n"

            case .horizontalRule:
                body += "\\noindent\\rule{\\linewidth}{0.4pt}\n\n"

            case .codeBlock(_, let code):
                body += "\\begin{verbatim}\n\(code)\n\\end{verbatim}\n\n"

            case .callout(let kind, let text):
                let env: String = {
                    switch kind {
                    case .merke: return "merkebox"
                    case .clinic: return "fallbox"
                    case .trap: return "fallebox"
                    case .guideline: return "leitliniebox"
                    case .background, .note: return "merkebox"
                    }
                }()
                body += "\\begin{\(env)}{\(escapeLaTeX(kind.displayTitle))}\n\(formatLaTeXInline(text))\n\\end{\(env)}\n\n"

            case .table(let headers, let rows):
                let cols = max(1, headers.count)
                let spec = columnShares(headers, rows).map { ">{\\raggedright\\arraybackslash}p{\(String(format: "%.3f", (0.98 - 0.027 * Double(cols)) * $0))\\linewidth}" }.joined(separator: " ")
                body += "\\begin{longtable}{\(spec)}\n\\toprule\n"
                body += headers.map { "\\textbf{\(formatLaTeXInline($0))}" }.joined(separator: " & ") + " \\\\\n\\midrule\n\\endhead\n"
                for row in rows {
                    let padded = (0..<cols).map { idx in idx < row.count ? formatLaTeXInline(row[idx]) : "" }
                    body += padded.joined(separator: " & ") + " \\\\\n"
                }
                body += "\\bottomrule\n\\end{longtable}\n\n"

            case .figure(let tagID):
                if let fig = figureByID[tagID] {
                    let caption = "\(fig.label.isEmpty ? "Abbildung %@".localizedText(fig.id) : fig.label) — \(fig.caption) (\(fig.documentTitle), \(SourceAnchor.pageLabel(fig.pageNumber)))"
                    let path = fig.imagePath.isEmpty ? "fig_\(fig.id).png" : fig.imagePath
                    body += """
                    \\begin{figure}[htbp]
                      \\centering
                      \\includegraphics[width=0.82\\linewidth]{\(escapeLaTeXPath(path))}
                      \\caption{\(formatLaTeXInline(caption))}
                    \\end{figure}

                    """
                }
            }
        }

        let subComment = subtitle.isEmpty ? "" : "\\\\[0.3em]\\large\\color{gray}{\(escapeLaTeX(subtitle))}"
        let covComment: String = {
            guard let r = qualityReport, r.totalKeyFacts > 0 else { return "" }
            return "% Quality Report: \(r.coveragePercent)% coverage (\(r.coveredKeyFacts)/\(r.totalKeyFacts) keyfacts)\n"
        }()

        return """
        % Generated by Hippo — LaTeX 2.0 Study Guide
        \(covComment)\\documentclass[11pt,a4paper]{article}
        \\usepackage[utf8]{inputenc}
        \\usepackage[T1]{fontenc}
        \\usepackage[\(documentLanguage == "de" ? "ngerman" : "english")]{babel}
        \\usepackage[margin=2cm]{geometry}
        \\usepackage{amssymb}
        \\usepackage{textcomp}
        \\usepackage{graphicx}
        \\usepackage{booktabs}
        \\usepackage{longtable}
        \\usepackage{array}
        \\usepackage{xcolor}
        \\usepackage[most]{tcolorbox}
        \\usepackage[hidelinks]{hyperref}
        \\usepackage{fancyhdr}
        % The headings bring their own numbers.
        \\setcounter{secnumdepth}{0}

        \\pagestyle{fancy}
        \\fancyhf{}
        \\lhead{\\small\\color{gray}{\(escapeLaTeX(title))}}
        \\rfoot{\\small\\color{gray}{Hippo · \("Seite".localizedText()) \\thepage}}

        \\newtcolorbox{merkebox}[1]{colback=blue!4!white,colframe=blue!60!black,title=#1,fonttitle=\\bfseries,breakable}
        \\newtcolorbox{fallbox}[1]{colback=teal!5!white,colframe=teal!60!black,title=#1,fonttitle=\\bfseries,breakable}
        \\newtcolorbox{fallebox}[1]{colback=red!4!white,colframe=red!65!black,title=#1,fonttitle=\\bfseries,breakable}
        \\newtcolorbox{leitliniebox}[1]{colback=violet!5!white,colframe=violet!60!black,title=#1,fonttitle=\\bfseries,breakable}

        \\title{\\textbf{\(escapeLaTeX(title))}\(subComment)}
        \\date{\\today}

        \\begin{document}
        \\maketitle
        \\tableofcontents
        \\vspace{1em}

        \(body)\\end{document}
        """
    }

    // MARK: - Escaping & Inline Formatting Helpers

    /// Hyphenation and fixed words of the exported file follow the language of the interface.
    static var documentLanguage: String { Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true && Bundle.main.localizations.contains("de") ? "en" : "de" }

    public static func escapeLaTeX(_ text: String) -> String {
        var s = text
        // Order matters: escape backslash first using a temporary placeholder
        s = s.replacingOccurrences(of: "\\", with: "\u{0001}BS\u{0001}")
        s = s.replacingOccurrences(of: "{", with: "\\{")
        s = s.replacingOccurrences(of: "}", with: "\\}")
        s = s.replacingOccurrences(of: "&", with: "\\&")
        s = s.replacingOccurrences(of: "%", with: "\\%")
        s = s.replacingOccurrences(of: "$", with: "\\$")
        s = s.replacingOccurrences(of: "#", with: "\\#")
        s = s.replacingOccurrences(of: "_", with: "\\_")
        s = s.replacingOccurrences(of: "~", with: "\\textasciitilde{}")
        s = s.replacingOccurrences(of: "^", with: "\\textasciicircum{}")
        s = s.replacingOccurrences(of: "\u{0001}BS\u{0001}", with: "\\textbackslash{}")
        return MathNotation.latexSymbols(in: s)
    }

    public static func escapeTypstContent(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count + 8)
        for ch in text {
            switch ch {
            case "\\", "#", "$", "@", "<", ">", "*", "_", "`", "[", "]", "~":
                out.append("\\")
                out.append(ch)
            default:
                out.append(ch)
            }
        }
        return out
    }

    private static func escapeTypstString(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static func escapeLaTeXPath(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "/")
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func formatTypstInline(_ text: String) -> String {
        // Parse **bold**, `code`, and escape remaining Typst content characters safely
        let segments = splitInlineMarkdown(text)
        return segments.map { seg in
            switch seg {
            case .plain(let t): return escapeTypstContent(t)
            // "*S*ituation" would not end inside a word; the semicolon keeps a following bracket out of the call.
            case .bold(let t): return "#strong[\(escapeTypstContent(t))];"
            case .italic(let t): return "#emph[\(escapeTypstContent(t))];"
            case .code(let t): return "`\(t.replacingOccurrences(of: "`", with: "'").replacingOccurrences(of: lineBreak, with: " "))`"
            }
        }.joined().replacingOccurrences(of: lineBreak, with: "#linebreak();")
    }

    private static func formatHTMLInline(_ text: String) -> String {
        let segments = splitInlineMarkdown(text)
        return segments.map { seg in
            switch seg {
            case .plain(let t): return escapeHTML(t).replacingOccurrences(of: "\n", with: "<br>")
            case .bold(let t): return "<strong>\(escapeHTML(t))</strong>"
            case .italic(let t): return "<em>\(escapeHTML(t))</em>"
            case .code(let t): return "<code>\(escapeHTML(t))</code>"
            }
        }.joined().replacingOccurrences(of: lineBreak, with: "<br>")
    }

    private static func formatLaTeXInline(_ text: String) -> String {
        let segments = splitInlineMarkdown(text)
        return segments.map { seg in
            switch seg {
            case .plain(let t): return escapeLaTeX(t)
            case .bold(let t): return "\\textbf{\(escapeLaTeX(t))}"
            case .italic(let t): return "\\textit{\(escapeLaTeX(t))}"
            case .code(let t): return "\\texttt{\(escapeLaTeX(t))}"
            }
        }.joined().replacingOccurrences(of: lineBreak, with: "\\newline ")
    }

    private enum InlineSegment {
        case plain(String)
        case bold(String)
        case italic(String)
        case code(String)
    }

    /// Stands for the "<br>" that models write into table cells until the format puts in its own.
    private static let lineBreak = "\u{2028}"

    private static func splitInlineMarkdown(_ raw: String) -> [InlineSegment] {
        let text = raw.replacingOccurrences(of: #"\s*<br\s*/?>\s*"#, with: lineBreak, options: [.regularExpression, .caseInsensitive])
        let star = "\u{E000}"
        return splitSegments(StudyTextFinisher.replacingGenderStars(in: text, with: star)).map { segment in
            switch segment {
            case .plain(let t): .plain(t.replacingOccurrences(of: star, with: "*"))
            case .bold(let t): .bold(t.replacingOccurrences(of: star, with: "*"))
            case .italic(let t): .italic(t.replacingOccurrences(of: star, with: "*"))
            case .code(let t): .code(t.replacingOccurrences(of: star, with: "*"))
            }
        }
    }

    private static func splitSegments(_ text: String) -> [InlineSegment] {
        guard let regex = try? NSRegularExpression(pattern: #"\*\*([^*]+)\*\*|`([^`]+)`|\*([^*]+)\*"#) else {
            return [.plain(text)]
        }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        if matches.isEmpty { return [.plain(text)] }
        var out: [InlineSegment] = []
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                out.append(.plain(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))))
            }
            if m.range(at: 1).location != NSNotFound {
                out.append(.bold(ns.substring(with: m.range(at: 1))))
            } else if m.range(at: 2).location != NSNotFound {
                out.append(.code(ns.substring(with: m.range(at: 2))))
            } else if m.range(at: 3).location != NSNotFound {
                out.append(.italic(ns.substring(with: m.range(at: 3))))
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            out.append(.plain(ns.substring(from: cursor)))
        }
        return out
    }

    private static func typstCalloutColors(_ kind: CalloutKind) -> (bg: String, accent: String) {
        switch kind {
        case .merke: return ("#eff6ff", "#1d4ed8")
        case .clinic: return ("#ecfdf5", "#047857")
        case .trap: return ("#fef2f2", "#b91c1c")
        case .guideline: return ("#f5f3ff", "#6d28d9")
        case .background: return ("#f3f4f6", "#374151")
        case .note: return ("#f5f3ff", "#4f46e5")
        }
    }

    private static func buildFigureLookup(_ figures: [StudyFigureManifestEntry]) -> [String: StudyFigureManifestEntry] {
        var map: [String: StudyFigureManifestEntry] = [:]
        for fig in figures {
            map[fig.id] = fig
            map[fig.figureID] = fig
        }
        return map
    }

    private static func matchStandaloneFigureTag(_ trimmed: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"^\[ABB:([A-Za-z0-9_\-]+)\]$"#) else { return nil }
        let ns = trimmed as NSString
        guard let m = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    /// Width of every column, adding up to 1: long texts get more room, but no column less than its longest word needs.
    public static func columnShares(_ headers: [String], _ rows: [[String]]) -> [Double] {
        let columns = max(1, headers.count)
        var least: [Double] = [], wish: [Double] = []
        for i in 0..<columns {
            let cells = ([headers.indices.contains(i) ? headers[i] : ""] + rows.compactMap { $0.indices.contains(i) ? $0[i] : nil }).map { $0.replacingOccurrences(of: "**", with: "") }
            let longestWord = cells.flatMap { $0.split { $0.isWhitespace || $0 == "-" || $0 == "/" || $0 == "<" } }.map(\.count).max() ?? 1
            least.append(min(0.9 / Double(columns), 0.02 + 0.0125 * Double(min(longestWord, 22))))
            wish.append(Double(max(4, cells.reduce(0) { $0 + $1.count } / cells.count)).squareRoot())
        }
        let free = max(0, 1 - least.reduce(0, +)), total = wish.reduce(0, +)
        return zip(least, wish).map { $0 + free * $1 / total }
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|") else { return false }
        let stripped = trimmed.replacingOccurrences(of: "|", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: " ", with: "")
        return stripped.isEmpty && trimmed.contains("-")
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func classifyCallout(_ raw: String) -> (CalloutKind, String) {
        let lower = raw.lowercased()
        let mappings: [(prefixes: [String], kind: CalloutKind)] = [
            (["**merke:**", "merke:", "**merksatz:**", "merksatz:"], .merke),
            (["**klinik / fall:**", "**klinik:**", "**fall:**", "klinik / fall:", "klinik:", "fallbeispiel:"], .clinic),
            (["**prüfungsfalle:**", "**falle:**", "**cave:**", "prüfungsfalle:", "cave:"], .trap),
            (["**leitlinie:**", "**guideline:**", "leitlinie:"], .guideline),
            (["**hintergrund:**", "hintergrund:"], .background),
        ]
        for entry in mappings {
            for p in entry.prefixes {
                if lower.hasPrefix(p) {
                    let body = String(raw.dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    return (entry.kind, body.isEmpty ? raw : body)
                }
            }
        }
        return (.note, raw)
    }
}
