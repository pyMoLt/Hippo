import Foundation

// MARK: - Per-Model LLM Profile

/// Per-model inference overrides (precedence: Model Profile > Global Settings > Server Defaults). Nil: like the global settings,
/// or not sent for values that have no global setting.
/// Keyed by normalized model ID (`LLMModelProfile.key(for:)`), so settings follow the model across endpoints.
public struct LLMModelProfile: Codable, Equatable, Sendable {
    public var temperature: LLMChoice<Double>?
    public var topP: Double?
    public var topK: Int?
    public var minP: Double?
    public var maxTokens: LLMChoice<Int>?
    public var enableThinking: LLMChoice<Bool>?
    /// Reasoning effort level (`"none"`, `"low"`, `"medium"`, `"high"`, `"xhigh"`).
    public var reasoningEffort: String?
    /// Keep previous turns' thinking blocks in follow-up prompts (`chat_template_kwargs.preserve_thinking`).
    public var preserveThinking: Bool?
    /// Override whether images/figures are sent to this model (nil = auto-detect from model name).
    public var visionEnabled: Bool?
    /// Arbitrary `chat_template_kwargs` strings (parsed to Bool / Int / Double / String when serialized).
    public var templateKwargs: [String: String] = [:]

    public var isEmpty: Bool { self == LLMModelProfile() }

    public init(
        temperature: LLMChoice<Double>? = nil,
        topP: Double? = nil,
        topK: Int? = nil,
        minP: Double? = nil,
        maxTokens: LLMChoice<Int>? = nil,
        enableThinking: LLMChoice<Bool>? = nil,
        reasoningEffort: String? = nil,
        preserveThinking: Bool? = nil,
        visionEnabled: Bool? = nil,
        templateKwargs: [String: String] = [:]
    ) {
        self.temperature = temperature
        self.topP = topP
        self.topK = topK
        self.minP = minP
        self.maxTokens = maxTokens
        self.enableThinking = enableThinking
        self.reasoningEffort = reasoningEffort
        self.preserveThinking = preserveThinking
        self.visionEnabled = visionEnabled
        self.templateKwargs = templateKwargs
    }

    /// Normalized lookup key stripping repo prefix and case (`"mlx-community/Qwen3.5-4B"` → `"qwen3.5-4b"`).
    public static func key(for model: String) -> String {
        (model.split(separator: "/").last.map(String.init) ?? model)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    /// Converts free-form template kwarg text into typed JSON values.
    public static func jsonValue(_ text: String) -> Any {
        let t = text.trimmingCharacters(in: .whitespaces)
        switch t.lowercased() {
        case "true", "an", "on", "yes", "ja": return true
        case "false", "aus", "off", "no", "nein": return false
        default: break
        }
        if let i = Int(t) { return i }
        if let d = Double(t) { return d }
        return t
    }
}

// MARK: - Known Model Family Presets ("Optimierte Einstellungen laden?")

public struct LLMModelFamilyPreset: Sendable, Equatable {
    public let name: String
    public let patterns: [String]
    public let summary: String
    public let effortLevels: [String]
    public let supportsPreserveThinking: Bool
    public let recommended: LLMModelProfile

    public static let all: [LLMModelFamilyPreset] = [
        LLMModelFamilyPreset(
            name: "Sage-A1.5",
            patterns: ["sage-a1.5", "sage-a1_5", "sage_a1.5"],
            summary: "Qwen3.6-Basis mit Verification-Modus: prüft im Gedankengang Belege und korrigiert falsche Wege.",
            effortLevels: [],
            supportsPreserveThinking: true,
            recommended: LLMModelProfile(
                temperature: 1.0, topP: 0.95, topK: 20, minP: 0.0,
                enableThinking: true, preserveThinking: true,
                templateKwargs: ["verification": "true"]
            )
        ),
        LLMModelFamilyPreset(
            name: "Qwen 3.8",
            patterns: ["qwen3.8", "qwen3_8"],
            summary: "Unterstützt Denkstufen über reasoning_effort (low–xhigh) sowie Preserve Thinking für Folgefragen.",
            effortLevels: ["low", "medium", "high", "xhigh"],
            supportsPreserveThinking: true,
            recommended: LLMModelProfile(
                temperature: 0.6, topP: 0.95, topK: 20, minP: 0.0,
                reasoningEffort: "medium", preserveThinking: true
            )
        ),
        LLMModelFamilyPreset(
            name: "Qwen 3.5 / 3.6",
            patterns: ["qwen3.6", "qwen3.5", "qwen3_6", "qwen3_5", "qwen3-", "qwen3."],
            summary: "Qwen 3.x: empfohlen mit Temperatur 0,6, Top-P 0,95, Top-K 20 und optionalem Denken.",
            effortLevels: [],
            supportsPreserveThinking: true,
            recommended: LLMModelProfile(
                temperature: 0.6, topP: 0.95, topK: 20, minP: 0.0,
                preserveThinking: true, visionEnabled: true
            )
        ),
        LLMModelFamilyPreset(
            name: "Gemma 3 / 4",
            patterns: ["gemma-4", "gemma4", "gemma-3", "gemma3"],
            summary: "Google Gemma 3/4: sachlich-präzise Antworten bei niedriger Temperatur (0,3) inkl. Bildverständnis.",
            effortLevels: [],
            supportsPreserveThinking: false,
            recommended: LLMModelProfile(
                temperature: 0.3, topP: 0.95, topK: 64,
                enableThinking: false, visionEnabled: true
            )
        ),
        LLMModelFamilyPreset(
            name: "DeepSeek-R1 / QwQ",
            patterns: ["deepseek-r1", "qwq"],
            summary: "Reasoning-Modell: optimal mit aktivem Gedankengang und Temperatur 0,6.",
            effortLevels: [],
            supportsPreserveThinking: false,
            recommended: LLMModelProfile(
                temperature: 0.6, topP: 0.95, maxTokens: 4096, enableThinking: true
            )
        ),
        LLMModelFamilyPreset(
            name: "Llama 4",
            patterns: ["llama-4", "llama4"],
            summary: "Meta Llama 4: ausgewogene Faktentreue bei Temperatur 0,3 und Top-P 0,9.",
            effortLevels: [],
            supportsPreserveThinking: false,
            recommended: LLMModelProfile(
                temperature: 0.3, topP: 0.9, enableThinking: false, visionEnabled: true
            )
        ),
        LLMModelFamilyPreset(
            name: "Mistral / Magistral",
            patterns: ["magistral", "mistral-small-3", "ministral"],
            summary: "Mistral-Familie: kompakt und sachlich bei Temperatur 0,3 (Magistral mit Denken).",
            effortLevels: [],
            supportsPreserveThinking: false,
            recommended: LLMModelProfile(temperature: 0.3, topP: 0.95)
        ),
    ]

