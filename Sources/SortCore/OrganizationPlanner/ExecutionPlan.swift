import Foundation

public enum PlanIssue: Sendable, Hashable, Codable {
    case lowConfidence
    case modelFlagged
    case sensitive
    case contentsUnavailable
    case nameConflict(resolvedName: String)
    case exactDuplicateAtDestination
    case duplicateInBatch(of: String)
    case pathRejected(String)
    case unknownCategory(String)
    case newCategory(String)
    case protectedUnit
    case notWritable
    case alreadyInPlace

    public var message: String {
        switch self {
        case .lowConfidence: "Gemini isn't sure about this one"
        case .modelFlagged: "Gemini suggested checking this file"
        case .sensitive: "Looks like a sensitive document"
        case .contentsUnavailable: "Contents couldn't be read; classified by name only"
        case .nameConflict(let n): "A file with this name exists; will be saved as \(n)"
        case .exactDuplicateAtDestination: "An identical file is already there"
        case .duplicateInBatch: "Identical to another file in this batch"
        case .pathRejected: "The suggested folder wasn't allowed; using the fallback"
        case .unknownCategory(let c): "\(c) isn't one of your categories; using the fallback"
        case .newCategory(let c): "New category: \(c)"
        case .protectedUnit: "Kept together as one item"
        case .notWritable: "Sort can't write here"
        case .alreadyInPlace: "Already in the right place"
        }
    }

    /// Issues that must be looked at by a person before running.
    public var needsReview: Bool {
        switch self {
        case .lowConfidence, .modelFlagged, .sensitive, .contentsUnavailable, .pathRejected, .unknownCategory: true
        default: false
        }
    }
}

public struct PlannedItem: Sendable, Hashable, Identifiable, Codable {
    public enum Status: String, Sendable, Codable {
        case ready, skipped, blocked
    }

    public var id: String
    public var source: URL
    public var kind: DiscoveredItem.Kind
    public var unitKind: LogicalUnitKind?
    public var contentHash: String
    public var size: Int64
    public var proposal: ClassificationProposal
    public var root: URL
    /// Relative folder components under `root` (validated).
    public var folderComponents: [String]
    public var finalName: String
    public var status: Status
    public var included: Bool
    public var issues: [PlanIssue]
    public var conflictResolution: ConflictResolution

    public var destinationFolder: URL {
        folderComponents.reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }
    }

    public var destination: URL { destinationFolder.appendingPathComponent(finalName, isDirectory: kind == .logicalUnit) }

    public var relativeFolder: String { folderComponents.joined(separator: "/") }

    public var requiresReview: Bool { issues.contains(where: \.needsReview) }

    public var isRename: Bool { finalName != source.lastPathComponent }

    public var category: String { proposal.category }
}

public struct ExecutionPlan: Sendable, Codable {
    public var id: UUID
    public var items: [PlannedItem]
    public var transfer: TransferMode
    public var reviewPolicy: ReviewPolicy
    public var skipped: [SkippedReason]

    public struct SkippedReason: Sendable, Codable, Hashable {
        public var path: String
        public var reason: String
    }

    public init(id: UUID = UUID(), items: [PlannedItem], transfer: TransferMode, reviewPolicy: ReviewPolicy, skipped: [SkippedReason]) {
        self.id = id
        self.items = items
        self.transfer = transfer
        self.reviewPolicy = reviewPolicy
        self.skipped = skipped
    }

    public var runnable: [PlannedItem] { items.filter { $0.included && $0.status == .ready } }

    public var needsReview: Bool {
        switch reviewPolicy {
        case .always: true
        case .ambiguousOnly, .automatic: items.contains { $0.included && $0.requiresReview }
        }
    }

    /// Counts by top-level folder for the notch summary, largest first.
    public var summary: [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for item in runnable {
            let top = item.folderComponents.first ?? item.root.lastPathComponent
            counts[top, default: 0] += 1
        }
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map { ($0.key, $0.value) }
    }
}

/// Node of the proposed folder hierarchy, for the review tree.
public struct FolderNode: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public var name: String
    public var path: String
    public var fileCount: Int
    public var children: [FolderNode]
    public var optionalChildren: [FolderNode]? { children.isEmpty ? nil : children }

    public static func tree(for items: [PlannedItem]) -> [FolderNode] {
        final class Box { var name: String; var path: String; var count = 0; var children: [String: Box] = [:]
            init(_ n: String, _ p: String) { name = n; path = p } }
        let root = Box("", "")
        for item in items where item.included && item.status == .ready {
            var node = root
            var path = item.root.lastPathComponent
            let rootKey = item.root.path
            if node.children[rootKey] == nil { node.children[rootKey] = Box(item.root.lastPathComponent, rootKey) }
            node = node.children[rootKey]!
            node.count += 1
            for c in item.folderComponents {
                path += "/" + c
                let key = node.path + "/" + c
                if node.children[key] == nil { node.children[key] = Box(c, key) }
                node = node.children[key]!
                node.count += 1
            }
        }
        func convert(_ b: Box) -> FolderNode {
            FolderNode(name: b.name, path: b.path, fileCount: b.count,
                       children: b.children.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map(convert))
        }
        return root.children.values.sorted { $0.name < $1.name }.map(convert)
    }
}
