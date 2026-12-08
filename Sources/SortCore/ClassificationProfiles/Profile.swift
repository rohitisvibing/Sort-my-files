import Foundation

public enum ClassificationMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case automatic, category, project, fileType, date, custom, combined
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: "Automatic"
        case .category: "By category"
        case .project: "By project"
        case .fileType: "By file type"
        case .date: "By date"
        case .custom: "Custom"
        case .combined: "Combined"
        }
    }

    public var explanation: String {
        switch self {
        case .automatic: "Gemini chooses folders from what the files contain."
        case .category: "Files go into your categories, like Work or Finance."
        case .project: "Related files are grouped by project, whatever their type."
        case .fileType: "Documents, images, videos and so on. No AI needed."
        case .date: "Folders by year, month or financial year. No AI needed."
        case .custom: "Describe your own system in plain words."
        case .combined: "Stack levels, like Category, then Year, then Month."
        }
    }

    /// Whether this mode needs a model call at all.
    public var usesAI: Bool {
        switch self {
        case .fileType, .date: false
        default: true
        }
    }
}

public enum HierarchyLevel: String, Codable, Sendable, CaseIterable, Identifiable {
    case category, subcategory, project, client, documentType, fileType, year, yearMonth, month, financialYear
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .category: "Category"
        case .subcategory: "Subcategory"
        case .project: "Project"
        case .client: "Client"
        case .documentType: "Document type"
        case .fileType: "File type"
        case .year: "Year"
        case .yearMonth: "Year and month"
        case .month: "Month"
        case .financialYear: "Financial year"
        }
    }

    /// Levels Sort fills in itself without asking the model.
    public var isDeterministic: Bool {
        switch self {
        case .fileType, .year, .yearMonth, .month, .financialYear: true
        default: false
        }
    }
}

public enum DateGranularity: String, Codable, Sendable, CaseIterable, Identifiable {
    case year, yearMonth, financialYear, custom
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .year: "Year"
        case .yearMonth: "Year and month"
        case .financialYear: "Financial year"
        case .custom: "Custom"
        }
    }
}

public enum DateSource: String, Codable, Sendable, CaseIterable, Identifiable {
    case content, created, modified
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .content: "Date in the file, then created"
        case .created: "Date created"
        case .modified: "Date modified"
        }
    }
}

public struct CategoryNode: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var description: String
    public var children: [CategoryNode]
    /// Optional override destination for this category (bookmark of a local folder).
    public var destinationBookmark: Data?
    public var destinationDisplayPath: String?

    public init(id: UUID = UUID(), name: String, description: String = "", children: [CategoryNode] = [],
                destinationBookmark: Data? = nil, destinationDisplayPath: String? = nil) {
        self.id = id
        self.name = name
        self.description = description
        self.children = children
        self.destinationBookmark = destinationBookmark
        self.destinationDisplayPath = destinationDisplayPath
    }

    /// `nil` children make OutlineGroup render leaves without a disclosure arrow.
    public var optionalChildren: [CategoryNode]? { children.isEmpty ? nil : children }
}

public enum ReviewPolicy: String, Codable, Sendable, CaseIterable, Identifiable {
    case always, ambiguousOnly, automatic
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .always: "Always review"
        case .ambiguousOnly: "Review uncertain files only"
        case .automatic: "Organize automatically"
        }
    }
}

public enum RenameStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case original, descriptive, dateDescription, projectDescription, custom
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .original: "Keep original names"
        case .descriptive: "Descriptive name"
        case .dateDescription: "Date + description"
        case .projectDescription: "Project + description"
        case .custom: "Custom"
        }
    }
}

public enum TransferMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case move, copy
    public var id: String { rawValue }
    public var title: String { self == .move ? "Move" : "Copy" }
}

public enum DestinationKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case localFolder, inPlace, askEachTime
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .localFolder: "A folder I choose"
        case .inPlace: "Where the files already are"
        case .askEachTime: "Ask every time"
        }
    }
}

public struct DestinationSettings: Codable, Sendable, Hashable {
    public var kind: DestinationKind
    public var rootBookmark: Data?
    public var rootDisplayPath: String?
    public var transfer: TransferMode
    public var retainLocalCopiesAfterUpload: Bool

    public init(kind: DestinationKind = .localFolder, rootBookmark: Data? = nil, rootDisplayPath: String? = nil,
                transfer: TransferMode = .move, retainLocalCopiesAfterUpload: Bool = true) {
        self.kind = kind
        self.rootBookmark = rootBookmark
        self.rootDisplayPath = rootDisplayPath
        self.transfer = transfer
        self.retainLocalCopiesAfterUpload = retainLocalCopiesAfterUpload
    }
}

public struct PrivacyPolicy: Codable, Sendable, Hashable {
    /// Explicit consent to send file contents (text excerpts, thumbnails) to Gemini.
    public var sendContents: Bool
    /// Allow uploading whole files through the Gemini Files API for deeper analysis.
    public var allowFileUploads: Bool
    /// Only names, types, sizes and dates are sent.
    public var metadataOnly: Bool
    public var excludedFolders: [String]
    /// Lower-cased extensions, without dot.
    public var excludedExtensions: [String]
    /// Files that look sensitive (IDs, tax, medical, banking) always go to review.
    public var reviewSensitiveFiles: Bool

