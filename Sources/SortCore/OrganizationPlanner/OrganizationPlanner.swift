import Foundation

/// Where files should land for one job.
public struct DestinationResolution: Sendable {
    /// nil = sort in place (each item's drop root).
    public var root: URL?
    /// Top-level category name (lower-cased) → override root.
    public var categoryRoots: [String: URL]

    public init(root: URL?, categoryRoots: [String: URL] = [:]) {
        self.root = root
        self.categoryRoots = categoryRoots
    }

    public static func from(profile: ClassificationProfile, chosenFolder: URL?) throws -> DestinationResolution {
        var overrides: [String: URL] = [:]
        for node in profile.categories {
            if let data = node.destinationBookmark, let r = Bookmarks.resolve(data) {
                overrides[node.name.lowercased()] = r.url
            }
        }
        if let chosenFolder { return DestinationResolution(root: chosenFolder, categoryRoots: overrides) }
        switch profile.destination.kind {
        case .inPlace:
            return DestinationResolution(root: nil, categoryRoots: overrides)
        case .localFolder:
            guard let data = profile.destination.rootBookmark, let r = Bookmarks.resolve(data) else {
                throw SortError.destinationMissing
            }
            return DestinationResolution(root: r.url, categoryRoots: overrides)
        case .askEachTime:
            throw SortError.destinationMissing
        }
    }
}

/// Stage 4/5: turns untrusted proposals into a validated, reversible plan.
/// Pure decisions plus read-only filesystem checks; never modifies anything.
public struct OrganizationPlanner: Sendable {
    public init() {}

    public func plan(items: [DiscoveredItem], cards: [String: FileCard], proposals: [String: ClassificationProposal],
                     profile: ClassificationProfile, destination: DestinationResolution,
                     existingFolders: [String] = [], skipped: [SkippedItem] = []) -> ExecutionPlan {
        let batchDuplicates = DuplicateDetector.duplicatesInBatch(items)
        var claimed = Set<String>()
        var planned: [PlannedItem] = []

        for item in items {
            let proposal = proposals[item.id] ?? ClassificationProposal(
                fileID: item.id, originalName: item.name, description: "", category: profile.fallbackCategory,
                destinationPath: profile.fallbackCategory, confidence: 0, reasoningSummary: "Not classified", requiresReview: true)
            var p = plannedItem(item: item, card: cards[item.id], proposal: proposal, profile: profile,
                                destination: destination, existingFolders: existingFolders, claimed: &claimed)
            if let original = batchDuplicates[item.id] {
                p.issues.append(.duplicateInBatch(of: original))
                p.included = false
                p.conflictResolution = .skip
                p.status = .skipped
                claimed.remove(p.destination.standardizedFileURL.path)
            }
            planned.append(p)
        }
        let skippedReasons = skipped.map { ExecutionPlan.SkippedReason(path: $0.url.path, reason: $0.reason) }
        return ExecutionPlan(items: planned, transfer: profile.destination.transfer, reviewPolicy: profile.reviewPolicy,
                             skipped: skippedReasons)
    }

    /// Re-validates one item after the person edits its folder or name in review.
    public func revise(_ item: PlannedItem, relativeFolder: String?, category: String?, name: String?,
                       in plan: ExecutionPlan, profile: ClassificationProfile) -> PlannedItem {
        var proposal = item.proposal
        if let category { proposal.category = category }
        if let relativeFolder { proposal.destinationPath = relativeFolder }
        if let name { proposal.suggestedName = (name as NSString).deletingPathExtension }
        var claimed = Set(plan.items.filter { $0.id != item.id && $0.included }.map { $0.destination.standardizedFileURL.path })
        let fakeItem = DiscoveredItem(id: item.id, url: item.source, kind: item.kind, unitKind: item.unitKind,
                                      typeIdentifier: item.proposal.description, size: item.size, created: nil,
                                      modified: nil, contentHash: item.contentHash, dropRoot: item.root)
        var revised = plannedItem(item: fakeItem, card: nil, proposal: proposal, profile: profile,
                                  destination: DestinationResolution(root: item.root), existingFolders: [],
                                  claimed: &claimed, userEdited: true)
        revised.included = item.included
        return revised
    }

