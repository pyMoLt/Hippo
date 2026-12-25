import Foundation
import HippoCore
import Tokenizers

/// Experimental Apple Neural Engine (Core AI) LLM provider backed by Apple's `CoreAIRunner` (`macOS 27+`, weak-linked).
public actor HippoCoreAILLMBridge: CoreAILLMBridge {
    public static let shared = HippoCoreAILLMBridge()

    private var loadedPath: String?
    private var engineStorage: Any?
    private var tokenizerStorage: (any Tokenizer)?

    public init() {}

    public nonisolated func status(modelPath: String) -> CoreAILLMStatus {
        guard #available(macOS 27.0, *) else {
            return CoreAILLMStatus(available: false, message: "Core AI (Neural Engine) braucht macOS 27.")
        }
        let trimmed = modelPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return CoreAILLMStatus(available: false, message: "Kein Core-AI-Modellordner gewählt.")
        }
        let url = URL(fileURLWithPath: trimmed).resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: url.path) else {
            return CoreAILLMStatus(available: false, message: "Modellordner nicht gefunden.")
        }
        do {
            let bundle = try LanguageBundle(at: url)
            return CoreAILLMStatus(
                available: true,
                message: "Bereit (\(bundle.name))",
                modelName: bundle.name,
                contextTokens: bundle.maxContextLength
            )
        } catch {
            return CoreAILLMStatus(available: false, message: "Ungültiges Core-AI-Sprachmodell-Bundle: \(error.localizedDescription)")
        }
    }

    public nonisolated func stream(
        modelPath: String,
        instructions: String,
        prompt: String,
        temperature: Double?,
        topP: Double?,
        topK: Int?,
        maxTokens: Int
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard #available(macOS 27.0, *) else {
                        throw AppleLanguageModels.AppleModelError.unavailable("Core AI (Neural Engine) braucht macOS 27.")
                    }
                    try await self.runStream(
                        modelPath: modelPath,
                        instructions: instructions,
                        prompt: prompt,
                        temperature: temperature,
                        topP: topP,
                        topK: topK,
                        maxTokens: maxTokens,
                        onAccumulated: { accumulated in continuation.yield(accumulated) }
                    )
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func unload() async {
        loadedPath = nil
        engineStorage = nil
        tokenizerStorage = nil
    }

    @available(macOS 27.0, *)
    private func runStream(
        modelPath: String,
        instructions: String,
        prompt: String,
        temperature: Double?,
        topP: Double?,
        topK: Int?,
        maxTokens: Int,
        onAccumulated: @Sendable (String) -> Void
    ) async throws {
        let trimmed = modelPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AppleLanguageModels.AppleModelError.unavailable("Kein Core-AI-Modellordner gewählt.")
        }
        let url = URL(fileURLWithPath: trimmed).resolvingSymlinksInPath()

        if loadedPath != url.path || engineStorage == nil || tokenizerStorage == nil {
            loadedPath = nil
            engineStorage = nil
            tokenizerStorage = nil

            let bundle = try LanguageBundle(at: url)
            let runner = CoreAIRunner(bundle: bundle)
            let engine = try await runner.makeInferenceEngine()
            let tokenizer: any Tokenizer
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("tokenizer.json").path) {
                tokenizer = try await AutoTokenizer.from(modelFolder: url)
            } else {
                tokenizer = try await TokenizerLoader.load(identifier: bundle.tokenizer)
            }
            engineStorage = engine
            tokenizerStorage = tokenizer
            loadedPath = url.path
        }

        guard let engine = engineStorage as? any InferenceEngine,
              let tokenizer = tokenizerStorage else {
            throw AppleLanguageModels.AppleModelError.unavailable("Core-AI-Engine konnte nicht initialisiert werden.")
        }

        try await engine.reset(to: 0)
        let combinedPrompt = instructions.isEmpty ? prompt : "\(instructions)\n\n\(prompt)"
        let sampling = SamplingConfiguration(
            // This runtime has no server whose default could apply.
            temperature: max(0.0, temperature ?? 0.2),
            topK: (topK ?? 0) > 0 ? topK : nil,
            topP: topP
        )
        let strategy = VanillaDecodingStrategy()
        let stopSequences = StopSequences(for: tokenizer)
        let sequence = try await strategy.decode(
            from: .prompt(combinedPrompt),
            tokenizer: tokenizer,
            inferenceEngine: engine,
            samplingConfiguration: sampling,
            options: InferenceOptions(maxTokens: max(64, maxTokens)),
            stopSequences: stopSequences
        )

        var accumulated = ""
        for try await step in sequence {
            if Task.isCancelled {
                try? await engine.cancel()
                break
            }
            accumulated += step.text
            onAccumulated(accumulated)
        }
    }
}
