import Foundation

/// Errors with a short user-facing message and a recovery action. Raw details are
/// kept separately for the activity history and never shown in the notch.
public enum SortError: Error, Sendable, Equatable {
    case missingAPIKey
    case invalidAPIKey
    case aiNotEnabled
    case quotaExhausted
    case rateLimited
    case usageLimitReached
    case network
    case modelUnavailable(String)
    case invalidModelResponse(String)
    case contentBlocked(String)
    case unsupportedFile(String)
    case fileTooLarge(String)
    case unreadableFile(String)
    case permissionDenied(String)
    case insufficientStorage
    case conflict(String)
    case pathRejected(String)
    case destinationMissing
    case cancelled
    case modifiedSinceOrganized(String)
    case originalPathOccupied(String)
    case database(String)
    case other(String)

    public var userMessage: String {
        switch self {
        case .missingAPIKey: "Add a Gemini API key to sort with AI."
        case .invalidAPIKey: "Gemini didn't accept your API key."
        case .aiNotEnabled: "Allow Sort to send file contents to Gemini in Settings."
        case .quotaExhausted: "Your Gemini quota is used up for now."
        case .rateLimited: "Gemini is busy. Try again in a minute."
        case .usageLimitReached: "You've reached the usage limit set in Settings."
        case .network: "Sort couldn't reach Gemini. Check your connection."
        case .modelUnavailable: "The selected model isn't available. Pick another in Settings."
        case .invalidModelResponse: "Gemini returned an unexpected answer."
        case .contentBlocked: "Gemini declined to classify some files."
        case .unsupportedFile: "This file type can't be read."
        case .fileTooLarge: "This file is too large to analyze."
        case .unreadableFile: "Sort couldn't read this file."
        case .permissionDenied: "Sort doesn't have permission for this folder."
        case .insufficientStorage: "There isn't enough free space at the destination."
        case .conflict: "A file with this name already exists."
        case .pathRejected: "The proposed location isn't allowed."
        case .destinationMissing: "Choose a destination folder in Settings."
        case .cancelled: "Cancelled."
        case .modifiedSinceOrganized: "This file changed after it was organized."
        case .originalPathOccupied: "Another file is now at the original location."
        case .database: "Sort couldn't save its history."
        case .other: "Something went wrong."
        }
    }

    public enum Recovery: String, Sendable {
        case openAISettings, openPrivacySettings, openDestinationSettings, retry, review, none
    }

    public var recovery: Recovery {
        switch self {
        case .missingAPIKey, .invalidAPIKey, .modelUnavailable, .usageLimitReached: .openAISettings
        case .aiNotEnabled: .openPrivacySettings
        case .destinationMissing, .permissionDenied: .openDestinationSettings
        case .network, .rateLimited, .invalidModelResponse: .retry
        case .conflict, .modifiedSinceOrganized, .originalPathOccupied, .contentBlocked: .review
        default: .none
        }
    }

    /// Technical detail for logs and history (already free of secrets).
    public var detail: String {
        switch self {
        case .modelUnavailable(let s), .invalidModelResponse(let s), .contentBlocked(let s),
             .unsupportedFile(let s), .fileTooLarge(let s), .unreadableFile(let s),
             .permissionDenied(let s), .conflict(let s), .pathRejected(let s),
             .modifiedSinceOrganized(let s), .originalPathOccupied(let s), .database(let s), .other(let s):
            return s
        default:
            return String(describing: self)
        }
    }

    public var isRetryable: Bool {
        switch self {
        case .network, .rateLimited: true
        default: false
        }
    }
}

extension SortError: LocalizedError {
    public var errorDescription: String? { userMessage }
}
