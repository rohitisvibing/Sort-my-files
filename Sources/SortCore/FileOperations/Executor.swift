import Foundation

public struct ExecutionResult: Sendable {
    public var batchID: String
    public var succeeded: [String]          // item IDs
    public var failed: [String: SortError]  // item ID → error
    public var destinations: [URL]

    public var summary: String {
        let n = succeeded.count
        return n == 1 ? "1 file organized" : "\(n) files organized"
    }
}

/// Stage 6: applies a validated plan. Each operation is logged as pending before it
/// runs and completed after verification, so a crash can always be reconciled.
public struct Executor: Sendable {
    let ledger: ActivityLedger

    public init(ledger: ActivityLedger) {
        self.ledger = ledger
    }

    public func execute(_ plan: ExecutionPlan, jobID: String?, summary: String,
                        progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> ExecutionResult {
        let items = plan.runnable
        let destinationLabel = Set(items.map { $0.root.path }).sorted().joined(separator: ", ")
        let batchID = try ledger.beginBatch(jobID: jobID, summary: summary, destination: destinationLabel, mode: plan.transfer)
        var result = ExecutionResult(batchID: batchID, succeeded: [], failed: [:], destinations: [])
        var seq = 0

        for (index, item) in items.enumerated() {
            if Task.isCancelled { break }
            do {
                // Folders, one level at a time, recording only the ones we create.
                var folder = item.root
                for component in item.folderComponents {
                    folder.appendPathComponent(component, isDirectory: true)
                    guard folder.isContained(in: item.root) else { throw SortError.pathRejected(folder.path) }
                    if !FileManager.default.fileExists(atPath: folder.path) {
                        seq += 1
                        let op = try ledger.begin(batchID: batchID, seq: seq, kind: .mkdir, source: nil, destination: folder,
                                                  originalName: nil, newName: nil, category: nil, contentHash: nil)
                        if try SafeFS.makeDirectory(folder) {
                            try ledger.complete(op, size: nil, mtime: nil)
                        } else {
                            try ledger.markUndone(op) // existed already: not ours to remove later
                        }
                    }
                }

                // Re-check immediately before acting: nothing may have appeared since planning.
                var destination = item.destination
                if FileManager.default.fileExists(atPath: destination.path) {
                    let name = OrganizationPlanner.uniqueName(item.finalName, in: item.destinationFolder, claimed: [])
                    destination = item.destinationFolder.appendingPathComponent(name)
                }
                guard FileManager.default.fileExists(atPath: item.source.path) else {
                    throw SortError.unreadableFile("source no longer exists")
                }

                seq += 1
                let kind: LedgerOperation.Kind = plan.transfer == .copy ? .copy : .move
                let op = try ledger.begin(batchID: batchID, seq: seq, kind: kind, source: item.source, destination: destination,
                                          originalName: item.source.lastPathComponent, newName: destination.lastPathComponent,
                                          category: item.relativeFolder, contentHash: item.contentHash)
                do {
                    var trashPath: String?
                    switch kind {
                    case .copy:
                        try SafeFS.copy(item.source, to: destination)
                        try SafeFS.verifyCopy(src: item.source, dst: destination, expectedHash: item.kind == .file ? item.contentHash : nil,
                                              isDirectory: item.kind == .logicalUnit)
                    default:
                        if case .copiedAndTrashed(let t) = try SafeFS.move(item.source, to: destination,
                                                                           expectedHash: item.kind == .file ? item.contentHash : nil,
                                                                           isDirectory: item.kind == .logicalUnit) {
                            trashPath = t
                        }
                    }
                    let attrs = SafeFS.attributes(destination)
                    try ledger.complete(op, size: attrs?.size, mtime: attrs?.mtime, trashPath: trashPath)
                    result.succeeded.append(item.id)
                    result.destinations.append(destination)
                } catch let e as SortError {
                    try? ledger.fail(op, error: e.detail)
                    throw e
                } catch {
                    try? ledger.fail(op, error: error.localizedDescription)
                    throw error
                }
            } catch let e as SortError {
                result.failed[item.id] = e
                Log.files.error("Item failed: \(e.detail, privacy: .private)")
            } catch {
                result.failed[item.id] = .other(error.localizedDescription)
            }
            progress?(index + 1, items.count)
        }

        try ledger.finishBatch(batchID, state: result.failed.isEmpty ? .completed : .partiallyFailed, summary: result.summary)
        return result
    }
}

public struct UndoOutcome: Sendable {
    public var restored: Int
    public var problems: [(operationID: Int64, error: SortError)]
}

/// Reverses logged operations safely. Never deletes: copies go to the Trash, and a
/// file that changed after it was organized is left alone unless the person insists.
public struct Undoer: Sendable {
    let ledger: ActivityLedger

    public init(ledger: ActivityLedger) {
        self.ledger = ledger
    }

