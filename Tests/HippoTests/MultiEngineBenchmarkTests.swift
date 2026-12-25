import XCTest
import Foundation
import Network
@testable import HippoApp
@testable import HippoCore
@testable import HippoEmbedders
@testable import HippoIPC

final class MultiEngineBenchmarkTests: XCTestCase {

    // MARK: - Always-on unit tests

    func testCoreMLCatalogVariantsShareVectorFamily() {
        let eg2CoreML = ModelCatalog.model(id: "embeddinggemma-2-coreml")
        XCTAssertNotNil(eg2CoreML)
        XCTAssertEqual(eg2CoreML?.runtime, .coreML)
        XCTAssertEqual(eg2CoreML?.effectiveVectorModelID, "embeddinggemma-2")
        XCTAssertEqual(ModelCatalog.coreMLCounterpart(for: "embeddinggemma-2")?.id, "embeddinggemma-2-coreml")
        XCTAssertEqual(ModelCatalog.ggufCounterpart(for: "embeddinggemma-2-coreml")?.id, "embeddinggemma-2")

        let jinaCoreML = ModelCatalog.model(id: "jina-v5-omni-nano-coreml")
        XCTAssertNotNil(jinaCoreML)
        XCTAssertEqual(jinaCoreML?.runtime, .coreML)
        XCTAssertEqual(jinaCoreML?.effectiveVectorModelID, "jina-v5-omni-nano")
        XCTAssertEqual(ModelCatalog.coreMLCounterpart(for: "jina-v5-omni-nano")?.id, "jina-v5-omni-nano-coreml")

        let bgeCoreML = ModelCatalog.model(id: "bge-reranker-v2-m3-coreml")
        XCTAssertEqual(bgeCoreML?.role, .reranker)
        XCTAssertEqual(bgeCoreML?.runtime, .coreML)
        XCTAssertEqual(bgeCoreML?.effectiveVectorModelID, "bge-reranker-v2-m3")

        let qwenRerankCoreML = ModelCatalog.model(id: "qwen3-reranker-0.6b-coreml")
        XCTAssertEqual(qwenRerankCoreML?.role, .reranker)
        XCTAssertEqual(qwenRerankCoreML?.runtime, .coreML)
        XCTAssertEqual(qwenRerankCoreML?.effectiveVectorModelID, "qwen3-reranker-0.6b")
    }

    func testAdvancedEnergyOverridesAndReset() throws {
        var s = HippoSettings()
        XCTAssertFalse(s.hasAdvancedEngineOverrides)
        s.advancedEmbedBatchChunks = 64
        s.advancedLlamaContextTokens = 4096
        s.advancedMLXCacheLimitMB = 384
        s.advancedRenderWorkers = 6
        s.advancedMaxChunkTokens = 1024
        s.engineForSaverMode = .coreML
        s.engineForMaximumMode = .dualGPUAndANE
        XCTAssertTrue(s.hasAdvancedEngineOverrides)

        let p = EffectiveEnergyProfile.forTier(.balanced, cores: 12, settings: s)
        XCTAssertEqual(p.embedBatchChunks, 64)
        XCTAssertEqual(p.llamaContextTokens, 4096)
        XCTAssertEqual(p.mlxCacheLimitBytes, 384 * 1024 * 1024)
        XCTAssertEqual(p.renderWorkers, 6)
        XCTAssertEqual(p.maxChunkTokens, 1024)

        let data = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(HippoSettings.self, from: data)
        XCTAssertEqual(decoded.engineForSaverMode, .coreML)
        XCTAssertEqual(decoded.engineForMaximumMode, .dualGPUAndANE)
        XCTAssertEqual(decoded.advancedLlamaContextTokens, 4096)
        XCTAssertEqual(decoded.autoStartLocalEndpoint, true)

        s.resetAdvancedEngineOverrides()
        XCTAssertFalse(s.hasAdvancedEngineOverrides)
        XCTAssertEqual(s.engineForSaverMode, .automatic)
    }

    func testNewCatalogModelsAvailableAndRecommended() {
        let parakeet = ModelCatalog.model(id: "parakeet-ultra-coreml")
        XCTAssertNotNil(parakeet)
        XCTAssertEqual(parakeet?.role, .transcription)
        XCTAssertEqual(parakeet?.availability, .available)
        XCTAssertEqual(ModelCatalog.Recommended.transcriptionFast, "parakeet-ultra-coreml")

        let parakeetCoreAI = ModelCatalog.model(id: "parakeet-ultra-coreai")
        XCTAssertEqual(parakeetCoreAI?.role, .transcription)
        XCTAssertEqual(parakeetCoreAI?.availability, .available)
        XCTAssertEqual(ModelCatalog.Recommended.transcriptionCoreAIFast, "parakeet-ultra-coreai")

        let cohereCoreAI = ModelCatalog.model(id: "cohere-transcribe-2-nano-coreai")
        XCTAssertEqual(cohereCoreAI?.role, .transcription)
        XCTAssertEqual(cohereCoreAI?.availability, .available)

        let cohereMLX = ModelCatalog.model(id: "cohere-transcribe-2-nano-8bit-mlx")
        XCTAssertEqual(cohereMLX?.role, .transcription)
        XCTAssertEqual(cohereMLX?.availability, .available)

        let jinaV3 = ModelCatalog.model(id: "jina-reranker-v3")
        XCTAssertEqual(jinaV3?.role, .reranker)
        XCTAssertEqual(jinaV3?.pooling, .listwiseJinaV3)
        XCTAssertEqual(jinaV3?.availability, .available)

        let clipstral = ModelCatalog.model(id: "mistral-multimodal-embed-1b")
        XCTAssertEqual(clipstral?.role, .embedding)
        XCTAssertEqual(clipstral?.runtime, .mlx)
        XCTAssertEqual(clipstral?.availability, .available)
        XCTAssertTrue(clipstral?.hasVisionEncoder == true)
        XCTAssertTrue(ModelCatalog.usableImageModels.contains(where: { $0.id == "mistral-multimodal-embed-1b" }))
    }

