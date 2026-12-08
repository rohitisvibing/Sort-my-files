import Foundation
import UniformTypeIdentifiers

public struct DiscoveryOptions: Sendable {
    public var preserveDroppedFolders: Bool
    public var excludedFolders: [String]
    public var excludedExtensions: [String]
    public var maxItems: Int

    public init(preserveDroppedFolders: Bool = false, excludedFolders: [String] = [],
                excludedExtensions: [String] = [], maxItems: Int = 10_000) {
        self.preserveDroppedFolders = preserveDroppedFolders
        self.excludedFolders = excludedFolders
        self.excludedExtensions = excludedExtensions.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        self.maxItems = maxItems
    }

    public init(profile: ClassificationProfile) {
        self.init(preserveDroppedFolders: profile.preserveDroppedFolders,
                  excludedFolders: profile.privacy.excludedFolders,
                  excludedExtensions: profile.privacy.excludedExtensions)
    }
}

public struct SkippedItem: Error, Sendable, Hashable {
    public var url: URL
    public var reason: String
}

public struct DiscoveryResult: Sendable {
    public var items: [DiscoveredItem]
    public var skipped: [SkippedItem]
}

/// Stage 1: walks dropped URLs, never following symbolic links, and hashes contents.
public struct DiscoveryService: Sendable {
    public init() {}

    static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isRegularFileKey, .contentTypeKey,
        .fileSizeKey, .creationDateKey, .contentModificationDateKey, .isHiddenKey,
    ]

    public func discover(_ urls: [URL], options: DiscoveryOptions,
                         progress: (@Sendable (Int) -> Void)? = nil) async throws -> DiscoveryResult {
        var candidates: [(URL, LogicalUnitKind?, URL)] = []   // (url, unit kind, drop root)
        var skipped: [SkippedItem] = []
        let fm = FileManager.default

        func excluded(_ url: URL) -> Bool {
            let path = url.standardizedFileURL.path
            if options.excludedFolders.contains(where: { !$0.isEmpty && (path == $0 || path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/")) }) {
                return true
            }
            return options.excludedExtensions.contains(url.pathExtension.lowercased())
        }

        for dropped in urls {
            try Task.checkCancellation()
            let url = dropped.standardizedFileURL
            let values = try? url.resourceValues(forKeys: Set(Self.keys))
            if PathGuard.isProtectedLocation(url) {
                skipped.append(SkippedItem(url: url, reason: "System or app data location")); continue
            }
            if values?.isSymbolicLink == true {
                skipped.append(SkippedItem(url: url, reason: "Symbolic links aren't followed")); continue
            }
            if excluded(url) {
                skipped.append(SkippedItem(url: url, reason: "Excluded in Privacy settings")); continue
            }
            guard fm.fileExists(atPath: url.path) else {
                skipped.append(SkippedItem(url: url, reason: "File no longer exists")); continue
            }
            if values?.isDirectory == true {
                if let unit = LogicalUnitDetector.detect(url) {
                    candidates.append((url, unit, url))
                } else if options.preserveDroppedFolders {
                    candidates.append((url, .preservedFolder, url))
                } else {
                    walk(url, root: url, into: &candidates, skipped: &skipped, excluded: excluded, limit: options.maxItems)
                }
            } else {
                candidates.append((url, nil, url.deletingLastPathComponent()))
            }
            if candidates.count >= options.maxItems { break }
        }

        progress?(candidates.count)

        // Hash and describe with bounded concurrency.
        let limit = max(2, ProcessInfo.processInfo.activeProcessorCount)
        var items: [DiscoveredItem] = []
        items.reserveCapacity(candidates.count)
        try await withThrowingTaskGroup(of: Result<DiscoveredItem, SkippedItem>.self) { group in
            var index = 0
            func addNext() {
                guard index < candidates.count else { return }
                let (url, unit, root) = candidates[index]
                index += 1
                group.addTask { Self.describe(url, unit: unit, dropRoot: root) }
            }
            for _ in 0..<min(limit, candidates.count) { addNext() }
            while let result = try await group.next() {
                try Task.checkCancellation()
                switch result {
                case .success(let item): items.append(item)
                case .failure(let skip): skipped.append(skip)
                }
                addNext()
            }
        }
        // Stable order: as dropped, then by path.
        items.sort { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        return DiscoveryResult(items: items, skipped: skipped)
    }

    private func walk(_ dir: URL, root: URL, into candidates: inout [(URL, LogicalUnitKind?, URL)],
                      skipped: inout [SkippedItem], excluded: (URL) -> Bool, limit: Int) {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: Self.keys,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
        while let next = e.nextObject() as? URL {
            if candidates.count >= limit { return }
            let v = try? next.resourceValues(forKeys: Set(Self.keys))
            if v?.isSymbolicLink == true {
                skipped.append(SkippedItem(url: next, reason: "Symbolic links aren't followed"))
                continue
            }
            if excluded(next) {
                if v?.isDirectory == true { e.skipDescendants() }
                skipped.append(SkippedItem(url: next, reason: "Excluded in Privacy settings"))
                continue
            }
            if v?.isDirectory == true {
                if let unit = LogicalUnitDetector.detect(next) {
                    candidates.append((next, unit, root))
                    e.skipDescendants()
                }
                continue
            }
            if v?.isRegularFile == true {
                candidates.append((next, nil, root))
            }
        }
    }

    static func describe(_ url: URL, unit: LogicalUnitKind?, dropRoot: URL) -> Result<DiscoveredItem, SkippedItem> {
        let v = try? url.resourceValues(forKeys: Set(keys))
        let id = "f_" + Hashing.sha256(url.standardizedFileURL.path).prefix(12)
        if let unit {
            let (size, hash) = manifestHash(url)
            let type = (v?.contentType ?? .folder).identifier
            return .success(DiscoveredItem(id: id, url: url, kind: .logicalUnit, unitKind: unit, typeIdentifier: type,
                                           size: size, created: v?.creationDate, modified: v?.contentModificationDate,
                                           contentHash: hash, dropRoot: dropRoot))
        }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            return .failure(SkippedItem(url: url, reason: "Sort can't read this file"))
        }
        let hash: String
        do { hash = try Hashing.sha256(of: url) } catch {
            return .failure(SkippedItem(url: url, reason: "Sort can't read this file"))
        }
        return .success(DiscoveredItem(id: id, url: url, kind: .file, typeIdentifier: (v?.contentType ?? .data).identifier,
                                       size: Int64(v?.fileSize ?? 0), created: v?.creationDate,
                                       modified: v?.contentModificationDate, contentHash: hash, dropRoot: dropRoot))
    }

    /// Hash of a folder's (relative path, size, mtime) listing — cheap, and changes when contents change.
    static func manifestHash(_ dir: URL, limit: Int = 20_000) -> (Int64, String) {
        var total: Int64 = 0
        var lines: [String] = []
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        if let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys, options: []) {
            while let u = e.nextObject() as? URL, lines.count < limit {
                guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
                let size = Int64(v.fileSize ?? 0)
                total += size
                let rel = String(u.path.dropFirst(dir.path.count))
                lines.append("\(rel)|\(size)|\(v.contentModificationDate?.timeIntervalSince1970 ?? 0)")
            }
        }
        lines.sort()
        return (total, Hashing.sha256(lines.joined(separator: "\n")))
    }
}
