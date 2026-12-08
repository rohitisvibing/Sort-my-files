import Foundation

/// A unit of work discovered from a drop: either a single file, or a folder kept
/// together as one logical entity (repository, bundle, website, design project…).
public struct DiscoveredItem: Sendable, Hashable, Codable, Identifiable {
    public enum Kind: String, Sendable, Codable {
        case file
        case logicalUnit
    }

    public var id: String
    public var url: URL
    public var kind: Kind
    public var unitKind: LogicalUnitKind?
    public var typeIdentifier: String
    public var size: Int64
    public var created: Date?
    public var modified: Date?
    /// SHA-256 hex of the file contents; for logical units a hash of the sorted
    /// (relative path, size, mtime) manifest.
    public var contentHash: String
    /// The URL the user actually dropped that contains this item.
    public var dropRoot: URL

    public init(id: String, url: URL, kind: Kind, unitKind: LogicalUnitKind? = nil,
                typeIdentifier: String, size: Int64, created: Date?, modified: Date?,
                contentHash: String, dropRoot: URL) {
        self.id = id
        self.url = url
        self.kind = kind
        self.unitKind = unitKind
        self.typeIdentifier = typeIdentifier
        self.size = size
        self.created = created
        self.modified = modified
        self.contentHash = contentHash
        self.dropRoot = dropRoot
    }

    public var name: String { url.lastPathComponent }
    public var isProtectedUnit: Bool { kind == .logicalUnit }
}

public enum LogicalUnitKind: String, Sendable, Codable, CaseIterable {
    case gitRepository
    case softwareProject
    case package          // .app, .bundle, .framework, .photoslibrary, …
    case website
    case designProject
    case preservedFolder  // user chose to keep dropped folders whole

    public var displayName: String {
        switch self {
        case .gitRepository: "Git repository"
        case .softwareProject: "Software project"
        case .package: "Package"
        case .website: "Website"
        case .designProject: "Design project"
        case .preservedFolder: "Folder"
        }
    }
}

/// Compact, local summary of a file handed to the classifier.
public struct FileCard: Sendable, Codable, Hashable {
    public enum Attachment: Sendable, Codable, Hashable {
        /// Small inline payload (e.g. downscaled JPEG thumbnail).
        case inline(mimeType: String, data: Data)
        /// The whole file should be uploaded through the provider's file API.
        case uploadFile(url: URL, mimeType: String)
    }

    public var itemID: String
    public var fileName: String
    public var typeIdentifier: String
    public var typeDescription: String
    public var size: Int64
    public var created: Date?
    public var modified: Date?
    public var contentDate: Date?
    public var textExcerpt: String?
    public var metadata: [String: String]
    public var attachments: [Attachment]
    /// True when nothing about the contents could be read (encrypted, corrupt, unsupported).
    public var metadataOnly: Bool
    public var unitKind: LogicalUnitKind?

    public init(itemID: String, fileName: String, typeIdentifier: String, typeDescription: String,
                size: Int64, created: Date?, modified: Date?, contentDate: Date? = nil,
                textExcerpt: String? = nil, metadata: [String: String] = [:],
                attachments: [Attachment] = [], metadataOnly: Bool = false,
                unitKind: LogicalUnitKind? = nil) {
        self.itemID = itemID
        self.fileName = fileName
        self.typeIdentifier = typeIdentifier
        self.typeDescription = typeDescription
        self.size = size
        self.created = created
        self.modified = modified
        self.contentDate = contentDate
        self.textExcerpt = textExcerpt
        self.metadata = metadata
        self.attachments = attachments
        self.metadataOnly = metadataOnly
        self.unitKind = unitKind
    }

    /// Best date to organize by: date found in content, else creation, else modification.
    public var effectiveDate: Date? { contentDate ?? created ?? modified }
}

/// The model's proposal for a single file. Untrusted until validated by the planner.
public struct ClassificationProposal: Sendable, Codable, Hashable {
    public var fileID: String
    public var originalName: String
    public var suggestedName: String?
    public var description: String
    public var category: String
    public var subcategory: String?
    public var destinationPath: String
    public var tags: [String]
    public var relatedFileIDs: [String]
    public var confidence: Double
    public var reasoningSummary: String
    public var requiresReview: Bool

    enum CodingKeys: String, CodingKey {
        case fileID = "file_id"
        case originalName = "original_name"
        case suggestedName = "suggested_name"
        case description
        case category
        case subcategory
        case destinationPath = "destination_path"
        case tags
        case relatedFileIDs = "related_file_ids"
        case confidence
        case reasoningSummary = "reasoning_summary"
        case requiresReview = "requires_review"
    }

    public init(fileID: String, originalName: String, suggestedName: String? = nil, description: String,
                category: String, subcategory: String? = nil, destinationPath: String, tags: [String] = [],
                relatedFileIDs: [String] = [], confidence: Double, reasoningSummary: String,
                requiresReview: Bool = false) {
        self.fileID = fileID
        self.originalName = originalName
        self.suggestedName = suggestedName
        self.description = description
        self.category = category
        self.subcategory = subcategory
        self.destinationPath = destinationPath
        self.tags = tags
        self.relatedFileIDs = relatedFileIDs
        self.confidence = confidence
        self.reasoningSummary = reasoningSummary
        self.requiresReview = requiresReview
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fileID = try c.decode(String.self, forKey: .fileID)
        originalName = try c.decodeIfPresent(String.self, forKey: .originalName) ?? ""
        suggestedName = try c.decodeIfPresent(String.self, forKey: .suggestedName)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        category = try c.decode(String.self, forKey: .category)
        subcategory = try c.decodeIfPresent(String.self, forKey: .subcategory)
        destinationPath = try c.decode(String.self, forKey: .destinationPath)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        relatedFileIDs = try c.decodeIfPresent([String].self, forKey: .relatedFileIDs) ?? []
        confidence = try c.decodeIfPresent(Double.self, forKey: .confidence) ?? 0
        reasoningSummary = try c.decodeIfPresent(String.self, forKey: .reasoningSummary) ?? ""
        requiresReview = try c.decodeIfPresent(Bool.self, forKey: .requiresReview) ?? false
    }
}

public enum DropTarget: String, Sendable, Codable {
    case smartSort
    case googleDrive
    case chooseFolder
}
