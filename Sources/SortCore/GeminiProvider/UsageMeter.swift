import Foundation

public struct UsageLimits: Codable, Sendable, Hashable {
    /// 0 = no limit.
    public var dailyRequests: Int
    public var dailyTokens: Int
    public var monthlyCostLimit: Double

    public init(dailyRequests: Int = 500, dailyTokens: Int = 2_000_000, monthlyCostLimit: Double = 0) {
        self.dailyRequests = dailyRequests
        self.dailyTokens = dailyTokens
        self.monthlyCostLimit = monthlyCostLimit
    }
}

public struct UsageSummary: Sendable, Hashable {
    public var requests: Int
    public var inputTokens: Int
    public var outputTokens: Int
    public var estimatedCost: Double?
    public var totalTokens: Int { inputTokens + outputTokens }

    public init(requests: Int, inputTokens: Int, outputTokens: Int, estimatedCost: Double?) {
        self.requests = requests
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.estimatedCost = estimatedCost
    }
}

/// Records API usage locally and enforces the user's limits before each call.
public final class UsageMeter: Sendable {
    let db: Database
    let prices: PriceTable?

    public init(db: Database, prices: PriceTable? = PriceTable.bundled()) {
        self.db = db
        self.prices = prices
    }

    static func day(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    public func record(model: String, inputTokens: Int, outputTokens: Int) {
        _ = try? db.execute("""
            INSERT INTO api_usage (day, model, requests, input_tokens, output_tokens) VALUES (?, ?, 1, ?, ?)
            ON CONFLICT(day, model) DO UPDATE SET requests = requests + 1,
                input_tokens = input_tokens + excluded.input_tokens, output_tokens = output_tokens + excluded.output_tokens
            """, [Self.day(), model, inputTokens, outputTokens])
    }

    public func summary(since: Date) -> UsageSummary {
        let rows = (try? db.query("SELECT model, SUM(requests) r, SUM(input_tokens) i, SUM(output_tokens) o FROM api_usage WHERE day >= ? GROUP BY model",
                                  [Self.day(since)])) ?? []
        var s = UsageSummary(requests: 0, inputTokens: 0, outputTokens: 0, estimatedCost: nil)
        var cost: Double = 0
        var anyPriced = false
        for row in rows {
            let model = row["model"]?.string ?? ""
            let i = Int(row["i"]?.int ?? 0), o = Int(row["o"]?.int ?? 0)
            s.requests += Int(row["r"]?.int ?? 0)
            s.inputTokens += i
            s.outputTokens += o
            if let c = prices?.estimate(model: model, inputTokens: i, outputTokens: o) {
                cost += c; anyPriced = true
            }
        }
        s.estimatedCost = anyPriced ? cost : nil
        return s
    }

    public func today() -> UsageSummary { summary(since: Calendar.current.startOfDay(for: Date())) }

    public func thisMonth() -> UsageSummary {
        let start = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
        return summary(since: start)
    }

    public func check(_ limits: UsageLimits) throws {
        let t = today()
        if limits.dailyRequests > 0 && t.requests >= limits.dailyRequests { throw SortError.usageLimitReached }
        if limits.dailyTokens > 0 && t.totalTokens >= limits.dailyTokens { throw SortError.usageLimitReached }
        if limits.monthlyCostLimit > 0, let cost = thisMonth().estimatedCost, cost >= limits.monthlyCostLimit {
            throw SortError.usageLimitReached
        }
    }

    public func reset() throws {
        try db.execute("DELETE FROM api_usage")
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
  "verified_on": "2026-12-10",
  "currency": "USD",
  "source": "https://aistudio.google.com/docs/pricing and /docs/models/gemini-decision-1 (paid tier, per 1M tokens; the free tier is free of charge). Older models stay listed for past usage. Estimates only — Google bills you directly.",
  "models": {
    "gemini-decision-1": { "input_per_million": 0.10, "output_per_million": 0 },
    "gemini-3.5-flash-lite": { "input_per_million": 0.30, "output_per_million": 2.50 },
    "gemini-3.1-flash-lite": { "input_per_million": 0.25, "output_per_million": 1.50 },
    "gemini-2.5-flash-lite": { "input_per_million": 0.10, "output_per_million": 0.40 }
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
