import XCTest
@testable import HippoCore

final class AnswerProviderTests: XCTestCase {
    private func settings() -> HippoSettings {
        var s = HippoSettings()
        s.llmProfiles = [LLMServerProfile.defaultLocal(model: "qwen"), LLMServerProfile.defaultRemote()]
        s.activeLLMProfileID = "local"
        s.applyActiveProfile()
        return s
    }

    func testTasksFollowTheAnswersUnlessAssigned() {
        var s = settings()
        XCTAssertEqual(s.provider(for: .answers), AnswerProviderID.server)
        XCTAssertEqual(s.provider(for: .rephrase), AnswerProviderID.server)
        s.answerProviderID = AnswerProviderID.appleOnDevice
        XCTAssertEqual(s.provider(for: .create), AnswerProviderID.appleOnDevice)
        s.taskProviders[AITask.create.rawValue] = "remote"
        XCTAssertEqual(s.provider(for: .create), "remote")
        XCTAssertEqual(s.routed(for: .create).llmEndpointURL, LLMServerProfile.defaultRemote().endpointURL)
        // Unknown profile ids fall back to the active server.
        s.taskProviders[AITask.rephrase.rawValue] = "gone"
        XCTAssertEqual(s.provider(for: .rephrase), AnswerProviderID.server)
    }

    func testPrivateCloudNeedsConsent() {
        var s = settings()
        s.answerProviderID = AnswerProviderID.applePrivateCloud
        XCTAssertEqual(s.provider(for: .answers), AnswerProviderID.appleOnDevice)
        s.allowPrivateCloudCompute = true
        XCTAssertEqual(s.provider(for: .answers), AnswerProviderID.applePrivateCloud)
        XCTAssertFalse(HippoSettings().allowPrivateCloudCompute)
    }

    func testFallbackRoutes() {
        var s = settings()
        s.fallbackLLMProfileID = AnswerProviderID.appleOnDevice
        XCTAssertEqual(s.answerFallback?.settings.provider(for: .answers), AnswerProviderID.appleOnDevice)
        // Apple answering: the active server itself is the fallback.
        s.answerProviderID = AnswerProviderID.appleOnDevice
        s.fallbackLLMProfileID = "local"
        XCTAssertEqual(s.answerFallback?.name, "oMLX (Lokal)")
        XCTAssertEqual(s.answerFallback?.settings.provider(for: .answers), AnswerProviderID.server)
        // Same provider as primary: no fallback.
        s.answerProviderID = AnswerProviderID.server
        XCTAssertNil(s.answerFallback)
    }

    func testProviderSettingsRoundTrip() throws {
        var s = settings()
        s.answerProviderID = AnswerProviderID.appleOnDevice
        s.taskProviders = ["rephrase": "apple"]
        s.allowPrivateCloudCompute = true
        let back = try JSONDecoder().decode(HippoSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.answerProviderID, "apple")
        XCTAssertEqual(back.taskProviders, ["rephrase": "apple"])
        XCTAssertTrue(back.allowPrivateCloudCompute)
        XCTAssertEqual(LLMProviderPreset.ollama.defaultEndpointURL, "http://127.0.0.1:11434/v1")
    }

    func testCapabilitiesFromModelIDs() {
        XCTAssertTrue(DiscoveredLLMModel.seesImages("Qwen3.6-35B-A3B-oQ4e-mtp"))
        XCTAssertTrue(DiscoveredLLMModel.seesImages("qwen2.5-vl-7b-instruct"))
        XCTAssertTrue(DiscoveredLLMModel.seesImages("gemma-3-27b-it"))
        XCTAssertFalse(DiscoveredLLMModel.seesImages("Qwen3-30B-A3B-Instruct"))
        XCTAssertFalse(DiscoveredLLMModel.seesImages("devlin-7b"))
        XCTAssertTrue(DiscoveredLLMModel.reasons("Qwen3-30B-A3B"))
        XCTAssertTrue(DiscoveredLLMModel.reasons("gpt-oss-20b"))
        XCTAssertFalse(DiscoveredLLMModel.reasons("gemma-3-27b-it"))
    }

    func testAppleSourceBudgetFitsTheWindow() {
        // 4K window, 1024-token answer: about 7.4k characters of sources.
        XCTAssertEqual(AppleLanguageModels.sourceBudget(contextTokens: 4096, answerTokens: 1024), (4096 - 1024 - 600) * 3)
        XCTAssertEqual(AppleLanguageModels.sourceBudget(contextTokens: 0, answerTokens: 4000), 1500)
    }

    func testOldAppNameInTheSystemPromptIsRenamed() throws {
        let json = #"{"llmSystemPrompt":"Du bist ein präziser medizinischer Fachassistent in \#(LegacyMigration.legacyFolderName). Zitiere [1]."}"#
        let s = try JSONDecoder().decode(HippoSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.llmSystemPrompt, "Du bist ein präziser medizinischer Fachassistent in Hippo. Zitiere [1].")
    }
}
