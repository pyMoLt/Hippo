import Foundation
import FoundationModels

/// Where an AI task is answered besides the server profiles. A profile id selects that server.
public enum AnswerProviderID {
    /// The active server profile (oMLX, LM Studio, Ollama, OpenAI-compatible).
    public static let server = ""
    /// Apple Intelligence on this Mac: no download, nothing leaves the Mac, small context (4K–8K tokens).
    public static let appleOnDevice = "apple"
    /// Apple Private Cloud Compute (macOS 27): larger context, but the request leaves the Mac. Off unless allowed.
    public static let applePrivateCloud = "apple-pcc"
    /// Experimental local Apple Neural Engine language model via Core AI (macOS 27+, CoreAIRunner).
    public static let coreAINeuralEngine = "coreai-ane"

    public static func isApple(_ id: String) -> Bool { id == appleOnDevice || id == applePrivateCloud }
    public static func isCoreAI(_ id: String) -> Bool { id == coreAINeuralEngine }
    public static func isBuiltIn(_ id: String) -> Bool { isApple(id) || isCoreAI(id) }
}

/// The jobs Hippo hands to a language model; each can use its own provider.
public enum AITask: String, Codable, CaseIterable, Identifiable, Sendable {
    case answers
    /// Everything made under "Lernen": sheets, slides, quizzes, podcasts, plans. Saved under its former name.
    case create = "summarize"
    case rephrase, imageDescription, indexing

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .answers: return "Antworten"
        case .rephrase: return "Umformulieren"
        case .create: return "Erstellen"
        case .imageDescription: return "Bildbeschreibungen"
        case .indexing: return "Indizierung (Graph / Baum / Kontext)"
        }
    }

    public var caption: String {
        switch self {
        case .answers: return "Zitierte Antworten zu den Suchergebnissen"
        case .rephrase: return "Frage für die Suche umformulieren"
        case .create: return "Lernblätter, Folien, Quiz, Podcast und Lernplan im Tab „Lernen“"
        case .imageDescription: return "Abbildungen beim Indizieren beschreiben"
        case .indexing: return "Relationen, Themenbaum-Summaries und Kontext-Veredelung (lokal oder per API)"
        }
    }

    public var symbol: String {
        switch self {
        case .answers: return "sparkles"
        case .rephrase: return "arrow.triangle.2.circlepath"
        case .create: return "graduationcap"
        case .imageDescription: return "photo.on.rectangle"
        case .indexing: return "square.stack.3d.up"
        }
    }

    /// Needs a model that can see images.
    public var needsImages: Bool { self == .imageDescription }
}

/// State of an Apple model on this Mac.
public struct AppleModelStatus: Sendable, Equatable {
    public var available: Bool
    public var message: String
    /// Tokens of prompt plus answer; 0 when unknown.
    public var contextTokens: Int
}

/// Apple's Foundation Models: on-device (macOS 26+) and Private Cloud Compute (macOS 27+). Text only.
public enum AppleLanguageModels {
    public enum AppleModelError: Error, LocalizedError {
        case unavailable(String)
        public var errorDescription: String? {
            switch self { case .unavailable(let s): return s }
        }
    }