    func plannedItem(item: DiscoveredItem, card: FileCard?, proposal: ClassificationProposal, profile: ClassificationProfile,
                     destination: DestinationResolution, existingFolders: [String], claimed: inout Set<String>,
                     userEdited: Bool = false) -> PlannedItem {
        var issues: [PlanIssue] = []
        var proposal = proposal

        // 1. Parse and sanitize the proposed folder path.
        var components: [String]
        do {
            components = try PathGuard.relativeComponents(proposal.destinationPath)
        } catch {
            issues.append(.pathRejected(proposal.destinationPath))
            components = [profile.fallbackCategory]
        }
        if components.isEmpty { components = [PathGuard.sanitizeComponent(proposal.category) ?? profile.fallbackCategory] }

        // 2. Hold the model to the person's categories.
        let usesCategories = profile.mode == .category || profile.mode == .combined && profile.hierarchy.first == .category
        if usesCategories && !profile.categories.isEmpty && !userEdited {
            let names = profile.topLevelCategoryNames
            if let match = names.first(where: { $0.caseInsensitiveCompare(components[0]) == .orderedSame }) {
                components[0] = match
                // Reuse configured subcategory spelling.
                if components.count > 1, let node = profile.categories.first(where: { $0.name == match }),
                   let sub = node.children.first(where: { $0.name.caseInsensitiveCompare(components[1]) == .orderedSame }) {
                    components[1] = sub.name
                }
            } else if components[0].caseInsensitiveCompare(profile.fallbackCategory) != .orderedSame,
                      !existingFolders.contains(where: { $0.caseInsensitiveCompare(components[0]) == .orderedSame }) {
                if profile.restrictToCategories {
                    issues.append(.unknownCategory(components[0]))
                    components = [profile.fallbackCategory]
                } else {
                    issues.append(.newCategory(components[0]))
                }
            }
        }
        // Reuse existing folder spelling ("finance" → "Finance").
        if let existing = existingFolders.first(where: { $0.caseInsensitiveCompare(components[0]) == .orderedSame }) {
            components[0] = existing
        }
        proposal.category = components[0]

        // 3. Choose the root.
        let root = destination.categoryRoots[components[0].lowercased()] ?? destination.root ?? item.dropRoot

        // 4. Name. Logical units (repos, bundles) and their contents are never renamed.
        // Sort never invents names; a name the person typed in review is kept.
        var name = item.name
        if item.kind == .file, proposal.suggestedName != nil, userEdited || profile.renameStyle != .original {
            name = PathGuard.fileName(suggested: proposal.suggestedName, original: item.name)
        }
        if item.kind == .logicalUnit { issues.append(.protectedUnit) }

        // 5. Review signals.
        if !userEdited {
            if proposal.requiresReview { issues.append(.modelFlagged) }
            if proposal.confidence < profile.confidenceThreshold && profile.mode.usesAI { issues.append(.lowConfidence) }
            if card?.metadata["sensitive"] == "true" && profile.privacy.reviewSensitiveFiles { issues.append(.sensitive) }
            if card?.metadataOnly == true && profile.mode.usesAI { issues.append(.contentsUnavailable) }
        }

        var planned = PlannedItem(id: item.id, source: item.url, kind: item.kind, unitKind: item.unitKind,
                                  contentHash: item.contentHash, size: item.size, proposal: proposal, root: root,
                                  folderComponents: components, finalName: name, status: .ready, included: true,
                                  issues: issues, conflictResolution: .keepBoth)

        // 6. Containment: proves the folder stays under the root, even through symlinks.
        do {
            _ = try PathGuard.resolve(components, under: root)
        } catch {
            planned.issues.append(.pathRejected(components.joined(separator: "/")))
            planned.folderComponents = [profile.fallbackCategory]
        }
        if PathGuard.isProtectedLocation(planned.destinationFolder) {
            planned.status = .blocked
            planned.included = false
            planned.issues.append(.notWritable)
            return planned
        }

        // 7. Already there? Moving a folder into itself?
        let src = item.url.standardizedFileURL.path
        if planned.destination.standardizedFileURL.path == src {
            planned.status = .skipped
            planned.included = false
            planned.issues.append(.alreadyInPlace)
            return planned
        }
        if planned.destinationFolder.standardizedFileURL.path.hasPrefix(src + "/") {
            planned.folderComponents = []
            planned.root = item.url.deletingLastPathComponent()
            planned.status = .skipped
            planned.included = false
            planned.issues.append(.alreadyInPlace)
            return planned
        }

        // 8. Conflicts on disk and within this batch.
        if let relation = DuplicateDetector.relation(incomingHash: item.contentHash, destination: planned.destination),
           relation == .exactDuplicateAtDestination, item.kind == .file {
            planned.issues.append(.exactDuplicateAtDestination)
            planned.conflictResolution = .skip
            planned.status = .skipped
            planned.included = false
            return planned
        }
        let unique = Self.uniqueName(planned.finalName, in: planned.destinationFolder, claimed: claimed)
        if unique != planned.finalName {
            planned.issues.append(.nameConflict(resolvedName: unique))
            planned.finalName = unique
        }
        claimed.insert(planned.destination.standardizedFileURL.path)

        // 9. Permissions (nearest existing ancestor must be writable; source parent for moves).
        if !Self.canWrite(into: planned.destinationFolder) {
            planned.status = .blocked
            planned.included = false
            planned.issues.append(.notWritable)
        }
        if profile.destination.transfer == .move,
           !FileManager.default.isWritableFile(atPath: item.url.deletingLastPathComponent().path) {
            planned.status = .blocked
            planned.included = false
            planned.issues.append(.notWritable)
        }
        return planned
    }

