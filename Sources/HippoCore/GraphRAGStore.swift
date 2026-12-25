import Foundation
import NaturalLanguage

// MARK: - Model-free Medical & Academic Entity Extractor (Lazy-HippoRAG)

public struct ExtractedEntity: Hashable, Sendable {
    public var canonical: String
    public var display: String
    public var entityType: String
    public var weight: Double

    public init(canonical: String, display: String, entityType: String = "term", weight: Double = 1.0) {
        self.canonical = canonical
        self.display = display
        self.entityType = entityType
        self.weight = weight
    }
}

public struct ExtractedRelationTriple: Hashable, Sendable {
    public var subject: String
    public var relation: String
    public var object: String

    public init(subject: String, relation: String, object: String) {
        self.subject = subject
        self.relation = relation
        self.object = object
    }
}

/// Fast deterministic entity & domain-term extractor using Apple `NaturalLanguage` + German/English medical heuristics.
/// Requires 0 LLM calls and processes ~30 000 chunks in a few seconds.
public enum MedicalTermExtractor {
    private static let stopTerms: Set<String> = [
        // German functional / layout words
        "aber", "alle", "allem", "allen", "aller", "alles", "also", "andere", "anderem", "anderen", "anderer", "anderes",
        "auch", "auf", "aus", "bei", "beim", "bereits", "besonders", "bild", "bzw", "dabei", "dadurch", "dafür", "dagegen",
        "daher", "damit", "danach", "dann", "darauf", "daraus", "darin", "darüber", "darunter", "dass", "dazu", "dein",
        "dem", "den", "denen", "denn", "der", "deren", "des", "deshalb", "dessen", "dich", "die", "dies", "diese", "diesem",
        "diesen", "dieser", "dieses", "doch", "dort", "durch", "eben", "ein", "eine", "einem", "einen", "einer", "eines",
        "einige", "einzelne", "ende", "erst", "erste", "etwa", "falls", "fast", "folge", "folie", "folien", "folgende",
        "frage", "für", "ganz", "gegen", "gehen", "gibt", "gleich", "große", "großen", "gute", "haben", "hatte", "häufig",
        "hier", "hinweis", "hoch", "hohe", "hohen", "ihre", "ihrem", "ihren", "ihrer", "immer", "indem", "inhalt", "insbesondere",
        "jedoch", "jede", "jedem", "jeden", "jeder", "jedes", "jetzt", "kann", "kapitel", "kein", "keine", "keinem", "keinen",
        "kleine", "kommen", "können", "könnte", "kurz", "lang", "lange", "lassen", "laut", "leider", "letzte", "liegt", "machen",
        "manche", "mehr", "meist", "meisten", "merke", "mit", "mittels", "möglich", "muss", "müssen", "nach", "nämlich", "neben",
        "neue", "neuen", "nicht", "nichts", "noch", "nun", "nur", "oben", "oder", "ohne", "punkt", "quelle", "recht", "regel",
        "sehr", "sein", "seine", "seinem", "seinen", "seiner", "seit", "seite", "seiten", "selbst", "sich", "sie", "siehe",
        "sind", "sogar", "solche", "soll", "sollen", "sollte", "sondern", "sonst", "sowie", "sowohl", "später", "stark", "statt",
        "steht", "stelle", "tabelle", "teil", "teile", "thema", "über", "unten", "unter", "usw", "viel", "viele", "vielen",
        "vom", "von", "vor", "vor allem", "während", "wann", "warum", "was", "weder", "wegen", "weil", "weit", "weiter", "weitere",
        "weiteren", "welche", "welchem", "welchen", "welcher", "welches", "wenn", "werden", "weshalb", "wichtig", "wichtige",
        "wie", "wieder", "wird", "wirklich", "wo", "wobei", "wohl", "wurde", "wurden", "zahl", "zeigt", "zeit", "ziel", "zum",
        "zur", "zusammen", "zwar", "zwei", "zwischen", "beispiel", "beispiele", "abbildung", "abbildungen", "übersicht",
        "zusammenfassung", "einleitung", "grundlagen", "allgemein", "allgemeine", "allgemeines", "definition", "einteilung",
        "ursache", "ursachen", "folge", "folgen", "form", "formen", "grad", "stadium", "stadien", "typ", "typen", "wert", "werte",
        // English functional words
        "about", "above", "after", "again", "against", "also", "among", "another", "because", "before", "being", "between",
        "both", "could", "during", "each", "either", "every", "example", "figure", "first", "following", "from", "further",
        "have", "having", "here", "however", "into", "just", "large", "like", "made", "make", "many", "more", "most", "much",
        "must", "neither", "only", "other", "over", "page", "part", "same", "section", "should", "shown", "since", "slide",
        "some", "such", "table", "than", "that", "their", "them", "then", "there", "these", "they", "this", "those", "through",
        "under", "using", "very", "what", "when", "where", "which", "while", "with", "within", "without", "would"
    ]

    public static func canonicalize(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
            .lowercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    /// Extracts up to `maxTerms` high-signal domain terms (abbreviations, medical nouns/compounds, named entities,
    /// and key bigrams) from `text`.
    public static func extract(from text: String, breadcrumb: String = "", maxTerms: Int = 16) -> [ExtractedEntity] {
        let combined = breadcrumb.isEmpty ? text : "\(breadcrumb)\n\(text)"
        guard !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }

        var counts: [String: (display: String, score: Double, type: String)] = [:]

        func record(_ rawDisplay: String, boost: Double = 1.0, explicitType: String? = nil) {
            let trimmed = rawDisplay.trimmingCharacters(in: CharacterSet.alphanumerics.inverted.subtracting(CharacterSet(charactersIn: "-/")))
            guard trimmed.count >= 2, trimmed.count <= 64 else { return }
            let canon = canonicalize(trimmed)
            guard canon.count >= 2, !stopTerms.contains(canon) else { return }
            // Skip pure numbers or date tokens
            if canon.range(of: #"^[\d.,:/%-]+$"#, options: .regularExpression) != nil { return }
            let type = explicitType ?? classifyType(display: trimmed, canonical: canon)
            let specificity = min(2.2, 0.75 + Double(canon.count) / 14.0) * boost
            if var existing = counts[canon] {
                existing.score += specificity
                if trimmed.first?.isUppercase == true && existing.display.first?.isUppercase != true {
                    existing.display = trimmed
                }
                counts[canon] = existing
            } else {
                counts[canon] = (trimmed, specificity, type)
            }
        }

        // 1. Fast regex scan for clinical abbreviations (SHT, HELLP, EKG, HbA1c, IL-6, ACE, NSAR, COPD, etc.)
        let nsText = combined as NSString
        let abbrevPattern = #"\b([A-ZÄÖÜ]{2,7}(?:-[A-Z0-9]{1,4})?|HbA1c|pCO2|pO2|SpO2|FiO2|SaO2|eGFR|hs-CRP|NT-proBNP|β-\w+|α-\w+)\b"#
        if let regex = try? NSRegularExpression(pattern: abbrevPattern) {
            for m in regex.matches(in: combined, range: NSRange(location: 0, length: nsText.length)) {
                let tok = nsText.substring(with: m.range)
                if !["ABB", "TAB", "VGL", "BSW", "BZW", "USW", "PDF", "URL", "WWW", "HTTP", "HTTPS"].contains(tok.uppercased()) {
                    record(tok, boost: 1.45)
                }
            }
        }

        // 2. Apple NaturalLanguage POS & Named-Entity tagging (nouns, proper nouns, domain phrases)
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .nameType])
        tagger.string = combined
        let options: NLTagger.Options = [.omitWhitespace, .omitPunctuation, .omitOther, .joinNames]
        var prevNoun: (text: String, end: String.Index)? = nil

