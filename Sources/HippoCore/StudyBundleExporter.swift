import Foundation

/// Everything that has been worked out about a document or a subject, as one readable file: progress and plan, own
/// highlights and notes, artifacts with their sources, and flashcards.
public enum StudyBundleExporter {
    public struct Bundle: Sendable {
        public var title: String
        public var documents: [LibraryDocument]
        public var progress: [String: DocumentProgress]
        public var plans: [StudyPlan]
        public var annotations: [ReaderAnnotation]
        public var artifacts: [StudyArtifact]
        public var cards: [StudyCard]

        public init(title: String, documents: [LibraryDocument], progress: [String: DocumentProgress] = [:], plans: [StudyPlan] = [], annotations: [ReaderAnnotation] = [],
                    artifacts: [StudyArtifact] = [], cards: [StudyCard] = []) {
            self.title = title
            self.documents = documents
            self.progress = progress
            self.plans = plans
            self.annotations = annotations
            self.artifacts = artifacts
            self.cards = cards
        }

        public var isEmpty: Bool { documents.isEmpty && artifacts.isEmpty && plans.isEmpty }
    }

    public struct Result: Sendable {
        public var folder: URL
        public var markdown: URL
        /// Text and pictures of the PDF.
        public var printed: String
        public var figures: [StudyFigureManifestEntry]
        /// nil: Typst is not installed or failed; the caller renders the PDF another way.
        public var pdf: URL?
        public var files: Int
    }

    /// Collects what belongs to the documents. An artifact belongs to them when it was made from one of them or cites one.
    public static func collect(db: HippoDatabase, title: String, documents: [LibraryDocument]) throws -> Bundle {
        let ids = Set(documents.map(\.id))
        let progress = try db.allDocumentProgress().filter { ids.contains($0.key) }
        let annotations = try documents.flatMap { try db.listAnnotations(documentID: $0.id) }
        let artifacts = try db.listStudyArtifacts(limit: 5000).filter { artifact in
            guard artifact.lifecycleState != .trashed, artifact.kind != .studyPlan else { return false }
            if ids.contains(artifact.documentID) { return true }
            let cited = Set(artifact.anchors.map(\.documentID))
            // A sheet about the whole library that quotes this document once does not belong to it.
            return !cited.isEmpty && cited.intersection(ids).count * 2 >= cited.count
        }
        let plans = try db.listStudyPlans().filter { plan in
            let own = plan.documentIDs
            return !own.isEmpty && own.intersection(ids).count * 2 >= own.count
        }
        return Bundle(title: title, documents: documents, progress: progress, plans: plans, annotations: annotations, artifacts: artifacts,
                      cards: documents.isEmpty ? [] : try db.listStudyCards(documentIDs: Array(ids), limit: 5000))
    }

    // MARK: Markdown

