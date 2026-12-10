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

/// Decides what needs AI and what doesn't, asks the decision model about each file,
/// caches answers and composes final destination paths. Never touches the filesystem
/// beyond the cache.
public final class ClassificationEngine: Sendable {
    let provider: AIProvider?
    let cache: ClassificationCache?
    /// Decisions are one request per file; this many run at once.
    public let concurrency: Int

    public init(provider: AIProvider?, cache: ClassificationCache?, concurrency: Int = 8) {
        self.provider = provider
        self.cache = cache
        self.concurrency = max(1, concurrency)
    }

    /// Returns one proposal per input file, keyed by item ID. Files that can't be
    /// classified get a fallback proposal that requires review, never dropped.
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

        let options = DecisionOptions.build(profile: profile, existingFolders: context.existingFolders)
        let instructions = DecisionOptions.instructions(profile: profile, learnedRules: context.learnedRules)
        let optionsKey = DecisionOptions.fingerprint(options) + Hashing.sha256(instructions)

        var pending: [ClassifiableFile] = []
        for f in files {
            if let cached = cache?.get(key: cacheKey(f, profile: profile, model: provider.modelID, options: optionsKey)) {
                var p = cached
                p.fileID = f.item.id
                p.originalName = f.item.name
                results[f.item.id] = compose(p, card: f.card, profile: profile)
            } else {
                pending.append(f)
            }
        }
        progress?(results.count)

        let decided = try await withThrowingTaskGroup(of: (ClassifiableFile, FileDecision?).self) { group in
            var out: [(ClassifiableFile, FileDecision?)] = []
            var next = 0
            func add() {
                guard next < pending.count else { return }
                let f = pending[next]
                next += 1
                group.addTask {
                    do {
                        return (f, try await provider.decide(FileDecisionRequest(instructions: instructions, options: options, card: f.card)))
                    } catch let e as SortError where e.stopsBatch {
                        throw e
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        Log.gemini.notice("One file couldn't be classified; it goes to review")
                        return (f, nil)
                    }
                }
            }
            for _ in 0..<min(concurrency, pending.count) { add() }
            while let r = try await group.next() {
                try Task.checkCancellation()
                out.append(r)
                progress?(results.count + out.count)
                add()
            }
            return out
        }

        let byID = Dictionary(uniqueKeysWithValues: options.map { ($0.id, $0) })
        for (f, decision) in decided {
            guard let decision, let id = decision.optionID else {
                results[f.item.id] = fallback(for: f, profile: profile, reason: "Sort couldn't get an answer for this file")
                continue
            }
            guard id != DecisionOptions.noneID, let option = byID[id] else {
                var p = fallback(for: f, profile: profile, reason: "None of your folders clearly fits")
                p.confidence = decision.confidence
                results[f.item.id] = p
                continue
            }
            let p = proposal(for: f, option: option, decision: decision, options: options)
            cache?.put(key: cacheKey(f, profile: profile, model: provider.modelID, options: optionsKey), proposal: p)
            results[f.item.id] = compose(p, card: f.card, profile: profile)
        }
        return results
    }

    func proposal(for f: ClassifiableFile, option: DecisionOption, decision: FileDecision,
                  options: [DecisionOption]) -> ClassificationProposal {
        let parts = option.path.split(separator: "/").map(String.init)
        return ClassificationProposal(
            fileID: f.item.id, originalName: f.item.name, description: f.card.typeDescription,
            category: parts.first ?? option.path, subcategory: parts.count > 1 ? parts[1] : nil,
            destinationPath: option.path, confidence: decision.confidence,
            reasoningSummary: DecisionOptions.explanation(chosen: option, decision: decision, options: options),
            requiresReview: false)
    }

    func cacheKey(_ f: ClassifiableFile, profile: ClassificationProfile, model: String, options: String) -> String {
        Hashing.sha256([f.item.contentHash, f.item.name, profile.fingerprint, model, options, PromptBuilder.schemaVersion]
            .joined(separator: "|"))
    }

    /// Inserts deterministic levels (dates, file types) around the chosen folder for combined hierarchies.
    func compose(_ p: ClassificationProposal, card: FileCard, profile: ClassificationProfile) -> ClassificationProposal {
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

extension SortError {
    /// Errors that would fail every remaining file too, so the job stops instead.
    var stopsBatch: Bool {
        switch self {
        case .invalidAPIKey, .quotaExhausted, .usageLimitReached, .missingAPIKey, .network, .rateLimited, .modelUnavailable: true
        default: false
        }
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