    func testLLMModelProfilesPresetsAndTemplates() throws {
        XCTAssertEqual(LLMModelProfile.key(for: "mlx-community/Qwen3.5-4B-Instruct"), "qwen3.5-4b-instruct")
        XCTAssertEqual(LLMModelProfile.jsonValue("true") as? Bool, true)
        XCTAssertEqual(LLMModelProfile.jsonValue("false") as? Bool, false)
        XCTAssertEqual(LLMModelProfile.jsonValue("42") as? Int, 42)
        XCTAssertEqual(LLMModelProfile.jsonValue("0.75") as? Double, 0.75)

        XCTAssertEqual(LLMModelFamilyPreset.matching("mlx-community/Sage-A1.5-8B")?.name, "Sage-A1.5")
        XCTAssertEqual(LLMModelFamilyPreset.matching("Qwen3.8-14B")?.effortLevels, ["low", "medium", "high", "xhigh"])
        XCTAssertEqual(LLMModelFamilyPreset.matching("Qwen3.5-9B")?.name, "Qwen 3.5 / 3.6")
        XCTAssertEqual(LLMModelFamilyPreset.matching("gemma-4-12b-it")?.name, "Gemma 3 / 4")
        XCTAssertEqual(LLMModelFamilyPreset.matching("DeepSeek-R1-Distill-Qwen-14B")?.name, "DeepSeek-R1 / QwQ")

        var s = HippoSettings()
        let p = LLMModelProfile(temperature: 0.6, topP: 0.95, topK: 20, enableThinking: true, reasoningEffort: "high", preserveThinking: true, templateKwargs: ["verification": "true"])
        s.setModelProfile(p, for: "org/Qwen3.8-14B")
        XCTAssertEqual(s.modelProfile(for: "Qwen3.8-14B"), p)

        s.activeAnswerTemplateID = LLMAnswerTemplate.examID
        XCTAssertTrue(s.resolvedSystemPrompt().contains("High-Yield"))

        let customTpl = LLMAnswerTemplate(id: "custom-pharm", name: "Pharma", summary: "Kurz", systemPrompt: "Nenne Wirkmechanismus und UAW.")
        s.customAnswerTemplates = [customTpl]
        s.activeAnswerTemplateID = "custom-pharm"
        XCTAssertEqual(s.resolvedSystemPrompt(), "Nenne Wirkmechanismus und UAW.")

        let data = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(HippoSettings.self, from: data)
        XCTAssertEqual(decoded.modelProfile(for: "qwen3.8-14b"), p)
        XCTAssertEqual(decoded.activeAnswerTemplateID, "custom-pharm")
        XCTAssertEqual(decoded.customAnswerTemplates, [customTpl])
    }

    func testCustomHuggingFaceCatalogModelMerge() {
        let original = HippoSettingsManager.shared.settings.customCatalogModels
        defer { HippoSettingsManager.shared.settings.customCatalogModels = original }

        let custom = ModelDescriptor(
            id: "custom-test-med-embed",
            name: "Test Med Embedder",
            vendor: "testorg · Eigen",
            role: .embedding,
            modalities: [.text],
            parameters: "GGUF",
            license: "MIT",
            commercialUse: true,
            summary: "Eigenes Testmodell",
            accuracyStars: 2,
            speed: .fast,
            memory: .small,
            runtime: .llamaGGUF,
            files: [ModelFile(repo: "testorg/med-embed-GGUF", path: "med-Q8_0.gguf", sizeMB: 300)],
            dimension: 768,
            contextTokens: 8192,
            pooling: .mean,
            queryTemplate: "query: {q}",
            documentTemplate: "passage: {full}",
            availability: .available
        )
        HippoSettingsManager.shared.settings.customCatalogModels = [custom]

        XCTAssertEqual(ModelCatalog.model(id: "custom-test-med-embed")?.name, "Test Med Embedder")
        XCTAssertTrue(ModelCatalog.embeddings.contains(where: { $0.id == "custom-test-med-embed" }))
        XCTAssertFalse(ModelCatalog.isBuiltInCatalogModel(id: "custom-test-med-embed"))
        XCTAssertTrue(ModelCatalog.isBuiltInCatalogModel(id: "embeddinggemma-2"))
    }

