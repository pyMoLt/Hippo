import Foundation

public enum EmbeddingGemmaStatus: Equatable, Sendable {
    case ready(textPath: String, mmprojPath: String)
    case missing(missingText: Bool, missingVision: Bool)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

public enum HippoModelDownloader {
    public static let textModelFileName = "embeddinggemma-2-Q8_0.gguf"
    public static let mmprojModelFileName = "mmproj-embeddinggemma-2-Q8_0.gguf"

    public static let textModelURL = URL(string: "https://huggingface.co/ggml-org/embeddinggemma-2-GGUF/resolve/main/embeddinggemma-2-Q8_0.gguf")!
    public static let mmprojModelURL = URL(string: "https://huggingface.co/ggml-org/embeddinggemma-2-GGUF/resolve/main/mmproj-embeddinggemma-2-Q8_0.gguf")!

    public static var localTextModelURL: URL {
        HippoPaths.llamaModelsDir.appendingPathComponent(textModelFileName)
    }

    public static var localMMProjModelURL: URL {
        HippoPaths.llamaModelsDir.appendingPathComponent(mmprojModelFileName)
    }

    /// Checks whether the required embedding model weights exist in Hippo's model folder.
    public static func checkEmbeddingGemmaStatus() -> EmbeddingGemmaStatus {
        let fm = FileManager.default
        let textExists = fm.fileExists(atPath: localTextModelURL.path)
        let visionExists = fm.fileExists(atPath: localMMProjModelURL.path)
        if textExists && visionExists {
            return .ready(textPath: localTextModelURL.path, mmprojPath: localMMProjModelURL.path)
        }
        return .missing(missingText: !textExists, missingVision: !visionExists)
    }

    /// Downloads EmbeddingGemma 2 (text model + image projector) into `HippoPaths.llamaModelsDir`: resumable,
    /// checksum-verified (`ModelDownloader`).
    public static func downloadEmbeddingGemma(
        progress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        try HippoPaths.ensureDirectories()
        guard let descriptor = ModelCatalog.model(id: "embeddinggemma-2") else { return }
        if checkEmbeddingGemmaStatus().isReady {
            progress(1.0, "Modelle bereits vorhanden")
            return
        }
        try await ModelDownloader.download(descriptor) { p in
            let mb = Double(p.receivedBytes) / 1_048_576
            let total = Double(p.totalBytes) / 1_048_576
            let text = p.phase == .verifying
                ? "Prüfe Dateien …"
                : String(format: "EmbeddingGemma 2: %.0f / %.0f MB (%.0f %%)", mb, total, p.fraction * 100)
            progress(min(p.fraction, 0.99), text)
        }
        progress(1.0, "EmbeddingGemma 2 vollständig installiert!")
    }
}
