import Foundation

public struct LedgerOperation: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable { case mkdir, move, copy }
    public enum State: String, Sendable { case pending, done, failed, undone }

    public var id: Int64
    public var batchID: String
    public var seq: Int
    public var kind: Kind
    public var source: URL?
    public var destination: URL
    public var originalName: String?
    public var newName: String?
    public var category: String?
    public var contentHash: String?
    public var destinationSize: Int64?
    public var destinationMTime: Double?
    public var state: State
    public var error: String?
    public var trashPath: String?
    public var createdAt: Date
}

public struct LedgerBatch: Sendable, Hashable, Identifiable {
    public enum State: String, Sendable { case running, completed, partiallyFailed, undone, partiallyUndone }
    public var id: String
    public var createdAt: Date
    public var summary: String
    public var destination: String?
    public var mode: TransferMode
    public var state: State
    public var operations: [LedgerOperation]

    public var fileOperations: [LedgerOperation] { operations.filter { $0.kind != .mkdir } }
    public var canUndo: Bool { operations.contains { $0.kind != .mkdir && $0.state == .done } }
}

/// Append-mostly log of every filesystem change Sort makes. The source of truth for
/// undo and crash recovery. Contents of files are never stored — only paths and hashes.
public final class ActivityLedger: Sendable {
    let db: Database

    public init(db: Database) {
        self.db = db
    }

    public func beginBatch(id: String = UUID().uuidString, jobID: String?, summary: String, destination: String?,
                           mode: TransferMode) throws -> String {
        try db.execute("INSERT INTO batch (id, job_id, created_at, summary, destination, mode, state) VALUES (?, ?, ?, ?, ?, ?, ?)",
                       [id, jobID, Date(), summary, destination, mode.rawValue, LedgerBatch.State.running.rawValue])
        return id
    }

    public func finishBatch(_ id: String, state: LedgerBatch.State, summary: String? = nil) throws {
        if let summary {
            try db.execute("UPDATE batch SET state = ?, summary = ? WHERE id = ?", [state.rawValue, summary, id])
        } else {
            try db.execute("UPDATE batch SET state = ? WHERE id = ?", [state.rawValue, id])
        }
    }

    /// Records intent before touching the disk.
    public func begin(batchID: String, seq: Int, kind: LedgerOperation.Kind, source: URL?, destination: URL,
                      originalName: String?, newName: String?, category: String?, contentHash: String?) throws -> Int64 {
        try db.execute("""
            INSERT INTO operation (batch_id, seq, kind, src, dst, original_name, new_name, category, content_hash, state, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?)
            """, [batchID, seq, kind.rawValue, source?.path, destination.path, originalName, newName, category, contentHash, Date()])
        return db.lastInsertRowID()
    }

    public func complete(_ opID: Int64, size: Int64?, mtime: Double?, trashPath: String? = nil) throws {
        try db.execute("UPDATE operation SET state = 'done', dst_size = ?, dst_mtime = ?, trash_path = ?, error = NULL WHERE id = ?",
                       [size, mtime, trashPath, opID])
    }

    public func fail(_ opID: Int64, error: String) throws {
        try db.execute("UPDATE operation SET state = 'failed', error = ? WHERE id = ?", [Redactor.redact(error), opID])
    }

    public func markUndone(_ opID: Int64) throws {
        try db.execute("UPDATE operation SET state = 'undone' WHERE id = ?", [opID])
    }

    public func setError(_ opID: Int64, error: String?) throws {
        try db.execute("UPDATE operation SET error = ? WHERE id = ?", [error, opID])
    }

    public func operations(batchID: String) throws -> [LedgerOperation] {
        try db.query("SELECT * FROM operation WHERE batch_id = ? ORDER BY seq, id", [batchID]).map(Self.operation)
    }

    public func pendingOperations() throws -> [LedgerOperation] {
        try db.query("SELECT * FROM operation WHERE state = 'pending' ORDER BY id").map(Self.operation)
    }

    public func batch(_ id: String) throws -> LedgerBatch? {
        guard let row = try db.query("SELECT * FROM batch WHERE id = ?", [id]).first else { return nil }
        return Self.batch(row, operations: try operations(batchID: id))
    }

    /// Most recent first. `search` matches file names, paths and categories.
    public func batches(limit: Int = 200, search: String = "") throws -> [LedgerBatch] {
        let rows: [SQLRow]
        if search.isEmpty {
            rows = try db.query("SELECT * FROM batch ORDER BY created_at DESC LIMIT ?", [limit])
        } else {
            let like = "%\(search)%"
            rows = try db.query("""
                SELECT DISTINCT b.* FROM batch b JOIN operation o ON o.batch_id = b.id
                WHERE o.original_name LIKE ? OR o.new_name LIKE ? OR o.dst LIKE ? OR o.src LIKE ? OR o.category LIKE ? OR b.summary LIKE ?
                ORDER BY b.created_at DESC LIMIT ?
                """, [like, like, like, like, like, like, limit])
        }
        return try rows.map { row in
            let id = row["id"]?.string ?? ""
            return Self.batch(row, operations: try operations(batchID: id))
        }
    }

    public func clearHistory() throws {
        try db.execute("DELETE FROM operation")
        try db.execute("DELETE FROM batch")
    }

    public func refreshBatchState(_ id: String) throws {
        let ops = try operations(batchID: id).filter { $0.kind != .mkdir }
        guard !ops.isEmpty else { return }
        let undone = ops.filter { $0.state == .undone }.count
        let failed = ops.filter { $0.state == .failed }.count
        let state: LedgerBatch.State
        if undone == ops.count { state = .undone }
        else if undone > 0 { state = .partiallyUndone }
        else if failed > 0 { state = .partiallyFailed }
        else { state = .completed }
        try finishBatch(id, state: state)
    }

    static func operation(_ r: SQLRow) -> LedgerOperation {
        LedgerOperation(
            id: r["id"]?.int ?? 0, batchID: r["batch_id"]?.string ?? "", seq: Int(r["seq"]?.int ?? 0),
            kind: LedgerOperation.Kind(rawValue: r["kind"]?.string ?? "") ?? .move,
            source: r["src"]?.string.map { URL(fileURLWithPath: $0) },
            destination: URL(fileURLWithPath: r["dst"]?.string ?? "/"),
            originalName: r["original_name"]?.string, newName: r["new_name"]?.string, category: r["category"]?.string,
            contentHash: r["content_hash"]?.string, destinationSize: r["dst_size"]?.int, destinationMTime: r["dst_mtime"]?.double,
            state: LedgerOperation.State(rawValue: r["state"]?.string ?? "") ?? .failed, error: r["error"]?.string,
            trashPath: r["trash_path"]?.string,
            createdAt: Date(timeIntervalSince1970: r["created_at"]?.double ?? 0))
    }

    static func batch(_ r: SQLRow, operations: [LedgerOperation]) -> LedgerBatch {
        LedgerBatch(id: r["id"]?.string ?? "", createdAt: Date(timeIntervalSince1970: r["created_at"]?.double ?? 0),
                    summary: r["summary"]?.string ?? "", destination: r["destination"]?.string,
                    mode: TransferMode(rawValue: r["mode"]?.string ?? "") ?? .move,
                    state: LedgerBatch.State(rawValue: r["state"]?.string ?? "") ?? .completed, operations: operations)
    }
}
