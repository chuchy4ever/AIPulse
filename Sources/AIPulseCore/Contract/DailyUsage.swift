public struct ModelUsage: Equatable, Sendable {
    public let model: String
    public let tokens: TokenCounts
    public let cost: Double

    public init(model: String, tokens: TokenCounts, cost: Double) {
        self.model = model
        self.tokens = tokens
        self.cost = cost
    }
}

public struct DailyUsage: Equatable, Sendable {
    public let day: String
    public let models: [ModelUsage]
    public var tokens: TokenCounts
    public var cost: Double

    public init(day: String, models: [ModelUsage]) {
        self.day = day
        self.models = models
        self.tokens = models.reduce(TokenCounts.zero) { $0 + $1.tokens }
        self.cost = models.reduce(0) { $0 + $1.cost }
    }
}