    public static func status(privateCloud: Bool) -> AppleModelStatus {
        if privateCloud {
            guard #available(macOS 27.0, *) else {
                return AppleModelStatus(available: false, message: "Private Cloud Compute braucht macOS 27.".localizedText(), contextTokens: 0)
            }
            let model = PrivateCloudComputeLanguageModel()
            switch model.availability {
            case .available:
                return AppleModelStatus(available: true, message: "Bereit".localizedText(), contextTokens: 32_768)
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible:
                    return AppleModelStatus(available: false, message: "Dieser Mac kann Private Cloud Compute nicht nutzen.".localizedText(), contextTokens: 0)
                case .systemNotReady:
                    return AppleModelStatus(available: false, message: "Private Cloud Compute ist noch nicht bereit.".localizedText(), contextTokens: 0)
                @unknown default:
                    return AppleModelStatus(available: false, message: "Private Cloud Compute ist nicht verfügbar.".localizedText(), contextTokens: 0)
                }
            }
        }
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            return AppleModelStatus(available: true, message: "Bereit".localizedText(), contextTokens: model.contextSize)
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return AppleModelStatus(available: false, message: "Dieser Mac unterstützt Apple Intelligence nicht.".localizedText(), contextTokens: 0)
            case .appleIntelligenceNotEnabled:
                return AppleModelStatus(available: false, message: "Apple Intelligence ist in den Systemeinstellungen ausgeschaltet.".localizedText(), contextTokens: 0)
            case .modelNotReady:
                return AppleModelStatus(available: false, message: "Das Apple-Modell wird noch geladen.".localizedText(), contextTokens: 0)
            @unknown default:
                return AppleModelStatus(available: false, message: "Apple Intelligence ist nicht verfügbar.".localizedText(), contextTokens: 0)
            }
        }
    }

    private static func session(privateCloud: Bool, instructions: String) throws -> LanguageModelSession {
        let state = status(privateCloud: privateCloud)
        guard state.available else { throw AppleModelError.unavailable(state.message) }
        if privateCloud, #available(macOS 27.0, *) {
            return LanguageModelSession(model: PrivateCloudComputeLanguageModel(), instructions: instructions)
        }
        return LanguageModelSession(instructions: instructions)
    }

    /// Streams the answer; every element is the whole text so far.
    public static func stream(privateCloud: Bool, instructions: String, prompt: String,
                              temperature: Double?, maxTokens: Int?) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let session = try session(privateCloud: privateCloud, instructions: instructions)
                    let options = GenerationOptions(temperature: temperature, maximumResponseTokens: maxTokens)
                    for try await snapshot in session.streamResponse(to: prompt, options: options) {
                        continuation.yield(snapshot.content)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// One complete answer (short tasks such as rephrasing).
    public static func respond(privateCloud: Bool, instructions: String, prompt: String,
                               temperature: Double?, maxTokens: Int?) async throws -> String {
        let session = try session(privateCloud: privateCloud, instructions: instructions)
        let options = GenerationOptions(temperature: temperature, maximumResponseTokens: maxTokens)
        return try await session.respond(to: prompt, options: options).content
    }

    /// Characters of source text that fit next to the instructions and the answer (≈ 3 characters per token for
    /// German medical text; a quarter of the window stays free for the answer).
    public static func sourceBudget(contextTokens: Int, answerTokens: Int) -> Int {
        let tokens = max(1024, contextTokens) - max(512, answerTokens) - 600
        return max(1500, tokens * 3)
    }
}

// MARK: - Experimental Core AI (Neural Engine) LLM Bridge (macOS 27+)

public struct CoreAILLMStatus: Sendable, Equatable {
    public var available: Bool
    public var message: String
    public var modelName: String
    public var contextTokens: Int

    public init(available: Bool, message: String, modelName: String = "", contextTokens: Int = 0) {
        self.available = available
        self.message = message
        self.modelName = modelName
        self.contextTokens = contextTokens
    }
}

public protocol CoreAILLMBridge: Sendable {
    func status(modelPath: String) -> CoreAILLMStatus
    func stream(
        modelPath: String,
        instructions: String,
        prompt: String,
        temperature: Double?,
        topP: Double?,
        topK: Int?,
        maxTokens: Int
    ) -> AsyncThrowingStream<String, Error>
    func unload() async
}

/// Process-wide hook populated by `HippoApp` / `HippoIPC` with the `CoreAILanguageVendored` bridge so `HippoCore`
/// never links against `CoreAI` directly.
public enum CoreAILLMRegistry {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var _bridge: (any CoreAILLMBridge)?

    public static var bridge: (any CoreAILLMBridge)? {
        lock.withLock { _bridge }
    }

    public static func register(_ bridge: any CoreAILLMBridge) {
        lock.withLock { _bridge = bridge }
    }

    public static func status(modelPath: String) -> CoreAILLMStatus {
        guard #available(macOS 27.0, *) else {
            return CoreAILLMStatus(available: false, message: "Core AI (Neural Engine) braucht macOS 27.".localizedText())
        }
        guard let bridge = self.bridge else {
            return CoreAILLMStatus(available: false, message: "Core-AI-Laufzeit nicht registriert.".localizedText())
        }
        return bridge.status(modelPath: modelPath)
    }
}