        tagger.enumerateTags(in: combined.startIndex..<combined.endIndex, unit: .word, scheme: .lexicalClass, options: options) { tag, range in
            let token = String(combined[range])
            let canon = canonicalize(token)
            let isCapitalized = token.first?.isUppercase == true
            let isLongCompound = canon.count >= 8 && (tag == .noun || tag == .otherWord || isCapitalized)
            let isNamedOrNoun = (tag == .noun && canon.count >= 4)
                || (isCapitalized && canon.count >= 5 && tag != .verb && tag != .preposition && tag != .conjunction && tag != .pronoun && tag != .determiner)
                || isLongCompound

            if isNamedOrNoun && !stopTerms.contains(canon) {
                let boost = isLongCompound ? 1.25 : 1.0
                record(token, boost: boost)

                // Track clinical adjective/noun bigrams (e.g., "Morbus Crohn", "Diabetes mellitus", "arterielle Hypertonie")
                if let prev = prevNoun,
                   combined.distance(from: prev.end, to: range.lowerBound) <= 2,
                   prev.text.lowercased() != canon {
                    let gap = String(combined[prev.end..<range.lowerBound])
                    if gap == " " || gap == "-" {
                        let phrase = "\(prev.text)\(gap)\(token)"
                        if phrase.count >= 8 && phrase.count <= 52 {
                            record(phrase, boost: 1.35)
                        }
                    }
                }
                prevNoun = (token, range.upperBound)
            } else if tag == .adjective, canon.count >= 5, !stopTerms.contains(canon),
                      isClinicalModifier(canon) {
                prevNoun = (token, range.upperBound)
            } else {
                prevNoun = nil
            }
            return true
        }

        // 3. Breadcrumb heading bonus (chapter/section title terms carry strong topical signal)
        if !breadcrumb.isEmpty {
            let parts = breadcrumb.components(separatedBy: " > ").dropFirst()
            for part in parts {
                let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.count >= 4 && trimmed.count <= 48 && !IndexTextPreparer.isGenericOutlineLabel(trimmed) {
                    record(trimmed, boost: 1.5)
                }
            }
        }

        let sorted = counts
            .map { ExtractedEntity(canonical: $0.key, display: $0.value.display, entityType: $0.value.type, weight: $0.value.score) }
            .sorted { a, b in
                if a.weight != b.weight { return a.weight > b.weight }
                return a.canonical < b.canonical
            }
        return Array(sorted.prefix(maxTerms))
    }

    private static func isClinicalModifier(_ canon: String) -> Bool {
        let prefixes = ["akut", "chron", "arteri", "venös", "diabet", "kardial", "renal", "hepat", "pulmon",
                        "zerebr", "myokard", "bakteri", "viral", "malign", "benign", "primär", "sekundär",
                        "autoimmun", "systol", "diastol", "metabol", "respirator", "toxisch", "ischäm"]
        return prefixes.contains { canon.hasPrefix($0) }
    }

    private static func classifyType(display: String, canonical: String) -> String {
        let drugSuffixes = ["olol", "pril", "sartan", "statin", "mycin", "cillin", "prazol", "sulfat", "formin",
                            "mab", "nib", "zepam", "triptan", "cyclin", "floxacin", "gliptin", "gliflozin",
                            "parin", "xaban", "profen", "phen", "cain", "cortison", "prednisolon", "insulin"]
        if drugSuffixes.contains(where: { canonical.hasSuffix($0) && canonical.count >= $0.count + 2 }) {
            return "drug"
        }
        let condSuffixes = ["itis", "ose", "pathie", "syndrom", "karzinom", "sarkom", "lymphom", "leukämie",
                            "ämie", "tonie", "klampsie", "insuffizienz", "infarkt", "embolie", "thrombose",
                            "stenose", "aneurysma", "ödem", "fibrose", "zirrhose", "nekrose", "sepsis",
                            "azidose", "alkalose", "diabetes", "pneumonie", "meningitis", "epilepsie"]
        if condSuffixes.contains(where: { canonical.hasSuffix($0) && canonical.count >= 6 }) {
            return "condition"
        }
        let labTerms: Set<String> = ["hba1c", "gfr", "egfr", "crp", "hs-crp", "pct", "tsh", "ft3", "ft4", "ldl", "hdl",
                                     "alt", "ast", "ggt", "inr", "ptt", "pco2", "po2", "spo2", "fio2", "troponin",
                                     "d-dimere", "nt-probnp", "bnp", "laktat", "kreatinin", "harnstoff", "bilirubin"]
        if labTerms.contains(canonical) { return "lab" }
        let procTerms: Set<String> = ["ekg", "eeg", "mrt", "ct", "pet-ct", "ercp", "pci", "pcr", "sonographie",
                                      "echokardiographie", "endoskopie", "biopsie", "bronchoskopie", "dialyse",
                                      "intubation", "reanimation", "thorakotomie", "laparoskopie"]
        if procTerms.contains(canonical) || canonical.hasSuffix("graphie") || canonical.hasSuffix("skopie") || canonical.hasSuffix("tomie") {
            return "procedure"
        }
        return "term"
    }
}

// MARK: - Graph-Store (HippoRAG 2 Dual-Node PPR + PathRAG Flow-Pruning)

public struct GraphSearchHit: Equatable, Sendable {
    public var chunkID: String
    public var score: Double
    public var paths: [String]

