import Foundation

public struct UsageTotals: Codable, Equatable, Sendable {
    public var input: Int
    public var output: Int
    public var cacheCreation: Int
    public var cacheRead: Int
    public var cost: Double

    public var cache: Int { cacheCreation + cacheRead }
    public var total: Int { input + output + cacheCreation + cacheRead }

    public static let zero = UsageTotals(tokens: .zero, cost: 0)

    public init(tokens: TokenCounts, cost: Double) {
        self.input = tokens.input
        self.output = tokens.output
        self.cacheCreation = tokens.cacheCreation
        self.cacheRead = tokens.cacheRead
        self.cost = cost
    }

    public static func + (l: UsageTotals, r: UsageTotals) -> UsageTotals {
        UsageTotals(
            tokens: TokenCounts(
                input: l.input + r.input,
                output: l.output + r.output,
                cacheCreation: l.cacheCreation + r.cacheCreation,
                cacheRead: l.cacheRead + r.cacheRead
            ),
            cost: l.cost + r.cost
        )
    }
}

public struct PeriodUsage: Codable, Equatable, Sendable {
    public var key: String
    public var totals: UsageTotals
}

public struct ModelTotal: Codable, Equatable, Sendable {
    public var model: String
    public var totals: UsageTotals
}

public struct WeekdayTotal: Codable, Equatable, Sendable {
    public var weekday: Int
    public var totals: UsageTotals
    public var days: Int
}

public struct ProviderUsage: Codable, Equatable, Sendable {
    public var totals: UsageTotals
    public var daily: [PeriodUsage]
    public var weekly: [PeriodUsage]
    public var monthly: [PeriodUsage]
    public var byModel: [ModelTotal]
    public var byWeekday: [WeekdayTotal]
    public var currentWeekByModel: [ModelTotal]
    public var limitWindowByWeekday: [WeekdayTotal]?
}

public struct ReportError: Codable, Equatable, Sendable {
    public var source: String
    public var message: String
}

public struct UsageReport: Codable, Equatable, Sendable {
    public static let schemaVersion = 1

    public var schemaVersion: Int
    public var generatedAt: String
    public var claude: ProviderUsage
    public var codex: ProviderUsage?
    public var limits: LimitsState?
    public var services: [String: ServiceStatus]
    public var auth: [String: ProviderAuth]
    public var errors: [ReportError]
}
