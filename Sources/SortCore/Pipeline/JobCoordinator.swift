import Foundation

public enum JobStage: String, Sendable, Codable {
    case discovering, understanding, classifying, planning, awaitingReview, organizing, completed, failed, cancelled

    public var title: String {
        switch self {
        case .discovering: "Finding files"
        case .understanding: "Reading contents"
        case .classifying: "Classifying"
        case .planning: "Checking destinations"
        case .awaitingReview: "Ready"
        case .organizing: "Organizing"
        case .completed: "Done"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }
}

public struct JobProgress: Sendable, Equatable {
    public var stage: JobStage
    public var done: Int
    public var total: Int

    public init(stage: JobStage, done: Int, total: Int) {
        self.stage = stage
        self.done = done
        self.total = total
    }

    public var fraction: Double { total == 0 ? 0 : min(1, Double(done) / Double(total)) }
}

/// Everything Sort keeps locally, opened once at launch.
public final class SortEnvironment: Sendable {
    public let db: Database
    public let profiles: ProfileStore
    public let ledger: ActivityLedger
    public let cache: ClassificationCache
    public let usage: UsageMeter
    public let corrections: CorrectionStore
    public let keychain: Keychain

    public init(db: Database, keychain: Keychain = Keychain()) {
        self.db = db
        self.profiles = ProfileStore(db: db)
        self.ledger = ActivityLedger(db: db)
        self.cache = ClassificationCache(db: db)
        self.usage = UsageMeter(db: db)
        self.corrections = CorrectionStore(db: db)
        self.keychain = keychain
    }

    public static func live(keychain: Keychain = Keychain()) throws -> SortEnvironment {
        let url = try AppPaths.supportDirectory().appendingPathComponent("sort.sqlite")
        return SortEnvironment(db: try Database(url: url), keychain: keychain)
    }
}

public struct PreparedJob: Sendable {
    public var id: String
    public var target: DropTarget
    public var profile: ClassificationProfile
    public var plan: ExecutionPlan
    public var cards: [String: FileCard]
}

/// Runs stages 1–5 for a drop and stage 6 once approved. Stateless between calls
/// apart from the job rows it persists, so the UI owns cancellation via Task.
public struct JobCoordinator: Sendable {
    let env: SortEnvironment
    let providerFactory: @Sendable (ClassificationProfile) throws -> AIProvider?

    public init(env: SortEnvironment, providerFactory: @escaping @Sendable (ClassificationProfile) throws -> AIProvider?) {
        self.env = env
        self.providerFactory = providerFactory
    }

    public func prepare(urls: [URL], target: DropTarget, profile: ClassificationProfile, chosenFolder: URL?,
                        progress: @escaping @Sendable (JobProgress) -> Void) async throws -> PreparedJob {
        let jobID = UUID().uuidString
        try env.db.execute("INSERT INTO job (id, created_at, target, profile_id, destination, state, stage, total) VALUES (?, ?, ?, ?, ?, 'running', ?, 0)",
                           [jobID, Date(), target.rawValue, profile.id.uuidString, chosenFolder?.path, JobStage.discovering.rawValue])
        do {
            let job = try await runStages(jobID: jobID, urls: urls, target: target, profile: profile,
                                          chosenFolder: chosenFolder, progress: progress)
            let planData = try? JSONEncoder().encode(job.plan)
            try env.db.execute("UPDATE job SET state = 'awaiting', stage = ?, plan_json = ? WHERE id = ?",
                               [JobStage.awaitingReview.rawValue, planData, jobID])
            return job
        } catch is CancellationError {
            _ = try? env.db.execute("UPDATE job SET state = 'cancelled', stage = ? WHERE id = ?", [JobStage.cancelled.rawValue, jobID])
            throw CancellationError()
        } catch {
            let detail = (error as? SortError)?.detail ?? error.localizedDescription
            _ = try? env.db.execute("UPDATE job SET state = 'failed', stage = ?, error = ? WHERE id = ?",
                                [JobStage.failed.rawValue, Redactor.redact(detail), jobID])
            throw error
        }
    }