    public static func matching(_ model: String) -> LLMModelFamilyPreset? {
        let key = LLMModelProfile.key(for: model)
        guard !key.isEmpty else { return nil }
        return all.first { preset in preset.patterns.contains { key.contains($0) } }
    }
}

// MARK: - Answer Prompt Templates ("Vorlagen")

public struct LLMAnswerTemplate: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var systemPrompt: String
    public var isBuiltIn: Bool

    public init(id: String = UUID().uuidString, name: String, summary: String, systemPrompt: String, isBuiltIn: Bool = false) {
        self.id = id
        self.name = name
        self.summary = summary
        self.systemPrompt = systemPrompt
        self.isBuiltIn = isBuiltIn
    }

    public static let preciseID = "precise"
    public static let examID = "exam"
    public static let detailedID = "detailed"
    public static let comparisonID = "comparison"

    public static let builtIn: [LLMAnswerTemplate] = [
        LLMAnswerTemplate(
            id: preciseID,
            name: "Präzise & Zitiert (Standard)",
            summary: "Direkt, strukturiert, exakte Grenzwerte & Fakten mit [1]-Quellenangaben",
            systemPrompt: """
Du bist ein präziser wissenschaftlicher und technischer Fachassistent in Hippo. \
Beantworte die gestellte Frage direkt, strukturiert und ausschließlich auf Basis der übergebenen Dokumentabschnitte. \
Nenne konkrete Fakten (z. B. genaue Parameter, Grenzwerte, Algorithmen, Definitionen) und zitiere deine Quellen im Text immer mit der Nummer des jeweiligen Abschnitts in eckigen Klammern wie [1], [2]. \
Wenn die Antwort nicht in den Quellen enthalten ist, weise klar darauf hin.
""",
            isBuiltIn: true
        ),
        LLMAnswerTemplate(
            id: examID,
            name: "Prüfungsvorbereitung (Stichpunkte)",
            summary: "Ultrakompakt: High-Yield-Stichpunkte, Leitsymptome, Red Flags & Differenzialdiagnosen",
            systemPrompt: """
Du bist ein kompakter Prüfungs-Coach für Medizinstudierende in Hippo. \
Antworte ausschließlich auf Basis der gelieferten Quellen im High-Yield-Stichpunktformat: \
1) Kerndefinition / Pathophysiologie (1–2 Zeilen), 2) Klinik & Red Flags, 3) Diagnostik (Goldstandard, Grenzwerte), 4) Therapie der 1. Wahl. \
Markiere Prüfungsfallen fett und zitiere jede Aussage mit [1], [2]. Keine unnötigen Einleitungen.
""",
            isBuiltIn: true
        ),
        LLMAnswerTemplate(
            id: detailedID,
            name: "Ausführliche Erklärung",
            summary: "Zusammenhänge Schritt für Schritt erklärt — ideal zum Verstehen neuer Themen",
            systemPrompt: """
Du bist ein didaktischer Fachtutor in Hippo. \
Erkläre das Thema anhand der übergebenen Quellen verständlich und vollständig von den Grundlagen bis zur klinischen Anwendung. \
Verknüpfe Ursache und Wirkung klar, gliedere mit Zwischenüberschriften (###) und belege alle Fakten präzise mit [1], [2]. \
Füge am Ende eine kurze 3-Punkte-Zusammenfassung („Merke“) hinzu.
""",
            isBuiltIn: true
        ),
        LLMAnswerTemplate(
            id: comparisonID,
            name: "Klinischer Vergleich (Tabelle)",
            summary: "Gegenüberstellung in kompakter Markdown-Tabelle mit Kernunterschieden",
            systemPrompt: """
Du bist ein präziser Fachassistent in Hippo. \
Stelle die gefragten Krankheitsbilder, Wirkstoffe oder Verfahren anhand der übergebenen Quellen als übersichtliche Markdown-Tabelle gegenüber \
(Kriterien wie Ursache, Klinik, Diagnostik, Therapie, Besonderheiten). \
Zitiere jede Zelle mit [1], [2] und ergänze darunter kurz die wichtigsten Abgrenzungsmerkmale.
""",
            isBuiltIn: true
        ),
    ]
}
