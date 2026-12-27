import Foundation

// The one place that decides which model parameters Hippo sends. Whatever is left to the server is not sent at all.

/// A model parameter: the server decides, or Hippo sends a value. Saved as "server" or as the bare value.
public enum LLMChoice<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    case server
    case own(Value)

    public var value: Value? { if case .own(let value) = self { return value } else { return nil } }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if (try? container.decode(String.self)) == "server" { self = .server } else { self = .own(try container.decode(Value.self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .server: try container.encode("server")
        case .own(let value): try container.encode(value)
        }
    }
}

extension LLMChoice: ExpressibleByBooleanLiteral where Value == Bool { public init(booleanLiteral value: Bool) { self = .own(value) } }
extension LLMChoice: ExpressibleByFloatLiteral where Value == Double { public init(floatLiteral value: Double) { self = .own(value) } }
extension LLMChoice: ExpressibleByIntegerLiteral where Value == Int { public init(integerLiteral value: Int) { self = .own(value) } }

/// What a task other than the answers does differently. Nil: like the answers, for the length: as much as the output needs.
public struct LLMTaskParameters: Codable, Equatable, Sendable {
    public var thinking: LLMChoice<Bool>?
    public var temperature: LLMChoice<Double>?
    public var maxTokens: LLMChoice<Int>?
    /// Another model of the same server; empty: the model of the endpoint.
    public var model: String

    public init(thinking: LLMChoice<Bool>? = nil, temperature: LLMChoice<Double>? = nil, maxTokens: LLMChoice<Int>? = nil, model: String = "") {
        (self.thinking, self.temperature, self.maxTokens, self.model) = (thinking, temperature, maxTokens, model)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        thinking = try c.decodeIfPresent(LLMChoice<Bool>.self, forKey: .thinking)
        temperature = try c.decodeIfPresent(LLMChoice<Double>.self, forKey: .temperature)
        maxTokens = try c.decodeIfPresent(LLMChoice<Int>.self, forKey: .maxTokens)
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
    }

    /// Where a task starts; the user sees these values and can change them or leave them to the server.
    /// Small tasks run by the thousand while indexing: no thinking. Texts to learn from start sober: at the 1.0 that model files
    /// recommend, Qwen 3.6 wrote twice as many words that do not exist as at 0.2.
    public static func standard(for task: AITask) -> LLMTaskParameters {
        switch task {
        case .answers: return .init()
        case .create: return .init(temperature: 0.2)
        case .rephrase, .imageDescription, .indexing: return .init(thinking: false)
        }
    }
}

/// Parameters of one request. Nil is not sent.
public struct LLMRequestParameters: Equatable, Sendable {
    public var thinking: Bool?
    public var temperature: Double?
    public var topP: Double?
    public var topK: Int?
    public var minP: Double?
    public var maxTokens: Int?
    public var reasoningEffort: String?
    public var preserveThinking: Bool?
    public var templateKwargs: [String: String] = [:]

    /// Task → model profile → general settings → server.
    /// - Parameters:
    ///   - settings: already routed to the provider of the task, because the profile belongs to its model.
    ///   - needed: tokens the output takes; nil for answers, whose length the user sets.
    ///   - canThink: false for built-in models, which have a small window and no switch for it.
    public static func resolve(_ settings: HippoSettings, task: AITask, needed: Int? = nil, canThink: Bool = true) -> LLMRequestParameters {
        let profile = settings.modelProfile(for: settings.llmSelectedModel)
        let own = task == .answers ? LLMTaskParameters() : settings.taskParameters(task)
        let thinking = (own.thinking ?? profile.enableThinking ?? settings.enableThinking).value
        let length = own.maxTokens ?? needed.map { .own($0) } ?? profile.maxTokens ?? settings.llmMaxTokens
        return LLMRequestParameters(
            thinking: thinking,
            temperature: (own.temperature ?? profile.temperature ?? settings.llmTemperature).value,
            topP: profile.topP,
            topK: profile.topK.flatMap { $0 > 0 ? $0 : nil },
            minP: profile.minP,
            // The limit is meant for the visible text. A model that may think gets room for that on top.
            maxTokens: length.value.map { $0 + (thinking == false || !canThink ? 0 : max(0, settings.llmThinkingReserve)) },
            reasoningEffort: thinking == false ? nil : profile.reasoningEffort.flatMap { $0.isEmpty ? nil : $0 },
            preserveThinking: profile.preserveThinking,
            templateKwargs: profile.templateKwargs
        )
    }

    /// Body of a chat request with these parameters and nothing hidden besides.
    public func payload(model: String, messages: [[String: Any]], stream: Bool, preset: LLMProviderPreset = .customOpenAI, keepAliveMinutes: Int? = nil, gpuPowerLimitWatts: Int? = nil) -> [String: Any] {
        var body: [String: Any] = ["model": model, "messages": messages, "stream": stream]
        if stream { body["stream_options"] = ["include_usage": true] }
        if let temperature { body["temperature"] = temperature }
        if let topP { body["top_p"] = topP }
        if let topK { body["top_k"] = topK }
        if let minP { body["min_p"] = minP }
        if let maxTokens { body["max_tokens"] = maxTokens }
        // Only Ollama knows this one.
        if preset == .ollama, let keepAliveMinutes { body["keep_alive"] = "\(keepAliveMinutes)m" }
        // oMLX supports a documented per-request GPU Watt ceiling on local Macs (MacBook & Desktop).
        if preset == .omlx, let gpuPowerLimitWatts, gpuPowerLimitWatts >= 5 {
            body["gpu_power_limit_w"] = min(1000, gpuPowerLimitWatts)
        }

        var template: [String: Any] = [:]
        if let thinking {
            // Servers read different names for the same switch.
            body["enable_thinking"] = thinking
            template["enable_thinking"] = thinking
            template["thinking"] = thinking
            if !thinking { body["reasoning_effort"] = "none" }
        }
        if let reasoningEffort { body["reasoning_effort"] = reasoningEffort }
        if let preserveThinking { template["preserve_thinking"] = preserveThinking }
        for (key, value) in templateKwargs {
            let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty { template[key] = LLMModelProfile.jsonValue(value) }
        }
        if !template.isEmpty { body["chat_template_kwargs"] = template }
        return body
    }
}

extension HippoSettings {
    public func taskParameters(_ task: AITask) -> LLMTaskParameters { llmTaskParameters[task.rawValue] ?? .standard(for: task) }

    public mutating func setTaskParameters(_ parameters: LLMTaskParameters, for task: AITask) {
        llmTaskParameters[task.rawValue] = parameters == .standard(for: task) ? nil : parameters
    }

    /// Body of a chat request to the server in these (routed) settings.
    func chatPayload(_ parameters: LLMRequestParameters, messages: [[String: Any]], stream: Bool) -> [String: Any] {
        let omlxPowerLimit: Int? = {
            guard llmProviderPreset == .omlx else { return nil }
            let cap = HippoLLMService.wattCap(for: self)
            return cap >= 5 ? cap : nil
        }()
        return parameters.payload(
            model: llmSelectedModel,
            messages: messages,
            stream: stream,
            preset: llmProviderPreset,
            keepAliveMinutes: autoUnloadEndpointModelOnIdle ? max(1, endpointIdleUnloadMinutes) : nil,
            gpuPowerLimitWatts: omlxPowerLimit
        )
    }
}
