import Foundation

/// Optional Contextual Retrieval & Dense-X Propositions enricher (Anthropic 2024 + Chen et al. EMNLP 2024).
/// Runs per-scope or per-document via `AITask.indexing` (local server OR external OpenAI API endpoint) and stores
/// concise document-level context headers + atomic factual statements in `chunk_enrichments`.
public enum ContextualEnricher {
    public struct EnrichmentSummary: Equatable, Sendable {
        public var enrichedChunks: Int
        public var skippedAlreadyEnriched: Int
        public var failedChunks: Int

        public init(enrichedChunks: Int = 0, skippedAlreadyEnriched: Int = 0, failedChunks: Int = 0) {
            self.enrichedChunks = enrichedChunks
            self.skippedAlreadyEnriched = skippedAlreadyEnriched
            self.failedChunks = failedChunks
        }
    }

    @discardableResult
    public static func enrich(
        db: HippoDatabase,
        scope: ScopeFilter = ScopeFilter(),
        settings: HippoSettings = HippoSettingsManager.shared.settings,
        force: Bool = false,
        maxChunks: Int = 250,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> EnrichmentSummary {
        let scopedDocIDs = try db.resolveScopedDocumentIDs(scope)
        let docs = try db.listDocuments().filter { doc in
            guard let allowed = scopedDocIDs else { return true }
            return allowed.contains(doc.id)
        }
        guard !docs.isEmpty else { return EnrichmentSummary() }

        let modelName = settings.providerName(settings.provider(for: .indexing))
        var summary = EnrichmentSummary()

        let (concurrency, isRemote) = LLMWorkScheduler.resolvedConcurrency(for: .indexing, settings: settings)
        let stableSystem = """
        Du veredelst Fachabschnitte für eine präzise Wissendatenbank (Contextual Retrieval).
        Gib genau zwei Blöcke zurück:
        KONTEXT: 1–2 knappe Sätze, die diesen Abschnitt im Gesamtdokument verorten (Thema, Krankheitsbild/Konzept, Kapitelbezug).
        FAKTEN:
        - 2 bis 4 atomare, eigenständig verständliche Kernaussagen aus dem Abschnitt (keine Pronomen ohne Bezug).
        """

        struct PendingChunk: Sendable {
            let docID: String
            let cleanTitle: String
            let tocLine: String
            let chunk: HippoDatabase.ChunkLocator
        }

        var pending: [PendingChunk] = []
        for doc in docs {
            try Task.checkCancellation()
            let chunks = try db.listChunks(documentID: doc.id)
            guard !chunks.isEmpty else { continue }
            let existing = force ? [:] : ((try? db.loadChunkEnrichments(chunkIDs: chunks.map(\.id))) ?? [:])
            let cleanTitle = HippoTextSanitizer.displayTitle(doc.title)
            let tocPreview = doc.toc.prefix(8).map(\.title).joined(separator: " · ")
            let tocLine = tocPreview.isEmpty ? String(doc.abstractSummary.prefix(180)) : tocPreview

            for ch in chunks {
                if pending.count >= maxChunks { break }
                if !force, existing[ch.id] != nil {
                    summary.skippedAlreadyEnriched += 1
                    continue
                }
                pending.append(PendingChunk(docID: doc.id, cleanTitle: cleanTitle, tocLine: tocLine, chunk: ch))
            }
            if pending.count >= maxChunks { break }
        }

        guard !pending.isEmpty else {
            progress?("Alle Abschnitte haben schon einen Kontext.".localizedText())
            return summary
        }

        if concurrency > 1 {
            progress?("%@ Abschnitte bekommen einen Kontext, %@ Anfragen gleichzeitig …".localizedText("\(pending.count)", "\(concurrency)"))
        }

        let results: [HippoDatabase.ChunkEnrichmentRecord?] = try await LLMWorkScheduler.shared.runBounded(
            items: pending,
            maxConcurrency: concurrency,
            isRemote: isRemote,
            settings: settings,
            onProgress: { done, total in
                if done % 5 == 0 || done == total {
                    progress?("Kontext: %@ von %@ Abschnitten …".localizedText("\(done)", "\(total)"))
                }
            }
        ) { item in
            let promptParts = CachedPromptParts(
                stableSystemPrefix: stableSystem,
                variableUserPrompt: """
                Dokument: \(item.cleanTitle)
                Gliederung: \(item.tocLine)
                Pfad: \(item.chunk.breadcrumb) (Seite \(item.chunk.pageNumber))

                Abschnitt:
                \(String(item.chunk.content.prefix(1400)))
                """
            )
            do {
                let raw = try await HippoLLMService.shared.complete(
                    task: .indexing,
                    system: promptParts.stableSystemPrefix,
                    prompt: promptParts.variableUserPrompt,
                    settings: settings,
                    maxTokens: 280
                )
                let parsed = parseEnrichmentResponse(raw)
                guard !parsed.contextHeader.isEmpty || !parsed.propositions.isEmpty else {
                    return nil
                }
                let record = HippoDatabase.ChunkEnrichmentRecord(
                    chunkID: item.chunk.id,
                    documentID: item.docID,
                    contextHeader: parsed.contextHeader,
                    propositions: parsed.propositions,
                    modelUsed: modelName
                )
                // At once: the work of minutes must not be lost when the user stops.
                try db.saveChunkEnrichment(record)
                return record
            } catch {
                return nil
            }
        }

        for record in results {
            if record != nil {
                summary.enrichedChunks += 1
            } else {
                summary.failedChunks += 1
            }
        }

        progress?("%@ Abschnitte haben jetzt einen Kontext.".localizedText("\(summary.enrichedChunks)"))
        return summary
    }

    public static func parseEnrichmentResponse(_ raw: String) -> (contextHeader: String, propositions: [String]) {
        var contextLines: [String] = []
        var props: [String] = []
        var inFacts = false

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let upper = line.uppercased()
            if upper.hasPrefix("KONTEXT:") || upper.hasPrefix("CONTEXT:") {
                inFacts = false
                let rest = String(line.drop(while: { $0 != ":" }).dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty { contextLines.append(rest) }
            } else if upper.hasPrefix("FAKTEN:") || upper.hasPrefix("FACTS:") || upper.hasPrefix("PROPOSITIONS:") {
                inFacts = true
                let rest = String(line.drop(while: { $0 != ":" }).dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty {
                    let cleaned = rest.replacingOccurrences(of: #"^[-•*\d.)\s]+"#, with: "", options: .regularExpression)
                    if cleaned.count >= 8 { props.append(cleaned) }
                }
            } else if inFacts || line.hasPrefix("- ") || line.hasPrefix("• ") || line.hasPrefix("* ") {
                let cleaned = line.replacingOccurrences(of: #"^[-•*\d.)\s]+"#, with: "", options: .regularExpression)
                if cleaned.count >= 8 { props.append(cleaned) }
            } else {
                contextLines.append(line)
            }
        }
        return (contextLines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines), Array(props.prefix(6)))
    }
}
