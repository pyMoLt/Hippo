import Foundation
import HippoCore
import HippoEmbedders
import HippoVision
import HippoIPC

// MARK: - Backend (only the running Hippo.app daemon)

/// CLI and MCP deliberately work only while Hippo.app runs with its daemon enabled.
/// Starting/quitting the app (or pausing the daemon) is the on/off switch for AI agents.
enum HippoBackend {
    static var offlineMessage: String {
        T("Hippo ist für Agenten nicht erreichbar: Die App läuft nicht oder der Zugriff ist ausgeschaltet. Starte Hippo oder schalte „Agenten“ in der Seitenleiste ein.",
          "Agents cannot reach Hippo: the app is not running or access is switched off. Start Hippo, or switch on “Agents” in the sidebar.")
    }

    static func send(_ req: IPCRequest) throws -> IPCResponse {
        guard HippoSocketClient.isDaemonRunning() else {
            throw HippoSocketClient.ClientError(offlineMessage)
        }
        var req = req
        req.language = CLILanguage.code
        return try HippoSocketClient.send(req)
    }
}

// MARK: - Argument helpers

struct ParsedArgs {
    var positional: [String] = []
    var flags: [String: String] = [:]
    var switches: Set<String> = []

    static let valueFlags: Set<String> = [
        "--module", "--collection", "--collection-id", "--folder", "--doc", "--kind", "--kinds",
        "--context", "--context-chunks",
        "--window", "--top-k", "--engine", "--page-start", "--page-end", "--pages", "--page", "--before", "--after",
        "--path", "--chunk-id", "--content", "--granularity", "--chunk-granularity", "--max-chars",
        "--max-chars-per-chunk", "--min-score"
    ]

    init(_ args: [String]) {
        var i = 0
        while i < args.count {
            let a = args[i]
            if Self.valueFlags.contains(a), i + 1 < args.count {
                flags[a] = args[i + 1]
                i += 2
            } else if a.hasPrefix("--") {
                switches.insert(a)
                i += 1
            } else {
                positional.append(a)
                i += 1
            }
        }
    }

    func value(_ names: String...) -> String? {
        for n in names { if let v = flags[n] { return v } }
        return nil
    }

    func int(_ names: String...) -> Int? {
        for n in names { if let v = flags[n], let i = Int(v) { return i } }
        return nil
    }

    func has(_ name: String) -> Bool { switches.contains(name) }
}

func splitCSV(_ raw: String?) -> [String]? {
    guard let raw else { return nil }
    let items = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    return items.isEmpty ? nil : items
}

/// "12-18" or "12" -> (12, 18) / (12, 12)
func parsePageRange(_ raw: String?) -> (Int, Int)? {
    guard let raw else { return nil }
    let parts = raw.split(separator: "-").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    if parts.count == 2 { return (parts[0], parts[1]) }
    if parts.count == 1 { return (parts[0], parts[0]) }
    return nil
}

func parseDocumentKinds(_ raw: [String]?) -> [DocumentKind]? {
    guard let raw else { return nil }
    let parsed = raw.compactMap { HippoDeepLink.parseDocumentKind($0) }
    return parsed.isEmpty ? nil : parsed
}

func scopeFromCLI(_ p: ParsedArgs) -> ScopeFilter {
    let useUI: Bool? = p.has("--use-ui-scope") ? true : ((p.has("--all-scope") || p.has("--all")) ? false : nil)
    return ScopeFilter(
        moduleNames: splitCSV(p.value("--module")),
        collectionNames: splitCSV(p.value("--collection")),
        folderNames: splitCSV(p.value("--folder")),
        documentTitles: splitCSV(p.value("--doc")),
        pageStart: p.int("--page-start"),
        pageEnd: p.int("--page-end"),
        documentKinds: parseDocumentKinds(splitCSV(p.value("--kind", "--kinds"))),
        useUISelection: useUI
    )
}

// MARK: - Compact, agent-friendly JSON views

enum AgentJSON {
    static func title(_ raw: String) -> String { HippoTextSanitizer.displayTitle(raw) }

    static func library(_ st: DaemonStatusPayload) -> [String: Any] {
        let tree: [[String: Any]] = st.hierarchy.map { mod in
            [
                "module": mod.name, "id": mod.id, "selected_in_app": mod.isSelectedInUI,
                "collections": mod.collections.map { col -> [String: Any] in
                    var c: [String: Any] = [
                        "collection": col.name, "id": col.id, "selected_in_app": col.isSelectedInUI,
                        "documents": col.directDocuments.map(doc)
                    ]
                    if !col.description.isEmpty { c["description"] = col.description }
                    if !col.folders.isEmpty {
                        c["folders"] = col.folders.map { f -> [String: Any] in
                            ["folder": f.name, "id": f.id, "path": f.path, "selected_in_app": f.isSelectedInUI, "documents": f.documents.map(doc)]
                        }
                    }
                    return c
                }
            ]
        }
        return [
            "engine": st.activeEngine,
            "app_selection": st.activeUIScope.isEmpty ? T("keine (ganze Bibliothek)", "none (entire library)") : st.activeUIScope.summaryDescription,
            "app_selection_applies_to_agents": st.enforceUIScopeForAgents && !st.activeUIScope.isEmpty,
            "guidance": guidance(st),
            "library": tree
        ]
    }

    private static func guidance(_ st: DaemonStatusPayload) -> String {
        if !st.activeUIScope.isEmpty, st.enforceUIScopeForAgents {
            let scope = st.activeUIScope.summaryDescription
            return T("Der Nutzer hat in der App eine Auswahl getroffen (\(scope)). Ohne eigene Filter wird nur darin gesucht. Andere Bereiche erreichst du mit module, collection, folder oder document (Name oder ID aus diesem Baum).",
                     "The user has made a selection in the app (\(scope)). Without filters of your own, only that is searched. Reach other parts with module, collection, folder or document (a name or ID from this tree).")
        }
        return T("Wähle den passenden Bereich aus diesem Baum und übergib module, collection, folder oder document (Name oder ID) an die Suche.",
                 "Pick the part of this tree that fits and pass module, collection, folder or document (a name or ID) to the search.")
    }

