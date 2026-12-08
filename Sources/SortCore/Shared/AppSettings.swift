import Foundation

/// App-wide, non-secret preferences. Secrets live in the Keychain only.
public struct AppSettings: Codable, Sendable, Hashable {
    public var onboardingCompleted = false
    /// nil = automatic (cheapest current model).
    public var selectedModel: String?
    public var resolvedAutomaticModel: String?
    public var knownModels: [String] = []
    public var apiKeyValidatedAt: Date?
    public var usageLimits = UsageLimits()
    public var notchEnabled = true
    public var menuBarIconEnabled = true
    public var notifyOnCompletion = true
    public var completionCollapseSeconds: Double = 6
    /// Phase 2: user-supplied Google Cloud desktop OAuth client ID.
    public var driveOAuthClientID: String?

    public init() {}

    public var effectiveModel: String? { selectedModel ?? resolvedAutomaticModel }

    static let key = "app.sort.settings.v1"

    public static func load(_ defaults: UserDefaults = .standard) -> AppSettings {
        guard let data = defaults.data(forKey: key),
              let s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return s
    }

    public func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

extension AppSettings {
    public init(from decoder: Decoder) throws {
        // Tolerant decoding: unknown/missing keys fall back to defaults across versions.
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        onboardingCompleted = (try? c.decode(Bool.self, forKey: .onboardingCompleted)) ?? onboardingCompleted
        selectedModel = try? c.decodeIfPresent(String.self, forKey: .selectedModel)
        resolvedAutomaticModel = try? c.decodeIfPresent(String.self, forKey: .resolvedAutomaticModel)
        knownModels = (try? c.decode([String].self, forKey: .knownModels)) ?? []
        apiKeyValidatedAt = try? c.decodeIfPresent(Date.self, forKey: .apiKeyValidatedAt)
        usageLimits = (try? c.decode(UsageLimits.self, forKey: .usageLimits)) ?? usageLimits
        notchEnabled = (try? c.decode(Bool.self, forKey: .notchEnabled)) ?? notchEnabled
        menuBarIconEnabled = (try? c.decode(Bool.self, forKey: .menuBarIconEnabled)) ?? menuBarIconEnabled
        notifyOnCompletion = (try? c.decode(Bool.self, forKey: .notifyOnCompletion)) ?? notifyOnCompletion
        completionCollapseSeconds = (try? c.decode(Double.self, forKey: .completionCollapseSeconds)) ?? completionCollapseSeconds
        driveOAuthClientID = try? c.decodeIfPresent(String.self, forKey: .driveOAuthClientID)
    }
}