    public init(sendContents: Bool = false, allowFileUploads: Bool = false, metadataOnly: Bool = false,
                excludedFolders: [String] = [], excludedExtensions: [String] = [], reviewSensitiveFiles: Bool = true) {
        self.sendContents = sendContents
        self.allowFileUploads = allowFileUploads
        self.metadataOnly = metadataOnly
        self.excludedFolders = excludedFolders
        self.excludedExtensions = excludedExtensions
        self.reviewSensitiveFiles = reviewSensitiveFiles
    }
}

public struct ClassificationProfile: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var mode: ClassificationMode
    public var hierarchy: [HierarchyLevel]
    public var dateGranularity: DateGranularity
    public var dateSource: DateSource
    public var financialYearStartMonth: Int
    /// e.g. "yyyy/MM MMMM" — DateFormatter pattern, "/" separates levels.
    public var customDatePattern: String
    public var instructions: String
    public var categories: [CategoryNode]
    public var restrictToCategories: Bool
    public var fallbackCategory: String
    public var renameStyle: RenameStyle
    public var customNamePattern: String
    public var reviewPolicy: ReviewPolicy
    public var confidenceThreshold: Double
    public var preserveDroppedFolders: Bool
    public var destination: DestinationSettings
    public var privacy: PrivacyPolicy

    public init(id: UUID = UUID(), name: String, mode: ClassificationMode = .category,
                hierarchy: [HierarchyLevel] = [.category, .subcategory],
                dateGranularity: DateGranularity = .yearMonth, dateSource: DateSource = .content,
                financialYearStartMonth: Int = 4, customDatePattern: String = "yyyy/MM",
                instructions: String = "", categories: [CategoryNode] = ClassificationProfile.suggestedCategories,
                restrictToCategories: Bool = false, fallbackCategory: String = "Unsorted",
                renameStyle: RenameStyle = .original, customNamePattern: String = "{date} {description}",
                reviewPolicy: ReviewPolicy = .always, confidenceThreshold: Double = 0.7,
                preserveDroppedFolders: Bool = true,
                destination: DestinationSettings = DestinationSettings(), privacy: PrivacyPolicy = PrivacyPolicy()) {
        self.id = id
        self.name = name
        self.mode = mode
        self.hierarchy = hierarchy
        self.dateGranularity = dateGranularity
        self.dateSource = dateSource
        self.financialYearStartMonth = financialYearStartMonth
        self.customDatePattern = customDatePattern
        self.instructions = instructions
        self.categories = categories
        self.restrictToCategories = restrictToCategories
        self.fallbackCategory = fallbackCategory
        self.renameStyle = renameStyle
        self.customNamePattern = customNamePattern
        self.reviewPolicy = reviewPolicy
        self.confidenceThreshold = confidenceThreshold
        self.preserveDroppedFolders = preserveDroppedFolders
        self.destination = destination
        self.privacy = privacy
    }

    public static let suggestedCategories: [CategoryNode] = [
        CategoryNode(name: "Work", description: "Jobs, clients, meetings, contracts",
                     children: [CategoryNode(name: "Documents"), CategoryNode(name: "Projects")]),
        CategoryNode(name: "Personal", description: "Identity, home and family",
                     children: [CategoryNode(name: "Identity"), CategoryNode(name: "Home")]),
        CategoryNode(name: "Finance", description: "Invoices, receipts, statements, taxes",
                     children: [CategoryNode(name: "Invoices"), CategoryNode(name: "Receipts"), CategoryNode(name: "Taxes")]),
        CategoryNode(name: "Health", description: "Medical records, insurance, fitness"),
        CategoryNode(name: "Education", description: "Courses, certificates, study notes"),
        CategoryNode(name: "Travel", description: "Tickets, bookings, itineraries"),
        CategoryNode(name: "Projects", description: "Side projects and their assets"),
        CategoryNode(name: "Media", description: "Photos, videos, music and recordings"),
    ]

    /// Every category path ("Finance", "Finance/Invoices", …) the user has defined.
    public var categoryPaths: [String] {
        func walk(_ nodes: [CategoryNode], prefix: String) -> [String] {
            nodes.flatMap { node -> [String] in
                let path = prefix.isEmpty ? node.name : "\(prefix)/\(node.name)"
                return [path] + walk(node.children, prefix: path)
            }
        }
        return walk(categories, prefix: "")
    }

    public var topLevelCategoryNames: [String] { categories.map(\.name) }

    /// Changes whenever anything that influences classification changes; part of the cache key.
    public var fingerprint: String {
        struct F: Encodable {
            let mode: ClassificationMode, hierarchy: [HierarchyLevel], dateGranularity: DateGranularity
            let dateSource: DateSource, fy: Int, pattern: String, instructions: String, categories: [String]
            let descriptions: [String], restrict: Bool, fallback: String, rename: RenameStyle, namePattern: String
            let metadataOnly: Bool, sendContents: Bool
        }
        func descs(_ n: [CategoryNode]) -> [String] { n.flatMap { ["\($0.name):\($0.description)"] + descs($0.children) } }
        let f = F(mode: mode, hierarchy: hierarchy, dateGranularity: dateGranularity, dateSource: dateSource,
                  fy: financialYearStartMonth, pattern: customDatePattern, instructions: instructions,
                  categories: categoryPaths, descriptions: descs(categories), restrict: restrictToCategories,
                  fallback: fallbackCategory, rename: renameStyle, namePattern: customNamePattern,
                  metadataOnly: privacy.metadataOnly, sendContents: privacy.sendContents)
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        return Hashing.sha256((try? enc.encode(f)) ?? Data())
    }
}
