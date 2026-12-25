import Foundation
import XCTest
@testable import HippoCore
@testable import HippoEmbedders

final class EnergyAndMemoryTests: XCTestCase {

    func testEffectiveEnergyProfilesScaleMonotonically() {
        let saver = EffectiveEnergyProfile.forTier(.saver, cores: 12)
        let balanced = EffectiveEnergyProfile.forTier(.balanced, cores: 12)
        let max = EffectiveEnergyProfile.forTier(.maximum, cores: 12)

        // Workers scale strictly: Saver (1, E-cores) < Balanced < Maximum (P-cores).
        XCTAssertEqual(saver.renderWorkers, 1)
        XCTAssertEqual(saver.workerQoS, .background)
        XCTAssertGreaterThan(balanced.renderWorkers, saver.renderWorkers)
        XCTAssertGreaterThan(max.renderWorkers, balanced.renderWorkers)
        XCTAssertEqual(max.workerQoS, .userInitiated)

        // Batch size, llama.cpp context, threads, reranker batch, MLX cache cap all scale cleanly.
        XCTAssertLessThan(saver.embedBatchChunks, balanced.embedBatchChunks)
        XCTAssertLessThan(balanced.embedBatchChunks, max.embedBatchChunks)
        XCTAssertEqual(saver.llamaContextTokens, 512)
        XCTAssertEqual(balanced.llamaContextTokens, 1024)
        XCTAssertEqual(max.llamaContextTokens, 2048)
        XCTAssertLessThan(saver.mlxCacheLimitBytes, balanced.mlxCacheLimitBytes)
        XCTAssertLessThan(balanced.mlxCacheLimitBytes, max.mlxCacheLimitBytes)
        XCTAssertLessThan(saver.rerankerBatchTokens, balanced.rerankerBatchTokens)
        XCTAssertLessThan(balanced.rerankerBatchTokens, max.rerankerBatchTokens)

        // Saver prefers Neural Engine & fast idle unload; Maximum enables document prefetching.
        XCTAssertTrue(saver.preferANEForIndexing)
        XCTAssertFalse(max.preferANEForIndexing)
        XCTAssertFalse(saver.prefetchNextDocument)
        XCTAssertTrue(max.prefetchNextDocument)
        XCTAssertLessThan(saver.visionIdleTimeoutSeconds, max.visionIdleTimeoutSeconds)
        XCTAssertLessThan(saver.rerankerIdleTimeoutSeconds, max.rerankerIdleTimeoutSeconds)
    }

    func testEnergyModeSettingsRoundTripAndLegacyFallback() throws {
        var s = HippoSettings()
        XCTAssertEqual(s.energyMode, .auto)
        XCTAssertTrue(s.preferNeuralEngine)

        HippoEnergyMode.saver.apply(to: &s)
        XCTAssertEqual(s.throttlingMode, .ecoSilent)
        XCTAssertEqual(s.batteryThrottlingMode, .ecoSilent)
        XCTAssertEqual(s.idleTimeoutMinutes, 2)
        XCTAssertEqual(HippoEnergyMode.from(s), .saver)

        HippoEnergyMode.maximum.apply(to: &s)
        XCTAssertEqual(s.throttlingMode, .turbo)
        XCTAssertEqual(s.batteryThrottlingMode, .turbo)
        XCTAssertEqual(s.idleMemoryMode, .standard)
        XCTAssertEqual(HippoEnergyMode.from(s), .maximum)

        let data = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(HippoSettings.self, from: data)
        XCTAssertEqual(decoded.energyMode, .maximum)
        XCTAssertEqual(decoded.preferNeuralEngine, true)

        // Legacy settings JSON without `energyMode` derives mode from throttling fields cleanly.
        let legacy = Data(#"{"throttlingMode":"ecoSilent","batteryThrottlingMode":"ecoSilent"}"#.utf8)
        let legacyDecoded = try JSONDecoder().decode(HippoSettings.self, from: legacy)
        XCTAssertEqual(legacyDecoded.energyMode, .saver)
        XCTAssertTrue(legacyDecoded.preferNeuralEngine)
    }

    func testMLXCacheLimitsFollowEnergyTier() {
        let eco = MLXSwiftBackend.cacheLimitBytes(mode: .ecoSilent)
        let bal = MLXSwiftBackend.cacheLimitBytes(mode: .balanced)
        let max = MLXSwiftBackend.cacheLimitBytes(mode: .turbo)
        XCTAssertEqual(eco, 64 << 20)
        XCTAssertEqual(bal, 192 << 20)
        XCTAssertEqual(max, 512 << 20)
    }

    func testCoreMLAvailabilityDetection() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("hippo-no-coreml-\(UUID().uuidString)")
        XCTAssertFalse(CoreMLEmbeddingGemmaBackend.isAvailable(at: missing))
    }

    func testCoreMLPack256ParityIfInstalled() async throws {
        let labDir = LabPaths.root.appendingPathComponent("models/embedding/embeddinggemma-2-coreml")
        guard ProcessInfo.processInfo.environment["HIPPO_TEST_COREML"] == "1",
              CoreMLEmbeddingGemmaBackend.isAvailable(at: labDir) else {
            throw XCTSkip("Core ML ANE test skipped (set HIPPO_TEST_COREML=1 to run)")
        }
        let backend = CoreMLEmbeddingGemmaBackend(directory: labDir)
        try await backend.loadTextTowerOnly()
        let q = try await backend.embedQuery("Präeklampsie Therapie Magnesiumsulfat", dimension: .d768)
        XCTAssertEqual(q.count, 768)
        let norm = q.reduce(0) { $0 + $1 * $1 }.squareRoot()
        XCTAssertEqual(norm, 1.0, accuracy: 1e-3)

        let docs = [
            (title: Optional("Gynäkologie"), body: "Präeklampsie wird bei schwerem Verlauf mit Magnesiumsulfat i.v. behandelt."),
            (title: Optional("Kardiologie"), body: "Vorhofflimmern führt zu einer absoluten Arrhythmie im EKG."),
            (title: Optional("Pädiatrie"), body: "Neugeborenenikterus tritt physiologisch ab dem 2. Lebenstag auf.")
        ]
        let vecs = try await backend.embedDocuments(docs, dimension: .d768)
        XCTAssertEqual(vecs.count, 3)
        // Relevant doc #0 should rank highest against the Präeklampsie query.
        func dot(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }
        XCTAssertGreaterThan(dot(q, vecs[0]), dot(q, vecs[1]))
        XCTAssertGreaterThan(dot(q, vecs[0]), dot(q, vecs[2]))
        await backend.unloadAll()
    }
}
