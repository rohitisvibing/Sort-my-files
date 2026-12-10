import Foundation
import Testing
@testable import SortCore

/// Serialized: MockURLProtocol uses shared static state.
@Suite(.serialized) struct GeminiTests {
    func decision(choice: String, probabilities: [String: Double], confidence: Double, tokens: Int = 640) -> Data {
        let probs = probabilities.map { "\"\($0.key)\": \($0.value)" }.joined(separator: ",")
        return Data("""
        {"answers":{"folder":{"type":"choice","choice":"\(choice)","probabilities":{\(probs)},"confidence":\(confidence)}},
         "usage":{"total_input_tokens":\(tokens),"input_tokens_by_modality":[{"modality":"text","tokens":\(tokens)}],
                  "total_output_tokens":0,"total_tokens":\(tokens)}}
        """.utf8)
    }

    func client() -> GeminiClient {
        GeminiClient(apiKey: "test-key", session: MockURLProtocol.session(), maxAttempts: 3, baseDelay: 0.01)
    }

    func card(_ id: String) -> FileCard {
        FileCard(itemID: id, fileName: "\(id).pdf", typeIdentifier: "com.adobe.pdf", typeDescription: "PDF",
                 size: 10, created: nil, modified: nil, textExcerpt: "Invoice")
    }

    let options = [DecisionOption(id: "o1", path: "Finance/Invoices", description: "Bills asking for payment."),
                   DecisionOption(id: "o2", path: "Travel", description: "Tickets and bookings.")]

    func request(_ card: FileCard) -> FileDecisionRequest {
        FileDecisionRequest(instructions: "Which folder?", options: options, card: card)
    }

    @Test func asksAChoiceQuestionAndReadsTheAnswer() async throws {
        MockURLProtocol.requests = []
        MockURLProtocol.handler = { _ in (200, [:], self.decision(choice: "o1", probabilities: ["o1": 0.9, "o2": 0.07, "none": 0.03], confidence: 0.88)) }
        let env = try makeEnv()
        let provider = GeminiDecisionProvider(client: client(), meter: env.usage, limits: UsageLimits())
        let d = try await provider.decide(request(card("f_1")))
        #expect(d.optionID == "o1")
        #expect(d.confidence == 0.88)
        #expect(d.probabilities["o2"] == 0.07)
        #expect(d.inputTokens == 640)

        let req = try #require(MockURLProtocol.requests.first)
        #expect(req.url?.path == "/v1beta/decisions")
        #expect(req.value(forHTTPHeaderField: "x-goog-api-key") == "test-key")
        #expect(req.url?.absoluteString.contains("key=") == false)
        let body = try JSONDecoder().decode(JSONValue.self, from: req.httpBody ?? Data())
        #expect(body["model"] == "gemini-decision-1")
        let question = try #require(body["questions"]?["folder"])
        #expect(question["type"] == "choice")
        #expect(question["criteria"]?["o1"] == "Bills asking for payment.")
        #expect(question["criteria"]?[DecisionOptions.noneID] != nil)
        let first = try #require(body["input"]?.arrayValue?.first)
        #expect(first["type"] == "text")
        #expect(first["text"]?.stringValue?.contains("<file id=\"f_1\">") == true)

        let usage = env.usage.today()
        #expect(usage.requests == 1 && usage.inputTokens == 640 && usage.outputTokens == 0)
    }

    @Test func imagesAreSentAsLowResolutionBlocks() async throws {
        MockURLProtocol.requests = []
        MockURLProtocol.handler = { _ in (200, [:], self.decision(choice: "o2", probabilities: ["o2": 1], confidence: 0.9)) }
        var c = card("f_2")
        c.attachments = [.inline(mimeType: "image/jpeg", data: Data([0xFF, 0xD8, 0xFF]))]
        _ = try await GeminiDecisionProvider(client: client(), meter: nil, limits: UsageLimits()).decide(request(c))
        let body = try JSONDecoder().decode(JSONValue.self, from: MockURLProtocol.requests.first?.httpBody ?? Data())
        let image = try #require(body["input"]?.arrayValue?.last)
        #expect(image["type"] == "image")
        #expect(image["mime_type"] == "image/jpeg")
        #expect(image["resolution"] == "low")
        #expect(image["data"] == .string(Data([0xFF, 0xD8, 0xFF]).base64EncodedString()))
    }

