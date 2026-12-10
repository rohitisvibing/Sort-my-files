import Foundation

/// Stores classification profiles locally. There is always at least one, and exactly one default.
public final class ProfileStore: Sendable {
    private let db: Database

    public init(db: Database) {
        self.db = db
    }

    public func all() throws -> [ClassificationProfile] {
        try db.query("SELECT json FROM profile ORDER BY is_default DESC, name").compactMap { row in
            guard let data = row["json"]?.data else { return nil }
            return (try? JSONDecoder().decode(ClassificationProfile.self, from: data))?.normalized()
        }
    }

    public func defaultProfile() throws -> ClassificationProfile {
        if let row = try db.query("SELECT json FROM profile WHERE is_default = 1 LIMIT 1").first,
           let data = row["json"]?.data,
           let p = try? JSONDecoder().decode(ClassificationProfile.self, from: data) {
            return p.normalized()
        }
        if let first = try all().first {
            try setDefault(first.id)
            return first
        }
        let p = ClassificationProfile(name: "Personal")
        try save(p, makeDefault: true)
        return p
    }

    public func profile(id: UUID) throws -> ClassificationProfile? {
        guard let data = try db.query("SELECT json FROM profile WHERE id = ?", [id.uuidString]).first?["json"]?.data
        else { return nil }
        return try JSONDecoder().decode(ClassificationProfile.self, from: data).normalized()
    }

    public func save(_ profile: ClassificationProfile, makeDefault: Bool = false) throws {
        let json = try JSONEncoder().encode(profile)
        try db.transaction {
            if makeDefault { try db.execute("UPDATE profile SET is_default = 0") }
            let existingDefault = try db.query("SELECT is_default FROM profile WHERE id = ?", [profile.id.uuidString])
                .first?["is_default"]?.bool ?? false
            try db.execute("""
                INSERT INTO profile (id, name, is_default, json, updated_at) VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET name = excluded.name, is_default = excluded.is_default,
                    json = excluded.json, updated_at = excluded.updated_at
                """, [profile.id.uuidString, profile.name, makeDefault || existingDefault, json, Date()])
        }
    }

    public func setDefault(_ id: UUID) throws {
        try db.transaction {
            try db.execute("UPDATE profile SET is_default = 0")
            try db.execute("UPDATE profile SET is_default = 1 WHERE id = ?", [id.uuidString])
        }
    }

    public func delete(_ id: UUID) throws {
        let profiles = try all()
        guard profiles.count > 1 else { return }
        let wasDefault = try db.query("SELECT is_default FROM profile WHERE id = ?", [id.uuidString]).first?["is_default"]?.bool ?? false
        try db.execute("DELETE FROM profile WHERE id = ?", [id.uuidString])
        if wasDefault, let next = try all().first { try setDefault(next.id) }
    }
}