    static func doc(_ d: LibraryDocument) -> [String: Any] {
        ["title": title(d.title), "id": d.id, "kind": d.documentKind.rawValue, "pages": d.pageCount, "chunks": d.chunkCount, "figures": d.figureCount]
    }

    static func figure(_ f: FigureResultItem, withDocument: Bool) -> [String: Any] {
        var o: [String: Any] = [
            "figure_id": f.figureID,
            "label": f.label.shownFigureLabel,
            "page": f.pageNumber,
            "image": f.croppedImagePath,
            "markdown": "![\(f.label.shownFigureLabel)](\(f.croppedImagePath))"
        ]
        let cleanedCaption = ChunkDisplayCleaner.clean(f.caption)
        if !cleanedCaption.isEmpty { o["caption"] = cleanedCaption }
        if withDocument {
            o["document"] = title(f.documentTitle)
            o["document_id"] = f.documentID
            o["page_image"] = f.fullPageImagePath
            o["score"] = f.score
            if !f.breadcrumb.isEmpty { o["section"] = title(f.breadcrumb) }
        }
        return o
    }

    static func hit(_ r: SearchResultItem, includeFigures: Bool) -> [String: Any] {
        var o: [String: Any] = [
            "rank": r.rank,
            "score": r.score,
            "chunk_id": r.chunkID,
            "document": title(r.documentTitle),
            "document_id": r.documentID,
            "collection": r.collectionName,
            "page": r.pageNumber,
            "section": title(r.breadcrumb),
            "text": HippoTextSanitizer.cleanText(r.matchedContent),
            "pdf_path": r.documentPath,
            "page_image": r.fullPageImagePath
        ]
        if r.isFigure { o["kind"] = "figure" }
        else if DocumentFormats.isAudioOrVideo(r.documentPath) {
            o["kind"] = "recording"
            if !r.breadcrumb.isEmpty { o["timestamp"] = r.breadcrumb }
        }
        if !r.contextBefore.isEmpty { o["context_before"] = HippoTextSanitizer.cleanText(r.contextBefore) }
        if !r.contextAfter.isEmpty { o["context_after"] = HippoTextSanitizer.cleanText(r.contextAfter) }
        if includeFigures && !r.figuresOnPage.isEmpty {
            o["figures_on_page"] = r.figuresOnPage.map { figure($0, withDocument: false) }
        }
        return o
    }

    static func render(_ resp: IPCResponse, includeFigures: Bool = true) -> Any {
        if !resp.ok { return ["error": resp.error ?? T("Unbekannter Fehler", "Unknown error")] }
        if let st = resp.status { return library(st) }
        if let sr = resp.searchResponse {
            return [
                "query": sr.query, "scope": sr.scope.summaryDescription, "latency_ms": Int(sr.latencyMs.rounded()),
                "results": sr.results.map { hit($0, includeFigures: includeFigures) }
            ] as [String: Any]
        }
        if let fr = resp.figureResponse {
            return [
                "query": fr.query, "scope": fr.scope.summaryDescription,
                "figures": fr.figures.map { figure($0, withDocument: true) }
            ] as [String: Any]
        }
        if let ex = resp.expandedItem { return hit(ex, includeFigures: true) }
        if let ov = resp.documentOverview {
            return [
                "title": title(ov.document.title), "id": ov.document.id, "pdf_path": ov.document.filePath,
                "module": ov.moduleName, "collection": ov.collectionName,
                "pages": ov.document.pageCount, "chunks": ov.document.chunkCount,
                "toc": ov.document.toc.map { ["title": $0.title, "page": $0.pageNumber, "level": $0.level] as [String: Any] },
                "figure_count": ov.figures.count,
                "figures_preview": ov.figures.prefix(15).map { figure($0, withDocument: false) },
                "hint": T("Weitere Abbildungen gezielt über hippo_search_figures oder hippo_get_page_figures mit document=<id> und page=<Seitenzahl> abrufen.", "For more figures use hippo_search_figures, or hippo_get_page_figures with document=<id> and page=<number>.")
            ] as [String: Any]
        }
        if let pt = resp.pageText {
            return [
                "document": title(pt.documentTitle), "document_id": pt.documentID, "page_count": pt.pageCount,
                "pdf_path": pt.documentPath,
                "pages": pt.pages.map { ["page": $0.page, "text": HippoTextSanitizer.cleanText($0.text)] as [String: Any] }
            ] as [String: Any]
        }
        if let d = resp.indexedDocument { return ["indexed": doc(d)] }
        if let b = resp.benchmarkReport {
            return ["hardware": b.hardwareModel, "recommendation": b.recommendation, "text_cosine_parity": b.meanTextCosineSimilarity ?? 0]
        }
        return ["ok": true]
    }

    static func string(_ obj: Any, pretty: Bool = true) -> String {
        let opts: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: opts) else {
            return "{}"
        }
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

// MARK: - CLI entry point

@main
struct HippoCLI {
    static func main() async {
        let args = CLILanguage.settle(Array(CommandLine.arguments.dropFirst()))
        guard let command = args.first else {
            printUsage()
            return
        }
        let p = ParsedArgs(Array(args.dropFirst()))

        if ["--help", "-h", "help"].contains(command) || p.has("--help") {
            printUsage()
            return
        }

        if command == "mcp" {
            await MCPServer().run()
            return
        }

        let json = p.has("--json")
        let compact = p.has("--compact")

        do {
            guard let req = try buildRequest(command: command, p: p) else {
                fputs("\(T("Unbekannter Befehl", "Unknown command")): \(command)\n\n", stderr)
                printUsage()
                Foundation.exit(1)
            }
            let resp = try HippoBackend.send(req)
            if compact {
                print(AgentJSON.string(AgentJSON.render(resp, includeFigures: !p.has("--no-figures"))))
            } else if json {
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                print(String(data: try enc.encode(resp), encoding: .utf8) ?? "{}")
            } else {
                printHuman(resp)
            }
            if !resp.ok { Foundation.exit(1) }
        } catch {
            if json || compact {
                print(AgentJSON.string(["ok": false, "error": "\(error)"]))
            } else {
                fputs("\(T("Fehler", "Error")): \(error)\n", stderr)
            }
            Foundation.exit(1)
        }
    }

