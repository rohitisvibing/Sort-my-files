import Foundation

/// A model provider that turns file cards into classification proposals.
/// Gemini is the only implementation today; local models can conform later.
public protocol AIProvider: Sendable {
    var modelID: String { get }
    func classify(_ request: AIClassificationRequest) async throws -> AIClassificationResponse
}

public struct AIClassificationRequest: Sendable {
    /// Trusted instructions (app rules + the user's preferences).
    public var systemInstruction: String
    /// Trusted batch-level context (existing folders, learned rules).
    public var context: String
    /// Untrusted file content, delimited by the provider.
    public var cards: [FileCard]
    /// JSON Schema the response must satisfy.
    public var responseSchema: JSONValue

    public init(systemInstruction: String, context: String, cards: [FileCard], responseSchema: JSONValue) {
        self.systemInstruction = systemInstruction
        self.context = context
        self.cards = cards
        self.responseSchema = responseSchema
    }
}

public struct AIClassificationResponse: Sendable {
    public var proposals: [ClassificationProposal]
    public var inputTokens: Int
    public var outputTokens: Int

    public init(proposals: [ClassificationProposal], inputTokens: Int = 0, outputTokens: Int = 0) {
        self.proposals = proposals
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }
}
