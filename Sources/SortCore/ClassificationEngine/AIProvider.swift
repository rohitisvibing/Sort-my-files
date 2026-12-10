import Foundation

/// One folder a file can go to, as offered to the decision model.
public struct DecisionOption: Sendable, Hashable {
    /// Short, stable ID sent to the API ("o1", "o2", …). Never shown to people.
    public var id: String
    /// Relative folder path, e.g. "Finance/Invoices".
    public var path: String
    /// What belongs here. The model decides from this text, not from the name alone.
    public var description: String

    public init(id: String, path: String, description: String) {
        self.id = id
        self.path = path
        self.description = description
    }
}

/// Asks which of the offered folders one file belongs in.
public struct FileDecisionRequest: Sendable {
    /// Trusted instructions: Sort's rules plus the person's own.
    public var instructions: String
    public var options: [DecisionOption]
    /// Untrusted file content, delimited by the provider.
    public var card: FileCard

    public init(instructions: String, options: [DecisionOption], card: FileCard) {
        self.instructions = instructions
        self.options = options
        self.card = card
    }
}

public struct FileDecision: Sendable {
    /// The chosen option's ID, `DecisionOptions.noneID`, or nil when the answer was unusable.
    public var optionID: String?
    /// Option ID → probability, summing to about 1.
    public var probabilities: [String: Double]
    /// Estimated probability that the chosen option is right.
    public var confidence: Double
    public var inputTokens: Int

    public init(optionID: String?, probabilities: [String: Double] = [:], confidence: Double, inputTokens: Int = 0) {
        self.optionID = optionID
        self.probabilities = probabilities
        self.confidence = confidence
        self.inputTokens = inputTokens
    }
}

/// A model that picks a folder for a file. The Gemini Decisions API is the only
/// implementation; it returns calibrated probabilities and never generates text.
public protocol AIProvider: Sendable {
    var modelID: String { get }
    func decide(_ request: FileDecisionRequest) async throws -> FileDecision
}