    static func buildRequest(command: String, p: ParsedArgs) throws -> IPCRequest? {
        switch command {
        case "status", "library", "tree":
            return IPCRequest(action: .status, source: "cli")

        case "engine":
            let raw = p.value("--engine") ?? p.positional.first ?? ""
            guard let kind = EngineKind(rawValue: raw.lowercased()) else {
                throw HippoSocketClient.ClientError(T("Bitte Engine angeben: hippo-cli engine llama|mlx", "Please name an engine: hippo-cli engine llama|mlx"))
            }
            return IPCRequest(action: .switchEngine, source: "cli", engine: kind)

        case "search", "figures":
            let query = p.positional.joined(separator: " ")
            guard !query.isEmpty else {
                throw HippoSocketClient.ClientError(T("Bitte einen Suchbegriff angeben, z. B. hippo-cli \(command) \"Leitsymptome Diabetes\"", "Please say what to search for, e.g. hippo-cli \(command) \"raft leader election\""))
            }
            let topK = p.int("--top-k") ?? 6
            let engine = p.value("--engine").flatMap { EngineKind(rawValue: $0.lowercased()) }
            if command == "figures" {
                return IPCRequest(action: .figures, source: "cli", query: query, scope: scopeFromCLI(p), topK: topK, engine: engine)
            }
            let contentMode = p.value("--content").flatMap { SearchContentMode(rawValue: $0.lowercased()) }
                ?? (p.has("--no-figures") ? .text : .all)
            return IPCRequest(
                action: .search, source: "cli", query: query, scope: scopeFromCLI(p),
                contextChunks: p.int("--context", "--context-chunks", "--window") ?? 1,
                includeFigures: !p.has("--no-figures"), content: contentMode, topK: topK, engine: engine,
                chunkGranularity: p.value("--granularity", "--chunk-granularity"),
                maxCharsPerChunk: p.int("--max-chars", "--max-chars-per-chunk"),
                minScore: p.value("--min-score").flatMap { Double($0) }
            )

        case "page-figures", "crop-page":
            let doc = p.value("--doc") ?? p.positional.first ?? ""
            guard !doc.isEmpty else {
                throw HippoSocketClient.ClientError(T("Bitte Titel oder ID eines Dokuments angeben, z. B. hippo-cli page-figures \"Distributed_Systems\" --page 19", "Please give the title or ID of a document, e.g. hippo-cli page-figures \"Distributed_Systems\" --page 19"))
            }
            let page = p.int("--page", "--page-start") ?? (p.positional.count >= 2 ? Int(p.positional[1]) : nil) ?? 1
            return IPCRequest(
                action: .pageFigures,
                source: "cli",
                documentQuery: doc,
                pageNumber: page,
                cropIfMissing: true
            )

        case "expand", "context":
            let chunkID = p.value("--chunk-id") ?? p.positional.first ?? ""
            guard !chunkID.isEmpty else { throw HippoSocketClient.ClientError(T("Bitte eine chunk_id angeben.", "Please give a chunk_id.")) }
            return IPCRequest(action: .expand, source: "cli", chunkID: chunkID,
                              beforeChunks: p.int("--before") ?? 2, afterChunks: p.int("--after") ?? 2)

        case "toc", "info", "overview":
            let doc = p.value("--doc") ?? p.positional.joined(separator: " ")
            guard !doc.isEmpty else { throw HippoSocketClient.ClientError(T("Bitte Titel oder ID eines Dokuments angeben.", "Please give the title or ID of a document.")) }
            return IPCRequest(action: .documentOverview, source: "cli", documentQuery: doc)

        case "read":
            let doc = p.value("--doc") ?? p.positional.joined(separator: " ")
            guard !doc.isEmpty else { throw HippoSocketClient.ClientError(T("Bitte Titel oder ID eines Dokuments angeben, z. B. hippo-cli read \"Distributed_Systems\" --pages 3-5", "Please give the title or ID of a document, e.g. hippo-cli read \"Distributed_Systems\" --pages 3-5")) }
            let range = parsePageRange(p.value("--pages")) ?? (p.int("--page-start") ?? 1, p.int("--page-end") ?? p.int("--page-start") ?? 1)
            return IPCRequest(action: .readPages, source: "cli",
                              scope: ScopeFilter(pageStart: range.0, pageEnd: range.1), documentQuery: doc)

        case "index", "ingest":
            let path = p.value("--path") ?? p.positional.first ?? ""
            guard !path.isEmpty else { throw HippoSocketClient.ClientError(T("Bitte --path <Datei oder Ordner> angeben.", "Please give --path <file or folder>.")) }
            let absPath = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: absPath, isDirectory: &isDir) else {
                throw HippoSocketClient.ClientError(T("Pfad nicht gefunden: \(absPath)", "Path not found: \(absPath)"))
            }
            return IPCRequest(
                action: isDir.boolValue ? .indexFolder : .indexPDF, source: "cli", path: absPath,
                collectionID: p.value("--collection-id"), collectionName: p.value("--collection"),
                engine: p.value("--engine").flatMap { EngineKind(rawValue: $0.lowercased()) },
                force: p.has("--force")
            )

        case "benchmark":
            return IPCRequest(action: .benchmark, source: "cli")

        default:
            return nil
        }
    }

    // MARK: Human readable output

    private static func size(_ d: LibraryDocument) -> String { "\(pages(d.pageCount)), \(d.figureCount) \(T("Abb.", "fig."))" }
    private static func pages(_ count: Int) -> String { "\(count) \(T("S.", "pp."))" }
    private static func page(_ number: Int) -> String { "\(T("S.", "p.")) \(number)" }