    /// "Report.pdf" → "Report 2.pdf" until free on disk and not claimed by another item.
    public static func uniqueName(_ name: String, in folder: URL, claimed: Set<String>) -> String {
        let fm = FileManager.default
        func taken(_ n: String) -> Bool {
            let path = folder.appendingPathComponent(n).standardizedFileURL.path
            return fm.fileExists(atPath: path) || claimed.contains(path)
        }
        guard taken(name) else { return name }
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        for i in 2...10_000 {
            let candidate = ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)"
            if !taken(candidate) { return candidate }
        }
        return "\(base) \(UUID().uuidString.prefix(8))" + (ext.isEmpty ? "" : ".\(ext)")
    }

    static func canWrite(into folder: URL) -> Bool {
        var probe = folder
        let fm = FileManager.default
        while !fm.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { return false }
            probe = parent
        }
        return fm.isWritableFile(atPath: probe.path)
    }

    /// Checks free space per destination volume for data that will be written.
    public static func checkSpace(_ plan: ExecutionPlan) throws {
        var needed: [String: Int64] = [:]
        var roots: [String: URL] = [:]
        for item in plan.runnable {
            let srcVol = try? item.source.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
            var probe = item.destinationFolder
            while !FileManager.default.fileExists(atPath: probe.path) { probe.deleteLastPathComponent() }
            let dstVol = try? probe.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
            let sameVolume = srcVol != nil && srcVol == dstVol
            if plan.transfer == .copy || !sameVolume {
                needed[probe.path, default: 0] += item.size
                roots[probe.path] = probe
            }
        }
        for (key, bytes) in needed {
            guard let url = roots[key],
                  let free = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                    .volumeAvailableCapacityForImportantUsage else { continue }
            if bytes + 50 << 20 > free { throw SortError.insufficientStorage }
        }
    }

    /// Existing folder names under the destination (2 levels), to encourage reuse.
    public static func existingFolders(under root: URL?, depth: Int = 2) -> [String] {
        guard let root else { return [] }
        var out: [String] = []
        func walk(_ url: URL, prefix: String, level: Int) {
            guard level <= depth, out.count < 300,
                  let children = try? FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: [.skipsHiddenFiles]) else { return }
            for c in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let v = try? c.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                guard v?.isDirectory == true, v?.isPackage != true, LogicalUnitDetector.detect(c) == nil else { continue }
                let rel = prefix.isEmpty ? c.lastPathComponent : prefix + "/" + c.lastPathComponent
                out.append(rel)
                walk(c, prefix: rel, level: level + 1)
            }
        }
        walk(root, prefix: "", level: 1)
        return out
    }
}