    func testDurationFormatting() {
        XCTAssertEqual(HippoFormat.duration(ms: 14.2), "14 ms")
        XCTAssertEqual(HippoFormat.duration(ms: 840), "840 ms")
        let over1s = HippoFormat.duration(ms: 2115)
        XCTAssertTrue(over1s == "2.1 s" || over1s == "2,1 s", "Expected 2.1 s / 2,1 s, got \(over1s)")
    }

    func testModelStoreSmallFilesAndUnpackedArchiveBytesOnDisk() throws {
        // 1. Small files (<= 3 MB catalog size) must count as installed even when rounded up (e.g. 1.6 MB vs 2 MB).
        let cohere = try XCTUnwrap(ModelCatalog.model(id: "cohere-transcribe-2-nano-8bit-mlx"))
        let cDir = ModelStore.directory(for: cohere)
        defer { try? FileManager.default.removeItem(at: cDir) }
        try FileManager.default.createDirectory(at: cDir.appendingPathComponent("alignment_tokenizer"), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 1_600_000).write(to: cDir.appendingPathComponent("tokenizer.json"))
        try Data(repeating: 0x42, count: 1_500_000).write(to: cDir.appendingPathComponent("alignment_tokenizer/tokenizer.json"))
        try Data("{}".utf8).write(to: cDir.appendingPathComponent("config.json"))
        XCTAssertTrue(ModelStore.isPresent(cohere.files[1], of: cohere))
        XCTAssertTrue(ModelStore.isPresent(cohere.files[2], of: cohere))
        XCTAssertTrue(ModelStore.isPresent(cohere.files[3], of: cohere))

        // 2. Unpacked .zip bundle (Parakeet Core AI) must report installed AND actual disk size after model.zip removal.
        let parakeet = try XCTUnwrap(ModelCatalog.model(id: "parakeet-ultra-coreai"))
        let pDir = ModelStore.directory(for: parakeet)
        defer { try? FileManager.default.removeItem(at: pDir) }
        let bundle = pDir.appendingPathComponent("parakeet-bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try Data("{\"version\":1}".utf8).write(to: bundle.appendingPathComponent("metadata.json"))
        try Data(repeating: 0x55, count: 123_456).write(to: bundle.appendingPathComponent("weights.bin"))
        XCTAssertTrue(ModelStore.isInstalled(parakeet))
        XCTAssertGreaterThanOrEqual(ModelStore.bytesOnDisk(parakeet), 123_456)
    }

    func testFolderWatcherDetectsNewSupportedFile() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hippo-fw-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let exp = expectation(description: "FolderWatcher reports new audio/pdf file")
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var roots: [String] = []
            var fulfilled = false
        }
        let box = Box()
        let watcher = FolderWatcher { roots in
            box.lock.lock()
            let shouldFulfill = !box.fulfilled
            if shouldFulfill {
                box.roots = roots
                box.fulfilled = true
            }
            box.lock.unlock()
            if shouldFulfill { exp.fulfill() }
        }
        defer { watcher.stop() }
        watcher.watch([dir.path], latency: 0.15)

        // Small delay so FSEvents registers the stream before an external process writes the file
        // (FolderWatcher uses kFSEventStreamCreateFlagIgnoreSelf to ignore Hippo's own writes).
        Thread.sleep(forTimeInterval: 0.25)
        let touch = Process()
        touch.executableURL = URL(fileURLWithPath: "/usr/bin/touch")
        touch.arguments = [dir.appendingPathComponent("vorlesung-01.m4a").path]
        try touch.run()
        touch.waitUntilExit()