    static func printHuman(_ resp: IPCResponse) {
        guard resp.ok else {
            fputs("\(T("Fehler", "Error")): \(resp.error ?? T("Unbekannter Fehler", "Unknown error"))\n", stderr)
            return
        }
        let t = AgentJSON.title

        if let st = resp.status {
            print("Hippo  ·  \(T("verbunden mit der App", "connected to the app")) (\(st.socketPath))")
            print("\(T("Suchmodell: ", "Engine:     ")) \(st.activeEngine)")
            let selection = st.activeUIScope.isEmpty ? T("keine – ganze Bibliothek", "none – entire library") : st.activeUIScope.summaryDescription
            print("\(T("App-Auswahl:", "Selection:  ")) \(selection)\(st.enforceUIScopeForAgents ? "" : T(" (gilt nicht für Agenten)", " (does not apply to agents)"))")
            print("")
            for mod in st.hierarchy {
                print("\(mod.isSelectedInUI ? "●" : "○") \(mod.name)  [\(mod.id)]")
                for col in mod.collections {
                    print("   \(col.isSelectedInUI ? "●" : "○") \(col.name)  [\(col.id)] · \(String.documentCount(col.totalDocumentCount))")
                    for fol in col.folders {
                        print("      \(fol.isSelectedInUI ? "●" : "○") 📁 \(fol.name)  [\(fol.id)]")
                        for d in fol.documents { print("         · \(t(d.title))  (\(size(d)))  [\(d.id)]") }
                    }
                    for d in col.directDocuments { print("      · \(t(d.title))  (\(size(d)))  [\(d.id)]") }
                }
            }
        }

        if let sr = resp.searchResponse {
            print("\(T("„\(sr.query)“", "“\(sr.query)”"))  ·  \(sr.results.count) \(T("Treffer", sr.results.count == 1 ? "hit" : "hits"))  ·  \(Int(sr.latencyMs.rounded())) ms  ·  \(sr.scope.summaryDescription)\n")
            for r in sr.results {
                let loc = DocumentFormats.isAudioOrVideo(r.documentPath)
                    ? (r.breadcrumb.isEmpty ? T("Aufnahme", "Recording") : r.breadcrumb)
                    : page(r.pageNumber)
                print("[\(r.rank)] \(t(r.documentTitle)) – \(loc)   (Score \(r.score))")
                if !DocumentFormats.isAudioOrVideo(r.documentPath) && !r.breadcrumb.isEmpty {
                    print("    \(t(r.breadcrumb))")
                }
                print("    chunk_id: \(r.chunkID)")
                let text = HippoTextSanitizer.cleanText(r.matchedContent)
                print(text.split(separator: "\n").map { "    │ \($0)" }.joined(separator: "\n"))
                for f in r.figuresOnPage.prefix(3) { print("    🖼  \(f.label.shownFigureLabel): \(f.croppedImagePath)") }
                print("")
            }
        }

        if let fr = resp.figureResponse {
            print("\(T("Abbildungen für „\(fr.query)“", "Figures for “\(fr.query)”"))  ·  \(fr.scope.summaryDescription)\n")
            for (i, f) in fr.figures.enumerated() {
                print("[\(i + 1)] \(f.label.shownFigureLabel) – \(t(f.documentTitle)), \(page(f.pageNumber))   (Score \(f.score))")
                let cleanedCaption = ChunkDisplayCleaner.clean(f.caption)
                if !cleanedCaption.isEmpty { print("    \(cleanedCaption)") }
                print("    \(f.croppedImagePath)\n")
            }
        }

        if let ex = resp.expandedItem {
            print("\(t(ex.documentTitle)) – \(page(ex.pageNumber))  ·  \(t(ex.breadcrumb))\n")
            if !ex.contextBefore.isEmpty { print("── \(T("davor", "before")) ──\n\(HippoTextSanitizer.cleanText(ex.contextBefore))\n") }
            print("── \(T("Treffer", "hit")) ──\n\(HippoTextSanitizer.cleanText(ex.matchedContent))\n")
            if !ex.contextAfter.isEmpty { print("── \(T("danach", "after")) ──\n\(HippoTextSanitizer.cleanText(ex.contextAfter))") }
        }

        if let ov = resp.documentOverview {
            print("\(t(ov.document.title))  [\(ov.document.id)]")
            print("\(ov.moduleName) › \(ov.collectionName)  ·  \(pages(ov.document.pageCount))  ·  \(ov.document.chunkCount) \(T("Abschnitte", "passages"))  ·  \(ov.figures.count) \(T("Abb.", "fig."))")
            print(ov.document.filePath)
            if !ov.document.toc.isEmpty {
                print("\n\(T("Inhalt", "Contents")):")
                for item in ov.document.toc {
                    print("\(String(repeating: "  ", count: max(0, item.level - 1)))  \(page(item.pageNumber))  \(item.title)")
                }
            }
        }

        if let pt = resp.pageText {
            print("\(t(pt.documentTitle))  (\(pages(pt.pageCount)))\n")
            if pt.pages.isEmpty { print(T("(Kein indizierter Text in diesem Seitenbereich.)", "(No indexed text on these pages.)")) }
            for page in pt.pages {
                print("━━ \(T("Seite", "Page")) \(page.page) ━━\n\(HippoTextSanitizer.cleanText(page.text))\n")
            }
        }

        if let d = resp.indexedDocument {
            print("✓ \(T("Indiziert", "Indexed")): \(t(d.title)) (\(size(d)), \(d.chunkCount) \(T("Abschnitte", "passages")))")
        }

        if let bm = resp.benchmarkReport {
            print("Benchmark (\(bm.hardwareModel))")
            for (name, m) in [("llama.cpp", bm.llamaMetrics), ("MLX", bm.mlxMetrics)] {
                guard let m else { continue }
                print("  \(name): Query p50 \(m.queryLatencyP50Ms) ms · p95 \(m.queryLatencyP95Ms) ms · \(m.batchTextThroughputChunksPerSec) \(T("Abschnitte/s · höchstens", "passages/s · peak")) \(m.peakMemoryMB) MB")
            }
            print("  \(T("Ähnlichkeit der Vektoren", "Similarity of the vectors")): \(bm.meanTextCosineSimilarity ?? 0)  ·  \(T("Gleicher erster Treffer", "Same first hit")): \(bm.topKAgreementRate ?? 0) %")
            print("  \(bm.recommendation)")
        }
    }

