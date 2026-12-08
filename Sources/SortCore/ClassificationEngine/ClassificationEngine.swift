import Foundation

public struct ClassifiableFile: Sendable {
    public var item: DiscoveredItem
    public var card: FileCard

    public init(item: DiscoveredItem, card: FileCard) {
        self.item = item
        self.card = card
    }
}

public struct ClassificationContext: Sendable {
    public var profile: ClassificationProfile
    /// Existing folders at the destination (relative, up to 2 levels).
    public var existingFolders: [String]
    public var learnedRules: [String]

    public init(profile: ClassificationProfile, existingFolders: [String] = [], learnedRules: [String] = []) {
        self.profile = profile
        self.existingFolders = existingFolders
        self.learnedRules = learnedRules
    }
}

/// Decides what needs AI and what doesn't, batches requests, caches results and
/// composes final destination paths. Never touches the filesystem beyond the cache.
public final class ClassificationEngine: Sendable {
    let provider: AIProvider?
    let cache: ClassificationCache?
    public let maxFilesPerBatch: Int
    public let maxCharsPerBatch: Int

    public init(provider: AIProvider?, cache: ClassificationCache?, maxFilesPerBatch: Int = 12, maxCharsPerBatch: Int = 40_000) {
        self.provider = provider
        self.cache = cache
        self.maxFilesPerBatch = maxFilesPerBatch
        self.maxCharsPerBatch = maxCharsPerBatch
    }

    /// Returns one proposal per input file, keyed by item ID. Files that fail to
    /// classify get a fallback proposal that requires review, never dropped.
    public func classify(_ files: [ClassifiableFile], context: ClassificationContext,
                         progress: (@Sendable (Int) -> Void)? = nil) async throws -> [String: ClassificationProposal] {
        let profile = context.profile
        var results: [String: ClassificationProposal] = [:]

        if !profile.mode.usesAI {
            for f in files { results[f.item.id] = DeterministicClassifier.proposal(for: f.card, profile: profile) }
            progress?(files.count)
            return results
        }
        guard let provider else { throw SortError.missingAPIKey }

        let aiLevels = Self.aiLevels(for: profile)
        var pending: [ClassifiableFile] = []
        for f in files {
            if let cached = cache?.get(key: cacheKey(f, profile: profile, model: provider.modelID)) {
                var p = cached
                p.fileID = f.item.id
                p.originalName = f.item.name
                results[f.item.id] = compose(p, card: f.card, profile: profile, aiLevels: aiLevels)
            } else {
                pending.append(f)
            }
        }
        progress?(results.count)

        let system = PromptBuilder.systemInstruction(profile: profile, aiLevels: aiLevels)
        let schema = PromptBuilder.responseSchema(allowRename: profile.renameStyle != .original)
        let ctx = PromptBuilder.context(existingFolders: context.existingFolders, learnedRules: context.learnedRules, batchNote: nil)

        for batch in batches(pending) {
            try Task.checkCancellation()
            let got = try await classifyBatch(batch, provider: provider, system: system, context: ctx, schema: schema)
            for f in batch {
                if var p = got[f.item.id] {
                    cache?.put(key: cacheKey(f, profile: profile, model: provider.modelID), proposal: p)
                    p.originalName = f.item.name
                    results[f.item.id] = compose(p, card: f.card, profile: profile, aiLevels: aiLevels)
                } else {
                    results[f.item.id] = fallback(for: f, profile: profile, reason: "Gemini didn't return a result for this file")
                }
            }
            progress?(results.count)
        }
        return results
    }

