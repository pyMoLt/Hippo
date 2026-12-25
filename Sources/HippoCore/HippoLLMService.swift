import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct DiscoveredLLMModel: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: String
    public var ownedBy: String
    public var isLoaded: Bool
    public var contextLength: Int?
    public var estimatedSizeGB: Double?

    public init(
        id: String,
        ownedBy: String = "local",
        isLoaded: Bool = false,
        contextLength: Int? = nil,
        estimatedSizeGB: Double? = nil
    ) {
        self.id = id
        self.ownedBy = ownedBy
        self.isLoaded = isLoaded
        self.contextLength = contextLength
        self.estimatedSizeGB = estimatedSizeGB
    }

    /// True for models that cannot answer chat requests (rerankers, embeddings, speech, tokenizers).
    public var isChatModel: Bool {
        let n = id.lowercased()
        return !["rerank", "embed", "tts", "voice", "whisper", "chatterbox", "tokenizer", "voxcpm", "omnivoice", "asr", "stt"].contains { n.contains($0) }
    }

    /// Best default chat model: loaded ones first, then the largest Qwen/Gemma/Llama by name.
    public static func preferredChatModel(in models: [DiscoveredLLMModel]) -> DiscoveredLLMModel? {
        let chat = models.filter(\.isChatModel)
        if let loaded = chat.first(where: \.isLoaded) { return loaded }
        func size(_ m: DiscoveredLLMModel) -> Double {
            let n = m.id.lowercased()
            guard let r = n.range(of: #"(\d+(\.\d+)?)b"#, options: .regularExpression) else { return 0 }
            return Double(n[r].dropLast()) ?? 0
        }
        return chat.max { size($0) < size($1) } ?? chat.first
    }

    /// Probably understands images (vision-language model), from the model id.
    public var likelySeesImages: Bool { Self.seesImages(id) }
    /// Probably thinks before answering (reasoning model), from the model id.
    public var likelyReasons: Bool { Self.reasons(id) }

    public static func seesImages(_ id: String) -> Bool {
        let n = id.lowercased()
        if n.range(of: #"(^|[-_/. ])(vl|vlm|vision|omni|llava|pixtral|minicpm-v|internvl|moondream)([-_/. ]|$)"#,
                   options: .regularExpression) != nil { return true }
        return ["qwen3.5", "qwen3.6", "qwen4", "gemma-3", "gemma3", "gemma-4", "gemma4", "llama-4", "llama4",
                "mistral-small-3", "magistral-small-2509"].contains { n.contains($0) }
    }

    public static func reasons(_ id: String) -> Bool {
        let n = id.lowercased()
        return ["qwen3", "qwen4", "qwq", "deepseek-r1", "-r1", "gpt-oss", "thinking", "magistral", "reasoning",
                "glm-4.5", "glm-4.6", "phi-4-mini-reasoning", "nemotron-nano"].contains { n.contains($0) }
    }

    public var displayLabel: String {
        var parts = [id]
        if let gb = estimatedSizeGB, gb > 0 {
            parts.append(String(format: "%.1f GB", gb))
        }
        if isLoaded {
            parts.append("Geladen")
        }
        return parts.joined(separator: " • ")
    }
}

public struct LLMPingResult: Codable, Equatable, Sendable {
    public var ok: Bool
    public var latencyMs: Double
    public var endpointURL: String
    public var models: [DiscoveredLLMModel]
    public var message: String
    /// Set when the configured endpoint fails but a corrected one (e.g. http instead of https) answers.
    public var suggestedEndpointURL: String?

    public init(
        ok: Bool,
        latencyMs: Double,
        endpointURL: String,
        models: [DiscoveredLLMModel] = [],
        message: String,
        suggestedEndpointURL: String? = nil
    ) {
        self.suggestedEndpointURL = suggestedEndpointURL
        self.ok = ok
        self.latencyMs = latencyMs
        self.endpointURL = endpointURL
        self.models = models
        self.message = message
    }
}

public struct AISynthesisCitation: Codable, Equatable, Identifiable, Sendable {
    public var id: Int { index }
    public var index: Int
    public var chunkID: String
    public var documentID: String
    public var documentTitle: String
    public var documentPath: String
    public var pageNumber: Int
    public var breadcrumb: String
    public var snippet: String

    public init(
        index: Int,
        chunkID: String,
        documentID: String,
        documentTitle: String,
        documentPath: String,
        pageNumber: Int,
        breadcrumb: String,
        snippet: String
    ) {
        self.index = index
        self.chunkID = chunkID
        self.documentID = documentID
        self.documentTitle = documentTitle
        self.documentPath = documentPath
        self.pageNumber = pageNumber
        self.breadcrumb = breadcrumb
        self.snippet = snippet
    }
}

public struct AgenticResearchStep: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var tool: String
    public var query: String
    public var summary: String
    public var hitCount: Int
    public var isRunning: Bool

    public init(
        id: String = UUID().uuidString,
        tool: String,
        query: String,
        summary: String = "",
        hitCount: Int = 0,
        isRunning: Bool = false
    ) {
        self.id = id
        self.tool = tool
        self.query = query
        self.summary = summary
        self.hitCount = hitCount
        self.isRunning = isRunning
    }
}

public struct AgenticToolProvider: Sendable {
    public var searchHybrid: @Sendable (String) async throws -> [SearchResultItem]
    public var searchGraph: @Sendable (String) async throws -> [SearchResultItem]
    public var browseTree: @Sendable (String) async throws -> [TreeBrowseMatch]
    public var getTOC: @Sendable (String) async throws -> String
    public var readPages: @Sendable (String, Int, Int) async throws -> [SearchResultItem]
    public var expandContext: @Sendable (String) async throws -> SearchResultItem?
    public var searchFigures: @Sendable (String) async throws -> [SearchResultItem]

    public init(
        searchHybrid: @escaping @Sendable (String) async throws -> [SearchResultItem],
        searchGraph: @escaping @Sendable (String) async throws -> [SearchResultItem],
        browseTree: @escaping @Sendable (String) async throws -> [TreeBrowseMatch],
        getTOC: @escaping @Sendable (String) async throws -> String,
        readPages: @escaping @Sendable (String, Int, Int) async throws -> [SearchResultItem],
        expandContext: @escaping @Sendable (String) async throws -> SearchResultItem?,
        searchFigures: @escaping @Sendable (String) async throws -> [SearchResultItem]
    ) {
        self.searchHybrid = searchHybrid
        self.searchGraph = searchGraph
        self.browseTree = browseTree
        self.getTOC = getTOC
        self.readPages = readPages
        self.expandContext = expandContext
        self.searchFigures = searchFigures
    }
}

public struct AISynthesisStreamState: Codable, Equatable, Sendable {
    public var isGenerating: Bool
    public var rawText: String
    public var thinkingText: String
    public var answerText: String
    public var modelUsed: String
    public var latencyMs: Double
    public var citations: [AISynthesisCitation]
    public var errorMessage: String?
    public var fullPrompt: String?
    /// Images sent with this round's question; replayed identically in follow-ups so the server can reuse its cache.
    public var promptImages: [HippoLLMService.PromptImage]
    /// Server-reported prompt size, the part served from the server's prompt cache, and time to the first token.
    public var promptTokens: Int?
    public var cachedPromptTokens: Int?
    public var firstTokenMs: Double?
    /// Live trace of tool calls executed during `Tiefenrecherche` (Agentic RAG).
    public var researchSteps: [AgenticResearchStep]
    /// Why nothing is written yet (server starts, watt cap); key of a translated text.
    public var waitNote: String?

    public init(
        isGenerating: Bool = false,
        rawText: String = "",
        thinkingText: String = "",
        answerText: String = "",
        modelUsed: String = "",
        latencyMs: Double = 0,
        citations: [AISynthesisCitation] = [],
        errorMessage: String? = nil,
        fullPrompt: String? = nil,
        promptImages: [HippoLLMService.PromptImage] = [],
        promptTokens: Int? = nil,
        cachedPromptTokens: Int? = nil,
        firstTokenMs: Double? = nil,
        researchSteps: [AgenticResearchStep] = [],
        waitNote: String? = nil
    ) {
        self.waitNote = waitNote
        self.promptImages = promptImages
        self.promptTokens = promptTokens
        self.cachedPromptTokens = cachedPromptTokens
        self.firstTokenMs = firstTokenMs
        self.researchSteps = researchSteps
        self.isGenerating = isGenerating
        self.rawText = rawText
        self.thinkingText = thinkingText
        self.answerText = answerText
        self.modelUsed = modelUsed
        self.latencyMs = latencyMs
        self.citations = citations
        self.errorMessage = errorMessage
        self.fullPrompt = fullPrompt
    }
}

/// One earlier question/answer pair of a follow-up conversation (answer without thinking).
public struct ConversationExchange: Codable, Equatable, Sendable {
    public var question: String
    public var answer: String
    public var fullPrompt: String?
    /// Exactly what was sent and generated in that round – replaying them unchanged keeps the conversation prefix
    /// identical, so the local server answers follow-ups from its prompt cache (0.25 s instead of ~1 s per 3 000 tokens).
    public var promptImages: [HippoLLMService.PromptImage]
    public var rawAnswer: String?
    public init(question: String, answer: String, fullPrompt: String? = nil,
                promptImages: [HippoLLMService.PromptImage] = [], rawAnswer: String? = nil) {
        self.question = question
        self.answer = answer
        self.fullPrompt = fullPrompt
        self.promptImages = promptImages
        self.rawAnswer = rawAnswer
    }
}

public final class HippoLLMService: @unchecked Sendable {
    public static let shared = HippoLLMService()

    private init() {}

