import Foundation

/// Ranks the models the user's key can actually use. Nothing here hard-codes a
/// model name: tiers are inferred from naming patterns of the live list.
public enum ModelRegistry {
    public enum Tier: Int, Comparable, Sendable {
        case economy = 0, balanced = 1, strong = 2, best = 3
        public static func < (a: Tier, b: Tier) -> Bool { a.rawValue < b.rawValue }

        public var title: String {
            switch self {
            case .economy: "Lowest cost"
            case .balanced: "Balanced"
            case .strong: "Higher quality"
            case .best: "Best quality"
            }
        }
    }

    /// Families that can't classify files (embeddings, speech, image/video generation, live audio…).
    static let excludedFragments = ["embedding", "tts", "image-generation", "imagen", "veo", "live", "native-audio",
                                    "aqa", "learnlm", "robotics", "computer-use", "gemma", "genie", "decision",
                                    "omni", "translate", "lyria", "-image"]

    public static func isSuitable(_ m: GeminiModel) -> Bool {
        let id = m.modelID.lowercased()
        guard id.hasPrefix("gemini"), m.supportedGenerationMethods?.contains("generateContent") ?? true else { return false }
        return !excludedFragments.contains { id.contains($0) }
    }

    public static func tier(_ id: String) -> Tier {
        let s = id.lowercased()
        if s.contains("flash-lite") || s.contains("flash-8b") || s.contains("nano") { return .economy }
        if s.contains("flash") || s.contains("hydrogen") { return .balanced }
        if s.contains("neon") { return .strong }
        if s.contains("pro") || s.contains("carbon") || s.contains("ultra") { return .best }
        return .strong
    }

    public static func isStable(_ id: String) -> Bool {
        let s = id.lowercased()
        return !(s.contains("preview") || s.contains("exp") || s.contains("latest") || s.contains("-001-tuning"))
    }

    /// Numeric generation, e.g. "gemini-3.5-flash-lite" → 3.5.
    public static func generation(_ id: String) -> Double {
        let s = id.lowercased()
        guard let r = s.range(of: #"gemini-(\d+(\.\d+)?)"#, options: .regularExpression) else { return 0 }
        return Double(s[r].dropFirst("gemini-".count)) ?? 0
    }

    public static func suitableModels(_ models: [GeminiModel]) -> [GeminiModel] {
        models.filter(isSuitable).sorted {
            let ta = tier($0.modelID), tb = tier($1.modelID)
            if ta != tb { return ta < tb }
            let ga = generation($0.modelID), gb = generation($1.modelID)
            if ga != gb { return ga > gb }
            return $0.modelID < $1.modelID
        }
    }

    /// Cheapest current stable model; falls back up the tiers, then to previews.
    public static func automaticChoice(_ models: [GeminiModel]) -> GeminiModel? {
        let suitable = suitableModels(models)
        for stableOnly in [true, false] {
            for t in [Tier.economy, .balanced, .strong, .best] {
                let candidates = suitable.filter { tier($0.modelID) == t && (!stableOnly || isStable($0.modelID)) }
                if let best = candidates.max(by: { generation($0.modelID) < generation($1.modelID) }) { return best }
            }
        }
        return suitable.first
    }
}

/// Dated price list shipped with the app, used only for estimates.
public struct PriceTable: Codable, Sendable {
    public struct Price: Codable, Sendable {
        public var inputPerMillion: Double
        public var outputPerMillion: Double
        enum CodingKeys: String, CodingKey {
            case inputPerMillion = "input_per_million"
            case outputPerMillion = "output_per_million"
        }
    }

    public var verifiedOn: String
    public var currency: String
    public var source: String
    public var models: [String: Price]

    enum CodingKeys: String, CodingKey {
        case verifiedOn = "verified_on"
        case currency, source, models
    }

    /// Built-in prices, overridable by `~/Library/Application Support/Sort/model-prices.json`
    /// (same format) so users can update estimates without a new release.
    public static func bundled() -> PriceTable? {
        let base = ProcessInfo.processInfo.environment["SORT_SUPPORT_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("Sort")
        if let base, let data = try? Data(contentsOf: base.appendingPathComponent("model-prices.json")),
           let table = try? JSONDecoder().decode(PriceTable.self, from: data) {
            return table
        }
        return try? JSONDecoder().decode(PriceTable.self, from: Data(builtInJSON.utf8))
    }

    static let builtInJSON = #"""
{
  "verified_on": "2026-12-08",
  "currency": "USD",
  "source": "https://aistudio.google.com/docs/pricing (standard tier, per 1M tokens). Estimates only — Google bills you directly.",
  "models": {
    "gemini-3.5-flash-lite": { "input_per_million": 0.30, "output_per_million": 2.50 },
    "gemini-3.1-flash-lite": { "input_per_million": 0.25, "output_per_million": 1.50 },
    "gemini-2.5-flash-lite": { "input_per_million": 0.10, "output_per_million": 0.40 },
    "gemini-3.8-flash": { "input_per_million": 0.75, "output_per_million": 3.75 },
    "gemini-3.6-flash": { "input_per_million": 0.75, "output_per_million": 3.75 },
    "gemini-3-flash-preview": { "input_per_million": 0.50, "output_per_million": 3.00 },
    "gemini-3.1-pro-preview": { "input_per_million": 2.00, "output_per_million": 12.00 },
    "gemini-4-hydrogen": { "input_per_million": 1.50, "output_per_million": 7.50 },
    "gemini-4-neon": { "input_per_million": 3.00, "output_per_million": 15.00 },
    "gemini-4-carbon": { "input_per_million": 4.00, "output_per_million": 20.00 }
  }
}
"""#

    /// Longest matching prefix, so "gemini-3.5-flash-lite-001" uses "gemini-3.5-flash-lite".
    public func price(for model: String) -> Price? {
        if let exact = models[model] { return exact }
        return models.filter { model.hasPrefix($0.key) }.max(by: { $0.key.count < $1.key.count })?.value
    }

    public func estimate(model: String, inputTokens: Int, outputTokens: Int) -> Double? {
        guard let p = price(for: model) else { return nil }
        return Double(inputTokens) / 1_000_000 * p.inputPerMillion + Double(outputTokens) / 1_000_000 * p.outputPerMillion
    }
}