    public init(chunkID: String, score: Double, paths: [String] = []) {
        self.chunkID = chunkID
        self.score = score
        self.paths = paths
    }
}

/// Engine 3: Local HippoRAG 2 + PathRAG knowledge graph layered on top of Hippo's SQLite chunks and VectorIndex.
/// Supports both Model-free Lazy-HippoRAG (Apple NaturalLanguage + medical term extraction) and optional LLM OpenIE.
public final class GraphRAGStore: @unchecked Sendable {
    public static let shared = GraphRAGStore()

    private let lock = NSLock()
    private var cachedGraph: SparseBipartiteGraph?
    private var cachedDBPath: String = ""
    private var cachedEdgeFingerprint: String = ""

    public init() {}

    public func clearCache() {
        lock.withLock {
            cachedGraph = nil
            cachedEdgeFingerprint = ""
        }
    }

    // MARK: - Build & Incremental Indexing

    /// Builds (or rebuilds) the Graph-Store for `scope` (whole library when empty).
    @discardableResult
    public func rebuild(
        db: HippoDatabase,
        scope: ScopeFilter = ScopeFilter(),
        mode: GraphBuildMode = .fastNLP,
        settings: HippoSettings = HippoSettingsManager.shared.settings,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> HippoDatabase.GraphStoreStats {
        let scopedDocIDs = try db.resolveScopedDocumentIDs(scope)
        let docs = try db.listDocuments().filter { doc in
            guard let allowed = scopedDocIDs else { return true }
            return allowed.contains(doc.id)
        }
        progress?("Bereite Graph-Store für %@ Dokumente vor …".localizedText("\(docs.count)"))
        if scopedDocIDs == nil {
            try db.clearGraphStore()
        } else {
            try db.clearGraphStore(documentIDs: docs.map(\.id))
        }

        // In-memory entity ID map to avoid per-term SELECT roundtrips during bulk build.
        var entityIDByCanonical: [String: Int] = [:]
        try db.query("SELECT id, canonical FROM graph_entities") { stmt in
            entityIDByCanonical[db.colText(stmt, 1)] = db.colInt(stmt, 0)
        }

        var processedDocs = 0
        var totalChunks = 0

        for doc in docs {
            try Task.checkCancellation()
            let chunks = try db.listChunks(documentID: doc.id)
            guard !chunks.isEmpty else {
                processedDocs += 1
                continue
            }

            // First step: entity extraction without a language model per chunk (always runs as the fast backbone).
            var chunkEntities: [(chunk: HippoDatabase.ChunkLocator, entities: [ExtractedEntity])] = []
            chunkEntities.reserveCapacity(chunks.count)
            for ch in chunks {
                let ents = MedicalTermExtractor.extract(from: ch.content, breadcrumb: ch.breadcrumb, maxTerms: 16)
                if !ents.isEmpty { chunkEntities.append((ch, ents)) }
            }

            // Optional second step: LLM OpenIE typed clinical relation extraction via bounded parallel scheduler.
            var llmTriplesByChunk: [String: [ExtractedRelationTriple]] = [:]
            if mode == .llmOpenIE {
                let (concurrency, isRemote) = LLMWorkScheduler.resolvedConcurrency(for: .indexing, settings: settings)
                let docTitle = doc.title
                let extracted: [(String, [ExtractedRelationTriple])] = try await LLMWorkScheduler.shared.runBounded(
                    items: chunks,
                    maxConcurrency: concurrency,
                    isRemote: isRemote,
                    settings: settings
                ) { ch in
                    let triples = await Self.extractLLMTriples(chunk: ch, docTitle: docTitle, settings: settings) ?? []
                    return (ch.id, triples)
                }
                for (chunkID, triples) in extracted where !triples.isEmpty {
                    llmTriplesByChunk[chunkID] = triples
                }
            }

            // Write this document's graph rows in one transaction.
            try db.transaction {
                func ensureEntityID(_ display: String, canonical: String, type: String, sourceMode: String) throws -> Int {
                    if let id = entityIDByCanonical[canonical] { return id }
                    try db.run(
                        """
                        INSERT INTO graph_entities (canonical, display, entity_type, doc_freq, source_mode)
                        VALUES (?, ?, ?, 0, ?)
                        ON CONFLICT(canonical) DO NOTHING
                        """,
                        [.text(canonical), .text(display), .text(type), .text(sourceMode)]
                    )
                    var resolved = 0
                    try db.query("SELECT id FROM graph_entities WHERE canonical = ? LIMIT 1", [.text(canonical)]) { stmt in
                        resolved = db.colInt(stmt, 0)
                    }
                    entityIDByCanonical[canonical] = resolved
                    return resolved
                }

                for (ch, ents) in chunkEntities {
                    var idsForChunk: [(id: Int, weight: Double)] = []
                    idsForChunk.reserveCapacity(ents.count)
                    for ent in ents {
                        let eid = try ensureEntityID(ent.display, canonical: ent.canonical, type: ent.entityType, sourceMode: "nlp")
                        guard eid > 0 else { continue }
                        try db.run(
                            "INSERT OR REPLACE INTO graph_edges (chunk_id, document_id, entity_id, weight) VALUES (?, ?, ?, ?)",
                            [.text(ch.id), .text(doc.id), .int(eid), .double(ent.weight)]
                        )
                        idsForChunk.append((eid, ent.weight))
                    }
                    // Intra-chunk top co-occurrence edges (top 4 entities → max 6 sparse high-signal bridges)
                    let topN = min(4, idsForChunk.count)
                    if topN >= 2 {
                        for i in 0..<topN {
                            for j in (i + 1)..<topN {
                                let a = min(idsForChunk[i].id, idsForChunk[j].id)
                                let b = max(idsForChunk[i].id, idsForChunk[j].id)
                                let w = min(idsForChunk[i].weight, idsForChunk[j].weight) * 0.5
                                try db.run(
                                    """
                                    INSERT INTO graph_relations (source_entity_id, target_entity_id, relation, chunk_id, document_id, weight, source_mode)
                                    VALUES (?, ?, 'cooccurs', ?, ?, ?, 'nlp')
                                    """,
                                    [.int(a), .int(b), .text(ch.id), .text(doc.id), .double(w)]
                                )
                            }
                        }
                    }
                }

                // Store typed LLM OpenIE triples with higher weight (`2.2`) so PathRAG prefers semantic clinical links.
                for (chunkID, triples) in llmTriplesByChunk {
                    for t in triples {
                        let sCanon = MedicalTermExtractor.canonicalize(t.subject)
                        let oCanon = MedicalTermExtractor.canonicalize(t.object)
                        guard sCanon.count >= 2, oCanon.count >= 2, sCanon != oCanon else { continue }
                        let sID = try ensureEntityID(t.subject, canonical: sCanon, type: "term", sourceMode: "llm")
                        let oID = try ensureEntityID(t.object, canonical: oCanon, type: "term", sourceMode: "llm")
                        guard sID > 0, oID > 0 else { continue }
                        try db.run(
                            "INSERT OR IGNORE INTO graph_edges (chunk_id, document_id, entity_id, weight) VALUES (?, ?, ?, 1.8)",
                            [.text(chunkID), .text(doc.id), .int(sID)]
                        )
                        try db.run(
                            "INSERT OR IGNORE INTO graph_edges (chunk_id, document_id, entity_id, weight) VALUES (?, ?, ?, 1.8)",
                            [.text(chunkID), .text(doc.id), .int(oID)]
                        )
                        try db.run(
                            """
                            INSERT INTO graph_relations (source_entity_id, target_entity_id, relation, chunk_id, document_id, weight, source_mode)
                            VALUES (?, ?, ?, ?, ?, 2.2, 'llm')
                            """,
                            [.int(sID), .int(oID), .text(t.relation), .text(chunkID), .text(doc.id)]
                        )
                    }
                }
            }

            processedDocs += 1
            totalChunks += chunks.count
            if processedDocs == docs.count || processedDocs % 15 == 0 {
                progress?("Graph-Store: %@/%@ Dokumente (%@ Abschnitte) …".localizedText("\(processedDocs)", "\(docs.count)", "\(totalChunks)"))
            }
        }

        // Recompute document frequencies once cleanly for IDF weighting.
        try db.execute("""
            UPDATE graph_entities
            SET doc_freq = COALESCE((
                SELECT COUNT(DISTINCT document_id) FROM graph_edges WHERE graph_edges.entity_id = graph_entities.id
            ), 0);
        """)

        clearCache()
        let stats = try db.graphStoreStats()
        progress?("Graph-Store bereit: %@ Begriffe, %@ Verknüpfungen.".localizedText("\(stats.entityCount)", "\(stats.edgeCount)"))
        return stats
    }

    /// Incrementally indexes a single newly imported document into an already built Graph-Store.
    public func indexDocumentIfBuilt(
        db: HippoDatabase,
        documentID: String,
        mode: GraphBuildMode = .fastNLP,
        settings: HippoSettings = HippoSettingsManager.shared.settings
    ) async {
        guard (try? db.graphStoreStats().isBuilt) == true else { return }
        _ = try? await rebuild(
            db: db,
            scope: ScopeFilter(documentIDs: [documentID]),
            mode: mode,
            settings: settings,
            progress: nil
        )
    }

    /// Optional LLM OpenIE triple extraction via `AITask.indexing`.
    static func extractLLMTriples(
        chunk: HippoDatabase.ChunkLocator,
        docTitle: String,
        settings: HippoSettings
    ) async -> [ExtractedRelationTriple]? {
        let system = """
        Extrahiere aus dem Fachabschnitt die wichtigsten fachlichen Beziehungen als Zeilen im Format:
        Subjekt | Relation | Objekt
        Erlaubte Relationen: treats, causes, contraindicates, diagnoses, inhibits, increases, part_of, interacts_with, relates_to.
        treats, contraindicates und diagnoses gelten nur für Medizin. Passt keine genau, nimm relates_to.
        Maximal 6 Zeilen, keine Erklärungen, keine Nummerierung.
        """
        let prompt = "Dokument: \(docTitle)\nAbschnitt (\(chunk.breadcrumb)):\n\(String(chunk.content.prefix(1200)))"
        guard let raw = try? await HippoLLMService.shared.complete(
            task: .indexing, system: system, prompt: prompt, settings: settings, maxTokens: 240
        ) else { return nil }
        return parseLLMTriples(raw)
    }

    public static func parseLLMTriples(_ raw: String) -> [ExtractedRelationTriple] {
        let allowed = Set(["treats", "causes", "contraindicates", "diagnoses", "inhibits", "increases", "part_of", "interacts_with"])
        var out: [ExtractedRelationTriple] = []
        for line in raw.components(separatedBy: .newlines) {
            let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"^[-•*\d.)\s]+"#, with: "", options: .regularExpression)
            let parts = clean.split(separator: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard parts.count == 3 else { continue }
            let subj = parts[0], rel = parts[1].lowercased(), obj = parts[2]
            guard subj.count >= 2, obj.count >= 2, subj.count <= 60, obj.count <= 60 else { continue }
            let normalizedRel = allowed.contains(rel) ? rel : "relates_to"
            out.append(ExtractedRelationTriple(subject: subj, relation: normalizedRel, object: obj))
            if out.count >= 8 { break }
        }
        return out
    }

    // MARK: - Personalized PageRank + PathRAG Search

    /// Runs HippoRAG 2 Dual-Node Personalized PageRank + PathRAG flow-pruning over the graph.
    /// - Parameters:
    ///   - denseSeeds: Top dense passage `(chunkID, cosineScore)` pairs to anchor PPR jointly with query entities.
    public func search(
        db: HippoDatabase,
        query: String,
        denseSeeds: [(chunkID: String, score: Double)],
        allowedDocumentIDs: Set<String>? = nil,
        pageRange: ClosedRange<Int>? = nil,
        topK: Int = 16,
        damping: Double = 0.55,
        iterations: Int = 12
    ) throws -> [GraphSearchHit] {
        guard let graph = try loadOrReuseGraph(db: db), graph.passageCount > 0, graph.entityCount > 0 else {
            return []
        }
        return graph.searchPPR(
            query: query,
            denseSeeds: denseSeeds,
            allowedDocumentIDs: allowedDocumentIDs,
            pageRange: pageRange,
            topK: topK,
            damping: damping,
            iterations: iterations
        )
    }

    private func loadOrReuseGraph(db: HippoDatabase) throws -> SparseBipartiteGraph? {
        var fp = "0-0-0"
        try db.query("SELECT (SELECT count(*) FROM graph_entities), (SELECT count(*) FROM graph_edges), (SELECT count(*) FROM graph_relations)") { stmt in
            fp = "\(db.colInt(stmt, 0))-\(db.colInt(stmt, 1))-\(db.colInt(stmt, 2))"
        }
        if fp.hasPrefix("0-") { return nil }
        if let existing = lock.withLock({ (cachedDBPath == db.path && cachedEdgeFingerprint == fp) ? cachedGraph : nil }) {
            return existing
        }
        let built = try SparseBipartiteGraph.load(from: db)
        lock.withLock {
            cachedGraph = built
            cachedDBPath = db.path
            cachedEdgeFingerprint = fp
        }
        return built
    }
}

// MARK: - In-RAM Sparse Bipartite Graph (Flat CSR Arrays: HippoRAG 2 PPR + PathRAG Flow-Pruning)

final class SparseBipartiteGraph: @unchecked Sendable {
    struct EntityNode {
        let sqlID: Int32
        let canonical: String
        let display: String
        let idf: Float
    }

    struct PassageNode {
        let chunkID: String
        let documentID: String
        let pageNumber: Int32
    }

    struct TypedRelationEdge {
        let targetEntityIdx: Int32
        let relation: String
        let weight: Float
        let isLLM: Bool
    }

    let entities: [EntityNode]
    let passages: [PassageNode]
    let entityIdxByCanonical: [String: Int32]
    /// 4-character prefix index over entity canonical names for O(1) German compound lookup.
    let entityByPrefix4: [String: [Int32]]
    let passageIdxByChunkID: [String: Int32]

    // Flat CSR arrays (zero per-node heap allocations, CPU cache friendly, < 14 MB for 32k chunks)
    let p2eOffsets: [Int32]
    let p2eTargets: [Int32]
    let p2eWeights: [Float]

    let e2pOffsets: [Int32]
    let e2pTargets: [Int32]
    let e2pWeights: [Float]

    let eRelOffsets: [Int32]
    let eRelTargets: [Int32]
    let eRelWeights: [Float]
    let eRelLabels: [String]
    let eRelIsLLM: [Bool]

    let outInvSum: [Float]

    var entityCount: Int { entities.count }
    var passageCount: Int { passages.count }

    private init(
        entities: [EntityNode],
        passages: [PassageNode],
        entityIdxByCanonical: [String: Int32],
        entityByPrefix4: [String: [Int32]],
        passageIdxByChunkID: [String: Int32],
        p2eOffsets: [Int32], p2eTargets: [Int32], p2eWeights: [Float],
        e2pOffsets: [Int32], e2pTargets: [Int32], e2pWeights: [Float],
        eRelOffsets: [Int32], eRelTargets: [Int32], eRelWeights: [Float], eRelLabels: [String], eRelIsLLM: [Bool],
        outInvSum: [Float]
    ) {
        self.entities = entities
        self.passages = passages
        self.entityIdxByCanonical = entityIdxByCanonical
        self.entityByPrefix4 = entityByPrefix4
        self.passageIdxByChunkID = passageIdxByChunkID
        self.p2eOffsets = p2eOffsets
        self.p2eTargets = p2eTargets
        self.p2eWeights = p2eWeights
        self.e2pOffsets = e2pOffsets
        self.e2pTargets = e2pTargets
        self.e2pWeights = e2pWeights
        self.eRelOffsets = eRelOffsets
        self.eRelTargets = eRelTargets
        self.eRelWeights = eRelWeights
        self.eRelLabels = eRelLabels
        self.eRelIsLLM = eRelIsLLM
        self.outInvSum = outInvSum
    }

    static func load(from db: HippoDatabase) throws -> SparseBipartiteGraph {
        var totalDocs = 1
        try db.query("SELECT count(*) FROM documents") { totalDocs = max(1, db.colInt($0, 0)) }

        var entities: [EntityNode] = []
        var sqlToIdx: [Int: Int32] = [:]
        var canonToIdx: [String: Int32] = [:]
        var prefix4: [String: [Int32]] = [:]

        try db.query("SELECT id, canonical, display, doc_freq FROM graph_entities") { stmt in
            let sqlID = db.colInt(stmt, 0)
            let canon = db.colText(stmt, 1)
            let disp = db.colText(stmt, 2)
            let df = max(1, db.colInt(stmt, 3))
            let idf = Float(max(0.15, log(1.0 + Double(totalDocs) / Double(df))))
            let idx = Int32(entities.count)
            entities.append(EntityNode(sqlID: Int32(sqlID), canonical: canon, display: disp, idf: idf))
            sqlToIdx[sqlID] = idx
            canonToIdx[canon] = idx
            if canon.count >= 4 {
                let p4 = String(canon.prefix(4))
                prefix4[p4, default: []].append(idx)
            }
        }

        var passages: [PassageNode] = []
        var chunkToIdx: [String: Int32] = [:]
        try db.query("""
            SELECT DISTINCT ch.id, ch.document_id, ch.page_number
            FROM graph_edges ge
            JOIN chunks ch ON ch.id = ge.chunk_id
        """) { stmt in
            let cid = db.colText(stmt, 0)
            let idx = Int32(passages.count)
            passages.append(PassageNode(chunkID: cid, documentID: db.colText(stmt, 1), pageNumber: Int32(db.colInt(stmt, 2))))
            chunkToIdx[cid] = idx
        }

        let pCount = passages.count
        let eCount = entities.count

        // Collect edges in flat pairs and build CSR arrays in two O(E) passes
        var rawP: [Int32] = []
        var rawE: [Int32] = []
        var rawW: [Float] = []
        var pDeg = [Int32](repeating: 0, count: pCount)
        var eDeg = [Int32](repeating: 0, count: eCount)

        try db.query("SELECT chunk_id, entity_id, weight FROM graph_edges") { stmt in
            let cid = db.colText(stmt, 0)
            let sqlEID = db.colInt(stmt, 1)
            let w = Float(max(0.1, db.colDouble(stmt, 2)))
            guard let pIdx = chunkToIdx[cid], let eIdx = sqlToIdx[sqlEID] else { return }
            let effW = w * entities[Int(eIdx)].idf
            rawP.append(pIdx)
            rawE.append(eIdx)
            rawW.append(effW)
            pDeg[Int(pIdx)] += 1
            eDeg[Int(eIdx)] += 1
        }

        var p2eOffsets = [Int32](repeating: 0, count: pCount + 1)
        for i in 0..<pCount { p2eOffsets[i + 1] = p2eOffsets[i] + pDeg[i] }
        var p2eTargets = [Int32](repeating: 0, count: rawP.count)
        var p2eWeights = [Float](repeating: 0, count: rawP.count)
        var pCursor = p2eOffsets

        var e2pOffsets = [Int32](repeating: 0, count: eCount + 1)
        for i in 0..<eCount { e2pOffsets[i + 1] = e2pOffsets[i] + eDeg[i] }
        var e2pTargets = [Int32](repeating: 0, count: rawP.count)
        var e2pWeights = [Float](repeating: 0, count: rawP.count)
        var eCursor = e2pOffsets

        for i in 0..<rawP.count {
            let p = Int(rawP[i])
            let e = Int(rawE[i])
            let w = rawW[i]
            let pPos = Int(pCursor[p]); pCursor[p] += 1
            p2eTargets[pPos] = Int32(e)
            p2eWeights[pPos] = w
            let ePos = Int(eCursor[e]); eCursor[e] += 1
            e2pTargets[ePos] = Int32(p)
            e2pWeights[ePos] = w
        }

        // Aggregate entity-to-entity relations (LLM triples + top 6 co-occurrence bridges per entity)
        var eRelLists = Array(repeating: [TypedRelationEdge](), count: eCount)
        var cooccurWeight: [UInt64: Float] = [:]
        try db.query("SELECT source_entity_id, target_entity_id, relation, weight, source_mode FROM graph_relations") { stmt in
            guard let a = sqlToIdx[db.colInt(stmt, 0)], let b = sqlToIdx[db.colInt(stmt, 1)], a != b else { return }
            let rel = db.colText(stmt, 2)
            let w = Float(db.colDouble(stmt, 3))
            let isLLM = db.colText(stmt, 4) == "llm"
            if isLLM || rel != "cooccurs" {
                eRelLists[Int(a)].append(TypedRelationEdge(targetEntityIdx: b, relation: rel, weight: max(0.5, w), isLLM: isLLM))
                eRelLists[Int(b)].append(TypedRelationEdge(targetEntityIdx: a, relation: rel, weight: max(0.35, w * 0.7), isLLM: isLLM))
            } else {
                let lo = min(a, b), hi = max(a, b)
                let key = (UInt64(UInt32(lo)) << 32) | UInt64(UInt32(hi))
                cooccurWeight[key, default: 0] += w
            }
        }
        var cooccurLists = Array(repeating: [(Int32, Float)](), count: eCount)
        for (key, sumW) in cooccurWeight {
            let a = Int32(key >> 32)
            let b = Int32(key & 0xFFFF_FFFF)
            let capped = min(4.0, log1p(sumW))
            cooccurLists[Int(a)].append((b, capped))
            cooccurLists[Int(b)].append((a, capped))
        }
        for i in 0..<eCount where !cooccurLists[i].isEmpty {
            let top = cooccurLists[i].sorted { $0.1 > $1.1 }.prefix(6)
            for (nbr, w) in top {
                eRelLists[i].append(TypedRelationEdge(targetEntityIdx: nbr, relation: "cooccurs", weight: w, isLLM: false))
            }
        }

        var eRelOffsets = [Int32](repeating: 0, count: eCount + 1)
        var totalRels = 0
        for i in 0..<eCount {
            totalRels += eRelLists[i].count
            eRelOffsets[i + 1] = Int32(totalRels)
        }
        var eRelTargets: [Int32] = []
        var eRelWeights: [Float] = []
        var eRelLabels: [String] = []
        var eRelIsLLM: [Bool] = []
        eRelTargets.reserveCapacity(totalRels)
        eRelWeights.reserveCapacity(totalRels)
        eRelLabels.reserveCapacity(totalRels)
        eRelIsLLM.reserveCapacity(totalRels)
        for list in eRelLists {
            for edge in list {
                eRelTargets.append(edge.targetEntityIdx)
                eRelWeights.append(edge.weight)
                eRelLabels.append(edge.relation)
                eRelIsLLM.append(edge.isLLM)
            }
        }

        // Precompute inverse out-degree once (avoids division inside every PPR iteration)
        let total = pCount + eCount
        var outInvSum = [Float](repeating: 0, count: total)
        for p in 0..<pCount {
            var s: Float = 0
            let start = Int(p2eOffsets[p]), end = Int(p2eOffsets[p + 1])
            if start < end { for k in start..<end { s += p2eWeights[k] } }
            outInvSum[p] = s > 0 ? (1.0 / s) : 0
        }
        for e in 0..<eCount {
            var s: Float = 0
            let s1 = Int(e2pOffsets[e]), e1 = Int(e2pOffsets[e + 1])
            if s1 < e1 { for k in s1..<e1 { s += e2pWeights[k] } }
            let s2 = Int(eRelOffsets[e]), e2 = Int(eRelOffsets[e + 1])
            if s2 < e2 { for k in s2..<e2 { s += eRelWeights[k] } }
            outInvSum[pCount + e] = s > 0 ? (1.0 / s) : 0
        }

        return SparseBipartiteGraph(
            entities: entities,
            passages: passages,
            entityIdxByCanonical: canonToIdx,
            entityByPrefix4: prefix4,
            passageIdxByChunkID: chunkToIdx,
            p2eOffsets: p2eOffsets, p2eTargets: p2eTargets, p2eWeights: p2eWeights,
            e2pOffsets: e2pOffsets, e2pTargets: e2pTargets, e2pWeights: e2pWeights,
            eRelOffsets: eRelOffsets, eRelTargets: eRelTargets, eRelWeights: eRelWeights,
            eRelLabels: eRelLabels, eRelIsLLM: eRelIsLLM,
            outInvSum: outInvSum
        )
    }

    func searchPPR(
        query: String,
        denseSeeds: [(chunkID: String, score: Double)],
        allowedDocumentIDs: Set<String>?,
        pageRange: ClosedRange<Int>?,
        topK: Int,
        damping: Double,
        iterations: Int
    ) -> [GraphSearchHit] {
        let pCount = passages.count
        let eCount = entities.count
        let total = pCount + eCount
        guard total > 0 else { return [] }

        // 1. O(1) exact & 4-char prefix compound matching (no 100k linear string scan!)
        let extracted = MedicalTermExtractor.extract(from: query, maxTerms: 12)
        let queryTokens = query
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map { MedicalTermExtractor.canonicalize($0) }
            .filter { $0.count >= 3 }

        var matchedEntitySeeds: [(idx: Int, weight: Float)] = []
        var seenEntities = Set<Int>()

        for ent in extracted {
            if let idx32 = entityIdxByCanonical[ent.canonical] {
                let idx = Int(idx32)
                if seenEntities.insert(idx).inserted {
                    matchedEntitySeeds.append((idx, entities[idx].idf * 1.6))
                }
            }
        }
        for tok in queryTokens {
            if let idx32 = entityIdxByCanonical[tok] {
                let idx = Int(idx32)
                if seenEntities.insert(idx).inserted {
                    matchedEntitySeeds.append((idx, entities[idx].idf * 1.4))
                }
            }
        }
        // Prefix-bucketed compound lookup (matches e.g. "präeklampsie" -> "präeklampsiescreening" in < 0.2 ms)
        for tok in queryTokens where tok.count >= 5 {
            let p4 = String(tok.prefix(4))
            if let bucket = entityByPrefix4[p4] {
                var added = 0
                for idx32 in bucket {
                    let idx = Int(idx32)
                    guard !seenEntities.contains(idx) else { continue }
                    let canon = entities[idx].canonical
                    if canon.contains(tok) || (canon.count >= 6 && tok.contains(canon)) {
                        seenEntities.insert(idx)
                        matchedEntitySeeds.append((idx, entities[idx].idf * 0.85))
                        added += 1
                        if added >= 6 || matchedEntitySeeds.count >= 24 { break }
                    }
                }
            }
        }

        // 2. Build sparse personalization seed list (active-frontier PPR!)
        var seedEntries: [(node: Int, weight: Float)] = []
        let entityWeightBudget: Float = matchedEntitySeeds.isEmpty ? 0.0 : (denseSeeds.isEmpty ? 1.0 : 0.62)
        let passageWeightBudget: Float = 1.0 - entityWeightBudget

        if !matchedEntitySeeds.isEmpty && entityWeightBudget > 0 {
            let sumE = matchedEntitySeeds.reduce(Float(0)) { $0 + $1.weight }
            if sumE > 0 {
                for (eIdx, w) in matchedEntitySeeds {
                    seedEntries.append((pCount + eIdx, entityWeightBudget * (w / sumE)))
                }
            }
        }
        if !denseSeeds.isEmpty && passageWeightBudget > 0 {
            let valid = denseSeeds.compactMap { s -> (Int, Float)? in
                guard let pIdx = passageIdxByChunkID[s.chunkID] else { return nil }
                return (Int(pIdx), Float(max(0.01, s.score)))
            }
            let sumP = valid.reduce(Float(0)) { $0 + $1.1 }
            if sumP > 0 {
                for (pIdx, w) in valid {
                    seedEntries.append((pIdx, passageWeightBudget * (w / sumP)))
                }
            }
        }

        let seedSum = seedEntries.reduce(Float(0)) { $0 + $1.weight }
        guard seedSum > 1e-9 else { return [] }
        for i in seedEntries.indices { seedEntries[i].weight /= seedSum }

        // 3. Fast Active-Frontier CSR Power Iteration (only visits nodes with rank > epsilon!)
        let alpha = Float(damping)
        let restart = 1.0 - alpha
        let eps: Float = 1e-5
        let iterCount = max(4, min(8, iterations))

        var rank = [Float](repeating: 0, count: total)
        var next = [Float](repeating: 0, count: total)
        var activeNodes: [Int] = []
        activeNodes.reserveCapacity(4096)
        var nextActive: [Int] = []
        nextActive.reserveCapacity(4096)
        var touchedStamp = [Int32](repeating: 0, count: total)
        var currentStamp: Int32 = 1

        for (node, w) in seedEntries {
            if rank[node] == 0 { activeNodes.append(node) }
            rank[node] += w
        }

        p2eOffsets.withUnsafeBufferPointer { p2eOff in
            p2eTargets.withUnsafeBufferPointer { p2eTgt in
                p2eWeights.withUnsafeBufferPointer { p2eW in
                    e2pOffsets.withUnsafeBufferPointer { e2pOff in
                        e2pTargets.withUnsafeBufferPointer { e2pTgt in
                            e2pWeights.withUnsafeBufferPointer { e2pW in
                                eRelOffsets.withUnsafeBufferPointer { relOff in
                                    eRelTargets.withUnsafeBufferPointer { relTgt in
                                        eRelWeights.withUnsafeBufferPointer { relW in
                                            outInvSum.withUnsafeBufferPointer { invDeg in
                                                for _ in 0..<iterCount {
                                                    currentStamp += 1
                                                    nextActive.removeAll(keepingCapacity: true)

                                                    for (node, w) in seedEntries {
                                                        if touchedStamp[node] != currentStamp {
                                                            touchedStamp[node] = currentStamp
                                                            next[node] = restart * w
                                                            nextActive.append(node)
                                                        } else {
                                                            next[node] += restart * w
                                                        }
                                                    }

                                                    for node in activeNodes {
                                                        let r = rank[node]
                                                        rank[node] = 0
                                                        let inv = invDeg[node]
                                                        guard r > eps, inv > 0 else { continue }
                                                        let factor = alpha * r * inv

                                                        if node < pCount {
                                                            let s = Int(p2eOff[node]), e = Int(p2eOff[node + 1])
                                                            var k = s
                                                            while k < e {
                                                                let dst = pCount + Int(p2eTgt[k])
                                                                let add = factor * p2eW[k]
                                                                if touchedStamp[dst] != currentStamp {
                                                                    touchedStamp[dst] = currentStamp
                                                                    next[dst] = add
                                                                    nextActive.append(dst)
                                                                } else {
                                                                    next[dst] += add
                                                                }
                                                                k += 1
                                                            }
                                                        } else {
                                                            let eIdx = node - pCount
                                                            let s1 = Int(e2pOff[eIdx]), e1 = Int(e2pOff[eIdx + 1])
                                                            var k = s1
                                                            while k < e1 {
                                                                let dst = Int(e2pTgt[k])
                                                                let add = factor * e2pW[k]
                                                                if touchedStamp[dst] != currentStamp {
                                                                    touchedStamp[dst] = currentStamp
                                                                    next[dst] = add
                                                                    nextActive.append(dst)
                                                                } else {
                                                                    next[dst] += add
                                                                }
                                                                k += 1
                                                            }
                                                            let s2 = Int(relOff[eIdx]), e2 = Int(relOff[eIdx + 1])
                                                            k = s2
                                                            while k < e2 {
                                                                let dst = pCount + Int(relTgt[k])
                                                                let add = factor * relW[k]
                                                                if touchedStamp[dst] != currentStamp {
                                                                    touchedStamp[dst] = currentStamp
                                                                    next[dst] = add
                                                                    nextActive.append(dst)
                                                                } else {
                                                                    next[dst] += add
                                                                }
                                                                k += 1
                                                            }
                                                        }
                                                    }
                                                    swap(&rank, &next)
                                                    swap(&activeNodes, &nextActive)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // 4. Filter active passages only (O(|active|) instead of O(pCount)) and normalize scores to [0, 1]
        var scoredPassages: [(idx: Int, score: Float)] = []
        scoredPassages.reserveCapacity(min(activeNodes.count, topK * 4))
        for node in activeNodes where node < pCount {
            let p = passages[node]
            if let allowed = allowedDocumentIDs, !allowed.contains(p.documentID) { continue }
            if let pages = pageRange, !pages.contains(Int(p.pageNumber)) { continue }
            let sc = rank[node]
            if sc > 1e-8 {
                scoredPassages.append((node, sc))
            }
        }
        scoredPassages.sort { $0.score > $1.score }
        let topEntries = Array(scoredPassages.prefix(max(1, topK)))
        let maxScore = topEntries.first?.score ?? 1.0

        // 5. PathRAG Flow-Pruning on CSR arrays
        let queryEntitySet = Set(matchedEntitySeeds.map(\.idx))
        return topEntries.map { entry in
            let normScore = maxScore > 0 ? Double(entry.score / maxScore) : 0
            let paths = extractPaths(forPassage: entry.idx, queryEntities: queryEntitySet, rank: rank, pCount: pCount)
            return GraphSearchHit(chunkID: passages[entry.idx].chunkID, score: normScore, paths: paths)
        }
    }

    /// "→ hemmt →" for a relation named by the language model, a plain arrow for an unnamed one.
    static func arrow(_ relation: String, isDirected: Bool) -> String {
        guard isDirected else { return "↔" }
        let word: String
        switch relation {
        case "causes": word = "verursacht".localizedText()
        case "inhibits": word = "hemmt".localizedText()
        case "increases": word = "steigert".localizedText()
        case "part_of": word = "gehört zu".localizedText()
        case "interacts_with": word = "wirkt zusammen mit".localizedText()
        // Small models name "treats", "contraindicates" and "diagnoses" also where they make no sense
        // ("B-tree treats transactions"). A wrong word is worse than none.
        default: return "→"
        }
        return "→ \(word) →"
    }

    private func name(_ entity: Int) -> String { entities[entity].display.replacingOccurrences(of: "_", with: " ") }

    /// Words of a term, for comparing "Kawasaki" with "Kawasaki-Syndrom".
    static func words(_ term: String) -> Set<String> {
        Set(term.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
    }

    /// A connection says something only if it joins different terms: none contained in another one
    /// ("Kawasaki ↔ Kawasaki-Syndrom") nor two halves of one term ("Kawasaki ↔ Syndrom").
    static func isTelling(_ chain: [String], knownTerms: [Set<String>]) -> Bool {
        let parts = chain.map(words)
        return parts.indices.allSatisfy { i in
            parts[(i + 1)...].allSatisfy { !parts[i].isSubset(of: $0) && !$0.isSubset(of: parts[i]) }
        } && zip(parts, parts.dropFirst()).allSatisfy { !knownTerms.contains($0.union($1)) }
    }

    private func extractPaths(forPassage pIdx: Int, queryEntities: Set<Int>, rank: [Float], pCount: Int) -> [String] {
        let pStart = Int(p2eOffsets[pIdx]), pEnd = Int(p2eOffsets[pIdx + 1])
        var passageEnts: [Int] = []
        passageEnts.reserveCapacity(max(0, pEnd - pStart))
        for k in pStart..<pEnd { passageEnts.append(Int(p2eTargets[k])) }
        passageEnts.sort { rank[pCount + $0] > rank[pCount + $1] }
        let passageEntSet = Set(passageEnts)

        var candidates: [(text: String, flow: Float)] = []
        var seen = Set<Set<String>>()
        let knownTerms = passageEnts.map { Self.words(entities[$0].display) }
        // The same terms in the other direction are the same connection.
        func isNew(_ chain: [String]) -> Bool { Self.isTelling(chain, knownTerms: knownTerms) && seen.insert(Set(chain)).inserted }

        for qIdx in queryEntities.sorted(by: { rank[pCount + $0] > rank[pCount + $1] }) {
            let qName = name(qIdx)
            let rStart = Int(eRelOffsets[qIdx]), rEnd = Int(eRelOffsets[qIdx + 1])
            if passageEntSet.contains(qIdx) {
                for k in rStart..<rEnd {
                    let tgt = Int(eRelTargets[k])
                    guard passageEntSet.contains(tgt) else { continue }
                    let tName = name(tgt)
                    let isLLM = eRelIsLLM[k]
                    let arrow = Self.arrow(eRelLabels[k], isDirected: isLLM)
                    let chain = "\(qName) \(arrow) \(tName)"
                    if isNew([qName, tName]) {
                        let flow = (rank[pCount + qIdx] + rank[pCount + tgt]) * (isLLM ? 2.5 : 1.0)
                        candidates.append((chain, flow))
                    }
                }
            } else {
                let lim1 = min(rEnd, rStart + 6)
                for k1 in rStart..<lim1 {
                    let mid = Int(eRelTargets[k1])
                    let mName = name(mid)
                    let llm1 = eRelIsLLM[k1]
                    let a1 = Self.arrow(eRelLabels[k1], isDirected: llm1)
                    if passageEntSet.contains(mid) {
                        let chain = "\(qName) \(a1) \(mName)"
                        if isNew([qName, mName]) {
                            let flow = (rank[pCount + qIdx] + rank[pCount + mid]) * (llm1 ? 2.2 : 0.9)
                            candidates.append((chain, flow))
                        }
                    } else {
                        let mStart = Int(eRelOffsets[mid]), mEnd = min(Int(eRelOffsets[mid + 1]), mStart + 4)
                        for k2 in mStart..<mEnd {
                            let tgt = Int(eRelTargets[k2])
                            guard tgt != qIdx, passageEntSet.contains(tgt) else { continue }
                            let tName = name(tgt)
                            let llm2 = eRelIsLLM[k2]
                            let a2 = Self.arrow(eRelLabels[k2], isDirected: llm2)
                            let chain = "\(qName) \(a1) \(mName) \(a2) \(tName)"
                            if isNew([qName, mName, tName]) {
                                let flow = (rank[pCount + qIdx] + rank[pCount + mid] + rank[pCount + tgt]) * ((llm1 || llm2) ? 1.8 : 0.75)
                                candidates.append((chain, flow))
                            }
                        }
                    }
                }
            }
        }

        if candidates.isEmpty, passageEnts.count >= 2 {
            var names: [String] = []
            for name in passageEnts.prefix(8).map({ name($0) }) where names.count < 3 {
                if names.allSatisfy({ Self.isTelling([$0, name], knownTerms: knownTerms) }) { names.append(name) }
            }
            return names.count >= 2 ? [names.joined(separator: " · ")] : []
        }
        return candidates.sorted { $0.flow > $1.flow }.prefix(3).map(\.text)
    }
}