        wait(for: [exp], timeout: 4.0)
        XCTAssertTrue(box.roots.contains(dir.path), "Expected \(dir.path) in \(box.roots)")
    }

    func testLLMModelProfilePayloadTransmission() async throws {
        final class Capture: @unchecked Sendable {
            let lock = NSLock()
            var body = Data()
            var answer = ""
        }
        final class ConnBuf: @unchecked Sendable {
            let lock = NSLock()
            var raw = Data()
        }
        let capture = Capture()
        let ready = expectation(description: "Mock HTTP listener ready")
        let listener = try NWListener(using: .tcp, on: .any)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
        }
        listener.newConnectionHandler = { conn in
            conn.start(queue: .global())
            let buf = ConnBuf()
            @Sendable func readMore() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, _ in
                    let result: (done: Bool, isGet: Bool, body: Data) = buf.lock.withLock {
                        if let data { buf.raw.append(data) }
                        guard let sep = buf.raw.range(of: Data("\r\n\r\n".utf8)) else { return (false, false, Data()) }
                        let headerStr = String(data: buf.raw[..<sep.lowerBound], encoding: .utf8) ?? ""
                        let isGet = headerStr.hasPrefix("GET ")
                        if isGet { return (true, true, Data()) }
                        let contentLen = headerStr
                            .components(separatedBy: "\r\n")
                            .first(where: { $0.lowercased().hasPrefix("content-length:") })
                            .flatMap { Int($0.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") } ?? 0
                        let bodyStart = sep.upperBound
                        if contentLen > 0 && buf.raw.count - bodyStart >= contentLen {
                            return (true, false, Data(buf.raw[bodyStart..<(bodyStart + contentLen)]))
                        }
                        if isComplete && buf.raw.count > bodyStart {
                            return (true, false, Data(buf.raw[bodyStart...]))
                        }
                        return (false, false, Data())
                    }
                    if result.done {
                        if result.isGet {
                            let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 11\r\nConnection: close\r\n\r\n{\"data\":[]}"
                            conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                        } else {
                            capture.lock.withLock { capture.body = result.body }
                            let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"OK [1]\"}}]}\n\ndata: [DONE]\n\n"
                            let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: \(sse.utf8.count)\r\nConnection: close\r\n\r\n\(sse)"
                            conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                        }
                        return
                    }
                    if !isComplete { readMore() }
                }
            }
            readMore()
        }
        listener.start(queue: .global())
        await fulfillment(of: [ready], timeout: 3.0)
        defer { listener.cancel() }
        let port = try XCTUnwrap(listener.port?.rawValue)

        var settings = HippoSettings()
        settings.autoStartLocalEndpoint = false
        settings.autoLoadEndpointModel = false
        settings.llmEndpointURL = "http://127.0.0.1:\(port)/v1"
        settings.llmSelectedModel = "mlx-community/Qwen3.8-14B"
        settings.activeAnswerTemplateID = LLMAnswerTemplate.examID
        settings.setModelProfile(
            LLMModelProfile(
                temperature: 0.65,
                topP: 0.92,
                topK: 0, // must be omitted when 0!
                minP: 0.05,
                maxTokens: 1024,
                enableThinking: true,
                reasoningEffort: "high",
                preserveThinking: true,
                templateKwargs: ["verification": "true"]
            ),
            for: settings.llmSelectedModel
        )

        let chunk = SearchResultItem(
            rank: 1, score: 0.95, vectorScore: 0.95, keywordScore: 0,
            chunkID: "c1", documentID: "d1", documentTitle: "Kardiologie",
            documentPath: "/tmp/k.pdf", collectionID: "col1", collectionName: "Innere",
            moduleID: "m1", moduleName: "Medizin", pageNumber: 12,
            breadcrumb: "Kardiologie > STEMI", contextBefore: "",
            matchedContent: "Bei STEMI erfolgt die sofortige Koronarangiographie.",
            contextAfter: "", fullPageImagePath: "", figuresOnPage: []
        )

        await HippoLLMService.shared.streamRAGSynthesis(
            query: "Therapie STEMI?",
            chunks: [chunk],
            settings: settings,
            allowImages: false
        ) { state in
            if !state.answerText.isEmpty {
                capture.lock.withLock { capture.answer = state.answerText }
            }
        }

        let finalAnswer = capture.lock.withLock { capture.answer }
        XCTAssertEqual(finalAnswer, "OK [1]")
        let body = capture.lock.withLock { capture.body }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["temperature"] as? Double ?? -1, 0.65, accuracy: 0.001)
        XCTAssertEqual(json["top_p"] as? Double ?? -1, 0.92, accuracy: 0.001)
        XCTAssertNil(json["top_k"], "top_k == 0 must be omitted from payload")
        XCTAssertEqual(json["min_p"] as? Double ?? -1, 0.05, accuracy: 0.001)
        XCTAssertEqual(json["reasoning_effort"] as? String, "high")
        let kwargs = try XCTUnwrap(json["chat_template_kwargs"] as? [String: Any])
        XCTAssertEqual(kwargs["preserve_thinking"] as? Bool, true)
        XCTAssertEqual(kwargs["verification"] as? Bool, true)
        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        let sys = try XCTUnwrap(messages.first?["content"] as? String)
        XCTAssertTrue(sys.contains("High-Yield"), "Expected exam template prompt in system message")
    }

    // MARK: - Live verification for Jina Reranker v3 listwise & Clipstral MLX (gated behind HIPPO_TEST_EXTRAS=1)

    func testLiveJinaV3AndClipstral() async throws {
        guard ProcessInfo.processInfo.environment["HIPPO_TEST_EXTRAS"] == "1" else {
            throw XCTSkip("Set HIPPO_TEST_EXTRAS=1 to verify Jina Reranker v3 and Clipstral MLX live")
        }
        let labRoot = LabPaths.root

        // 1. Live Jina Reranker v3 listwise scoring
        let jinaModel = labRoot.appendingPathComponent("models/reranker/jina-reranker-v3-Q4_K_M.gguf")
        let jinaProj = labRoot.appendingPathComponent("models/reranker/jina-reranker-v3-projector.safetensors")
        let reranker = try LlamaReranker(jinaV3ModelURL: jinaModel, projectorURL: jinaProj, maxPerformance: true)
        let docs = [
            "Die Therapie der arteriellen Hypertonie in der Schwangerschaft erfolgt primär mit Alpha-Methyldopa, Nifedipin oder Labetalol.",
            "Die typische Trias der Präeklampsie umfasst Hypertonie >= 140/90 mmHg ab der 20. SSW plus Proteinurie oder Organmanifestation; beim HELLP-Syndrom bestehen Hämolyse, erhöhte Leberenzyme und Thrombozytopenie.",
            "Der Apgar-Score beurteilt Atmung, Puls, Grundtonus, Aussehen und Reflexe des Neugeborenen nach 1, 5 und 10 Minuten.",
        ]
        let t0 = DispatchTime.now().uptimeNanoseconds
        let scores = try await reranker.score(query: "Was sind die Kriterien von Präeklampsie und HELLP-Syndrom?", documents: docs)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        print(String(format: "Jina Reranker v3 listwise (3 docs): %.1f ms | scores = %@", ms, scores.map { String(format: "%.3f", $0) }.joined(separator: ", ")))
        XCTAssertEqual(scores.count, 3)
        XCTAssertGreaterThan(scores[1], scores[0], "Relevant HELLP/Präeklampsie doc must outscore hypertension doc")
        XCTAssertGreaterThan(scores[1], scores[2], "Relevant HELLP/Präeklampsie doc must outscore Apgar doc")
        await reranker.unload()

        // 2. Live Clipstral MLX text + image encoding
        let clipSnap = labRoot.appendingPathComponent("models/hf-cache/hub/models--Xylolabs--Mistral-Multimodal-Embed-1B-MLX-8bit/snapshots/8901f956fae33d452183686b9aa8128b34181c36")
        let clipstral = ClipstralMLXBackend(directory: clipSnap)
        let t1 = DispatchTime.now().uptimeNanoseconds
        let qVec = try await clipstral.embedQuery("EKG Kurve mit ST-Hebung bei Myokardinfarkt", dimension: .d768)
        let qMs = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1e6
        XCTAssertEqual(qVec.count, 1024)
        let qNorm = qVec.map { $0 * $0 }.reduce(0, +).squareRoot()
        XCTAssertEqual(qNorm, 1.0, accuracy: 0.01)

        // Create a simple synthetic 256x192 CGImage and encode it through the 24-layer Pixtral ViT
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: 256, height: 192, bitsPerComponent: 8, bytesPerRow: 256 * 4, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 256, height: 192))
        let cgImg = ctx.makeImage()!
        let t2 = DispatchTime.now().uptimeNanoseconds
        let imgVec = try await clipstral.embedCGImage(cgImg, softTokens: 280, dimension: .d768)
        let iMs = Double(DispatchTime.now().uptimeNanoseconds - t2) / 1e6
        XCTAssertEqual(imgVec.count, 1024)
        let iNorm = imgVec.map { $0 * $0 }.reduce(0, +).squareRoot()
        XCTAssertEqual(iNorm, 1.0, accuracy: 0.01)
        print(String(format: "Clipstral MLX 8-bit | text=%.1f ms (dim=%d) | vision=%.1f ms (dim=%d)", qMs, qVec.count, iMs, imgVec.count))
        await clipstral.unloadAll()
    }

    // MARK: - Live M5 Pro Multi-Engine Benchmark (gated behind HIPPO_BENCH_ENGINES=1)

    func testLiveMultiEngineBenchmark() async throws {
        guard ProcessInfo.processInfo.environment["HIPPO_BENCH_ENGINES"] == "1" else {
            throw XCTSkip("Set HIPPO_BENCH_ENGINES=1 to run the live Core ML vs llama.cpp vs MLX benchmark")
        }

        let labRoot = LabPaths.root
        let evalURL = labRoot.appendingPathComponent("data/eval/eval.json")
        let evalData = try Data(contentsOf: evalURL)
        struct EvalChunk: Decodable { let title: String; let breadcrumb: String; let content: String }
        struct EvalFile: Decodable { let corpus: [EvalChunk] }
        let eval = try JSONDecoder().decode(EvalFile.self, from: evalData)

        // 120 real medical chunks (representative lengths ~230-310 tokens) + 15 queries
        let docs: [(title: String?, body: String)] = Array(eval.corpus.prefix(120)).map {
            (title: $0.title, body: "\($0.breadcrumb)\n\($0.content)")
        }
        let queries = [
            "Was sind die Diagnosekriterien der Präeklampsie und des HELLP-Syndroms?",
            "Wie wird eine akute bakterielle Meningitis bei Neugeborenen empirisch therapiert?",
            "Welche typischen EKG-Veränderungen treten bei Hyperkaliämie auf?",
            "Pathophysiologie und Therapie des Diabetes insipidus centralis vs. renalis",
            "Wann ist eine Sectio caesarea bei Beckenendlage indiziert?",
            "Welche Nebenwirkungen haben Aminoglykoside und wie erfolgt das Monitoring?",
            "Symptome und Diagnostik der hypertrophen Pylorusstenose beim Säugling",
            "Unterschied zwischen Morbus Crohn und Colitis ulcerosa in der Endoskopie",
            "Leitsymptome und Erstmaßnahmen beim anaphylaktischen Schock",
            "Welche Faktoren bestimmen den Apgar-Score beim Neugeborenen?",
        ]

        func cosine(_ a: [Float], _ b: [Float]) -> Float {
            var dot: Float = 0, na: Float = 0, nb: Float = 0
            for i in 0..<min(a.count, b.count) {
                dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i]
            }
            return dot / max(1e-9, (na * nb).squareRoot())
        }

        func median(_ vals: [Double]) -> Double {
            let s = vals.sorted()
            return s.isEmpty ? 0 : s[s.count / 2]
        }

        func measureQueryLatency(_ run: () async throws -> [Float]) async throws -> (p50Ms: Double, vec: [Float]) {
            _ = try await run() // warmup
            var times: [Double] = []
            var firstVec: [Float] = []
            for _ in 0..<10 {
                let t0 = DispatchTime.now().uptimeNanoseconds
                let v = try await run()
                let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
                times.append(ms)
                if firstVec.isEmpty { firstVec = v }
            }
            return (median(times), firstVec)
        }

        print("\n================ LIVE M5 PRO MULTI-ENGINE BENCHMARK (120 real medical chunks) ================")

        // 1. EmbeddingGemma 2: llama.cpp Metal vs Core ML ANE (c=1, c=4) vs Dual GPU+ANE vs MLX Swift
        do {
            let ggufURL = labRoot.appendingPathComponent("models/embedding/embeddinggemma-2-Q8_0.gguf")
            let coreDir = labRoot.appendingPathComponent("models/embedding/embeddinggemma-2-coreml")

            let llama = LlamaCppMetalBackend(profile: LlamaEmbeddingProfile(
                descriptor: ModelCatalog.model(id: "embeddinggemma-2")!,
                modelURL: ggufURL
            ))
            try await llama.loadTextTowerOnly()
            let (lqMs, lqVec) = try await measureQueryLatency { try await llama.embedQuery(queries[0], dimension: .d768) }
            let t0 = DispatchTime.now().uptimeNanoseconds
            let lDocs = try await llama.embedDocuments(docs, dimension: .d768)
            let lSec = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
            let lMem = Double(ProcessMemory.residentBytes()) / 1_048_576
            print(String(format: "EG2 | llama.cpp Metal       | q_p50=%5.2f ms | bulk=%6.1f ch/s (%.2fs) | RSS=%.0f MB", lqMs, Double(docs.count)/lSec, lSec, lMem))

            let ane = CoreMLEmbeddingGemmaBackend(directory: coreDir)
            try await ane.loadTextTowerOnly()
            let (aqMs, aqVec) = try await measureQueryLatency { try await ane.embedQuery(queries[0], dimension: .d768) }
            let t1 = DispatchTime.now().uptimeNanoseconds
            let aDocs1 = try await ane.embedDocuments(docs, dimension: .d768, maxConcurrent: 1)
            let aSec1 = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1e9

            let t2 = DispatchTime.now().uptimeNanoseconds
            let aDocs4 = try await ane.embedDocuments(docs, dimension: .d768, maxConcurrent: 4)
            let aSec4 = Double(DispatchTime.now().uptimeNanoseconds - t2) / 1e9

            let qCos = cosine(lqVec, aqVec)
            let avgDocCos = zip(lDocs, aDocs4).map { cosine($0, $1) }.reduce(0, +) / Float(docs.count)
            print(String(format: "EG2 | Core ML ANE (c=1)     | q_p50=%5.2f ms | bulk=%6.1f ch/s (%.2fs) | q_cos=%.4f", aqMs, Double(docs.count)/aSec1, aSec1, qCos))
            print(String(format: "EG2 | Core ML ANE (c=4+pack)| q_p50=%5.2f ms | bulk=%6.1f ch/s (%.2fs) | doc_cos=%.4f", aqMs, Double(docs.count)/aSec4, aSec4, avgDocCos))
            XCTAssertGreaterThan(qCos, 0.99)
            XCTAssertEqual(aDocs1.count, docs.count)

            // Dual GPU + ANE simultaneously
            let split = (docs.count * 55) / 100
            let tDual = DispatchTime.now().uptimeNanoseconds
            async let gPart = llama.embedDocuments(Array(docs[..<split]), dimension: .d768)
            async let aPart = ane.embedDocuments(Array(docs[split...]), dimension: .d768, maxConcurrent: 4)
            let dualVecs = try await (gPart + aPart)
            let dSec = Double(DispatchTime.now().uptimeNanoseconds - tDual) / 1e9
            XCTAssertEqual(dualVecs.count, docs.count)
            print(String(format: "EG2 | DUAL GPU + ANE        | q_p50=%5.2f ms | bulk=%6.1f ch/s (%.2fs) | speedup=%.2fx vs GPU", aqMs, Double(docs.count)/dSec, dSec, lSec / dSec))

            await llama.unloadAll()
            await ane.unloadAll()

            // MLX Swift (optimized MLXFast.rmsNorm + MLXFast.RoPE + length bucketing) if weights exist locally
            let candidateMLXDirs = [
                labRoot.appendingPathComponent("home/Models/mlx"),
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Hippo/Models/mlx"),
            ]
            if let mlxDir = candidateMLXDirs.first(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("text-q8/model.safetensors").path) }) {
                let mlx = MLXSwiftBackend(modelsDirectory: mlxDir)
                try await mlx.loadTextTowerOnly()
                let (mqMs, mqVec) = try await measureQueryLatency { try await mlx.embedQuery(queries[0], dimension: .d768) }
                let tm = DispatchTime.now().uptimeNanoseconds
                let mDocs = try await mlx.embedDocuments(docs, dimension: .d768)
                let mSec = Double(DispatchTime.now().uptimeNanoseconds - tm) / 1e9
                let mCos = cosine(lqVec, mqVec)
                let mDocCos = zip(lDocs, mDocs).map { cosine($0, $1) }.reduce(0, +) / Float(docs.count)
                print(String(format: "EG2 | MLX Swift (MLXFast)   | q_p50=%5.2f ms | bulk=%6.1f ch/s (%.2fs) | q_cos=%.4f doc_cos=%.4f", mqMs, Double(docs.count)/mSec, mSec, mCos, mDocCos))
                XCTAssertGreaterThan(mCos, 0.99)
                await mlx.unloadAll()
            } else {
                print("EG2 | MLX Swift             | skipped (no local text-q8 directory found)")
            }
        }

        // 2. Jina v5 omni nano (★★★): llama.cpp Metal vs Core ML ANE (c=1, c=4) vs Dual GPU+ANE
        do {
            let ggufDesc = ModelCatalog.model(id: "jina-v5-omni-nano")!
            let coreDesc = ModelCatalog.model(id: "jina-v5-omni-nano-coreml")!
            let ggufURL = labRoot.appendingPathComponent("models/embedding/jina-embeddings-v5-omni-nano-retrieval-Q8_0.gguf")
            let coreDir = labRoot.appendingPathComponent("models/coreml/jina-v5-omni-nano-coreml")

            let llama = LlamaCppMetalBackend(profile: LlamaEmbeddingProfile(descriptor: ggufDesc, modelURL: ggufURL))
            try await llama.loadTextTowerOnly()
            let (lqMs, lqVec) = try await measureQueryLatency { try await llama.embedQuery(queries[0], dimension: .d768) }
            let t0 = DispatchTime.now().uptimeNanoseconds
            let lDocs = try await llama.embedDocuments(docs, dimension: .d768)
            let lSec = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
            print(String(format: "Jina| llama.cpp Metal       | q_p50=%5.2f ms | bulk=%6.1f ch/s (%.2fs)", lqMs, Double(docs.count)/lSec, lSec))

            let spec = CoreMLTextEmbeddingSpec.forDescriptor(coreDesc)!
            let ane = CoreMLTextEmbeddingBackend(spec: spec, directory: coreDir)
            try await ane.loadTextTowerOnly()
            let (aqMs, aqVec) = try await measureQueryLatency { try await ane.embedQuery(queries[0], dimension: .d768) }
            let t1 = DispatchTime.now().uptimeNanoseconds
            let aDocs1 = try await ane.embedDocuments(docs, dimension: .d768, maxConcurrent: 1)
            let aSec1 = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1e9
            let t2 = DispatchTime.now().uptimeNanoseconds
            let aDocs4 = try await ane.embedDocuments(docs, dimension: .d768, maxConcurrent: 4)
            let aSec4 = Double(DispatchTime.now().uptimeNanoseconds - t2) / 1e9
            let qCos = cosine(lqVec, aqVec)
            let avgDocCos = zip(lDocs, aDocs4).map { cosine($0, $1) }.reduce(0, +) / Float(docs.count)
            print(String(format: "Jina| Core ML ANE (c=1)     | q_p50=%5.2f ms | bulk=%6.1f ch/s (%.2fs) | q_cos=%.4f", aqMs, Double(docs.count)/aSec1, aSec1, qCos))
            print(String(format: "Jina| Core ML ANE (c=4)     | q_p50=%5.2f ms | bulk=%6.1f ch/s (%.2fs) | doc_cos=%.4f", aqMs, Double(docs.count)/aSec4, aSec4, avgDocCos))
            XCTAssertGreaterThan(qCos, 0.98)
            XCTAssertEqual(aDocs1.count, docs.count)

            let split = (docs.count * 50) / 100
            let tDual = DispatchTime.now().uptimeNanoseconds
            async let gPart = llama.embedDocuments(Array(docs[..<split]), dimension: .d768)
            async let aPart = ane.embedDocuments(Array(docs[split...]), dimension: .d768, maxConcurrent: 4)
            let dualVecs = try await (gPart + aPart)
            let dSec = Double(DispatchTime.now().uptimeNanoseconds - tDual) / 1e9
            XCTAssertEqual(dualVecs.count, docs.count)
            print(String(format: "Jina| DUAL GPU + ANE        | q_p50=%5.2f ms | bulk=%6.1f ch/s (%.2fs) | speedup=%.2fx vs GPU", aqMs, Double(docs.count)/dSec, dSec, lSec / dSec))

            await llama.unloadAll()
            await ane.unloadAll()
        }

        // 3. BGE Reranker v2-M3: llama.cpp Metal vs Core ML ANE INT8 (c=1, c=4) on 20 medical passages
        let rerankDocs = Array(docs.prefix(20)).map { "\($0.title ?? "")\n\($0.body)" }
        let rerankQuery = queries[0]
        do {
            let llamaBGE = LlamaReranker(modelURL: labRoot.appendingPathComponent("models/reranker/bge-reranker-v2-m3-Q8_0.gguf"), maxPerformance: true)
            try await llamaBGE.load()
            _ = try await llamaBGE.score(query: rerankQuery, documents: Array(rerankDocs.prefix(4)))
            let t0 = DispatchTime.now().uptimeNanoseconds
            let lScores = try await llamaBGE.score(query: rerankQuery, documents: rerankDocs)
            let lMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
            print(String(format: "BGE | llama.cpp Metal (20d) | %6.1f ms (%5.1f doc/s) | top1_idx=%d", lMs, 20.0/(lMs/1000), lScores.enumerated().max(by: { $0.1 < $1.1 })?.0 ?? -1))
            await llamaBGE.unload()

            let aneBGE = CoreMLReranker(kind: .bgeV2M3, directory: labRoot.appendingPathComponent("models/coreml/bge-reranker-v2-m3-coreml-int8"))
            try await aneBGE.load()
            _ = try await aneBGE.score(query: rerankQuery, documents: Array(rerankDocs.prefix(2)), maxConcurrent: 1)
            let t1 = DispatchTime.now().uptimeNanoseconds
            let aScores1 = try await aneBGE.score(query: rerankQuery, documents: rerankDocs, maxConcurrent: 1)
            let aMs1 = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1e6
            let t2 = DispatchTime.now().uptimeNanoseconds
            let aScores4 = try await aneBGE.score(query: rerankQuery, documents: rerankDocs, maxConcurrent: 4)
            let aMs4 = Double(DispatchTime.now().uptimeNanoseconds - t2) / 1e6
            let topLlama = lScores.enumerated().max(by: { $0.1 < $1.1 })?.0 ?? -1
            let topANE = aScores4.enumerated().max(by: { $0.1 < $1.1 })?.0 ?? -1
            print(String(format: "BGE | Core ML ANE c=1 (20d) | %6.1f ms (%5.1f doc/s) | top1_idx=%d", aMs1, 20.0/(aMs1/1000), aScores1.enumerated().max(by: { $0.1 < $1.1 })?.0 ?? -1))
            print(String(format: "BGE | Core ML ANE c=4 (20d) | %6.1f ms (%5.1f doc/s) | top1_match=%@", aMs4, 20.0/(aMs4/1000), topLlama == topANE ? "YES" : "NO(\(topANE) vs \(topLlama))"))
            await aneBGE.unload()
        }

        // 4. Qwen3-Reranker 0.6B: llama.cpp Metal vs Core ML ANE INT8 (c=1, c=4) on 20 medical passages
        do {
            let llamaQ3 = LlamaReranker(modelURL: labRoot.appendingPathComponent("models/reranker/qwen3-reranker-0.6b-q8_0.gguf"), maxPerformance: true)
            try await llamaQ3.load()
            _ = try await llamaQ3.score(query: rerankQuery, documents: Array(rerankDocs.prefix(4)))
            let t0 = DispatchTime.now().uptimeNanoseconds
            let lScores = try await llamaQ3.score(query: rerankQuery, documents: rerankDocs)
            let lMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
            print(String(format: "Qw3R| llama.cpp Metal (20d) | %6.1f ms (%5.1f doc/s) | top1_idx=%d", lMs, 20.0/(lMs/1000), lScores.enumerated().max(by: { $0.1 < $1.1 })?.0 ?? -1))
            await llamaQ3.unload()

            let aneQ3 = CoreMLReranker(kind: .qwen3Reranker06B, directory: labRoot.appendingPathComponent("models/coreml/qwen3-reranker-0.6b-coreml-int8"))
            try await aneQ3.load()
            _ = try await aneQ3.score(query: rerankQuery, documents: Array(rerankDocs.prefix(2)), maxConcurrent: 1)
            let t1 = DispatchTime.now().uptimeNanoseconds
            let aScores1 = try await aneQ3.score(query: rerankQuery, documents: rerankDocs, maxConcurrent: 1)
            let aMs1 = Double(DispatchTime.now().uptimeNanoseconds - t1) / 1e6
            let t2 = DispatchTime.now().uptimeNanoseconds
            let aScores4 = try await aneQ3.score(query: rerankQuery, documents: rerankDocs, maxConcurrent: 4)
            let aMs4 = Double(DispatchTime.now().uptimeNanoseconds - t2) / 1e6
            let topLlama = lScores.enumerated().max(by: { $0.1 < $1.1 })?.0 ?? -1
            let topANE = aScores4.enumerated().max(by: { $0.1 < $1.1 })?.0 ?? -1
            print(String(format: "Qw3R| Core ML ANE c=1 (20d) | %6.1f ms (%5.1f doc/s) | top1_idx=%d", aMs1, 20.0/(aMs1/1000), aScores1.enumerated().max(by: { $0.1 < $1.1 })?.0 ?? -1))
            print(String(format: "Qw3R| Core ML ANE c=4 (20d) | %6.1f ms (%5.1f doc/s) | top1_match=%@", aMs4, 20.0/(aMs4/1000), topLlama == topANE ? "YES" : "NO(\(topANE) vs \(topLlama))"))
            await aneQ3.unload()
        }
        print("============================================================================================\n")
    }
}