    static func printUsage() {
        print(T("""
        hippo-cli – Hippo auf der Kommandozeile und für KI-Agenten

        Bibliothek
          hippo-cli status                          Bibliothek, Suchmodell, Auswahl in der App
          hippo-cli toc "<Dokument>"                Inhaltsverzeichnis und Umfang
          hippo-cli read "<Dokument>" --pages 3-5   Text einzelner Seiten (höchstens 20)

        Suchen
          hippo-cli search "<Frage>" [Filter]       Textstellen und Abbildungen
              --content all|text|figures|tables     was gesucht wird
              --top-k 6                             Zahl der Treffer (höchstens 100)
              --context 1                           Abschnitte davor und danach
              --granularity compact|standard|expanded, --max-chars N, --min-score 0.4, --no-figures
          hippo-cli figures "<Beschreibung>"        nur Abbildungen
          hippo-cli page-figures "<Dokument>" --page 14
                                                    alle Abbildungen einer Seite
          hippo-cli expand <chunk_id> [--before 2] [--after 2]
                                                    mehr Text um einen Treffer

        Filter
          --module, --collection, --folder, --doc   Name oder ID, mehrere mit Komma
          --kind slides|script|book|recording       Art der Dokumente
          --page-start N, --page-end N
          --use-ui-scope                            nur die Auswahl in der App
          --all                                     ganze Bibliothek, auch wenn in der App etwas ausgewählt ist

        Verwalten
          hippo-cli index <Datei oder Ordner> --collection <Name> [--force]
          hippo-cli engine llama|mlx
          hippo-cli benchmark

        Agenten
          hippo-cli mcp                             MCP-Server über stdio

        Ausgabe
          --compact                                 kurzes JSON für Skripte und Agenten
          --json                                    vollständiges JSON
          --lang de|en                              Sprache; sonst die der App

        Hippo muss laufen, und „Agenten“ muss in der Seitenleiste eingeschaltet sein.
        """, """
        hippo-cli – Hippo on the command line and for AI agents

        Library
          hippo-cli status                          library, search model, selection in the app
          hippo-cli toc "<document>"                table of contents and size
          hippo-cli read "<document>" --pages 3-5   text of single pages (20 at most)

        Search
          hippo-cli search "<question>" [filters]   passages and figures
              --content all|text|figures|tables     what to look for
              --top-k 6                             number of hits (100 at most)
              --context 1                           passages before and after
              --granularity compact|standard|expanded, --max-chars N, --min-score 0.4, --no-figures
          hippo-cli figures "<description>"         figures only
          hippo-cli page-figures "<document>" --page 14
                                                    all figures of a page
          hippo-cli expand <chunk_id> [--before 2] [--after 2]
                                                    more text around a hit

        Filters
          --module, --collection, --folder, --doc   name or ID, several with commas
          --kind slides|script|book|recording       type of document
          --page-start N, --page-end N
          --use-ui-scope                            only the selection in the app
          --all                                     entire library, even if something is selected in the app

        Manage
          hippo-cli index <file or folder> --collection <name> [--force]
          hippo-cli engine llama|mlx
          hippo-cli benchmark

        Agents
          hippo-cli mcp                             MCP server over stdio

        Output
          --compact                                 short JSON for scripts and agents
          --json                                    complete JSON
          --lang de|en                              language; otherwise that of the app

        Hippo has to be running, and “Agents” has to be switched on in the sidebar.
        """))
    }
}

// MARK: - MCP server (JSON-RPC 2.0 over stdio)

struct MCPServer {
    static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    static var instructions: String { T("""
    Hippo durchsucht die eigene Bibliothek des Nutzers (Lehrbücher, Folien, Skripte, Aufnahmen) nach Bedeutung und Wortlaut.
    1) hippo_list_library: Bibliothek mit Bereichen, Sammlungen, Ordnern und Dokumenten, dazu die Auswahl in der App.
    2) hippo_search_knowledge: Suche nach Textstellen und Abbildungen.
       - Kurz halten: chunk_granularity "compact" oder max_chars_per_chunk (z. B. 400); min_score (z. B. 0.35–0.5) lässt schwache Treffer weg.
       - Bilder ansehen: include_base64_images true oder hippo_get_page_figures.
    3) hippo_get_page_figures: alle Abbildungen einer Seite als Dateien, auf Wunsch als Bilddaten.
    4) hippo_expand_context und hippo_read_pages: längere Stellen am Stück; hippo_get_document_overview: Inhaltsverzeichnis.
    Nenne zu jeder Fundstelle den Titel des Dokuments und die Seite.
    """, """
    Hippo searches the user's own library (textbooks, slides, scripts, recordings) by meaning and by wording.
    1) hippo_list_library: the library with its areas, collections, folders and documents, and the selection made in the app.
    2) hippo_search_knowledge: search for passages and figures.
       - Keep it short: chunk_granularity "compact" or max_chars_per_chunk (e.g. 400); min_score (e.g. 0.35–0.5) drops weak hits.
       - Look at pictures: include_base64_images true, or hippo_get_page_figures.
    3) hippo_get_page_figures: all figures of a page as files, on request as image data.
    4) hippo_expand_context and hippo_read_pages: longer stretches of text; hippo_get_document_overview: table of contents.
    Name the title of the document and the page for everything you cite.
    """) }

