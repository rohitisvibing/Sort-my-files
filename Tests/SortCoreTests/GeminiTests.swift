import Foundation
import Testing
@testable import SortCore

/// Serialized: MockURLProtocol uses shared static state.
@Suite(.serialized) struct GeminiTests {
    func response(_ files: String, finish: String = "STOP") -> Data {
        let text = files.replacingOccurrences(of: "\"", with: "\\\"")
        return Data("""
        {"candidates":[{"content":{"parts":[{"text":"\(text)"}],"role":"model"},"finishReason":"\(finish)"}],
         "usageMetadata":{"promptTokenCount":1200,"candidatesTokenCount":300,"totalTokenCount":1500}}
        """.utf8)
    }

    func client() -> GeminiClient {
        GeminiClient(apiKey: "test-key", session: MockURLProtocol.session(), maxAttempts: 3, baseDelay: 0.01)
    }

    func card(_ id: String) -> FileCard {
        FileCard(itemID: id, fileName: "\(id).pdf", typeIdentifier: "com.adobe.pdf", typeDescription: "PDF",
                 size: 10, created: nil, modified: nil, textExcerpt: "Invoice")
    }

    @Test func classifiesWithStructuredOutput() async throws {
        MockURLProtocol.requests = []
        MockURLProtocol.handler = { _ in
            (200, [:], self.response(#"{"files":[{"file_id":"f_1","category":"Finance","destination_path":"Finance/Bills","confidence":0.96,"reasoning_summary":"bill","requires_review":false,"description":"Internet bill"}]}"#))
        }
        let env = try makeEnv()
        let provider = GeminiProvider(client: client(), modelID: "gemini-test", meter: env.usage, limits: UsageLimits())
        let r = try await provider.classify(AIClassificationRequest(systemInstruction: "sys", context: "", cards: [card("f_1")],
                                                                    responseSchema: PromptBuilder.responseSchema(allowRename: false)))
        #expect(r.proposals.first?.destinationPath == "Finance/Bills")
        #expect(r.inputTokens == 1200)
        let req = try #require(MockURLProtocol.requests.first)
        #expect(req.value(forHTTPHeaderField: "x-goog-api-key") == "test-key")
        #expect(req.url?.absoluteString.contains("key=") == false)
        let body = try JSONDecoder().decode(JSONValue.self, from: req.httpBody ?? Data())
        #expect(body["generationConfig"]?["responseMimeType"] == "application/json")
        #expect(body["generationConfig"]?["responseJsonSchema"] != nil)
        #expect(body["generationConfig"]?["temperature"] == nil)
        #expect(env.usage.today().requests == 1)
    }

    @Test func malformedJSONIsAnError() async throws {
        MockURLProtocol.handler = { _ in (200, [:], self.response("not json at all")) }
        let provider = GeminiProvider(client: client(), modelID: "m", meter: nil, limits: UsageLimits())
        await #expect(throws: SortError.invalidModelResponse("not JSON")) {
            _ = try await provider.classify(AIClassificationRequest(systemInstruction: "", context: "", cards: [card("f_1")], responseSchema: [:]))
        }
    }

    @Test func schemaViolationsAreDroppedAndClamped() throws {
        let decoded = try GeminiProvider.decodeProposals(#"""
        ```json
        {"files":[{"file_id":"a","category":"X","destination_path":"X","confidence":7},{"category":"missing id"}]}
        ```
        """#)
        #expect(decoded.count == 1)
        #expect(decoded[0].confidence == 1)
    }

    @Test func retriesRateLimitsThenSucceeds() async throws {
        let attempts = Counter()
        MockURLProtocol.handler = { _ in
            attempts.increment()
            if attempts.value < 3 {
                return (429, ["Retry-After": "0"], Data(#"{"error":{"code":429,"status":"RESOURCE_EXHAUSTED","message":"Too many requests"}}"#.utf8))
            }
            return (200, [:], self.response(#"{"files":[]}"#))
        }
        let provider = GeminiProvider(client: client(), modelID: "m", meter: nil, limits: UsageLimits())
        _ = try await provider.classify(AIClassificationRequest(systemInstruction: "", context: "", cards: [], responseSchema: [:]))
        #expect(attempts.value == 3)
    }

    @Test func mapsErrors() {
        #expect(GeminiClient.mapError(status: 400, data: Data(#"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}"#.utf8)) == .invalidAPIKey)
        #expect(GeminiClient.mapError(status: 401, data: Data(#"{"error":{"code":"authentication","message":"The API key is missing, invalid, or expired"}}"#.utf8)) == .invalidAPIKey)
        #expect(GeminiClient.mapError(status: 429, data: Data(#"{"error":{"code":"quota_exceeded","message":"Daily quota"}}"#.utf8)) == .quotaExhausted)
        #expect(GeminiClient.mapError(status: 429, data: Data(#"{"error":{"code":"rate_limit_exceeded","message":"slow down"}}"#.utf8)) == .rateLimited)
        if case .modelUnavailable = GeminiClient.mapError(status: 404, data: Data()) {} else { Issue.record("404 mapping") }
    }

    @Test func blockedResponses() throws {
        let blocked = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"promptFeedback":{"blockReason":"SAFETY"}}"#.utf8))
        #expect(throws: SortError.self) { try GeminiClient.responseText(blocked) }
        let thought = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"candidates":[{"content":{"parts":[{"text":"thinking","thought":true},{"text":"{}"}]},"finishReason":"STOP"}]}"#.utf8))
        #expect(try GeminiClient.responseText(thought) == "{}")
    }

    @Test func usageLimitsStopCalls() async throws {
        let env = try makeEnv()
        env.usage.record(model: "m", inputTokens: 10, outputTokens: 10)
        let provider = GeminiProvider(client: client(), modelID: "m", meter: env.usage, limits: UsageLimits(dailyRequests: 1))
        await #expect(throws: SortError.usageLimitReached) {
            _ = try await provider.classify(AIClassificationRequest(systemInstruction: "", context: "", cards: [], responseSchema: [:]))
        }
    }

    @Test func modelRegistryPicksCheapestStable() {
        let names = ["gemini-4-carbon", "gemini-3.8-flash", "gemini-3.5-flash-lite", "gemini-3.1-flash-lite",
                     "gemini-3-flash-preview", "text-embedding-004", "gemini-4-live", "gemini-2.5-flash-preview-tts",
                     "imagen-4.0-generate-001"]
        let models = names.map { GeminiModel(name: "models/\($0)") }
        #expect(ModelRegistry.automaticChoice(models)?.modelID == "gemini-3.5-flash-lite")
        let suitable = ModelRegistry.suitableModels(models).map(\.modelID)
        #expect(!suitable.contains("text-embedding-004"))
        #expect(!suitable.contains("gemini-4-live"))
        #expect(!suitable.contains("gemini-2.5-flash-preview-tts"))
        #expect(suitable.contains("gemini-4-carbon"))
    }

    @Test func priceTableEstimates() throws {
        let table = try #require(PriceTable.bundled())
        let cost = try #require(table.estimate(model: "gemini-3.5-flash-lite-001", inputTokens: 1_000_000, outputTokens: 0))
        #expect(abs(cost - 0.30) < 0.0001)
        #expect(table.estimate(model: "unknown-model", inputTokens: 1, outputTokens: 1) == nil)
    }
}
