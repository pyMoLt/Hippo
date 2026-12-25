import Foundation
import Testing
@testable import HippoCore

@Suite("Model parameters", .serialized)
struct LLMRequestParametersTests {
    private func settings(_ change: (inout HippoSettings) -> Void = { _ in }) -> HippoSettings {
        var s = HippoSettings()
        s.llmProfiles = [LLMServerProfile(id: "test", name: "Test", preset: .customOpenAI, endpointURL: "http://hippo.test/v1", apiKey: "", model: "Modell-A", isRemote: true)]
        s.activeLLMProfileID = "test"
        s = s.using(profile: s.llmProfiles[0])
        change(&s)
        return s
    }

    private func payload(_ s: HippoSettings, _ task: AITask, needed: Int? = nil) -> [String: Any] {
        let routed = s.routed(for: task)
        return routed.chatPayload(.resolve(routed, task: task, needed: needed), messages: [], stream: false)
    }

    @Test("What is left to the server is not sent at all")
    func serverDefault() {
        let s = settings { $0.enableThinking = .server; $0.llmMaxTokens = .server; $0.setTaskParameters(.init(maxTokens: .server), for: .create) }
        for task in [AITask.answers, .create] { #expect(Set(payload(s, task, needed: task == .create ? 900 : nil).keys) == ["model", "messages", "stream"], "\(task)") }
    }

    @Test("Task before model profile before general setting before server")
    func order() {
        var s = settings { $0.llmTemperature = 0.5; $0.enableThinking = false }
        #expect(payload(s, .create, needed: 900)["temperature"] as? Double == 0.2)
        s.setTaskParameters(.init(), for: .create)
        #expect(payload(s, .create, needed: 900)["temperature"] as? Double == 0.5)
        #expect(payload(s, .create, needed: 900)["enable_thinking"] as? Bool == false)
        #expect(payload(s, .create, needed: 900)["max_tokens"] as? Int == 900)
        s.setModelProfile(.init(temperature: 0.7, topP: 0.9, topK: 40, minP: 0.05, enableThinking: true, reasoningEffort: "high", templateKwargs: ["verification": "true"]), for: "Modell-A")
        for task in [AITask.answers, .create] {
            let body = payload(s, task, needed: 900), template = body["chat_template_kwargs"] as? [String: Any]
            #expect(body["temperature"] as? Double == 0.7 && body["top_p"] as? Double == 0.9 && body["top_k"] as? Int == 40 && body["min_p"] as? Double == 0.05)
            #expect(body["reasoning_effort"] as? String == "high")
            #expect(template?["enable_thinking"] as? Bool == true && template?["verification"] as? Bool == true)
            // Room for thinking comes on top.
            #expect(body["max_tokens"] as? Int == 900 + s.llmThinkingReserve)
        }
        s.setModelProfile(.init(temperature: .server), for: "Modell-A")
        #expect(payload(s, .answers)["temperature"] == nil)
        s.setTaskParameters(.init(thinking: .server, temperature: 0.1, maxTokens: 3_000, model: "Modell-B"), for: .create)
        let body = payload(s, .create, needed: 900)
        #expect(body["model"] as? String == "Modell-B" && body["temperature"] as? Double == 0.1 && body["max_tokens"] as? Int == 3_000 + s.llmThinkingReserve && body["enable_thinking"] == nil)
        #expect(payload(s, .answers)["model"] as? String == "Modell-A")
    }

    @Test("Helper tasks start without thinking, but only as a setting that can be changed")
    func helpers() {
        var s = settings { $0.enableThinking = true }
        for task in [AITask.rephrase, .imageDescription, .indexing] {
            #expect(payload(s, task, needed: 200)["enable_thinking"] as? Bool == false)
            s.setTaskParameters(.init(), for: task)
            #expect(payload(s, task, needed: 200)["enable_thinking"] as? Bool == true)
            s.setTaskParameters(.init(thinking: .server), for: task)
            #expect(payload(s, task, needed: 200)["enable_thinking"] == nil)
            s.setTaskParameters(.standard(for: task), for: task)
        }
        #expect(s.llmTaskParameters.isEmpty)
    }

    @Test("Settings of earlier versions: the former fixed temperature becomes the server default, own values stay")
    func migration() throws {
        func decoded(_ json: String) throws -> HippoSettings { try JSONDecoder().decode(HippoSettings.self, from: Data(json.utf8)) }
        let old = try decoded(#"{"llmTemperature":0.2,"llmMaxTokens":3072,"enableThinking":false,"llmModelProfiles":{"a":{"temperature":0.6,"enableThinking":true,"maxTokens":4096,"templateKwargs":{}}}}"#)
        #expect(old.llmTemperature == .server && old.llmMaxTokens == 3_072 && old.enableThinking == false)
        #expect(old.modelProfile(for: "a") == LLMModelProfile(temperature: 0.6, maxTokens: 4_096, enableThinking: true))
        #expect(try decoded(#"{"llmTemperature":0.45}"#).llmTemperature == 0.45)
        // Chosen again in this version, 0.2 is an own value.
        var new = HippoSettings()
        new.llmTemperature = 0.2
        new.llmMaxTokens = .server
        new.setTaskParameters(.init(), for: .indexing)
        let copy = try JSONDecoder().decode(HippoSettings.self, from: JSONEncoder().encode(new))
        #expect(copy.llmTemperature == 0.2 && copy.llmMaxTokens == .server && copy.taskParameters(.indexing).thinking == nil)
    }

    @Test("Parameters are written in one file only")
    func noHiddenParameters() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.allObjects as? [URL])
            .filter { $0.pathExtension == "swift" && !$0.path.contains("Vendored") && $0.lastPathComponent != "LLMRequestParameters.swift" }
        #expect(files.count > 50)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for name in ["enable_thinking", "reasoning_effort", "chat_template_kwargs", "temperature", "top_p", "max_tokens", "keep_alive\": \"", "cache_prompt"] {
                #expect(text.range(of: #"(\[|,|\n)\s*""# + name + #""(\]\s*=|\s*:)"#, options: .regularExpression) == nil, "\(file.lastPathComponent): \(name)")
            }
        }
    }

    // MARK: Transport

    private func complete(_ lines: [String], status: Int = 200, _ change: (inout HippoSettings) -> Void = { _ in }) async throws -> String {
        URLProtocol.registerClass(StubServer.self)
        defer { URLProtocol.unregisterClass(StubServer.self) }
        StubServer.reply = (status, lines.joined(separator: "\n") + "\n")
        return try await HippoLLMService.shared.complete(task: .create, system: "S", prompt: "P", settings: settings(change), maxTokens: 500)
    }

    private func delta(_ key: String, _ text: String, finish: String? = nil) -> String {
        "data: " + String(decoding: try! JSONSerialization.data(withJSONObject: ["choices": [["delta": [key: text], "finish_reason": finish as Any? ?? NSNull()]]]), as: UTF8.self)
    }

    @Test("Thinking stays out of the text, whether it comes as an own field or in the text")
    func streaming() async throws {
        #expect(try await complete([delta("reasoning_content", "Ich überlege"), delta("content", "Hallo "), delta("content", "Welt"), "data: [DONE]"]) == "Hallo Welt")
        #expect(try await complete([delta("content", "<think>hm"), delta("content", "</think>\nFertig"), "data: [DONE]"]) == "Fertig")
        #expect(StubServer.lastBody?["stream"] as? Bool == true)
        #expect(try await complete([#"{"choices":[{"message":{"content":"In einem Stück"}}]}"#]) == "In einem Stück")
        await #expect(throws: (any Error).self) { try await complete([delta("reasoning_content", "endlos"), delta("content", "", finish: "length")]) }
        await #expect(throws: (any Error).self) { try await complete([#"{"error":"kaputt"}"#], status: 500) }
    }

    @Test("A server that rejects a parameter gets the request once more without parameters")
    func rejectedParameters() async throws {
        defer { StubServer.rejected = nil }
        let text = [delta("content", "Geht"), "data: [DONE]"]
        for status in [400, 422] {
            StubServer.rejected = (status, "temperature")
            StubServer.requests = 0
            #expect(try await complete(text) == "Geht")
            #expect(StubServer.requests == 2)
            #expect(Set(StubServer.lastBody?.keys.map { $0 } ?? []) == ["model", "messages", "stream"])
        }
        // The message of the first answer stays if the second attempt fails too.
        StubServer.rejected = (422, "model")
        StubServer.requests = 0
        do {
            _ = try await complete(text)
            Issue.record("no error")
        } catch { #expect((error as NSError).code == 422) }
        #expect(StubServer.requests == 2)
        // Other errors are not repeated.
        StubServer.rejected = (500, "temperature")
        StubServer.requests = 0
        await #expect(throws: (any Error).self) { try await complete(text) }
        #expect(StubServer.requests == 1)
    }

    @Test("The connection test and answers use the second attempt too")
    func rejectedParametersElsewhere() async throws {
        URLProtocol.registerClass(StubServer.self)
        defer { URLProtocol.unregisterClass(StubServer.self); StubServer.rejected = nil }
        StubServer.rejected = (400, "max_tokens")
        let s = settings { $0.llmMaxTokens = 500 }
        StubServer.reply = (200, #"{"choices":[{"message":{"content":"Aktiv."}}]}"#)
        let test = await HippoLLMService.shared.testGeneration(endpointURL: s.llmEndpointURL, apiKey: "", model: s.llmSelectedModel, preset: .customOpenAI)
        #expect(test.ok && test.responseText == "Aktiv.")

        StubServer.reply = (200, delta("content", "Antwort") + "\ndata: [DONE]\n")
        let chunk = SearchResultItem(
            rank: 1, score: 1, vectorScore: 1, keywordScore: 0, chunkID: "a", documentID: "d", documentTitle: "D",
            documentPath: "", collectionID: "", collectionName: "", moduleID: "", moduleName: "",
            pageNumber: 1, breadcrumb: "", contextBefore: "", matchedContent: "Text", contextAfter: "", fullPageImagePath: "", figuresOnPage: []
        )
        let state = LockedValue<AISynthesisStreamState?>(nil)
        await HippoLLMService.shared.streamRAGSynthesis(query: "Frage", chunks: [chunk], settings: s) { state.value = $0 }
        #expect(state.value?.answerText == "Antwort" && state.value?.errorMessage == nil)
    }

    @Test("A model that repeats itself is stopped")
    func loop() async throws {
        let block = "Dieser Satz kommt immer wieder und hört nicht auf. "
        let answer = try await complete((0..<400).map { _ in delta("content", block) } + ["data: [DONE]"])
        #expect(answer.count < 200)
    }
}

private final class StubServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var reply = (200, "")
    nonisolated(unsafe) static var lastBody: [String: Any]?
    /// Status for requests that contain this field.
    nonisolated(unsafe) static var rejected: (status: Int, field: String)?
    nonisolated(unsafe) static var requests = 0

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "hippo.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        if let stream = request.httpBodyStream {
            stream.open()
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4_096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(contentsOf: buffer[0..<count]) }
            Self.lastBody = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        Self.requests += 1
        let status = Self.rejected.flatMap { Self.lastBody?[$0.field] == nil ? nil : $0.status } ?? Self.reply.0
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.reply.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
