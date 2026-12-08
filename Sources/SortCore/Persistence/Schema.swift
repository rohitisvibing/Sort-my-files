import Foundation

/// Versioned migrations. Append new steps; never edit shipped ones.
enum Schema {
    static let migrations: [String] = [
        // v1
        """
        CREATE TABLE profile (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            is_default INTEGER NOT NULL DEFAULT 0,
            json BLOB NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE TABLE job (
            id TEXT PRIMARY KEY,
            created_at REAL NOT NULL,
            target TEXT NOT NULL,
            profile_id TEXT,
            destination TEXT,
            state TEXT NOT NULL,
            stage TEXT NOT NULL,
            total INTEGER NOT NULL DEFAULT 0,
            error TEXT,
            plan_json BLOB
        );
        CREATE TABLE job_item (
            id TEXT NOT NULL,
            job_id TEXT NOT NULL REFERENCES job(id) ON DELETE CASCADE,
            path TEXT NOT NULL,
            kind TEXT NOT NULL,
            unit_kind TEXT,
            uti TEXT,
            size INTEGER,
            content_hash TEXT,
            status TEXT NOT NULL,
            error TEXT,
            proposal_json BLOB,
            planned_path TEXT,
            excluded INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (job_id, id)
        );
        CREATE TABLE batch (
            id TEXT PRIMARY KEY,
            job_id TEXT,
            created_at REAL NOT NULL,
            summary TEXT NOT NULL,
            destination TEXT,
            mode TEXT NOT NULL,
            state TEXT NOT NULL
        );
        CREATE TABLE operation (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            batch_id TEXT NOT NULL REFERENCES batch(id) ON DELETE CASCADE,
            seq INTEGER NOT NULL,
            kind TEXT NOT NULL,
            src TEXT,
            dst TEXT NOT NULL,
            original_name TEXT,
            new_name TEXT,
            category TEXT,
            content_hash TEXT,
            dst_size INTEGER,
            dst_mtime REAL,
            state TEXT NOT NULL,
            error TEXT,
            upload_status TEXT,
            trash_path TEXT,
            created_at REAL NOT NULL
        );
        CREATE INDEX operation_batch ON operation(batch_id, seq);
        CREATE INDEX operation_state ON operation(state);
        CREATE TABLE classification_cache (
            key TEXT PRIMARY KEY,
            json BLOB NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE TABLE api_usage (
            day TEXT NOT NULL,
            model TEXT NOT NULL,
            requests INTEGER NOT NULL DEFAULT 0,
            input_tokens INTEGER NOT NULL DEFAULT 0,
            output_tokens INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (day, model)
        );
        CREATE TABLE correction (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            file_name TEXT NOT NULL,
            type_identifier TEXT,
            from_category TEXT,
            to_category TEXT,
            from_path TEXT,
            to_path TEXT,
            created_at REAL NOT NULL
        );
        CREATE TABLE learned_rule (
            id TEXT PRIMARY KEY,
            text TEXT NOT NULL,
            state TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        """,
    ]

    static func migrate(_ db: Database) throws {
        let version = try db.query("PRAGMA user_version").first?["user_version"]?.int ?? 0
        guard version < migrations.count else { return }
        for (i, sql) in migrations.enumerated() where i >= version {
            for statement in sql.components(separatedBy: ";\n") {
                let s = statement.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { try db.execute(s) }
            }
            try db.execute("PRAGMA user_version = \(i + 1)")
        }
    }
}
