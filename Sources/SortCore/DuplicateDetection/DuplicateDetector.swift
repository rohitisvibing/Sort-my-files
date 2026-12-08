import Foundation

public enum DuplicateRelation: String, Sendable, Codable {
    /// Same bytes as another item in the batch.
    case exactDuplicateInBatch
    /// Same bytes as the file already at the destination.
    case exactDuplicateAtDestination
    /// Same name as a file at the destination but different contents.
    case nameConflict
}

public enum ConflictResolution: String, Sendable, Codable, CaseIterable, Identifiable {
    case keepBoth, skip, renameIncoming, review
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .keepBoth: "Keep both"
        case .skip: "Skip"
        case .renameIncoming: "Rename incoming file"
        case .review: "Review manually"
        }
    }
}

public enum DuplicateDetector {
    /// Groups items whose content hashes match. The first item of each group is the "original".
    public static func duplicatesInBatch(_ items: [DiscoveredItem]) -> [String: String] {
        var firstByHash: [String: String] = [:]
        var duplicateOf: [String: String] = [:]
        for item in items where item.kind == .file {
            if let first = firstByHash[item.contentHash] {
                duplicateOf[item.id] = first
            } else {
                firstByHash[item.contentHash] = item.id
            }
        }
        return duplicateOf
    }

    /// Compares an incoming file with whatever already sits at `destination`.
    public static func relation(incomingHash: String, destination: URL) -> DuplicateRelation? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: destination.path, isDirectory: &isDir) else { return nil }
        if isDir.boolValue { return .nameConflict }
        if let existing = try? Hashing.sha256(of: destination), existing == incomingHash {
            return .exactDuplicateAtDestination
        }
        return .nameConflict
    }
}