    private func runStages(jobID: String, urls: [URL], target: DropTarget, profile: ClassificationProfile,
                           chosenFolder: URL?, progress: @escaping @Sendable (JobProgress) -> Void) async throws -> PreparedJob {
        // Destination first: fail fast before doing any work.
        let destination = try DestinationResolution.from(profile: profile, chosenFolder: chosenFolder)

        // 1. Discovery
        progress(JobProgress(stage: .discovering, done: 0, total: 0))
        let discovered = try await DiscoveryService().discover(urls, options: DiscoveryOptions(profile: profile)) { n in
            progress(JobProgress(stage: .discovering, done: n, total: n))
        }
        let items = discovered.items
        try env.db.execute("UPDATE job SET total = ?, stage = ? WHERE id = ?", [items.count, JobStage.understanding.rawValue, jobID])
        try persistItems(jobID: jobID, items: items)
        guard !items.isEmpty else {
            return PreparedJob(id: jobID, target: target, profile: profile,
                               plan: OrganizationPlanner().plan(items: [], cards: [:], proposals: [:], profile: profile,
                                                                destination: destination, skipped: discovered.skipped),
                               cards: [:])
        }

        // 2. Content understanding (local)
        let provider = profile.mode.usesAI ? try providerFactory(profile) : nil
        if profile.mode.usesAI && provider == nil { throw SortError.missingAPIKey }
        let policy = profile.mode.usesAI ? ExtractionPolicy(privacy: profile.privacy) : .metadataOnly
        let extractor = ContentExtractor()
        var cards: [String: FileCard] = [:]
        let limit = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
        try await withThrowingTaskGroup(of: FileCard.self) { group in
            var next = 0
            func add() {
                guard next < items.count else { return }
                let item = items[next]
                next += 1
                group.addTask { await extractor.card(for: item, policy: policy) }
            }
            for _ in 0..<min(limit, items.count) { add() }
            while let card = try await group.next() {
                try Task.checkCancellation()
                cards[card.itemID] = card
                progress(JobProgress(stage: .understanding, done: cards.count, total: items.count))
                add()
            }
        }

        // 3–4. Relationships + classification
        try env.db.execute("UPDATE job SET stage = ? WHERE id = ?", [JobStage.classifying.rawValue, jobID])
        progress(JobProgress(stage: .classifying, done: 0, total: items.count))
        let existing = OrganizationPlanner.existingFolders(under: destination.root)
        let engine = ClassificationEngine(provider: provider, cache: env.cache)
        let files = items.compactMap { item in cards[item.id].map { ClassifiableFile(item: item, card: $0) } }
        let context = ClassificationContext(profile: profile, existingFolders: existing,
                                            learnedRules: (try? env.corrections.acceptedRules()) ?? [])
        let proposals = try await engine.classify(files, context: context) { done in
            progress(JobProgress(stage: .classifying, done: done, total: items.count))
        }
        try persistProposals(jobID: jobID, proposals: proposals)

        // 5. Validation
        progress(JobProgress(stage: .planning, done: 0, total: items.count))
        let plan = OrganizationPlanner().plan(items: items, cards: cards, proposals: proposals, profile: profile,
                                              destination: destination, existingFolders: existing, skipped: discovered.skipped)
        try OrganizationPlanner.checkSpace(plan)
        progress(JobProgress(stage: .awaitingReview, done: items.count, total: items.count))
        return PreparedJob(id: jobID, target: target, profile: profile, plan: plan, cards: cards)
    }

    public func execute(_ job: PreparedJob, plan: ExecutionPlan,
                        progress: @escaping @Sendable (JobProgress) -> Void) async throws -> ExecutionResult {
        try env.db.execute("UPDATE job SET state = 'executing', stage = ? WHERE id = ?", [JobStage.organizing.rawValue, job.id])
        try OrganizationPlanner.checkSpace(plan)
        recordCorrections(original: job.plan, final: plan)
        let total = plan.runnable.count
        progress(JobProgress(stage: .organizing, done: 0, total: total))
        let summary = total == 1 ? "1 file" : "\(total) files"
        let result = try await Executor(ledger: env.ledger).execute(plan, jobID: job.id, summary: summary) { done, total in
            progress(JobProgress(stage: .organizing, done: done, total: total))
        }
        try env.db.execute("UPDATE job SET state = ?, stage = ? WHERE id = ?",
                           [result.failed.isEmpty ? "completed" : "partial", JobStage.completed.rawValue, job.id])
        progress(JobProgress(stage: .completed, done: result.succeeded.count, total: total))
        return result
    }

    public func discard(_ job: PreparedJob) {
        _ = try? env.db.execute("UPDATE job SET state = 'cancelled', stage = ?, plan_json = NULL WHERE id = ?",
                            [JobStage.cancelled.rawValue, job.id])
    }

    /// Jobs interrupted before execution are marked so they don't look in-flight forever.
    public static func markInterruptedJobs(_ env: SortEnvironment) {
        _ = try? env.db.execute("UPDATE job SET state = 'interrupted' WHERE state IN ('running', 'executing')")
    }

    // MARK: - Persistence

    private func persistItems(jobID: String, items: [DiscoveredItem]) throws {
        try env.db.transaction {
            for i in items {
                try env.db.execute("""
                    INSERT OR REPLACE INTO job_item (id, job_id, path, kind, unit_kind, uti, size, content_hash, status)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'discovered')
                    """, [i.id, jobID, i.url.path, i.kind.rawValue, i.unitKind?.rawValue, i.typeIdentifier, i.size, i.contentHash])
            }
        }
    }

    private func persistProposals(jobID: String, proposals: [String: ClassificationProposal]) throws {
        try env.db.transaction {
            for (id, p) in proposals {
                try env.db.execute("UPDATE job_item SET proposal_json = ?, status = 'classified' WHERE job_id = ? AND id = ?",
                                   [try JSONEncoder().encode(p), jobID, id])
            }
        }
    }

    /// Remembers what the person changed in review, for future rule suggestions.
    private func recordCorrections(original: ExecutionPlan, final: ExecutionPlan) {
        let before = Dictionary(uniqueKeysWithValues: original.items.map { ($0.id, $0) })
        for item in final.items {
            guard let old = before[item.id], old.relativeFolder != item.relativeFolder else { continue }
            env.corrections.record(fileName: item.source.lastPathComponent, typeIdentifier: nil,
                                   fromCategory: old.category, toCategory: item.category,
                                   fromPath: old.relativeFolder, toPath: item.relativeFolder)
        }
    }
}

/// Local record of corrections and confirmed rules (rule suggestions arrive in a later phase).
public final class CorrectionStore: Sendable {
    let db: Database

    public init(db: Database) {
        self.db = db
    }

    public func record(fileName: String, typeIdentifier: String?, fromCategory: String?, toCategory: String?,
                       fromPath: String?, toPath: String?) {
        _ = try? db.execute("""
            INSERT INTO correction (file_name, type_identifier, from_category, to_category, from_path, to_path, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """, [fileName, typeIdentifier, fromCategory, toCategory, fromPath, toPath, Date()])
    }

    public func acceptedRules() throws -> [String] {
        try db.query("SELECT text FROM learned_rule WHERE state = 'accepted' ORDER BY created_at").compactMap { $0["text"]?.string }
    }

    public func clear() throws {
        try db.execute("DELETE FROM correction")
    }
}