    /// Normalizes a base URL to always point to the `/v1` root (e.g. `http://127.0.0.1:8000/v1`)
    public static func normalizedV1BaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.hasSuffix("/v1/chat/completions") {
            trimmed = String(trimmed.dropLast("/chat/completions".count))
        } else if trimmed.hasSuffix("/chat/completions") {
            trimmed = String(trimmed.dropLast("/chat/completions".count))
            if !trimmed.hasSuffix("/v1") {
                trimmed += "/v1"
            }
        } else if !trimmed.hasSuffix("/v1") {
            trimmed += "/v1"
        }
        return trimmed
    }

    /// Messages of the system end with a full stop or without one.
    static func sentence(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || ".!?".contains(text.last!) ? text : text + "."
    }

    private static func makeRequest(url: URL, method: String = "GET", apiKey: String, timeout: TimeInterval = 30) -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanKey.isEmpty, !SettingsSecrets.isSealed(cleanKey) {
            req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    /// Everything else in a chat request is a wish the server may not know.
    private static let requiredKeys: Set<String> = ["model", "messages", "stream"]

    /// Sends a chat request. If the server rejects it as invalid, it is sent once more with only the required fields;
    /// if that fails too, the first answer stands.
    private static func send<Reply>(_ request: URLRequest, body: [String: Any],
                                    with transfer: (URLRequest) async throws -> (Reply, URLResponse)) async throws -> (Reply, URLResponse) {
        var request = request
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let first = try await transfer(request)
        let required = body.filter { requiredKeys.contains($0.key) }
        guard let status = (first.1 as? HTTPURLResponse)?.statusCode, status == 400 || status == 422, required.count < body.count else { return first }
        request.httpBody = try JSONSerialization.data(withJSONObject: required)
        let second = try await transfer(request)
        guard let http = second.1 as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return first }
        return second
    }

    /// Pings the OpenAI-compatible / oMLX endpoint, measures latency, and lists available models
    public func pingAndDiscoverModels(endpointURL: String, apiKey: String) async -> LLMPingResult {
        let base = Self.normalizedV1BaseURL(endpointURL)
        guard let modelsURL = URL(string: "\(base)/models") else {
            return LLMPingResult(ok: false, latencyMs: 0, endpointURL: base, message: "Ungültige Endpunkt-URL: %@".localizedText("\(base)"))
        }

        let start = DispatchTime.now()
        let req = Self.makeRequest(url: modelsURL, method: "GET", apiKey: apiKey, timeout: 8)

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0
            let roundedMs = (ms * 10).rounded() / 10

            guard let http = response as? HTTPURLResponse else {
                return LLMPingResult(ok: false, latencyMs: roundedMs, endpointURL: base, message: "Keine gültige HTTP-Antwort erhalten.".localizedText())
            }

            if http.statusCode == 401 || http.statusCode == 403 {
                return LLMPingResult(
                    ok: false,
                    latencyMs: roundedMs,
                    endpointURL: base,
                    message: "Authentifizierung fehlgeschlagen (HTTP %@). Bitte API-Key prüfen (bei oMLX meist 'admin').".localizedText("\(http.statusCode)")
                )
            }

            guard (200...299).contains(http.statusCode) else {
                let errBody = String(data: data, encoding: .utf8) ?? ""
                return LLMPingResult(
                    ok: false,
                    latencyMs: roundedMs,
                    endpointURL: base,
                    message: HTTPErrorSummary.message(status: http.statusCode, body: errBody)
                )
            }

            var discovered: [DiscoveredLLMModel] = []
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let arr = json["data"] as? [[String: Any]] {
                for item in arr {
                    if let id = item["id"] as? String {
                        let owner = (item["owned_by"] as? String) ?? "local"
                        let ctx = item["max_model_len"] as? Int
                        discovered.append(DiscoveredLLMModel(id: id, ownedBy: owner, contextLength: ctx))
                    }
                }
            }

            // Enrich with oMLX `/v1/models/status` if available
            if let statusURL = URL(string: "\(base)/models/status") {
                let statusReq = Self.makeRequest(url: statusURL, method: "GET", apiKey: apiKey, timeout: 4)
                if let (stData, stResp) = try? await URLSession.shared.data(for: statusReq),
                   let stHttp = stResp as? HTTPURLResponse, stHttp.statusCode == 200,
                   let stJSON = try? JSONSerialization.jsonObject(with: stData) as? [String: Any],
                   let stModels = stJSON["models"] as? [[String: Any]] {
                    var statusMap: [String: (loaded: Bool, sizeGB: Double?)] = [:]
                    for m in stModels {
                        if let mid = m["id"] as? String {
                            let loaded = (m["loaded"] as? Bool) ?? false
                            let bytes = (m["estimated_size"] as? Double) ?? 0
                            let gb = bytes > 0 ? bytes / (1024 * 1024 * 1024) : nil
                            statusMap[mid] = (loaded, gb)
                        }
                    }
                    discovered = discovered.map { d in
                        var copy = d
                        if let extra = statusMap[d.id] {
                            copy.isLoaded = extra.loaded
                            copy.estimatedSizeGB = extra.sizeGB
                        }
                        return copy
                    }
                }
            }

            let countStr = discovered.isEmpty ? "Keine Modelle gelistet".localizedText() : (discovered.count == 1 ? "1 Modell bereit".localizedText() : "%@ Modelle bereit".localizedText("\(discovered.count)"))
            return LLMPingResult(
                ok: true,
                latencyMs: roundedMs,
                endpointURL: base,
                models: discovered,
                message: "Verbunden (%@ ms) • %@".localizedText("\(roundedMs)", "\(countStr)")
            )
        } catch {
            // Common misconfiguration: "https://" for a server that only speaks plain HTTP (TLS handshake fails).
            if base.hasPrefix("https://"), Self.isTLSFailure(error) {
                let httpBase = "http://" + base.dropFirst("https://".count)
                if let url = URL(string: "\(httpBase)/models"),
                   let (_, resp) = try? await URLSession.shared.data(for: Self.makeRequest(url: url, method: "GET", apiKey: apiKey, timeout: 5)),
                   let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    return LLMPingResult(
                        ok: false, latencyMs: 0, endpointURL: base,
                        message: "Der Server antwortet nur über HTTP, nicht HTTPS. Endpunkt auf http:// umstellen.".localizedText(),
                        suggestedEndpointURL: httpBase
                    )
                }
            }
            return LLMPingResult(
                ok: false,
                latencyMs: 0,
                endpointURL: base,
                message: "Verbindung fehlgeschlagen: %@".localizedText("\(error.localizedDescription)")
            )
        }
    }

    static func isTLSFailure(_ error: Error) -> Bool {
        guard let e = error as? URLError else { return false }
        return [.secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected].contains(e.code)
    }

    /// Sends a short test prompt to verify generation capability
    public func testGeneration(endpointURL: String, apiKey: String, model: String, preset: LLMProviderPreset = .omlx) async -> (ok: Bool, responseText: String, latencyMs: Double) {
        let s = HippoSettingsManager.shared.settings
        _ = await ensureLocalEndpointReady(preset: preset, endpointURL: endpointURL, apiKey: apiKey, modelID: model, settings: s)
        let base = Self.normalizedV1BaseURL(endpointURL)
        guard let url = URL(string: "\(base)/chat/completions") else {
            return (false, "Ungültige URL".localizedText(), 0)
        }
        let start = DispatchTime.now()
        let req = Self.makeRequest(url: url, method: "POST", apiKey: apiKey, timeout: 60)
        var routed = s
        (routed.llmEndpointURL, routed.llmApiKey, routed.llmSelectedModel, routed.llmProviderPreset) = (endpointURL, apiKey, model, preset)
        // The parameters of the answers, sent the same way as a real question.
        let body = routed.chatPayload(.resolve(routed, task: .answers, needed: 80), messages: [
            ["role": "user", "content": "Antworte bitte in einem einzigen kurzen deutschen Satz: Bestätige, dass die Verbindung zu Hippo aktiv ist."],
        ], stream: false)

        do {
            let (data, response) = try await Self.send(req, body: body) { try await URLSession.shared.data(for: $0) }
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0
            let roundedMs = (ms * 10).rounded() / 10
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let errStr = String(data: data, encoding: .utf8) ?? ""
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                return (false, HTTPErrorSummary.message(status: status, body: errStr), roundedMs)
            }
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let choices = json["choices"] as? [[String: Any]],
               let first = choices.first,
               let msg = first["message"] as? [String: Any],
               let content = msg["content"] as? String {
                let parsed = Self.splitThinkingAndAnswer(content)
                let finalAnswer = parsed.answer.isEmpty ? content : parsed.answer
                return (true, finalAnswer.trimmingCharacters(in: .whitespacesAndNewlines), roundedMs)
            }
            return (false, "Antwort konnte nicht gelesen werden.".localizedText(), roundedMs)
        } catch {
            return (false, "Fehler: %@".localizedText("\(error.localizedDescription)"), 0)
        }
    }

    /// Streams a grounded RAG synthesis answer from the configured OpenAI-compatible / oMLX endpoint
    public func streamRAGSynthesis(
        query: String,
        chunks: [SearchResultItem],
        settings: HippoSettings,
        history: [ConversationExchange] = [],
        newSourcesStartIndex: Int = 0,
        useAllChunks: Bool = false,
        allowImages: Bool = true,
        languageSample: String? = nil,
        onUpdate: @escaping @Sendable (AISynthesisStreamState) -> Void
    ) async {
        // Follow-ups pass a fixed, already numbered source list so that [n] stays stable across turns.
        let topChunks = useAllChunks ? chunks : Array(chunks.prefix(max(1, settings.maxChunksForLLM)))
        let citations: [AISynthesisCitation] = topChunks.enumerated().map { idx, ch in
            AISynthesisCitation(
                index: idx + 1,
                chunkID: ch.chunkID,
                documentID: ch.documentID,
                documentTitle: Self.sanitizeTitle(ch.documentTitle),
                documentPath: ch.documentPath,
                pageNumber: ch.pageNumber,
                breadcrumb: Self.sanitizeTitle(ch.breadcrumb),
                snippet: String(HippoTextSanitizer.cleanText(ch.matchedContent).prefix(220))
            )
        }

        // Built-in local providers: Apple Foundation Models or experimental Core AI Neural Engine LLM.
        let activeProviderID = settings.provider(for: .answers)
        let appleProvider: String? = AnswerProviderID.isApple(activeProviderID) ? activeProviderID : nil
        let isCoreAIProvider = AnswerProviderID.isCoreAI(activeProviderID)
        let modelName: String = {
            if let appleProvider { return settings.providerName(appleProvider) }
            if isCoreAIProvider { return settings.providerName(activeProviderID) }
            return settings.llmSelectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        }()
        guard !modelName.isEmpty else {
            onUpdate(AISynthesisStreamState(
                isGenerating: false,
                modelUsed: "Kein Modell gewählt".localizedText(),
                citations: citations,
                errorMessage: "Wähle zuerst unter Einstellungen → KI-Antworten ein Modell.".localizedText()
            ))
            return
        }

        guard !topChunks.isEmpty else {
            onUpdate(AISynthesisStreamState(
                isGenerating: false,
                modelUsed: modelName,
                citations: [],
                errorMessage: "Keine passenden Textabschnitte für die Zusammenfassung gefunden.".localizedText()
            ))
            return
        }

        // Figures go along as images when the model can see (vision models such as Qwen3.5/3.6).
        // For follow-ups, only attach newly added figures so we don't duplicate previous turns' vision tokens.
        // A follow-up that adds no sources ("kürzer", "als Tabelle") sends no source block and no images at all; resending
        // everything grew the prompt by thousands of tokens and the images by ~0.3 s each.
        let deltaChunks = history.isEmpty
            ? topChunks
            : Array(topChunks.dropFirst(min(max(0, newSourcesStartIndex), topChunks.count)))
        let images = (appleProvider == nil && !isCoreAIProvider && allowImages && !Self.isTextOnlyModel(modelName))
            ? Self.imagesForPrompt(history.isEmpty ? topChunks : deltaChunks, max: settings.maxImagesForLLM)
            : []

        // Explicit, last-position language instruction: a general rule in the system prompt is easily
        // overridden by German sources and instructions.
        let target: ContentLanguage? = {
            switch settings.answerLanguage {
            case .german: return .german
            case .english: return .english
            // A follow-up of a word or two ("Kürzer") goes on in the language of the conversation.
            case .auto: return LanguageRules.detectLanguage(languageSample ?? query) ?? history.last.flatMap { LanguageRules.detectLanguage($0.question) }
            }
        }()
        let languageLine: String
        switch target {
        case .english: languageLine = "\n\nAnswer in English (the sources may be German; translate the facts accurately)."
        case .german: languageLine = "\n\nAntworte auf Deutsch."
        default: languageLine = ""
        }

        // Built-in local models have finite context windows: budget each source cleanly.
        let sourceLimit: Int? = {
            let count = max(1, (history.isEmpty ? topChunks : deltaChunks).count)
            if let appleProvider {
                let status = AppleLanguageModels.status(privateCloud: appleProvider == AnswerProviderID.applePrivateCloud)
                return AppleLanguageModels.sourceBudget(contextTokens: status.contextTokens, answerTokens: settings.llmMaxTokens.value ?? 1024) / count
            }
            if isCoreAIProvider {
                let ctx = CoreAILLMRegistry.status(modelPath: settings.coreAILLMModelPath).contextTokens
                return AppleLanguageModels.sourceBudget(contextTokens: ctx > 0 ? ctx : 4096, answerTokens: settings.llmMaxTokens.value ?? 1024) / count
            }
            return nil
        }()
        func clip(_ text: String) -> String {
            guard let sourceLimit, text.count > sourceLimit else { return text }
            return String(text.prefix(sourceLimit)) + " …"
        }
        func sourceBlock(_ idx: Int, _ ch: SearchResultItem) -> String {
            if let fig = ch.figure {
                var block = "[\(idx + 1)] Abbildung: \(fig.label) – \(fig.caption) | Dokument: \(Self.sanitizeTitle(ch.documentTitle)) | Seite \(ch.pageNumber)\n"
                if images.contains(where: { $0.index == idx + 1 }) { block += "(Das Bild ist unten als „Bild zu Quelle [\(idx + 1)]“ beigefügt.)\n" }
                let context = HippoTextSanitizer.cleanText(fig.surroundingContext)
                if !context.isEmpty { block += "Text auf der Seite: \(clip(String(context.prefix(500))))\n" }
                return block
            }
            var block = "[\(idx + 1)] Dokument: \(Self.sanitizeTitle(ch.documentTitle)) | Seite \(ch.pageNumber) | Kapitel: \(Self.sanitizeTitle(ch.breadcrumb))\n"
            if let ctx = ch.contextHeader, !ctx.isEmpty {
                block += "Einordnung: \(ctx)\n"
            }
            if let treeCtx = ch.treeContext, !treeCtx.isEmpty {
                block += "Strukturkontext: \(treeCtx.prefix(260))\n"
            }
            if let paths = ch.graphPaths, !paths.isEmpty {
                block += "Beziehungspfade: \(paths.joined(separator: " ; "))\n"
            }
            if images.contains(where: { $0.index == idx + 1 }) { block += "(Eine Abbildung dieser Seite ist als „Bild zu Quelle [\(idx + 1)]“ beigefügt.)\n" }
            let cleanBefore = HippoTextSanitizer.cleanText(ch.contextBefore)
            if sourceLimit == nil, !cleanBefore.isEmpty { block += "Kontext davor: \(cleanBefore.prefix(350))\n" }
            block += "Hauptabschnitt:\n\(clip(HippoTextSanitizer.cleanText(ch.matchedContent)))\n"
            let cleanAfter = HippoTextSanitizer.cleanText(ch.contextAfter)
            if sourceLimit == nil, !cleanAfter.isEmpty { block += "Kontext danach: \(cleanAfter.prefix(350))\n" }
            return block
        }

        let userPrompt: String
        if history.isEmpty {
            // Turn 1: Initial RAG synthesis with all primary sources
            let contextBlocks = topChunks.enumerated().map { sourceBlock($0.offset, $0.element) }

            userPrompt = """
Frage / Suchbegriff: \(query)

Verfügbare Quellen aus der indizierten Fachbibliothek:
\(contextBlocks.joined(separator: "\n---\n"))

Aufgabe:
Beantworte die Frage präzise, übersichtlich und fachlich fundiert anhand der obigen Quellen. \
Hebe wichtige Angaben (wie Dosierungen, Kriterien, Wirkmechanismen oder Definitionen) strukturiert hervor und verweise mit [1], [2] etc. auf die jeweilige Quelle.
\(images.isEmpty ? "" : "Einige Quellen sind als Bild beigefügt (Diagramme, Tabellen, Schemata): lies Werte, Beschriftungen und Zusammenhänge daraus ab und zitiere sie mit ihrer Quellennummer.\n")Formatiere die Antwort in Markdown: kurze Einleitung, bei Bedarf Zwischenüberschriften (###), Aufzählungen und – für Vergleiche – Tabellen. Fett (**…**) nur für Schlüsselbegriffe.\(languageLine)
"""
        } else {
            // Follow-up: Append-only delta prompt structure preserving the KV cache of earlier turns!
            if !deltaChunks.isEmpty {
                let deltaBlocks = deltaChunks.enumerated().map { sourceBlock(newSourcesStartIndex + $0.offset, $0.element) }

                userPrompt = """
Frage / Nachfrage: \(query)

Ergänzende Quellen für diese Nachfrage:
\(deltaBlocks.joined(separator: "\n---\n"))

Aufgabe:
Dies ist eine Nachfrage im laufenden Gespräch. Beantworte die Nachfrage präzise und fachlich fundiert anhand der bisherigen Quellen sowie der oben genannten ergänzenden Quellen. \
Wiederhole bereits beantwortete Aspekte nicht unnötig und nutze bei Belegen dieselbe Quellennummerierung [1], [2], [3]...
\(images.isEmpty ? "" : "Neue Quellen sind teilweise als Bild beigefügt: lies relevante Details direkt daraus ab.\n")Formatiere die Antwort in Markdown: prägnant, bei Bedarf Aufzählungen oder Tabellen. Fett (**…**) nur für Schlüsselbegriffe.\(languageLine)
"""
            } else {
                userPrompt = """
Frage / Nachfrage: \(query)

Aufgabe:
Dies ist eine Nachfrage im laufenden Gespräch. Beantworte die Nachfrage präzise und knapp anhand der bereits vorliegenden Quellen und des bisherigen Gesprächsverlaufs. \
Wiederhole bereits beantwortete Aspekte nicht unnötig und nutze dieselbe Quellennummerierung [1], [2]... für Belege.\(languageLine)
"""
            }
        }

        if let appleProvider {
            await streamApple(privateCloud: appleProvider == AnswerProviderID.applePrivateCloud, label: modelName,
                              userPrompt: userPrompt, history: history, citations: citations, settings: settings,
                              onUpdate: onUpdate)
            return
        }
        if isCoreAIProvider {
            await streamCoreAI(label: modelName, userPrompt: userPrompt, history: history,
                               citations: citations, settings: settings, onUpdate: onUpdate)
            return
        }

        let base = Self.normalizedV1BaseURL(settings.llmEndpointURL)
        guard let url = URL(string: "\(base)/chat/completions") else {
            onUpdate(AISynthesisStreamState(
                isGenerating: false,
                modelUsed: modelName,
                citations: citations,
                errorMessage: "Ungültige Endpunkt-URL: %@".localizedText("\(base)"),
                fullPrompt: userPrompt,
                promptImages: images
            ))
            return
        }

        let start = DispatchTime.now()
        let promptText = userPrompt, promptImages = images
        let wait: @Sendable (String?) -> Void = { note in
            onUpdate(AISynthesisStreamState(isGenerating: true, modelUsed: modelName, citations: citations,
                                            fullPrompt: promptText, promptImages: promptImages, waitNote: note))
        }
        wait(nil)

        // Auto-start local oMLX / LM Studio / Ollama server and pre-load model if configured.
        _ = await ensureLocalEndpointReady(
            preset: settings.llmProviderPreset,
            endpointURL: settings.llmEndpointURL,
            apiKey: settings.llmApiKey,
            modelID: modelName,
            settings: settings,
            onStart: { wait("Lokaler KI-Server wird gestartet …".localizedText()) }
        )
        recordServerActivity(modelID: modelName, endpointURL: settings.llmEndpointURL, preset: settings.llmProviderPreset)

        let parameters = LLMRequestParameters.resolve(settings, task: .answers)
        let effectiveImages = (settings.modelProfile(for: modelName).visionEnabled == false) ? [] : images

        var systemPrompt = settings.resolvedSystemPrompt() + "\n\n" + settings.answerLanguage.instruction
        if parameters.thinking == false {
            systemPrompt += "\n\nWICHTIG: Antworte direkt und ohne jegliche Denkschritte oder <think>-Tags. Starte unmittelbar mit der sachlichen Antwort."
        }

        var messages: [[String: Any]] = [
            ["role": "system", "content": systemPrompt]
        ]
        // Replay historical turns with their exact original prompt to maximize KV cache hits on local servers.
        for ex in history {
            messages.append(["role": "user", "content": Self.userContent(ex.fullPrompt ?? ex.question, images: ex.promptImages)])
            // The unparsed model output is what the server generated; the cleaned answer would differ in details.
            messages.append(["role": "assistant", "content": ex.rawAnswer.flatMap { $0.contains("<think>") ? nil : $0 } ?? ex.answer])
        }
        messages.append(["role": "user", "content": Self.userContent(userPrompt, images: effectiveImages)])

        let req = Self.makeRequest(url: url, method: "POST", apiKey: settings.llmApiKey, timeout: 120)
        let body = settings.chatPayload(parameters, messages: messages, stream: true)

        do {
            let ticket = try await LLMPowerPacer.shared.begin(capWatts: Self.wattCap(for: settings)) { wait("Wattgrenze: Die Antwort beginnt nach einer kurzen Pause …".localizedText()) }
            defer { ticket?.finish() }
            let (bytes, response) = try await Self.send(req, body: body) { try await URLSession.shared.bytes(for: $0) }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                // A model without vision rejects image parts: remember it and answer from text only.
                if !effectiveImages.isEmpty {
                    Self.markTextOnly(modelName)
                    ticket?.finish()
                    await streamRAGSynthesis(query: query, chunks: chunks, settings: settings, history: history,
                                             newSourcesStartIndex: newSourcesStartIndex,
                                             useAllChunks: useAllChunks, allowImages: false, languageSample: languageSample, onUpdate: onUpdate)
                    return
                }
                var errorLines = ""
                for try await line in bytes.lines {
                    errorLines += line
                    if errorLines.count > 300 { break }
                }
                let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0
                onUpdate(AISynthesisStreamState(
                    isGenerating: false,
                    modelUsed: modelName,
                    latencyMs: (ms * 10).rounded() / 10,
                    citations: citations,
                    errorMessage: "Endpunkt-Fehler: %@".localizedText(HTTPErrorSummary.message(status: http.statusCode, body: errorLines)),
                    fullPrompt: userPrompt,
                promptImages: images
                ))
                return
            }

            var accumulatedRaw = ""
            var accumulatedReasoning = ""
            var promptTokens: Int?
            var cachedTokens: Int?
            var firstTokenMs: Double?

            for try await line in bytes.lines {
                if Task.isCancelled { return }
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.hasPrefix("data:") else { continue }
                let dataStr = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if dataStr == "[DONE]" { break }

                guard let jsonData = dataStr.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else { continue }
                if let usage = obj["usage"] as? [String: Any] {
                    promptTokens = usage["prompt_tokens"] as? Int ?? promptTokens
                    cachedTokens = (usage["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? cachedTokens
                }
                guard let choices = obj["choices"] as? [[String: Any]], let first = choices.first else { continue }

                if let delta = first["delta"] as? [String: Any] {
                    if let rChunk = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String) {
                        accumulatedReasoning += rChunk
                    }
                    if let cChunk = delta["content"] as? String {
                        accumulatedRaw += cChunk
                    }
                    if firstTokenMs == nil, !accumulatedRaw.isEmpty || !accumulatedReasoning.isEmpty {
                        firstTokenMs = (Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0).rounded()
                    }
                } else if let msg = first["message"] as? [String: Any],
                          let fullContent = msg["content"] as? String {
                    accumulatedRaw = fullContent
                }

                let parsed = Self.splitThinkingAndAnswer(accumulatedRaw)
                let combinedThinking = [accumulatedReasoning, parsed.thinking]
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
                let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0

                onUpdate(AISynthesisStreamState(
                    isGenerating: true,
                    rawText: accumulatedRaw,
                    thinkingText: combinedThinking,
                    answerText: parsed.answer,
                    modelUsed: modelName,
                    latencyMs: (ms * 10).rounded() / 10,
                    citations: citations,
                    errorMessage: nil,
                    fullPrompt: userPrompt,
                    promptImages: images,
                    firstTokenMs: firstTokenMs
                ))
            }

            let finalParsed = Self.splitThinkingAndAnswer(accumulatedRaw)
            let finalThinking = [accumulatedReasoning, finalParsed.thinking]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            let totalMs = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0

            var finalAnswer = finalParsed.answer
            if finalAnswer.isEmpty {
                // If model stopped inside thinking before closing, extract or fallback to raw
                finalAnswer = accumulatedRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            onUpdate(AISynthesisStreamState(
                isGenerating: false,
                rawText: accumulatedRaw,
                thinkingText: finalThinking,
                answerText: finalAnswer,
                modelUsed: modelName,
                latencyMs: (totalMs * 10).rounded() / 10,
                citations: citations,
                errorMessage: nil,
                fullPrompt: userPrompt,
                promptImages: images,
                promptTokens: promptTokens,
                cachedPromptTokens: cachedTokens,
                firstTokenMs: firstTokenMs
            ))
        } catch {
            if Task.isCancelled { return }
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0
            onUpdate(AISynthesisStreamState(
                isGenerating: false,
                modelUsed: modelName,
                latencyMs: (ms * 10).rounded() / 10,
                citations: citations,
                errorMessage: Self.isTLSFailure(error) && base.hasPrefix("https://")
                    ? "TLS-Verbindung zu %@ fehlgeschlagen. Spricht der Server nur HTTP? Dann in den Einstellungen „http://“ verwenden.".localizedText(base)
                    : "KI-Server nicht erreichbar: %@ Läuft oMLX, LM Studio oder Ollama?".localizedText(Self.sentence(error.localizedDescription)),
                fullPrompt: userPrompt,
                promptImages: images
            ))
        }
    }

    // MARK: Apple models

    /// Answer from an Apple model. Its session starts empty, so earlier turns go into the prompt as short text.
    private func streamApple(
        privateCloud: Bool, label: String, userPrompt: String, history: [ConversationExchange],
        citations: [AISynthesisCitation], settings: HippoSettings,
        onUpdate: @escaping @Sendable (AISynthesisStreamState) -> Void
    ) async {
        var prompt = ""
        for ex in history.suffix(2) {
            prompt += "Frühere Frage: \(ex.question)\nFrühere Antwort: \(ex.answer.prefix(600))\n\n"
        }
        prompt += userPrompt
        let instructions = settings.llmSystemPrompt + "\n\n" + settings.answerLanguage.instruction
        let start = DispatchTime.now()
        func elapsed() -> Double { ((Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0) * 10).rounded() / 10 }
        onUpdate(AISynthesisStreamState(isGenerating: true, modelUsed: label, latencyMs: 0, citations: citations,
                                        errorMessage: nil, fullPrompt: userPrompt))
        var text = ""
        var firstTokenMs: Double?
        do {
            for try await partial in AppleLanguageModels.stream(privateCloud: privateCloud, instructions: instructions, prompt: prompt,
                                                                temperature: settings.llmTemperature.value,
                                                                maxTokens: settings.llmMaxTokens.value) {
                if Task.isCancelled { return }
                text = partial
                if firstTokenMs == nil, !text.isEmpty { firstTokenMs = elapsed().rounded() }
                onUpdate(AISynthesisStreamState(isGenerating: true, rawText: text, answerText: text, modelUsed: label,
                                                latencyMs: elapsed(), citations: citations, errorMessage: nil,
                                                fullPrompt: userPrompt, firstTokenMs: firstTokenMs))
            }
            onUpdate(AISynthesisStreamState(isGenerating: false, rawText: text,
                                            answerText: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                            modelUsed: label, latencyMs: elapsed(), citations: citations, errorMessage: nil,
                                            fullPrompt: userPrompt, firstTokenMs: firstTokenMs))
        } catch {
            if Task.isCancelled { return }
            onUpdate(AISynthesisStreamState(isGenerating: false, rawText: text, answerText: text, modelUsed: label,
                                            latencyMs: elapsed(), citations: citations,
                                            errorMessage: "\(label): \(error.localizedDescription)", fullPrompt: userPrompt))
        }
    }

    /// Answer from the experimental local Apple Neural Engine (Core AI) LLM runner (`macOS 27+`).
    private func streamCoreAI(
        label: String, userPrompt: String, history: [ConversationExchange],
        citations: [AISynthesisCitation], settings: HippoSettings,
        onUpdate: @escaping @Sendable (AISynthesisStreamState) -> Void
    ) async {
        let start = DispatchTime.now()
        func elapsed() -> Double { ((Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000.0) * 10).rounded() / 10 }

        guard let bridge = CoreAILLMRegistry.bridge else {
            onUpdate(AISynthesisStreamState(
                isGenerating: false, modelUsed: label, latencyMs: elapsed(), citations: citations,
                errorMessage: "Core-AI-Laufzeit nicht verfügbar.".localizedText(), fullPrompt: userPrompt
            ))
            return
        }

        var prompt = ""
        for ex in history.suffix(2) {
            prompt += "Frühere Frage: \(ex.question)\nFrühere Antwort: \(ex.answer.prefix(600))\n\n"
        }
        prompt += userPrompt
        let instructions = settings.resolvedSystemPrompt() + "\n\n" + settings.answerLanguage.instruction
        let profile = settings.modelProfile(for: label)
        let temp = (profile.temperature ?? settings.llmTemperature).value
        let maxToks = (profile.maxTokens ?? settings.llmMaxTokens).value ?? 2048

        onUpdate(AISynthesisStreamState(isGenerating: true, modelUsed: label, latencyMs: 0, citations: citations,
                                        errorMessage: nil, fullPrompt: userPrompt))
        var raw = ""
        var firstTokenMs: Double?
        do {
            for try await partial in bridge.stream(
                modelPath: settings.coreAILLMModelPath,
                instructions: instructions,
                prompt: prompt,
                temperature: temp,
                topP: profile.topP,
                topK: profile.topK,
                maxTokens: maxToks
            ) {
                if Task.isCancelled { return }
                raw = partial
                if firstTokenMs == nil, !raw.isEmpty { firstTokenMs = elapsed().rounded() }
                let parsed = Self.splitThinkingAndAnswer(raw)
                onUpdate(AISynthesisStreamState(
                    isGenerating: true, rawText: raw, thinkingText: parsed.thinking,
                    answerText: parsed.answer, modelUsed: label, latencyMs: elapsed(),
                    citations: citations, errorMessage: nil, fullPrompt: userPrompt, firstTokenMs: firstTokenMs
                ))
            }
            let parsed = Self.splitThinkingAndAnswer(raw)
            let answer = parsed.answer.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : parsed.answer
            onUpdate(AISynthesisStreamState(
                isGenerating: false, rawText: raw, thinkingText: parsed.thinking,
                answerText: answer, modelUsed: label, latencyMs: elapsed(),
                citations: citations, errorMessage: nil, fullPrompt: userPrompt, firstTokenMs: firstTokenMs
            ))
        } catch {
            if Task.isCancelled { return }
            onUpdate(AISynthesisStreamState(
                isGenerating: false, rawText: raw, answerText: raw, modelUsed: label,
                latencyMs: elapsed(), citations: citations,
                errorMessage: "\(label): \(error.localizedDescription)", fullPrompt: userPrompt
            ))
        }
    }

    public func unloadCoreAIModel() async {
        await CoreAILLMRegistry.bridge?.unload()
    }

    // MARK: Other tasks

    /// What a model is doing while it writes an output for the study tab.
    public struct Progress: Sendable {
        public var isThinking: Bool
        /// Written so far, and about what the output takes (`needed` tokens).
        public var characters: Int
        public var needed: Int
    }

    /// Set once at the start of the app.
    nonisolated(unsafe) public static var onCreateProgress: (@Sendable (Progress) -> Void)?

    /// One complete reply from the task's provider, with the parameters the user set for that task.
    /// - Parameters:
    ///   - parametersOf: task whose parameters count, if another one than the one that picks the provider.
    ///   - maxTokens: what the output takes; used while the length of the task is "automatic".
    public func complete(task: AITask, parametersOf: AITask? = nil, system: String, prompt: String, settings: HippoSettings,
                         maxTokens: Int = 600) async throws -> String {
        let s = settings.routed(for: task)
        let id = s.provider(for: .answers)
        let kind = parametersOf ?? task
        if AnswerProviderID.isApple(id) {
            let parameters = LLMRequestParameters.resolve(s, task: kind, needed: maxTokens, canThink: false)
            return try await AppleLanguageModels.respond(privateCloud: id == AnswerProviderID.applePrivateCloud,
                                                         instructions: system, prompt: prompt,
                                                         temperature: parameters.temperature, maxTokens: parameters.maxTokens)
        }
        if AnswerProviderID.isCoreAI(id) {
            guard let bridge = CoreAILLMRegistry.bridge else {
                throw AppleLanguageModels.AppleModelError.unavailable("Core-AI-Laufzeit nicht verfügbar.")
            }
            let parameters = LLMRequestParameters.resolve(s, task: kind, needed: maxTokens, canThink: false)
            var raw = ""
            let ticket = try await LLMPowerPacer.shared.begin(capWatts: PowerBudgetController.llmWattCap(settings: s, tier: PowerManager.shared.effectiveProfile(settings: s).tier))
            defer { ticket?.finish() }
            for try await partial in bridge.stream(
                modelPath: s.coreAILLMModelPath,
                instructions: system,
                prompt: prompt,
                temperature: parameters.temperature,
                topP: parameters.topP,
                topK: parameters.topK,
                maxTokens: parameters.maxTokens ?? maxTokens
            ) {
                raw = partial
            }
            return Self.splitThinkingAndAnswer(raw).answer.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let messages = [["role": "system", "content": system], ["role": "user", "content": prompt]]
        return try await askServer(s, parameters: .resolve(s, task: kind, needed: maxTokens), messages: messages, needed: maxTokens, onProgress: task == .create ? Self.onCreateProgress : nil)
    }

    /// Sends a chat request to the server in these (routed) settings and collects the visible text. It is streamed, so that a model
    /// may think for minutes without running into a timeout, and a model that repeats itself is stopped.
    private func askServer(_ s: HippoSettings, parameters: LLMRequestParameters, messages: [[String: Any]], needed: Int, onProgress: (@Sendable (Progress) -> Void)? = nil) async throws -> String {
        guard let url = URL(string: "\(Self.normalizedV1BaseURL(s.llmEndpointURL))/chat/completions") else { throw URLError(.badURL) }
        await prepareServer(s)
        // Between two pieces of text, not for the whole answer: reading a long prompt or loading a model takes its time.
        let req = Self.makeRequest(url: url, method: "POST", apiKey: s.llmApiKey, timeout: 300)
        let payload = s.chatPayload(parameters, messages: messages, stream: true)
        let ticket = try await LLMPowerPacer.shared.begin(capWatts: Self.wattCap(for: s))
        defer {
            ticket?.finish()
            recordServerActivity(modelID: s.llmSelectedModel, endpointURL: s.llmEndpointURL, preset: s.llmProviderPreset)
        }
        let (bytes, response) = try await Self.send(req, body: payload) { try await URLSession.shared.bytes(for: $0) }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            var body = ""
            for try await line in bytes.lines where body.count < 600 { body += line }
            throw NSError(domain: "Hippo", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: HTTPErrorSummary.message(status: http.statusCode, body: body)])
        }

        var text = "", reasoningLength = 0, plainBody = "", isCutOff = false
        var checkedLength = 0, reported = Date.distantPast
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { plainBody += line; continue }
            let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if data == "[DONE]" { break }
            guard let object = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any],
                  let choice = (object["choices"] as? [[String: Any]])?.first else { continue }
            if let delta = choice["delta"] as? [String: Any] {
                reasoningLength += ((delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String) ?? "").count
                text += delta["content"] as? String ?? ""
            }
            if choice["finish_reason"] as? String == "length" { isCutOff = true }
            if let onProgress, -reported.timeIntervalSinceNow > 0.25 {
                reported = Date()
                let isThinking = text.isEmpty || (text.contains("<think>") && !text.contains("</think>"))
                onProgress(Progress(isThinking: isThinking && (reasoningLength > 0 || !text.isEmpty), characters: isThinking ? 0 : text.count, needed: needed))
            }
            if text.count - checkedLength > 1_500 {
                checkedLength = text.count
                if LLMRepetitionGuard.repeatingTailLength(in: text) > 0 { break }
            }
        }
        // A server that does not stream answers in one piece.
        if text.isEmpty, let object = try? JSONSerialization.jsonObject(with: Data(plainBody.utf8)) as? [String: Any], let choice = (object["choices"] as? [[String: Any]])?.first {
            text = (choice["message"] as? [String: Any])?["content"] as? String ?? ""
            if choice["finish_reason"] as? String == "length" { isCutOff = true }
        }
        let answer = Self.splitThinkingAndAnswer(text).answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if answer.isEmpty, isCutOff {
            throw NSError(domain: "Hippo", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Das Modell hat die ganze Länge zum Nachdenken gebraucht und nichts geschrieben. Erhöhe unter „KI-Antworten“ die Reserve fürs Denken oder schalte Denken aus.".localizedText()])
        }
        return LLMRepetitionGuard.sanitize(answer).text
    }

    /// Starts the local server and loads the model if the user wants that. Not again for every one of many requests in a row.
    private func prepareServer(_ s: HippoSettings) async {
        let isInUse = Self.lifecycleLock.withLock {
            Self.lastServerUse.map { !$0.unloaded && $0.modelID == s.llmSelectedModel && $0.endpointURL == s.llmEndpointURL && -$0.date.timeIntervalSinceNow < 60 } ?? false
        }
        if !isInUse {
            _ = await ensureLocalEndpointReady(preset: s.llmProviderPreset, endpointURL: s.llmEndpointURL, apiKey: s.llmApiKey, modelID: s.llmSelectedModel, settings: s)
        }
        recordServerActivity(modelID: s.llmSelectedModel, endpointURL: s.llmEndpointURL, preset: s.llmProviderPreset)
    }

    /// Generates a short factual description of a figure or slide image during indexing (task `.imageDescription`).
    /// Requires a vision-capable server model; returns nil silently for text-only providers or Apple on-device.
    public func describeImage(
        imagePath: String,
        documentTitle: String,
        figureLabel: String,
        existingCaption: String,
        settings: HippoSettings
    ) async throws -> String? {
        let hint = existingCaption.isEmpty ? "" : "\nVorhandene Bildunterschrift: \(existingCaption)"
        return try? await askAboutImage(
            imagePath,
            system: "Beschreibe medizinische/wissenschaftliche Abbildungen und Folien präzise und sachlich in 2–3 Sätzen auf Deutsch (dargestellte Strukturen, Beschriftungen, Achsen, klinischer Befund). Keine Einleitung.",
            question: "Dokument: \(HippoTextSanitizer.displayTitle(documentTitle)) · \(figureLabel)\(hint)\nBeschreibe kurz, was diese Abbildung zeigt.",
            maxTokens: 180, settings: settings
        )
    }

    /// Whether there is a server model to show pictures to. If it cannot see after all, `pictureTitle` throws.
    static func seesPictures(_ settings: HippoSettings) -> Bool {
        let s = settings.routed(for: .imageDescription)
        return !AnswerProviderID.isBuiltIn(s.provider(for: .answers)) && !s.llmEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !s.llmSelectedModel.isEmpty && !isTextOnlyModel(s.llmSelectedModel)
    }

    /// Short name of what a picture shows; nil for a text box, a page header or the like.
    func pictureTitle(_ imagePath: String, settings: HippoSettings) async throws -> String? {
        let answer = try await askAboutImage(
            imagePath,
            system: """
            Du benennst Abbildungen aus Lehrbüchern und Folien. Beurteile nur, was auf dem Bild zu sehen ist.
            „title“ sagt in höchstens 10 Wörtern, was die Abbildung zeigt. „isPicture“ ist true für Fotos, Zeichnungen, Schemata, Diagramme und Aufnahmen, false für reine Textkästen, Seitenköpfe, Logos und abgeschnittenen Text.
            Antworte NUR mit JSON: {"title":"…","isPicture":true}
            """,
            question: "Was zeigt diese Abbildung?", maxTokens: 120, settings: settings
        )
        guard let data = StudyStudioService.extractJSONObjectData(from: answer), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["isPicture"] as? Bool == true,
              let title = (object["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        return String(title.prefix(120))
    }

    private func askAboutImage(_ imagePath: String, system: String, question: String, maxTokens: Int, settings: HippoSettings) async throws -> String {
        let s = settings.routed(for: .imageDescription)
        guard Self.seesPictures(settings), let picture = Self.jpegDataURL(imagePath, maxPixel: 1024) else { throw URLError(.unsupportedURL) }
        let answer = try await askServer(s, parameters: .resolve(s, task: .imageDescription, needed: maxTokens), messages: [
            ["role": "system", "content": system],
            ["role": "user", "content": [["type": "text", "text": question], ["type": "image_url", "image_url": ["url": picture]]]],
        ], needed: maxTokens)
        guard !answer.isEmpty else { throw URLError(.zeroByteResource) }
        return answer
    }

    // MARK: Images for vision models

    public struct PromptImage: Codable, Sendable, Equatable {
        public let index: Int
        public let path: String
    }

    /// Figure hits first (in rank order), then one figure of each text hit's page, at most `max`, no duplicates.
    public static func imagesForPrompt(_ chunks: [SearchResultItem], max: Int) -> [PromptImage] {
        guard max > 0 else { return [] }
        var out: [PromptImage] = []
        for (i, ch) in chunks.enumerated() where out.count < max {
            if let fig = ch.figure, FileManager.default.fileExists(atPath: fig.croppedImagePath) {
                out.append(PromptImage(index: i + 1, path: fig.croppedImagePath))
            }
        }
        for (i, ch) in chunks.enumerated() where out.count < max && ch.figure == nil {
            if let fig = ch.figuresOnPage.first, FileManager.default.fileExists(atPath: fig.croppedImagePath),
               !out.contains(where: { $0.path == fig.croppedImagePath }) {
                out.append(PromptImage(index: i + 1, path: fig.croppedImagePath))
            }
        }
        return out
    }

    /// OpenAI-style content: text, then each image labelled with its source number.
    static func userContent(_ text: String, images: [PromptImage]) -> Any {
        guard !images.isEmpty else { return text }
        var parts: [[String: Any]] = [["type": "text", "text": text]]
        for img in images {
            guard let url = jpegDataURL(img.path) else { continue }
            parts.append(["type": "text", "text": "Bild zu Quelle [\(img.index)]:"])
            parts.append(["type": "image_url", "image_url": ["url": url]])
        }
        return parts
    }

    /// Downscaled JPEG (max. 1024 px) as data URL – crops are rendered at print resolution.
    static func jpegDataURL(_ path: String, maxPixel: Int = 1024) -> String? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return "data:image/jpeg;base64," + (data as Data).base64EncodedString()
    }

    private static let textOnlyLock = NSLock()
    nonisolated(unsafe) private static var textOnlyModels: Set<String> = []

    public static func isTextOnlyModel(_ model: String) -> Bool {
        textOnlyLock.withLock { textOnlyModels.contains(model) }
    }

    static func markTextOnly(_ model: String) {
        _ = textOnlyLock.withLock { textOnlyModels.insert(model) }
    }

    // MARK: - Local Endpoint Lifecycle (Auto-Start, Auto-Load, Auto-Unload for oMLX / LM Studio / Ollama)

    private struct LastServerUse: Sendable {
        var date: Date
        var modelID: String
        var endpointURL: String
        var preset: LLMProviderPreset
        var unloaded: Bool
    }
    private static let lifecycleLock = NSLock()
    nonisolated(unsafe) private static var lastServerUse: LastServerUse?

    public func recordServerActivity(modelID: String, endpointURL: String, preset: LLMProviderPreset) {
        Self.lifecycleLock.withLock {
            Self.lastServerUse = LastServerUse(date: Date(), modelID: modelID, endpointURL: endpointURL, preset: preset, unloaded: false)
        }
    }

    public static func isLoopbackEndpoint(_ rawURL: String) -> Bool {
        guard let host = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() else {
            return false
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "0.0.0.0"
    }

    /// Watt cap for a request to the server in `settings`; 0 for servers that do not run on this Mac.
    static func wattCap(for settings: HippoSettings) -> Int {
        guard settings.llmWattCapMode != .off, isLoopbackEndpoint(settings.llmEndpointURL) else { return 0 }
        return PowerBudgetController.llmWattCap(settings: settings, tier: PowerManager.shared.effectiveProfile(settings: settings).tier)
    }

    private static func runCLI(_ executable: String, arguments: [String], timeoutSeconds: TimeInterval = 20) async -> Bool {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return false }
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                proc.standardOutput = Pipe()
                proc.standardError = Pipe()
                do {
                    try proc.run()
                    let deadline = Date().addingTimeInterval(timeoutSeconds)
                    while proc.isRunning && Date() < deadline {
                        Thread.sleep(forTimeInterval: 0.1)
                    }
                    if proc.isRunning { proc.terminate() }
                    cont.resume(returning: proc.terminationStatus == 0)
                } catch {
                    cont.resume(returning: false)
                }
            }
        }
    }

    private static func launchAppInBackground(appName: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-gj", "-a", appName]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
    }

    private static func resolveExecutable(candidates: [String]) -> String? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Checks whether the local server is reachable; if not and `autoStartLocalEndpoint` is enabled, starts oMLX,
    /// LM Studio, or Ollama automatically and optionally pre-loads the selected model. Never touches remote hosts.
    @discardableResult
    public func ensureLocalEndpointReady(
        preset: LLMProviderPreset,
        endpointURL: String,
        apiKey: String,
        modelID: String,
        settings: HippoSettings,
        onStart: (@Sendable () -> Void)? = nil
    ) async -> Bool {
        guard settings.autoStartLocalEndpoint || settings.autoLoadEndpointModel else { return true }
        guard preset != .customOpenAI, Self.isLoopbackEndpoint(endpointURL) else { return true }
        let base = Self.normalizedV1BaseURL(endpointURL)
        guard let modelsURL = URL(string: "\(base)/models") else { return false }

        func quickReachable() async -> Bool {
            let req = Self.makeRequest(url: modelsURL, method: "GET", apiKey: apiKey, timeout: 1.5)
            guard let (_, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse else { return false }
            return (200...299).contains(http.statusCode) || http.statusCode == 401 || http.statusCode == 403
        }

        var reachable = await quickReachable()
        if !reachable, settings.autoStartLocalEndpoint {
            onStart?()
            // The command line tools return when the server runs; an app that is opened needs a moment.
            var checks = 24
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            switch preset {
            case .omlx:
                if let cli = Self.resolveExecutable(candidates: ["\(home)/.omlx/bin/omlx", "/opt/homebrew/bin/omlx", "/usr/local/bin/omlx"]) {
                    checks = await Self.runCLI(cli, arguments: ["start", "--timeout", "12"], timeoutSeconds: 15) ? 4 : 1
                } else {
                    Self.launchAppInBackground(appName: "oMLX")
                }
            case .lmStudio:
                if let cli = Self.resolveExecutable(candidates: ["\(home)/.lmstudio/bin/lms", "/opt/homebrew/bin/lms", "/usr/local/bin/lms"]) {
                    checks = await Self.runCLI(cli, arguments: ["server", "start"], timeoutSeconds: 12) ? 4 : 1
                } else {
                    Self.launchAppInBackground(appName: "LM Studio")
                }
            case .ollama:
                if let cli = Self.resolveExecutable(candidates: ["/opt/homebrew/bin/ollama", "/usr/local/bin/ollama"]) {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: cli)
                    proc.arguments = ["serve"]
                    proc.standardOutput = Pipe()
                    proc.standardError = Pipe()
                    try? proc.run()
                } else {
                    Self.launchAppInBackground(appName: "Ollama")
                }
            case .customOpenAI:
                break
            }

            // Poll until the local server responds (max 12 s)
            for _ in 0..<checks {
                if await quickReachable() {
                    reachable = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }

        guard reachable else { return false }

        if settings.autoLoadEndpointModel, !modelID.isEmpty {
            _ = await loadModelInServer(modelID: modelID, endpointURL: endpointURL, apiKey: apiKey, preset: preset)
        }
        return true
    }

    /// Periodically called by Hippo's idle timer: unloads the active model on a local oMLX / LM Studio / Ollama server
    /// after `endpointIdleUnloadMinutes` of inactivity when `autoUnloadEndpointModelOnIdle` is enabled.
    public func checkAndUnloadIdleLocalEndpoint(settings: HippoSettings) async {
        guard settings.autoUnloadEndpointModelOnIdle else { return }
        let snapshot: LastServerUse? = Self.lifecycleLock.withLock { Self.lastServerUse }
        guard let last = snapshot, !last.unloaded, !last.modelID.isEmpty,
              last.preset != .customOpenAI, Self.isLoopbackEndpoint(last.endpointURL) else {
            return
        }
        let idleSeconds = Date().timeIntervalSince(last.date)
        guard idleSeconds >= Double(max(1, settings.endpointIdleUnloadMinutes) * 60) else { return }
        let res = await unloadModelInServer(
            modelID: last.modelID,
            endpointURL: last.endpointURL,
            apiKey: settings.llmApiKey,
            preset: last.preset
        )
        if res.ok {
            Self.lifecycleLock.withLock {
                if Self.lastServerUse?.date == last.date {
                    Self.lastServerUse?.unloaded = true
                }
            }
        }
    }

    /// Loads a model into the local server (oMLX via `/v1/models/{id}/load`, LM Studio via `lms load`, Ollama on demand).
    public func loadModelInServer(
        modelID: String,
        endpointURL: String,
        apiKey: String,
        preset: LLMProviderPreset = .omlx
    ) async -> (ok: Bool, message: String) {
        switch preset {
        case .omlx:
            let base = Self.normalizedV1BaseURL(endpointURL)
            let cleanID = modelID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? modelID
            guard let url = URL(string: "\(base)/models/\(cleanID)/load") else {
                return (false, "Ungültige URL".localizedText())
            }
            var req = Self.makeRequest(url: url, method: "POST", apiKey: apiKey, timeout: 60)
            req.httpBody = Data("{}".utf8)
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    let err = String(data: data, encoding: .utf8) ?? "Fehler".localizedText()
                    return (false, "Laden fehlgeschlagen: %@".localizedText("\(err)"))
                }
                return (true, "Modell '%@' erfolgreich geladen".localizedText("\(modelID)"))
            } catch {
                return (false, error.localizedDescription)
            }

        case .lmStudio:
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            if Self.isLoopbackEndpoint(endpointURL),
               let cli = Self.resolveExecutable(candidates: ["\(home)/.lmstudio/bin/lms", "/opt/homebrew/bin/lms", "/usr/local/bin/lms"]) {
                let ok = await Self.runCLI(cli, arguments: ["load", modelID, "--yes"], timeoutSeconds: 45)
                return ok ? (true, "Modell '%@' in LM Studio geladen".localizedText("\(modelID)")) : (false, "LM Studio lädt Modell bei Bedarf".localizedText())
            }
            return (true, "LM Studio lädt Modell bei Bedarf".localizedText())

        case .ollama, .customOpenAI:
            return (true, "Modell wird bei Anfrage geladen".localizedText())
        }
    }

    /// Unloads a model from oMLX, LM Studio, or Ollama to immediately reclaim Unified Memory / VRAM.
    public func unloadModelInServer(
        modelID: String,
        endpointURL: String,
        apiKey: String,
        preset: LLMProviderPreset = .omlx
    ) async -> (ok: Bool, message: String) {
        let base = Self.normalizedV1BaseURL(endpointURL)
        switch preset {
        case .omlx:
            let cleanID = modelID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? modelID
            guard let url = URL(string: "\(base)/models/\(cleanID)/unload") else {
                return (false, "Ungültige URL".localizedText())
            }
            var req = Self.makeRequest(url: url, method: "POST", apiKey: apiKey, timeout: 20)
            req.httpBody = Data("{}".utf8)
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    let err = String(data: data, encoding: .utf8) ?? "Fehler".localizedText()
                    return (false, "Entladen fehlgeschlagen: %@".localizedText("\(err)"))
                }
                return (true, "Modell '%@' aus dem Speicher entladen".localizedText("\(modelID)"))
            } catch {
                return (false, error.localizedDescription)
            }

        case .lmStudio:
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            if Self.isLoopbackEndpoint(endpointURL),
               let cli = Self.resolveExecutable(candidates: ["\(home)/.lmstudio/bin/lms", "/opt/homebrew/bin/lms", "/usr/local/bin/lms"]) {
                let ok = await Self.runCLI(cli, arguments: ["unload", modelID], timeoutSeconds: 15)
                if ok { return (true, "Modell '%@' aus LM Studio entladen".localizedText("\(modelID)")) }
            }
            // Fallback HTTP unload for LM Studio v0/v1 API
            let hostBase = base.hasSuffix("/v1") ? String(base.dropLast(3)) : base
            if let url = URL(string: "\(hostBase)/api/v0/models/unload") {
                var req = Self.makeRequest(url: url, method: "POST", apiKey: apiKey, timeout: 15)
                req.httpBody = try? JSONSerialization.data(withJSONObject: ["model": modelID])
                if let (_, resp) = try? await URLSession.shared.data(for: req),
                   let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    return (true, "Modell '%@' aus LM Studio entladen".localizedText("\(modelID)"))
                }
            }
            return (false, "Entladen über LM Studio fehlgeschlagen".localizedText())

        case .ollama:
            let hostBase = base.hasSuffix("/v1") ? String(base.dropLast(3)) : base
            guard let url = URL(string: "\(hostBase)/api/generate") else {
                return (false, "Ungültige Ollama-URL".localizedText())
            }
            var req = Self.makeRequest(url: url, method: "POST", apiKey: apiKey, timeout: 15)
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["model": modelID, "keep_alive": 0])
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    let err = String(data: data, encoding: .utf8) ?? "Fehler".localizedText()
                    return (false, "Ollama-Entladen fehlgeschlagen: %@".localizedText("\(err)"))
                }
                return (true, "Modell '%@' aus Ollama entladen".localizedText("\(modelID)"))
            } catch {
                return (false, error.localizedDescription)
            }

        case .customOpenAI:
            return (false, "Dieser OpenAI-Endpunkt unterstützt kein Remote-Entladen.".localizedText())
        }
    }

    /// Cleans up double-encoded UTF-8 artifacts in PDF titles for display
    public static func sanitizeTitle(_ raw: String) -> String {
        HippoTextSanitizer.displayTitle(raw)
    }

    /// Separates `<think>...</think>` or `Thinking Process:` blocks from the visible answer
    public static func splitThinkingAndAnswer(_ text: String) -> (thinking: String, answer: String) {
        // Some chat templates (Qwen 3.x) put the opening <think> into the prompt, so only </think> is streamed.
        if !text.contains("<think>"), let endRange = text.range(of: "</think>") {
            let thinkContent = String(text[..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let answerContent = String(text[endRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (thinkContent, answerContent)
        }
        if text.contains("<think>") {
            if let startRange = text.range(of: "<think>") {
                if let endRange = text.range(of: "</think>") {
                    let thinkContent = String(text[startRange.upperBound..<endRange.lowerBound])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let before = String(text[..<startRange.lowerBound])
                    let after = String(text[endRange.upperBound...])
                    let answerContent = (before + after).trimmingCharacters(in: .whitespacesAndNewlines)
                    return (thinkContent, answerContent)
                } else {
                    let thinkContent = String(text[startRange.upperBound...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let before = String(text[..<startRange.lowerBound])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return (thinkContent, before)
                }
            }
        }

        if text.hasPrefix("Thinking Process:\n") || text.hasPrefix("Thinking Process:") {
            let lines = text.components(separatedBy: "\n")
            var thinkingLines: [String] = []
            var answerLines: [String] = []
            var isAnswer = false

            for line in lines {
                if !isAnswer && (line.starts(with: "## Antwort") || line.starts(with: "Antwort:") || line.starts(with: "Final Answer:") || line.starts(with: "Conclusion:")) {
                    isAnswer = true
                    continue
                }
                if isAnswer {
                    answerLines.append(line)
                } else {
                    thinkingLines.append(line)
                }
            }
            if !answerLines.isEmpty {
                return (thinkingLines.joined(separator: "\n"), answerLines.joined(separator: "\n"))
            }
        }

        return ("", text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - Agentic Tiefenrecherche (Multi-Step Tool Loop + Cited Final Synthesis)

    public struct ParsedToolCall: Equatable, Sendable {
        public var tool: String
        public var arg1: String
        public var arg2: String?

        public init(tool: String, arg1: String, arg2: String? = nil) {
            self.tool = tool
            self.arg1 = arg1
            self.arg2 = arg2
        }
    }

    /// Parses structured tool requests emitted by the planning turn (supports both `TOOL: name | arg` lines
    /// and compact JSON arrays `[{"tool": "...", "query": "..."}]`).
    public static func parseAgenticToolCalls(_ raw: String) -> [ParsedToolCall] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.uppercased().hasPrefix("DONE") || trimmed.uppercased() == "FERTIG" {
            return []
        }

        // 1. Try JSON array / object extraction if model responded in JSON
        if let start = trimmed.firstIndex(of: "["), let end = trimmed.lastIndex(of: "]"), start < end,
           let data = String(trimmed[start...end]).data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            var calls: [ParsedToolCall] = []
            for obj in arr {
                guard let name = (obj["tool"] as? String ?? obj["name"] as? String)?.lowercased().trimmingCharacters(in: .whitespaces),
                      !name.isEmpty else { continue }
                let q = (obj["query"] as? String ?? obj["arg"] as? String ?? obj["document"] as? String ?? obj["chunk_id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let p = (obj["pages"] as? String ?? obj["arg2"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                if !q.isEmpty { calls.append(ParsedToolCall(tool: name, arg1: q, arg2: p)) }
            }
            if !calls.isEmpty { return Array(calls.prefix(2)) }
        }

        // 2. Parse robust line-oriented `TOOL: <tool> | <arg1> [| <arg2>]` format
        let allowed = Set(["search_hybrid", "search_graph", "browse_tree", "get_toc", "read_pages", "expand_context", "search_figures"])
        var calls: [ParsedToolCall] = []
        for line in trimmed.components(separatedBy: .newlines) {
            let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"^[-•*\d.)\s]+"#, with: "", options: .regularExpression)
            if clean.uppercased() == "DONE" || clean.uppercased() == "FERTIG" { break }
            let body: String
            if clean.uppercased().hasPrefix("TOOL:") {
                body = String(clean.dropFirst("TOOL:".count)).trimmingCharacters(in: .whitespaces)
            } else {
                body = clean
            }
            let parts = body.split(separator: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard parts.count >= 2 else { continue }
            let toolName = parts[0].lowercased()
            guard allowed.contains(toolName), !parts[1].isEmpty else { continue }
            let arg2 = parts.count >= 3 ? parts[2] : nil
            calls.append(ParsedToolCall(tool: toolName, arg1: parts[1], arg2: arg2))
            if calls.count >= 2 { break }
        }
        return calls
    }

    /// Runs an autonomous 1–3 step research loop (Graph, Tree, Hybrid, TOC, Read Pages, Expand, Figures)
    /// before streaming the final cited `[1][2]` answer.
    public func streamAgenticRAGSynthesis(
        query: String,
        initialChunks: [SearchResultItem],
        settings: HippoSettings,
        tools: AgenticToolProvider,
        maxRounds: Int = 2,
        onSourcesUpdated: (@Sendable ([SearchResultItem]) -> Void)? = nil,
        onUpdate: @escaping @Sendable (AISynthesisStreamState) -> Void
    ) async {
        let modelName = AnswerProviderID.isBuiltIn(settings.provider(for: .answers))
            ? settings.providerName(settings.provider(for: .answers))
            : settings.llmSelectedModel

        var gathered = initialChunks
        var seenChunkIDs = Set(gathered.map(\.chunkID))
        var steps: [AgenticResearchStep] = [
            AgenticResearchStep(
                tool: "initial",
                query: query,
                summary: "%@ Ersttreffer aus %@".localizedText("\(initialChunks.count)", settings.ragStoreEngine.displayName.localizedText()),
                hitCount: initialChunks.count,
                isRunning: false
            )
        ]
        var extraNotes: [String] = []

        func emitPlanningState() {
            let cits = gathered.enumerated().map { idx, ch in
                AISynthesisCitation(
                    index: idx + 1,
                    chunkID: ch.chunkID,
                    documentID: ch.documentID,
                    documentTitle: ch.documentTitle,
                    documentPath: ch.documentPath,
                    pageNumber: ch.pageNumber,
                    breadcrumb: ch.breadcrumb,
                    snippet: String(ch.matchedContent.prefix(240))
                )
            }
            onUpdate(AISynthesisStreamState(
                isGenerating: true,
                modelUsed: modelName,
                citations: cits,
                researchSteps: steps
            ))
        }

        emitPlanningState()

        let plannerSystem = """
        Du bist der Recherche-Planer von Hippo. Prüfe, ob die bisherigen Quellen ausreichen, um die Nutzerfrage vollständig, \
        präzise und fachlich lückenlos zu beantworten (inkl. Dosierungen, Differentialdiagnosen, Kontraindikationen, Tabellen/Abbildungen oder Querverbindungen).
        Wenn sie ausreichen, antworte ausschließlich mit:
        DONE
        Andernfalls wähle 1 bis 2 gezielte Folge-Werkzeuge, genau eines pro Zeile im Format:
        TOOL: search_hybrid | <neue präzisere Suchanfrage>
        TOOL: search_graph | <verknüpfte Fachbegriffe für Multi-Hop>
        TOOL: browse_tree | <übergeordnetes Thema oder Kapitel>
        TOOL: get_toc | <Dokumenttitel>
        TOOL: read_pages | <Dokumenttitel> | <StartSeite>-<EndSeite>
        TOOL: expand_context | <chunkID>
        TOOL: search_figures | <gesuchtes Schema / Tabelle / Diagramm>
        Gib keine Erklärung aus, nur DONE oder die TOOL:-Zeilen.
        """

        for _ in 0..<max(1, min(3, maxRounds)) {
            if Task.isCancelled { return }
            let sourceDigest = gathered.prefix(8).enumerated().map { i, item in
                "[\(i + 1)] \(Self.sanitizeTitle(item.documentTitle)) (S. \(item.pageNumber), id=\(item.chunkID)): \(item.matchedContent.prefix(220))"
            }.joined(separator: "\n")
            let notesDigest = extraNotes.isEmpty ? "" : "\nZusatzinfos aus bisherigen Schritten:\n" + extraNotes.joined(separator: "\n")
            let plannerPrompt = """
            Frage: \(query)

            Bisherige Quellen (\(gathered.count)):
            \(sourceDigest)\(notesDigest)
            """

            guard let planRaw = try? await complete(
                task: .answers, parametersOf: .rephrase, system: plannerSystem, prompt: plannerPrompt, settings: settings, maxTokens: 160
            ) else { break }

            let calls = Self.parseAgenticToolCalls(planRaw)
            if calls.isEmpty { break }

            for call in calls {
                if Task.isCancelled { return }
                let stepID = UUID().uuidString
                let displayQuery = call.arg2.map { "\(call.arg1) (\($0))" } ?? call.arg1
                steps.append(AgenticResearchStep(id: stepID, tool: call.tool, query: displayQuery, summary: "Läuft …".localizedText(), hitCount: 0, isRunning: true))
                emitPlanningState()

                var added = 0
                var summaryNote = ""

                do {
                    switch call.tool {
                    case "search_hybrid":
                        let hits = try await tools.searchHybrid(call.arg1)
                        for h in hits where gathered.count < 12 && seenChunkIDs.insert(h.chunkID).inserted {
                            gathered.append(h)
                            added += 1
                        }
                        summaryNote = "+%@ neue Textstellen".localizedText("\(added)")
                    case "search_graph":
                        let hits = try await tools.searchGraph(call.arg1)
                        for h in hits where gathered.count < 12 && seenChunkIDs.insert(h.chunkID).inserted {
                            gathered.append(h)
                            added += 1
                        }
                        summaryNote = "+%@ Treffer aus dem Begriffsnetz".localizedText("\(added)")
                    case "browse_tree":
                        let nodes = try await tools.browseTree(call.arg1)
                        added = nodes.count
                        let lines = nodes.prefix(4).map { "• \($0.node.title): \($0.node.summary.prefix(160))" }
                        if !lines.isEmpty { extraNotes.append("Baum-Überblick zu „\(call.arg1)“:\n" + lines.joined(separator: "\n")) }
                        summaryNote = "%@ passende Kapitel".localizedText("\(nodes.count)")
                    case "get_toc":
                        let tocText = try await tools.getTOC(call.arg1)
                        if !tocText.isEmpty {
                            extraNotes.append("Gliederung „\(call.arg1)“:\n\(tocText.prefix(500))")
                            added = 1
                            summaryNote = "Gliederung geladen".localizedText()
                        } else {
                            summaryNote = "Keine Gliederung gefunden".localizedText()
                        }
                    case "read_pages":
                        let rangeParts = (call.arg2 ?? "1").split(separator: "-").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                        let pStart = rangeParts.first ?? 1
                        let pEnd = rangeParts.count > 1 ? rangeParts[1] : pStart
                        let pages = try await tools.readPages(call.arg1, pStart, min(pStart + 3, max(pStart, pEnd)))
                        for h in pages where gathered.count < 12 && seenChunkIDs.insert(h.chunkID).inserted {
                            gathered.append(h)
                            added += 1
                        }
                        summaryNote = "+%@ Abschnitte gelesen".localizedText("\(added)")
                    case "expand_context":
                        if let exp = try await tools.expandContext(call.arg1) {
                            if let idx = gathered.firstIndex(where: { $0.chunkID == exp.chunkID }) {
                                gathered[idx] = exp
                            } else if gathered.count < 12 {
                                gathered.append(exp)
                            }
                            added = 1
                            summaryNote = "Umfeld gelesen".localizedText()
                        } else {
                            summaryNote = "Abschnitt nicht gefunden".localizedText()
                        }
                    case "search_figures":
                        let figs = try await tools.searchFigures(call.arg1)
                        for h in figs where gathered.count < 12 && seenChunkIDs.insert(h.chunkID).inserted {
                            gathered.append(h)
                            added += 1
                        }
                        summaryNote = "+%@ Abbildungen".localizedText("\(added)")
                    default:
                        summaryNote = "Übersprungen"
                    }
                } catch {
                    summaryNote = "Fehler: \(error.localizedDescription)"
                }

                if let idx = steps.firstIndex(where: { $0.id == stepID }) {
                    steps[idx].isRunning = false
                    steps[idx].hitCount = added
                    steps[idx].summary = summaryNote
                }
                onSourcesUpdated?(gathered)
                emitPlanningState()
            }
        }

        // Final cited synthesis streaming with preserved research steps trace!
        let finalSteps = steps
        let enrichedQuery = extraNotes.isEmpty
            ? query
            : "\(query)\n\n[Zusätzliche Struktur-/Gliederungsergebnisse der Tiefenrecherche:\n\(extraNotes.joined(separator: "\n"))]"

        await streamRAGSynthesis(
            query: enrichedQuery,
            chunks: gathered,
            settings: settings,
            history: [],
            newSourcesStartIndex: 0,
            useAllChunks: true
        ) { state in
            var copy = state
            copy.researchSteps = finalSteps
            onUpdate(copy)
        }
    }
}

/// Short, readable reason from an HTTP error body. Proxies and tunnels (e.g. Cloudflare) answer with a whole HTML
/// page, which must not end up in the settings or the answer view.
public enum HTTPErrorSummary {
    public static func text(_ body: String, limit: Int = 160) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        // OpenAI-compatible servers: {"error": {"message": "…"}} or {"error": "…"} or {"detail": "…"}.
        if let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let message = (json["error"] as? [String: Any])?["message"] as? String
                ?? json["error"] as? String ?? json["detail"] as? String ?? json["message"] as? String
            if let message { return String(message.prefix(limit)) }
        }
        if trimmed.range(of: #"<(!doctype|html|head|body)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            if let r = trimmed.range(of: #"(?is)<title[^>]*>(.*?)</title>"#, options: .regularExpression) {
                let title = String(trimmed[r])
                    .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { return String(title.prefix(limit)) }
            }
            return ""
        }
        let flat = trimmed.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }

    /// "HTTP 530 · reason" (reason from the body, else the standard phrase for the status code).
    public static func message(status: Int, body: String) -> String {
        let reason = text(body)
        let fallback = HTTPURLResponse.localizedString(forStatusCode: status)
        return "HTTP \(status) · " + (reason.isEmpty ? fallback : reason)
    }
}