    public static func markdown(_ bundle: Bundle, now: Date = Date(), withPictures: Bool = false) -> String {
        let group = GroupProgress(documentIDs: bundle.documents.map(\.id), progress: bundle.progress)
        var out = ["# \("Lernpaket".localizedText()): \(bundle.title)", "",
                   "*\("Stand: %@".localizedText(now.formatted(date: .long, time: .omitted))) · \("%@ Dokumente".localizedText("\(group.total)")) · \("%@ / %@ gelernt (%@ %%)".localizedText("\(group.learned)", "\(group.total)", "\(group.learnedPercent)"))*", ""]

        out += ["## \("Lernfortschritt".localizedText())", ""]
        out += ["| \("Dokument".localizedText()) | \("Seiten".localizedText()) | \("Stand".localizedText()) | \("Lesezeit".localizedText()) |", "|---|---|---|---|"]
        for document in bundle.documents {
            let state = bundle.progress[document.id]
            let status = (state?.status ?? .unread).displayName.localizedText()
            let percent = state.map { $0.status == .inProgress ? " (\(Int(($0.fraction * 100).rounded())) %)" : "" } ?? ""
            let minutes = Int((state?.readSeconds ?? 0) / 60)
            out.append("| \(cell(HippoTextSanitizer.displayTitle(document.title))) | \(document.pageCount) | \(status)\(percent) | \(minutes > 0 ? "\(minutes) min" : "–") |")
        }
        out.append("")

        for plan in bundle.plans { out += [shifted(StudyPlanService.markdown(plan, progress: bundle.progress), by: 1, prefix: "Lernplan".localizedText() + ": "), ""] }

        let marks = bundle.annotations.filter { $0.kind != .bookmark && (!$0.selectedText.isEmpty || !$0.noteText.isEmpty) }
        if !marks.isEmpty {
            out += ["## \("Markierungen & Notizen".localizedText())", ""]
            for document in bundle.documents {
                let own = marks.filter { $0.documentID == document.id }.sorted { ($0.pageNumber, $0.createdAt) < ($1.pageNumber, $1.createdAt) }
                guard !own.isEmpty else { continue }
                out += ["### \(HippoTextSanitizer.displayTitle(document.title))", ""]
                for mark in own {
                    let text = mark.selectedText.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    out.append("- **S. \(mark.pageNumber)**\(text.isEmpty ? "" : " – „\(text)“")")
                    let note = mark.noteText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !note.isEmpty { out.append("  - \("Notiz".localizedText()): \(note.replacingOccurrences(of: "\n", with: "\n    "))") }
                }
                out.append("")
            }
        }

        if !bundle.artifacts.isEmpty {
            out += ["## \("Artefakte".localizedText())", ""]
            for artifact in bundle.artifacts {
                out += ["### \(artifact.title)", "", "*\(artifact.kind.displayName.localizedText()) · \(Date(timeIntervalSince1970: artifact.updatedAt).formatted(date: .abbreviated, time: .omitted))*", "",
                        withoutTitle(shifted(withPictures ? artifact.illustratedMarkdown.text : artifact.readableMarkdown, by: 3), title: artifact.title), ""]
            }
        }

        if !bundle.cards.isEmpty {
            out += ["## \("Karteikarten".localizedText())", "", "| \("Frage".localizedText()) | \("Antwort".localizedText()) | \("Quelle".localizedText()) |", "|---|---|---|"]
            for card in bundle.cards {
                let front = card.front.replacingOccurrences(of: #"\{\{c\d+::([^}]+)\}\}"#, with: "[…]", options: .regularExpression)
                let answer = card.back.isEmpty ? card.front.replacingOccurrences(of: #"\{\{c\d+::([^}]+)\}\}"#, with: "$1", options: .regularExpression) : card.back
                out.append("| \(cell(front)) | \(cell(answer)) | \(cell(card.sourceTitle)), S. \(card.pageNumber) |")
            }
            out.append("")
        }
        return out.joined(separator: "\n")
    }

    /// Headings of an inserted text go below the heading it stands under. Lines inside code blocks stay untouched.
    static func shifted(_ markdown: String, by levels: Int, prefix: String = "") -> String {
        var inCode = false
        var isFirst = true
        return markdown.components(separatedBy: "\n").map { line in
            if line.hasPrefix("```") { inCode.toggle() }
            guard !inCode, line.range(of: #"^#{1,6} "#, options: .regularExpression) != nil else { return line }
            let level = line.prefix { $0 == "#" }.count
            let text = line.dropFirst(level + 1)
            defer { isFirst = false }
            return String(repeating: "#", count: min(6, level + levels)) + " " + (isFirst ? prefix : "") + text
        }.joined(separator: "\n")
    }

    /// The artifact usually begins with its own title, which already stands above it.
    private static func withoutTitle(_ markdown: String, title: String) -> String {
        var lines = markdown.components(separatedBy: "\n")
        if let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }), lines[first].hasPrefix("#"),
           lines[first].drop(while: { $0 == "#" || $0 == " " }) == title { lines.removeSubrange(0...first) }
        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    private static func cell(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    // MARK: Files

    /// Writes the bundle into a new folder: the complete text as Markdown and A4 PDF, and each artifact on its own.
    public static func write(_ bundle: Bundle, into parent: URL, now: Date = Date()) throws -> Result {
        let manager = FileManager.default
        let name = "\(fileName(bundle.title)) – \("Lernpaket".localizedText())"
        var folder = parent.appendingPathComponent(name, isDirectory: true)
        var number = 2
        // An earlier export is never overwritten.
        while manager.fileExists(atPath: folder.path) {
            folder = parent.appendingPathComponent("\(name) \(number)", isDirectory: true)
            number += 1
        }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = markdown(bundle, now: now)
        let main = folder.appendingPathComponent("\("Lernpaket".localizedText()).md")
        try text.write(to: main, atomically: true, encoding: .utf8)
        var files = 1

        if !bundle.artifacts.isEmpty {
            let own = folder.appendingPathComponent("Artefakte".localizedText(), isDirectory: true)
            try manager.createDirectory(at: own, withIntermediateDirectories: true)
            var names = Set<String>()
            for artifact in bundle.artifacts {
                var file = fileName(artifact.title)
                while !names.insert(file.lowercased()).inserted { file += " (2)" }
                try artifact.readableMarkdown.write(to: own.appendingPathComponent("\(file).md"), atomically: true, encoding: .utf8)
                files += 1
            }
        }

        let printed = printable(markdown(bundle, now: now, withPictures: true)), figures = bundle.artifacts.flatMap { $0.illustratedMarkdown.figures }
        var pdf: URL?
        if TypstToolchain.isInstalled {
            let target = folder.appendingPathComponent("\("Lernpaket".localizedText()).pdf")
            if (try? StudyDocumentExporter.compileTypstPDF(title: bundle.title, subtitle: "Lernpaket".localizedText(), markdown: printed, figures: figures, to: target)) != nil {
                pdf = target
                files += 1
            }
        }
        return Result(folder: folder, markdown: main, printed: printed, figures: figures, pdf: pdf, files: files)
    }

    /// Text for the PDF: without the title, which stands on its first page already, and with drawn check boxes.
    public static func printable(_ markdown: String) -> String {
        markdown.components(separatedBy: "\n").dropFirst(2).joined(separator: "\n")
            .replacingOccurrences(of: "- [x] ", with: "- ☑ ").replacingOccurrences(of: "- [ ] ", with: "- ☐ ")
    }

    static func fileName(_ title: String) -> String {
        let clean = title.replacingOccurrences(of: ": ", with: " – ").components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|\n")).joined(separator: "-").trimmingCharacters(in: CharacterSet(charactersIn: " .-"))
        return clean.isEmpty ? "Hippo" : String(clean.prefix(90))
    }
}