    @Test func wholeFilesAreSentInlineWhenSmall() async throws {
        let t = try TempDir()
        let audio = try t.file("memo.m4a", "fake audio bytes")
        MockURLProtocol.requests = []
        MockURLProtocol.handler = { _ in (200, [:], self.decision(choice: "none", probabilities: ["none": 0.8, "o1": 0.2], confidence: 0.8)) }
        var c = card("f_3")
        c.attachments = [.uploadFile(url: audio, mimeType: "audio/x-m4a")]
        let d = try await GeminiDecisionProvider(client: client(), meter: nil, limits: UsageLimits()).decide(request(c))
        #expect(d.optionID == DecisionOptions.noneID)
        #expect(MockURLProtocol.requests.count == 1) // no Files API upload
        let body = try JSONDecoder().decode(JSONValue.self, from: MockURLProtocol.requests.first?.httpBody ?? Data())
        let block = try #require(body["input"]?.arrayValue?.last)
        #expect(block["type"] == "audio")
        #expect(block["mime_type"] == "audio/m4a")
    }

    @Test func answersOutsideTheOptionsAreIgnored() throws {
        let json = try JSONDecoder().decode(JSONValue.self, from: decision(choice: "o99", probabilities: ["o99": 0.9, "o1": 0.1], confidence: 7))
        let d = try GeminiDecisionProvider.parse(json, validIDs: ["o1", "none"], inputTokens: 0)
        #expect(d.optionID == nil)
        #expect(d.probabilities["o99"] == nil)
        #expect(d.confidence == 1) // clamped
        let empty = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"answers":{}}"#.utf8))
        #expect(throws: SortError.self) { try GeminiDecisionProvider.parse(empty, validIDs: [], inputTokens: 0) }
    }

    @Test func retriesRateLimitsThenSucceeds() async throws {
        let attempts = Counter()
        MockURLProtocol.handler = { _ in
            attempts.increment()
            if attempts.value < 3 {
                return (429, ["Retry-After": "0"], Data(#"{"error":{"code":429,"status":"RESOURCE_EXHAUSTED","message":"Too many requests"}}"#.utf8))
            }
            return (200, [:], self.decision(choice: "o1", probabilities: ["o1": 1], confidence: 1))
        }
        let provider = GeminiDecisionProvider(client: client(), meter: nil, limits: UsageLimits())
        _ = try await provider.decide(request(card("f_4")))
        #expect(attempts.value == 3)
    }

    @Test func connectionTestAsksAYesNoQuestion() async throws {
        MockURLProtocol.requests = []
        MockURLProtocol.handler = { _ in
            (200, [:], Data(#"{"answers":{"ok":{"type":"noul","noul":0.99,"confidence":0.99}},"usage":{"total_input_tokens":20}}"#.utf8))
        }
        try await GeminiConnection.test(apiKey: "k", session: MockURLProtocol.session())
        let body = try JSONDecoder().decode(JSONValue.self, from: MockURLProtocol.requests.first?.httpBody ?? Data())
        #expect(body["questions"]?["ok"]?["type"] == "noul")
        MockURLProtocol.handler = { _ in (401, [:], Data(#"{"error":{"code":"authentication","message":"bad key"}}"#.utf8)) }
        await #expect(throws: SortError.invalidAPIKey) { try await GeminiConnection.test(apiKey: "k", session: MockURLProtocol.session()) }
    }

    @Test func mapsErrors() {
        #expect(GeminiClient.mapError(status: 400, data: Data(#"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}"#.utf8)) == .invalidAPIKey)
        #expect(GeminiClient.mapError(status: 401, data: Data(#"{"error":{"code":"authentication","message":"The API key is missing, invalid, or expired"}}"#.utf8)) == .invalidAPIKey)
        #expect(GeminiClient.mapError(status: 429, data: Data(#"{"error":{"code":"quota_exceeded","message":"Daily quota"}}"#.utf8)) == .quotaExhausted)
        #expect(GeminiClient.mapError(status: 429, data: Data(#"{"error":{"code":"rate_limit_exceeded","message":"slow down"}}"#.utf8)) == .rateLimited)
        if case .modelUnavailable = GeminiClient.mapError(status: 404, data: Data()) {} else { Issue.record("404 mapping") }
    }

    @Test func usageLimitsStopCalls() async throws {
        let env = try makeEnv()
        env.usage.record(model: "m", inputTokens: 10, outputTokens: 10)
        let provider = GeminiDecisionProvider(client: client(), meter: env.usage, limits: UsageLimits(dailyRequests: 1))
        await #expect(throws: SortError.usageLimitReached) {
            _ = try await provider.decide(request(card("f_5")))
        }
    }

    @Test func priceTableEstimates() throws {
        let table = try #require(PriceTable.bundled())
        let cost = try #require(table.estimate(model: "gemini-decision-1", inputTokens: 1_000_000, outputTokens: 0))
        #expect(abs(cost - 0.10) < 0.0001)
        let older = try #require(table.estimate(model: "gemini-3.5-flash-lite-001", inputTokens: 1_000_000, outputTokens: 0))
        #expect(abs(older - 0.30) < 0.0001) // past usage still priced
        #expect(table.estimate(model: "unknown-model", inputTokens: 1, outputTokens: 1) == nil)
    }
}