    public struct Options: Sendable {
        public var allowModified: Bool
        public var restoreWithSuffixIfOccupied: Bool
        public init(allowModified: Bool = false, restoreWithSuffixIfOccupied: Bool = false) {
            self.allowModified = allowModified
            self.restoreWithSuffixIfOccupied = restoreWithSuffixIfOccupied
        }
    }

    public func undoBatch(_ batchID: String, options: Options = Options()) throws -> UndoOutcome {
        let ops = try ledger.operations(batchID: batchID).filter { $0.state == .done }
        var outcome = UndoOutcome(restored: 0, problems: [])
        for op in ops.reversed() {
            do {
                if try undo(op, options: options) { outcome.restored += 1 }
            } catch let e as SortError {
                outcome.problems.append((op.id, e))
                try? ledger.setError(op.id, error: "Undo: " + e.userMessage)
            }
        }
        try ledger.refreshBatchState(batchID)
        return outcome
    }

    public func undoOperation(_ op: LedgerOperation, options: Options = Options()) throws {
        _ = try undo(op, options: options)
        try ledger.refreshBatchState(op.batchID)
    }

    /// Returns true when a file/folder was restored (false for directory cleanup).
    @discardableResult
    func undo(_ op: LedgerOperation, options: Options) throws -> Bool {
        let fm = FileManager.default
        switch op.kind {
        case .mkdir:
            // Only if we made it and it's empty now.
            if SafeFS.removeDirectoryIfEmpty(op.destination) || !fm.fileExists(atPath: op.destination.path) {
                try ledger.markUndone(op.id)
            }
            return false

        case .move, .copy:
            guard fm.fileExists(atPath: op.destination.path) else {
                throw SortError.unreadableFile("\(op.destination.lastPathComponent) is no longer where Sort put it")
            }
            if !options.allowModified, isModified(op) {
                throw SortError.modifiedSinceOrganized(op.destination.lastPathComponent)
            }
            if op.kind == .copy {
                try fm.trashItem(at: op.destination, resultingItemURL: nil)
                try ledger.markUndone(op.id)
                return true
            }
            guard var original = op.source else { throw SortError.other("missing original path") }
            if fm.fileExists(atPath: original.path) {
                guard options.restoreWithSuffixIfOccupied else {
                    throw SortError.originalPathOccupied(original.lastPathComponent)
                }
                let name = OrganizationPlanner.uniqueName(original.lastPathComponent,
                                                          in: original.deletingLastPathComponent(), claimed: [])
                original = original.deletingLastPathComponent().appendingPathComponent(name)
            }
            try fm.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
            let isDir = (try? op.destination.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            _ = try SafeFS.move(op.destination, to: original, expectedHash: isDir ? nil : op.contentHash, isDirectory: isDir == true)
            try ledger.markUndone(op.id)
            return true
        }
    }

    func isModified(_ op: LedgerOperation) -> Bool {
        guard let now = SafeFS.attributes(op.destination) else { return true }
        let isDir = (try? op.destination.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        if let size = op.destinationSize, size != now.size { return true }
        if isDir == true { return false }
        if let mtime = op.destinationMTime, abs(mtime - now.mtime) > 1 {
            // Touched; compare contents to be sure.
            if let hash = op.contentHash, let current = try? Hashing.sha256(of: op.destination) { return hash != current }
            return true
        }
        return false
    }
}

/// Reconciles operations left `pending` by a crash or forced quit.
public struct Recovery: Sendable {
    let ledger: ActivityLedger

    public init(ledger: ActivityLedger) {
        self.ledger = ledger
    }

    @discardableResult
    public func reconcile() throws -> Int {
        let fm = FileManager.default
        var fixed = 0
        for op in try ledger.pendingOperations() {
            let dstExists = fm.fileExists(atPath: op.destination.path)
            let srcExists = op.source.map { fm.fileExists(atPath: $0.path) } ?? false
            switch op.kind {
            case .mkdir:
                if dstExists { try ledger.complete(op.id, size: nil, mtime: nil) } else { try ledger.fail(op.id, error: "interrupted") }
            case .move:
                if dstExists && !srcExists {
                    let a = SafeFS.attributes(op.destination)
                    try ledger.complete(op.id, size: a?.size, mtime: a?.mtime)
                } else if dstExists && srcExists {
                    // Interrupted cross-volume copy: the source is intact, so the partial copy is ours to trash.
                    try? fm.trashItem(at: op.destination, resultingItemURL: nil)
                    try ledger.fail(op.id, error: "interrupted; original kept")
                } else {
                    try ledger.fail(op.id, error: "interrupted; original kept")
                }
            case .copy:
                if dstExists, let hash = op.contentHash, (try? Hashing.sha256(of: op.destination)) == hash {
                    let a = SafeFS.attributes(op.destination)
                    try ledger.complete(op.id, size: a?.size, mtime: a?.mtime)
                } else {
                    if dstExists { try? fm.trashItem(at: op.destination, resultingItemURL: nil) }
                    try ledger.fail(op.id, error: "interrupted; original kept")
                }
            }
            try ledger.refreshBatchState(op.batchID)
            fixed += 1
        }
        return fixed
    }
}
