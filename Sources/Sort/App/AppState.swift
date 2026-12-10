import AppKit
import SortCore
import SwiftUI
import UserNotifications

enum ConnectionStatus: Equatable {
    case unknown, testing, connected, failed(String)
}

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, classification, destinations, ai, privacy, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .classification: "Classification"
        case .destinations: "Destinations"
        case .ai: "AI & API"
        case .privacy: "Privacy"
        case .about: "About"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .classification: "square.stack.3d.up"
        case .destinations: "folder"
        case .ai: "sparkles"
        case .privacy: "hand.raised"
        case .about: "info.circle"
        }
    }
}

/// App-wide state and the flow from drop → plan → organize → undo.
@MainActor @Observable
final class AppState {
    let env: SortEnvironment
    let notch = NotchModel()
    var windows: WindowManager!

    var settings: AppSettings { didSet { settings.save() } }
    var profiles: [ClassificationProfile] = []
    var activeProfileID: UUID
    var settingsPane: SettingsPane = .general

    var hasAPIKey = false
    var connection: ConnectionStatus = .unknown
    var availableModels: [GeminiModel] = []

    var currentJob: PreparedJob?
    var currentPlan: ExecutionPlan?
    var lastResult: ExecutionResult?
    var historyRevision = 0

    private var jobTask: Task<Void, Never>?
    private var collapseTask: Task<Void, Never>?
    private var jobStartedAt = Date()

    init(env: SortEnvironment) {
        self.env = env
        settings = AppSettings.load()
        let defaultProfile = (try? env.profiles.defaultProfile()) ?? ClassificationProfile(name: "Personal")
        activeProfileID = defaultProfile.id
        reloadProfiles()
        // Screenshot mode shows a connected key without reading the Keychain.
        hasAPIKey = DemoMode.isEnabled || env.keychain.get(.geminiAPIKey) != nil
        if hasAPIKey && settings.apiKeyValidatedAt != nil { connection = .connected }
        availableModels = settings.knownModels.map { GeminiModel(name: "models/\($0)") }
    }

    // MARK: - Profiles

    var activeProfile: ClassificationProfile {
        profiles.first { $0.id == activeProfileID } ?? profiles.first ?? ClassificationProfile(name: "Personal")
    }

    var defaultProfileID: UUID? { (try? env.profiles.defaultProfile())?.id }

    func reloadProfiles() {
        profiles = (try? env.profiles.all()) ?? []
        if profiles.isEmpty, let p = try? env.profiles.defaultProfile() { profiles = [p] }
        if !profiles.contains(where: { $0.id == activeProfileID }), let first = profiles.first { activeProfileID = first.id }
    }