    func run() async {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard let data = trimmed.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data) else {
                send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
                continue
            }
            if let batch = parsed as? [[String: Any]] {
                for msg in batch { await handle(msg) }
            } else if let msg = parsed as? [String: Any] {
                await handle(msg)
            }
        }
    }

    private func handle(_ msg: [String: Any]) async {
        let method = msg["method"] as? String ?? ""
        let id = msg["id"]
        let params = msg["params"] as? [String: Any] ?? [:]
        // Notifications (no id) never get a response.
        guard let id, !(id is NSNull) else { return }

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            let version = Self.supportedVersions.contains(requested) ? requested : Self.supportedVersions[0]
            reply(id, [
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "hippo", "title": T("Hippo Fachbibliothek", "Hippo library"), "version": "2.0.0"],
                "instructions": Self.instructions
            ])
        case "ping":
            reply(id, [:])
        case "tools/list":
            reply(id, ["tools": Self.tools])
        case "resources/list":
            reply(id, ["resources": [Any]()])
        case "resources/templates/list":
            reply(id, ["resourceTemplates": [Any]()])
        case "prompts/list":
            reply(id, ["prompts": [Any]()])
        case "tools/call":
            await callTool(id: id, params: params)
        default:
            send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]])
        }
    }

    private func callTool(id: Any, params: [String: Any]) async {
        var name = params["name"] as? String ?? ""
        // Agents configured before the rename still call `cortex_*`.
        if name.hasPrefix("cortex_") { name = "hippo_" + name.dropFirst("cortex_".count) }
        let args = params["arguments"] as? [String: Any] ?? [:]

        let req: IPCRequest
        var includeFigures = true
        var includeBase64Images = false
        do {
            switch name {
            case "hippo_list_library":
                req = IPCRequest(action: .status, source: "mcp")
            case "hippo_get_document_overview":
                req = IPCRequest(action: .documentOverview, source: "mcp", documentQuery: try requireString(args, "document", "document_title", "document_id", "document_name"))
            case "hippo_search_knowledge":
                includeFigures = bool(args["include_figures"]) ?? true
                includeBase64Images = bool(args["include_base64_images"]) ?? false
                let contentMode = (args["content"] as? String).flatMap { SearchContentMode(rawValue: $0.lowercased()) }
                    ?? (includeFigures ? .all : .text)
                req = IPCRequest(
                    action: .search, source: "mcp", query: try requireString(args, "query"), scope: scope(args),
                    contextChunks: min(5, max(0, int(args["context_chunks"]) ?? 1)), includeFigures: includeFigures,
                    content: contentMode, topK: min(30, max(1, int(args["top_k"]) ?? 6)), engine: engine(args),
                    chunkGranularity: args["chunk_granularity"] as? String,
                    maxCharsPerChunk: int(args["max_chars_per_chunk"]),
                    minScore: double(args["min_score"])
                )
            case "hippo_search_figures":
                includeBase64Images = bool(args["include_base64_images"]) ?? false
                req = IPCRequest(action: .figures, source: "mcp", query: try requireString(args, "query"), scope: scope(args),
                                 topK: min(30, max(1, int(args["top_k"]) ?? 6)), engine: engine(args))
            case "hippo_get_page_figures":
                let doc = try requireString(args, "document", "document_id", "document_title", "document_name")
                let page = int(args["page"] ?? args["page_number"] ?? args["page_start"]) ?? 1
                let cropIfMissing = bool(args["crop_if_missing"]) ?? true
                includeBase64Images = bool(args["include_base64_images"]) ?? false
                req = IPCRequest(
                    action: .pageFigures,
                    source: "mcp",
                    documentQuery: doc,
                    pageNumber: page,
                    cropIfMissing: cropIfMissing
                )
            case "hippo_expand_context":
                req = IPCRequest(action: .expand, source: "mcp", chunkID: try requireString(args, "chunk_id"),
                                 beforeChunks: min(10, max(0, int(args["before"]) ?? 2)),
                                 afterChunks: min(10, max(0, int(args["after"]) ?? 2)))
            case "hippo_read_pages":
                let start = int(args["page_start"] ?? args["page"]) ?? 1
                let end = int(args["page_end"]) ?? start
                req = IPCRequest(action: .readPages, source: "mcp", scope: ScopeFilter(pageStart: start, pageEnd: end),
                                 documentQuery: try requireString(args, "document", "document_title", "document_id", "document_name"))
            case "hippo_switch_engine":
                guard let eng = engine(args) else { throw ToolError(T("Parameter 'engine' muss 'llama' oder 'mlx' sein.", "The parameter 'engine' has to be 'llama' or 'mlx'.")) }
                req = IPCRequest(action: .switchEngine, source: "mcp", engine: eng)
            default:
                send(["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "Unknown tool: \(name)"]])
                return
            }
        } catch {
            reply(id, ["content": [["type": "text", "text": "\(error)"]], "isError": true])
            return
        }

        do {
            let resp = try HippoBackend.send(req)
            let body = AgentJSON.render(resp, includeFigures: includeFigures)
            var contentBlocks: [[String: Any]] = [["type": "text", "text": AgentJSON.string(body, pretty: false)]]
            if includeBase64Images {
                var imagesToInclude: [String] = []
                if let figs = resp.figureResponse?.figures {
                    imagesToInclude.append(contentsOf: figs.prefix(4).map(\.croppedImagePath))
                } else if let topHit = resp.searchResponse?.results.first {
                    imagesToInclude.append(contentsOf: topHit.figuresOnPage.prefix(3).map(\.croppedImagePath))
                }
                for path in imagesToInclude {
                    if let data = try? Data(contentsOf: URL(fileURLWithPath: path)) {
                        contentBlocks.append([
                            "type": "image",
                            "data": data.base64EncodedString(),
                            "mimeType": "image/png"
                        ])
                    }
                }
            }
            // Compact JSON keeps agent context usage low.
            reply(id, ["content": contentBlocks, "isError": !resp.ok])
        } catch {
            reply(id, ["content": [["type": "text", "text": "\(T("Fehler", "Error")): \(error)"]], "isError": true])
        }
    }

    // MARK: Argument parsing

    struct ToolError: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }

    private func requireString(_ args: [String: Any], _ keys: String...) throws -> String {
        for k in keys {
            if let s = args[k] as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty { return s }
        }
        throw ToolError(T("Pflichtparameter '\(keys[0])' fehlt.", "The required parameter '\(keys[0])' is missing."))
    }

    private func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let s = v as? String { return Int(s) }
        return nil
    }

    private func double(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s) }
        return nil
    }

    private func bool(_ v: Any?) -> Bool? {
        if let b = v as? Bool { return b }
        if let s = v as? String { return ["true", "1", "yes", "ja"].contains(s.lowercased()) }
        return nil
    }

    private func list(_ v: Any?) -> [String]? {
        if let s = v as? String { return splitCSV(s) }
        if let arr = v as? [Any] {
            let items = arr.compactMap { $0 as? String }.flatMap { splitCSV($0) ?? [] }
            return items.isEmpty ? nil : items
        }
        return nil
    }

    private func engine(_ args: [String: Any]) -> EngineKind? {
        (args["engine"] as? String).flatMap { EngineKind(rawValue: $0.lowercased()) }
    }

    private func scope(_ args: [String: Any]) -> ScopeFilter {
        ScopeFilter(
            moduleNames: list(args["module"] ?? args["modules"]),
            collectionNames: list(args["collection"] ?? args["collections"]),
            folderNames: list(args["folder"] ?? args["folders"]),
            documentTitles: list(args["document"] ?? args["documents"]),
            pageStart: int(args["page_start"]),
            pageEnd: int(args["page_end"]),
            documentKinds: parseDocumentKinds(list(args["document_kinds"] ?? args["kind"] ?? args["kinds"])),
            useUISelection: bool(args["use_ui_selection"])
        )
    }

    // MARK: Output

    private func reply(_ id: Any, _ result: [String: Any]) {
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func send(_ msg: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: msg, options: [.withoutEscapingSlashes]),
              let str = String(data: data, encoding: .utf8) else { return }
        print(str)
        fflush(stdout)
    }

    // MARK: Tool definitions

    static var scopeProperties: [String: Any] { [
        "module": ["type": "string", "description": T("Bereich (Name oder ID), mehrere mit Komma", "Area (name or ID), several with commas")],
        "collection": ["type": "string", "description": T("Sammlung, z. B. 'Verteilte Systeme' (Name oder ID), mehrere mit Komma", "Collection, e.g. 'Distributed Systems' (name or ID), several with commas")],
        "folder": ["type": "string", "description": T("Ordner (Name, Pfad oder ID)", "Folder (name, path or ID)")],
        "document": ["type": "string", "description": T("Einzelne Dokumente: Titel oder ID, mehrere mit Komma", "Single documents: title or ID, several with commas")],
        "document_kinds": ["type": "string", "description": T("Art der Dokumente: slides, script, book, recording (mit Komma)", "Type of document: slides, script, book, recording (with commas)")],
        "use_ui_selection": ["type": "boolean", "description": T("true: nur in der Auswahl der App suchen. false: diese Auswahl nicht beachten.", "true: search only the selection made in the app. false: ignore that selection.")]
    ] }

    static var tools: [[String: Any]] {
        let readOnly: [String: Any] = ["readOnlyHint": true, "openWorldHint": false]
        var searchProps = scopeProperties
        searchProps["query"] = ["type": "string", "description": T("Frage oder Fachbegriff in natürlicher Sprache", "Question or term in natural language")]
        searchProps["content"] = ["type": "string", "enum": ["all", "text", "figures", "tables"], "description": T("Was gesucht wird: 'all' (Text und Abbildungen, Standard), 'text', 'figures' oder 'tables'", "What to look for: 'all' (text and figures, default), 'text', 'figures' or 'tables'")]
        searchProps["page_start"] = ["type": "integer", "description": T("Nur ab dieser Seite", "Only from this page on")]
        searchProps["page_end"] = ["type": "integer", "description": T("Nur bis zu dieser Seite", "Only up to this page")]
        searchProps["context_chunks"] = ["type": "integer", "description": T("Abschnitte davor und danach (0–5, Standard 1)", "Passages before and after (0–5, default 1)")]
        searchProps["top_k"] = ["type": "integer", "description": T("Zahl der Treffer (1–30, Standard 6)", "Number of hits (1–30, default 6)")]
        searchProps["include_figures"] = ["type": "boolean", "description": T("Abbildungen der Fundseite mitliefern (Standard true)", "Include the figures of the page (default true)")]
        searchProps["include_base64_images"] = ["type": "boolean", "description": T("Abbildungen der Seite zusätzlich als Bilddaten (Base64) liefern (Standard false)", "Also return the figures of the page as image data (Base64) (default false)")]
        searchProps["chunk_granularity"] = [
            "type": "string",
            "enum": ["compact", "standard", "expanded"],
            "description": T("Länge der Auszüge: 'compact' (etwa 300 Zeichen, spart Kontext), 'standard' (ganzer Abschnitt, 800–1200 Zeichen), 'expanded' (mit den Abschnitten davor und danach)", "Length of the excerpts: 'compact' (about 300 characters, saves context), 'standard' (whole passage, 800–1200 characters), 'expanded' (with the passages before and after)")
        ]
        searchProps["max_chars_per_chunk"] = [
            "type": "integer",
            "description": T("Höchstens so viele Zeichen je Abschnitt (z. B. 400 oder 800)", "At most this many characters per passage (e.g. 400 or 800)")
        ]
        searchProps["min_score"] = [
            "type": "number",
            "description": T("Mindestwert (0.0 bis 1.0), lässt schwache Treffer weg", "Minimum score (0.0 to 1.0), drops weak hits")
        ]

        var figureProps = scopeProperties
        figureProps["query"] = ["type": "string", "description": T("Beschreibung der gesuchten Abbildung, Tabelle oder des Schemas", "Description of the figure, table or diagram")]
        figureProps["top_k"] = ["type": "integer", "description": T("Zahl der Abbildungen (1–30, Standard 6)", "Number of figures (1–30, default 6)")]
        figureProps["include_base64_images"] = ["type": "boolean", "description": T("Bilder zusätzlich als Bilddaten (Base64) liefern (Standard false)", "Also return the pictures as image data (Base64) (default false)")]

        return [
            [
                "name": "hippo_list_library",
                "title": T("Bibliothek anzeigen", "Show the library"),
                "description": T("Zuerst aufrufen. Liefert die Bibliothek (Bereich → Sammlung → Ordner → Dokument) mit IDs, Seiten- und Abbildungszahlen und die Auswahl des Nutzers in der App.", "Call this first. Returns the library (area → collection → folder → document) with IDs, numbers of pages and figures, and the selection the user has made in the app."),
                "inputSchema": ["type": "object", "properties": [String: Any]()],
                "annotations": readOnly
            ],
            [
                "name": "hippo_search_knowledge",
                "title": T("Textstellen und Abbildungen suchen", "Search passages and figures"),
                "description": T("Sucht nach Bedeutung und Wortlaut in Text und Abbildungen. Jeder Treffer enthält Text, Dokument, Seite, Kapitel, chunk_id, benachbarte Abschnitte und die Abbildungen der Seite (figures_on_page). Mit chunk_granularity oder max_chars_per_chunk bleiben die Antworten kurz, min_score lässt schwache Treffer weg, include_base64_images liefert Bilddaten. Ohne Filter gilt die Auswahl in der App, sonst die ganze Bibliothek.", "Searches text and figures by meaning and by wording. Every hit has its text, document, page, chapter, chunk_id, neighbouring passages and the figures of the page (figures_on_page). chunk_granularity or max_chars_per_chunk keep the answers short, min_score drops weak hits, include_base64_images adds image data. Without filters the selection in the app applies, otherwise the entire library."),
                "inputSchema": ["type": "object", "properties": searchProps, "required": ["query"]],
                "annotations": readOnly
            ],
            [
                "name": "hippo_search_figures",
                "title": T("Abbildungen suchen", "Search figures"),
                "description": T("Sucht Abbildungen, Diagramme und Tabellen. Liefert Bilddateien (image, page_image), Markdown, Bildunterschrift, Dokument und Seite.", "Searches figures, diagrams and tables. Returns image files (image, page_image), Markdown, caption, document and page."),
                "inputSchema": ["type": "object", "properties": figureProps, "required": ["query"]],
                "annotations": readOnly
            ],
            [
                "name": "hippo_get_page_figures",
                "title": T("Abbildungen einer Seite", "Figures of a page"),
                "description": T("Liefert alle Abbildungen, Diagramme und Tabellen einer Seite als Dateien und als Markdown. Fehlen sie noch, schneidet Hippo sie dabei aus. Mit include_base64_images auch als Bilddaten.", "Returns all figures, diagrams and tables of a page as files and as Markdown. If they do not exist yet, Hippo cuts them out. With include_base64_images also as image data."),
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "document": ["type": "string", "description": T("Titel, ID oder Pfad des Dokuments (z. B. aus einem Treffer)", "Title, ID or path of the document (e.g. from a hit)")],
                        "page": ["type": "integer", "description": T("Seite, gezählt ab 1", "Page, counted from 1")],
                        "include_base64_images": ["type": "boolean", "description": T("Bilder zusätzlich als Bilddaten (Base64) liefern (Standard false)", "Also return the pictures as image data (Base64) (default false)")]
                    ],
                    "required": ["document", "page"]
                ],
                "annotations": readOnly
            ],
            [
                "name": "hippo_expand_context",
                "title": T("Mehr Text um einen Treffer", "More text around a hit"),
                "description": T("Liefert die Abschnitte vor und nach einer chunk_id (oder fig:<figure_id>) aus einem Suchergebnis.", "Returns the passages before and after a chunk_id (or fig:<figure_id>) from a search result."),
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "chunk_id": ["type": "string", "description": T("chunk_id aus hippo_search_knowledge, auch fig:<id>", "chunk_id from hippo_search_knowledge, also fig:<id>")],
                        "before": ["type": "integer", "description": T("Abschnitte davor (0–10, Standard 2)", "Passages before (0–10, default 2)")],
                        "after": ["type": "integer", "description": T("Abschnitte danach (0–10, Standard 2)", "Passages after (0–10, default 2)")]
                    ],
                    "required": ["chunk_id"]
                ],
                "annotations": readOnly
            ],
            [
                "name": "hippo_read_pages",
                "title": T("Seiten lesen", "Read pages"),
                "description": T("Liest den Text eines Seitenbereichs (höchstens 20 Seiten je Aufruf), z. B. ein ganzes Kapitel.", "Reads the text of a range of pages (20 pages at most per call), e.g. a whole chapter."),
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "document": ["type": "string", "description": T("Titel oder ID des Dokuments", "Title or ID of the document")],
                        "page_start": ["type": "integer", "description": T("Erste Seite (Standard 1)", "First page (default 1)")],
                        "page_end": ["type": "integer", "description": T("Letzte Seite (Standard = page_start)", "Last page (default = page_start)")]
                    ],
                    "required": ["document"]
                ],
                "annotations": readOnly
            ],
            [
                "name": "hippo_get_document_overview",
                "title": T("Inhaltsverzeichnis", "Table of contents"),
                "description": T("Inhaltsverzeichnis mit Seitenzahlen, Umfang und Abbildungen eines Dokuments.", "Table of contents with page numbers, size and figures of a document."),
                "inputSchema": [
                    "type": "object",
                    "properties": ["document": ["type": "string", "description": T("Titel oder ID des Dokuments", "Title or ID of the document")]],
                    "required": ["document"]
                ],
                "annotations": readOnly
            ],
            [
                "name": "hippo_switch_engine",
                "title": T("Rechenweg der Suche wechseln", "Switch the search engine"),
                "description": T("Wechselt zwischen 'llama' (llama.cpp) und 'mlx' (MLX). Nur für Vergleiche nötig.", "Switches between 'llama' (llama.cpp) and 'mlx' (MLX). Only needed for comparisons."),
                "inputSchema": [
                    "type": "object",
                    "properties": ["engine": ["type": "string", "enum": ["llama", "mlx"]]],
                    "required": ["engine"]
                ],
                "annotations": ["readOnlyHint": false, "idempotentHint": true, "openWorldHint": false]
            ]
        ]
    }
}
