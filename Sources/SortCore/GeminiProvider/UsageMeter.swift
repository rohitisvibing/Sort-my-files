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