    func save(_ profile: ClassificationProfile) {
        do {
            try env.profiles.save(profile)
            if let i = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[i] = profile } else { profiles.append(profile) }
        } catch {
            Log.ui.error("Saving profile failed")
        }
    }

    func binding(for id: UUID) -> Binding<ClassificationProfile> {
        Binding(get: { [weak self] in self?.profiles.first { $0.id == id } ?? ClassificationProfile(name: "") },
                set: { [weak self] in self?.save($0) })
    }

    // MARK: - Gemini

    func setAPIKey(_ key: String) async {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        connection = .testing
        do {
            let result = try await GeminiConnection.test(apiKey: trimmed)
            try env.keychain.set(trimmed, for: .geminiAPIKey)
            hasAPIKey = true
            availableModels = result.models
            settings.knownModels = result.models.map(\.modelID)
            settings.resolvedAutomaticModel = result.recommended?.modelID
            if let selected = settings.selectedModel, !settings.knownModels.contains(selected) { settings.selectedModel = nil }
            settings.apiKeyValidatedAt = Date()
            connection = .connected
        } catch let e as SortError {
            connection = .failed(e.userMessage)
        } catch {
            connection = .failed("Sort couldn't reach Gemini.")
        }
    }

    func retestConnection() async {
        guard let key = env.keychain.get(.geminiAPIKey) else { connection = .unknown; return }
        await setAPIKey(key)
    }

    func removeAPIKey() {
        env.keychain.remove(.geminiAPIKey)
        hasAPIKey = false
        connection = .unknown
        settings.apiKeyValidatedAt = nil
    }

    func makeProvider(for profile: ClassificationProfile) throws -> AIProvider? {
        // Screenshot mode never reads the real key; only cached classifications succeed there.
        guard let key = DemoMode.isEnabled ? "demo-mode" : env.keychain.get(.geminiAPIKey) else { throw SortError.missingAPIKey }
        guard let model = settings.effectiveModel else { throw SortError.modelUnavailable("no model selected") }
        let client = GeminiClient(apiKey: key)
        return GeminiProvider(client: client, modelID: model, meter: env.usage, limits: settings.usageLimits)
    }

    // MARK: - Drop → plan

    /// Called by the notch panel. Returns false to refuse the drop.
    func handleDrop(urls: [URL], target: DropTarget, display: CGDirectDisplayID?) -> Bool {
        guard notch.state.acceptsDrop, jobTask == nil, currentJob == nil else { return false }
        let profile = activeProfile
        // A default folder that was never chosen, or has since moved, is asked for once and remembered.
        let defaultFolderMissing = target == .smartSort && profile.destination.kind == .localFolder
            && (try? DestinationResolution.from(profile: profile, chosenFolder: nil)) == nil
        if target == .chooseFolder || defaultFolderMissing || (target == .smartSort && profile.destination.kind == .askEachTime) {
            notch.set(.idle)
            let count = urls.count == 1 ? "this item" : "these \(urls.count) items"
            let message = defaultFolderMissing
                ? "Choose where Smart Sort should put files. Sort will remember this folder."
                : "Choose where to organize \(count)."
            // Let the drag session finish before showing a modal panel.
            DispatchQueue.main.async { [weak self] in
                guard let self, let folder = self.chooseFolder(prompt: "Organize Here", message: message) else { return }
                if defaultFolderMissing, var p = self.profiles.first(where: { $0.id == profile.id }) {
                    p.destination.rootBookmark = Bookmarks.makeOrPlain(for: folder)
                    p.destination.rootDisplayPath = folder.path
                    self.save(p)
                }
                self.startJob(urls: urls, target: target, chosenFolder: folder, display: display)
            }
            return true
        }
        startJob(urls: urls, target: target, chosenFolder: nil, display: display)
        return true
    }

    func chooseFilesToOrganize() {
        notch.set(.idle)
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Organize"
        panel.message = "Choose files and folders to organize."
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        _ = handleDrop(urls: panel.urls, target: .smartSort, display: windows.notchController?.preferredDisplay)
    }

    func chooseFolder(prompt: String, message: String) -> URL? {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func startJob(urls: [URL], target: DropTarget, chosenFolder: URL?, display: CGDirectDisplayID?) {
        let profile = activeProfile
        if profile.mode.usesAI && !hasAPIKey {
            show(.missingAPIKey, display: display)
            return
        }
        // Build the provider here, on the main actor; the pipeline runs off it.
        let provider: AIProvider?
        do {
            provider = profile.mode.usesAI ? try makeProvider(for: profile) : nil
        } catch let e as SortError {
            show(e, display: display)
            return
        } catch {
            show(.other(error.localizedDescription), display: display)
            return
        }
        collapseTask?.cancel()
        let shownDisplay = display ?? windows.notchController?.preferredDisplay
        notch.set(.processing(JobProgress(stage: .discovering, done: 0, total: 0)), on: shownDisplay)
        jobStartedAt = Date()
        let coordinator = JobCoordinator(env: env) { _ in provider }
        jobTask = Task { [weak self] in
            do {
                let job = try await coordinator.prepare(urls: urls, target: target, profile: profile, chosenFolder: chosenFolder) { p in
                    Task { @MainActor in
                        guard let self, case .processing = self.notch.state else { return }
                        self.notch.state = .processing(p)
                    }
                }
                guard let self else { return }
                self.jobTask = nil
                self.jobPrepared(job)
            } catch is CancellationError {
                self?.jobTask = nil
                self?.notch.set(.idle)
            } catch let e as SortError {
                self?.jobTask = nil
                if e == .cancelled { self?.notch.set(.idle) } else { self?.show(e, display: nil) }
            } catch {
                self?.jobTask = nil
                self?.show(.other(error.localizedDescription), display: nil)
            }
        }
    }

    private func jobPrepared(_ job: PreparedJob) {
        let plan = job.plan
        if plan.items.isEmpty {
            let reason = plan.skipped.first?.reason ?? "There was nothing to organize."
            notch.set(.message(plan.skipped.isEmpty ? "There was nothing to organize." : "Nothing to organize. \(reason).", recovery: .none))
            scheduleCollapse(after: 5)
            return
        }
        currentJob = job
        currentPlan = plan
        if plan.needsReview || plan.runnable.isEmpty {
            showReviewSummary()
            if plan.items.contains(where: { $0.included && $0.requiresReview }) && plan.reviewPolicy == .automatic {
                openReview()
            }
        } else {
            organizeCurrentJob()
        }
    }

    func showReviewSummary() {
        guard let plan = currentPlan else { return }
        let rows = plan.summary.map { SummaryRow(name: $0.name, count: $0.count) }
        let attention = plan.items.filter { $0.included && $0.requiresReview }.count
        notch.set(.review(total: plan.runnable.count, rows: rows, attention: attention))
    }

    func updatePlan(_ plan: ExecutionPlan) {
        currentPlan = plan
        if case .review = notch.state { showReviewSummary() }
    }

    // MARK: - Organize

    func organizeCurrentJob() {
        guard let job = currentJob, let plan = currentPlan, jobTask == nil else { return }
        guard !plan.runnable.isEmpty else {
            discardJob()
            return
        }
        windows.close(.review)
        notch.set(.organizing(JobProgress(stage: .organizing, done: 0, total: plan.runnable.count)),
                  on: notch.activeDisplay ?? windows.notchController?.preferredDisplay)
        let coordinator = JobCoordinator(env: env) { _ in nil }
        jobTask = Task { [weak self] in
            do {
                let result = try await coordinator.execute(job, plan: plan) { p in
                    Task { @MainActor in
                        guard let self, case .organizing = self.notch.state else { return }
                        self.notch.state = .organizing(p)
                    }
                }
                guard let self else { return }
                self.jobTask = nil
                self.currentJob = nil
                self.currentPlan = nil
                self.lastResult = result
                self.historyRevision += 1
                self.notch.set(.completed(count: result.succeeded.count, failed: result.failed.count))
                self.notifyIfLong(result)
                self.scheduleCollapse(after: self.settings.completionCollapseSeconds)
            } catch let e as SortError {
                self?.jobTask = nil
                self?.show(e, display: nil)
            } catch {
                self?.jobTask = nil
                self?.show(.other(error.localizedDescription), display: nil)
            }
        }
    }

    func cancelJob() {
        jobTask?.cancel()
        jobTask = nil
        notch.set(.idle)
    }

    func discardJob() {
        if let job = currentJob { JobCoordinator(env: env) { _ in nil }.discard(job) }
        currentJob = nil
        currentPlan = nil
        windows.close(.review)
        notch.set(.idle)
    }

    // MARK: - Undo & results

    func undoLastBatch() {
        guard let result = lastResult else { return }
        undo(batchID: result.batchID)
    }

    /// Undo a batch from the notch or Activity. Problems open the Activity window.
    @discardableResult
    func undo(batchID: String, options: Undoer.Options = Undoer.Options()) -> UndoOutcome? {
        do {
            let outcome = try Undoer(ledger: env.ledger).undoBatch(batchID, options: options)
            historyRevision += 1
            if lastResult?.batchID == batchID { lastResult = nil }
            if outcome.problems.isEmpty {
                if !notch.state.isIdle {
                    notch.set(.undone(count: outcome.restored))
                    scheduleCollapse(after: 3)
                }
            } else if !notch.state.isIdle {
                notch.set(.message("\(outcome.problems.count) couldn't be put back automatically.", recovery: .review))
            }
            return outcome
        } catch {
            show(.database(error.localizedDescription), display: nil)
            return nil
        }
    }

    func revealLastResult() {
        guard let result = lastResult else { return }
        NSWorkspace.shared.activateFileViewerSelecting(Array(result.destinations.prefix(50)))
        collapseNotch()
    }

    // MARK: - Notch helpers

    func show(_ error: SortError, display: CGDirectDisplayID?) {
        Log.ui.notice("Showing error: \(error.detail, privacy: .private)")
        notch.set(.message(error.userMessage, recovery: error.recovery),
                  on: display ?? notch.activeDisplay ?? windows.notchController?.preferredDisplay)
        if error.recovery == .none { scheduleCollapse(after: 6) }
    }

    func performRecovery(_ recovery: SortError.Recovery) {
        switch recovery {
        case .openAISettings: openSettings(.ai)
        case .openPrivacySettings: openSettings(.privacy)
        case .openDestinationSettings: openSettings(.destinations)
        case .review: currentPlan != nil ? openReview() : openActivity()
        case .retry, .none: break
        }
        collapseNotch()
    }

    func toggleMenu(display: CGDirectDisplayID) {
        switch notch.state {
        case .idle: notch.set(.menu, on: display)
        case .menu: notch.set(.idle)
        case .completed, .undone, .message, .hint: collapseNotch()
        default: break
        }
    }

    func collapseNotch() {
        collapseTask?.cancel()
        if currentJob != nil, currentPlan != nil, jobTask == nil {
            // A plan is waiting: keep its summary reachable.
            showReviewSummary()
            return
        }
        notch.set(.idle)
    }

    private func scheduleCollapse(after seconds: Double) {
        collapseTask?.cancel()
        collapseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            while let self, self.notch.pointerInside, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled, let self else { return }
            switch self.notch.state {
            case .completed, .undone, .message, .hint: self.notch.set(.idle)
            default: break
            }
        }
    }

    private func notifyIfLong(_ result: ExecutionResult) {
        guard settings.notifyOnCompletion, Date().timeIntervalSince(jobStartedAt) > 20,
              Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = result.summary.prefix(1).uppercased() + result.summary.dropFirst()
        content.body = result.failed.isEmpty ? "Open Activity to review or undo." : "\(result.failed.count) couldn't be moved."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: result.batchID, content: content, trigger: nil))
    }

    /// One-time demonstration after onboarding: the notch opens as if files were dragged to it.
    func playNotchDemo() {
        guard settings.notchEnabled, let display = windows.notchController?.preferredDisplay else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            notch.demo = true
            notch.set(.dragging, on: display)
            try? await Task.sleep(for: .seconds(1.2))
            notch.hoveredTarget = .smartSort
            try? await Task.sleep(for: .seconds(1.4))
            notch.demo = false
            notch.set(.hint("Drag files here to sort them"), on: display)
            scheduleCollapse(after: 5)
        }
    }

    // MARK: - Windows

    func openSettings(_ pane: SettingsPane? = nil) {
        if let pane { settingsPane = pane }
        notch.set(currentPlan != nil ? notch.state : .idle)
        windows.show(.settings)
    }

    func openReview() {
        guard currentPlan != nil else { return }
        windows.show(.review)
    }

    func openActivity() {
        if notch.state == .menu { notch.set(.idle) }
        windows.show(.activity)
    }
}
