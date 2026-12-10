import Foundation

/// `AIProvider` backed by the Gemini Decisions API (`gemini-decision-1`). Each file
/// gets one `choice` question over the profile's folders; the answer is a set of
/// probabilities, never generated text.
public struct GeminiDecisionProvider: AIProvider {
    public static let model = "gemini-decision-1"
    public let modelID = GeminiDecisionProvider.model
    let client: GeminiClient
    let meter: UsageMeter?
    let limits: UsageLimits
    /// Whole files up to this size are sent inline; larger ones go through the Files API.
    let maxInlineFileBytes: Int

    public init(client: GeminiClient, meter: UsageMeter?, limits: UsageLimits, maxInlineFileBytes: Int = 20 << 20) {
        self.client = client
        self.meter = meter
        self.limits = limits
        self.maxInlineFileBytes = maxInlineFileBytes
    }

    public func decide(_ request: FileDecisionRequest) async throws -> FileDecision {
        try meter?.check(limits)

        var uploaded: [String] = []
        defer {
            // Remove remote copies right away rather than waiting for the 48 h expiry.
            let names = uploaded, client = client
            if !names.isEmpty { Task.detached { for n in names { await client.deleteFile(n) } } }
        }

        var input: [JSONValue] = [["type": "text", "text": .string(PromptBuilder.render(request.card))]]
        for attachment in request.card.attachments {
            switch attachment {
            case .inline(let mime, let data):
                guard let type = Self.blockType(for: mime) else { continue }
                input.append(Self.block(type, mime: mime, data: data))
            case .uploadFile(let url, let rawMime):
                let mime = GeminiMIME.normalize(rawMime)
                guard let type = Self.blockType(for: mime) else { continue }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if size > 0 && size <= maxInlineFileBytes, let data = try? Data(contentsOf: url) {
                    input.append(Self.block(type, mime: mime, data: data))
                    continue
                }
                do {
                    let file = try await client.uploadFile(url, mimeType: mime, displayName: request.card.itemID)
                    uploaded.append(file.name)
                    if let uri = file.uri {
                        input.append(["type": .string(type), "uri": .string(uri), "mime_type": .string(file.mimeType ?? mime)])
                    }
                } catch let e as SortError where e == .invalidAPIKey || e == .quotaExhausted {
                    throw e
                } catch {
                    Log.gemini.notice("Upload skipped for one file; deciding from local content")
                }
            }
        }

        var criteria: [String: JSONValue] = [:]
        for option in request.options { criteria[option.id] = .string(option.description) }
        criteria[DecisionOptions.noneID] = .string(DecisionOptions.noneDescription)

        let body: JSONValue = [
            "model": .string(modelID),
            "input": .array(input),
            "questions": ["folder": [
                "type": "choice",
                "instructions": .string(request.instructions),
                "criteria": .object(criteria),
            ]],
        ]
        let (json, usage) = try await client.decide(body: body)
        meter?.record(model: modelID, inputTokens: usage.promptTokens, outputTokens: usage.outputTokens)
        return try Self.parse(json, validIDs: Set(criteria.keys), inputTokens: usage.promptTokens)
    }

    /// Reads `answers.folder`. An ID we didn't offer is treated as no answer.
    public static func parse(_ json: JSONValue, validIDs: Set<String>, inputTokens: Int) throws -> FileDecision {
        guard let answer = json["answers"]?["folder"] else { throw SortError.invalidModelResponse("no answer") }
        var probabilities: [String: Double] = [:]
        if case .object(let probs)? = answer["probabilities"] {
            for (k, v) in probs where validIDs.contains(k) {
                if let n = v.numberValue, n.isFinite { probabilities[k] = min(max(n, 0), 1) }
            }
        }
        let choice = answer["choice"]?.stringValue.flatMap { validIDs.contains($0) ? $0 : nil }
        let rawConfidence = answer["confidence"]?.numberValue ?? choice.flatMap { probabilities[$0] } ?? 0
        let confidence = rawConfidence.isFinite ? min(max(rawConfidence, 0), 1) : 0
        return FileDecision(optionID: choice, probabilities: probabilities, confidence: confidence, inputTokens: inputTokens)
    }

    static func blockType(for mime: String) -> String? {
        if mime.hasPrefix("image/") { return "image" }
        if mime.hasPrefix("audio/") { return "audio" }
        if mime.hasPrefix("video/") { return "video" }
        if mime == "application/pdf" { return "document" }
        return nil
    }

    static func block(_ type: String, mime: String, data: Data) -> JSONValue {
        var b: [String: JSONValue] = ["type": .string(type), "data": .string(data.base64EncodedString()), "mime_type": .string(mime)]
        // Low resolution is plenty to tell what a picture or page is, and costs far fewer tokens.
        if type == "image" || type == "document" { b["resolution"] = "low" }
        return .object(b)
    }
}

/// Checks that a key can use the Decisions API.
public enum GeminiConnection {
    public static func test(apiKey: String, session: URLSession = .shared) async throws {
        let client = GeminiClient(apiKey: apiKey, session: session, maxAttempts: 2)
        let body: JSONValue = [
            "model": .string(GeminiDecisionProvider.model),
            "input": "Sort connection check.",
            "questions": ["ok": ["type": "noul", "instructions": "Is this a short test message?"]],
        ]
        let (json, _) = try await client.decide(body: body)
        guard json["answers"]?["ok"] != nil else { throw SortError.invalidModelResponse("no answer") }
    }
}