    /// One batch, with a single retry for files the model skipped.
    private func classifyBatch(_ batch: [ClassifiableFile], provider: AIProvider, system: String, context: String,
                               schema: JSONValue) async throws -> [String: ClassificationProposal] {
        let ids = Set(batch.map(\.item.id))
        var out: [String: ClassificationProposal] = [:]
        let response = try await provider.classify(AIClassificationRequest(
            systemInstruction: system, context: context, cards: batch.map(\.card), responseSchema: schema))
        for p in response.proposals where ids.contains(p.fileID) && out[p.fileID] == nil {
            out[p.fileID] = p
        }
        let missing = batch.filter { out[$0.item.id] == nil }
        if !missing.isEmpty && missing.count < batch.count {
            let retry = try await provider.classify(AIClassificationRequest(
                systemInstruction: system, context: context, cards: missing.map(\.card), responseSchema: schema))
            let missingIDs = Set(missing.map(\.item.id))
            for p in retry.proposals where missingIDs.contains(p.fileID) && out[p.fileID] == nil {
                out[p.fileID] = p
            }
        }
        return out
    }

    func batches(_ files: [ClassifiableFile]) -> [[ClassifiableFile]] {
        var result: [[ClassifiableFile]] = []
        var current: [ClassifiableFile] = []
        var chars = 0
        var images = 0
        for f in files {
            let size = (f.card.textExcerpt?.count ?? 0) + 400
            let imgs = f.card.attachments.count
            if !current.isEmpty && (current.count >= maxFilesPerBatch || chars + size > maxCharsPerBatch || images + imgs > 16) {
                result.append(current)
                current = []; chars = 0; images = 0
            }
            current.append(f); chars += size; images += imgs
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    func cacheKey(_ f: ClassifiableFile, profile: ClassificationProfile, model: String) -> String {
        Hashing.sha256([f.item.contentHash, f.item.name, profile.fingerprint, model, PromptBuilder.schemaVersion].joined(separator: "|"))
    }

    static func aiLevels(for profile: ClassificationProfile) -> [HierarchyLevel] {
        switch profile.mode {
        case .combined: profile.hierarchy.filter { !$0.isDeterministic }
        case .category: [.category, .subcategory]
        case .project: [.project]
        default: []
        }
    }

    /// Inserts deterministic levels (dates, file types) into the model's path for combined hierarchies.
    func compose(_ p: ClassificationProposal, card: FileCard, profile: ClassificationProfile,
                 aiLevels: [HierarchyLevel]) -> ClassificationProposal {
        guard profile.mode == .combined, profile.hierarchy.contains(where: \.isDeterministic) else { return p }
        var aiParts = (try? PathGuard.relativeComponents(p.destinationPath)) ?? [p.category]
        var parts: [String] = []
        for level in profile.hierarchy {
            if level.isDeterministic {
                parts += DeterministicClassifier.level(level, card: card, profile: profile)
            } else if !aiParts.isEmpty {
                parts.append(aiParts.removeFirst())
            }
        }
        parts += aiParts
        var out = p
        out.destinationPath = parts.joined(separator: "/")
        return out
    }

    func fallback(for f: ClassifiableFile, profile: ClassificationProfile, reason: String) -> ClassificationProposal {
        ClassificationProposal(fileID: f.item.id, originalName: f.item.name, description: f.card.typeDescription,
                               category: profile.fallbackCategory, destinationPath: profile.fallbackCategory,
                               confidence: 0, reasoningSummary: reason, requiresReview: true)
    }
}

/// Local cache of model answers keyed by content hash + preferences + model.
public final class ClassificationCache: Sendable {
    let db: Database

    public init(db: Database) {
        self.db = db
    }

    public func get(key: String) -> ClassificationProposal? {
        guard let data = try? db.query("SELECT json FROM classification_cache WHERE key = ?", [key]).first?["json"]?.data
        else { return nil }
        return try? JSONDecoder().decode(ClassificationProposal.self, from: data)
    }

    public func put(key: String, proposal: ClassificationProposal) {
        guard let data = try? JSONEncoder().encode(proposal) else { return }
        _ = try? db.execute("INSERT OR REPLACE INTO classification_cache (key, json, created_at) VALUES (?, ?, ?)",
                            [key, data, Date()])
    }

    public func clear() throws {
        try db.execute("DELETE FROM classification_cache")
    }

    public func count() -> Int {
        Int((try? db.query("SELECT COUNT(*) AS n FROM classification_cache").first?["n"]?.int) ?? 0)
    }
}
