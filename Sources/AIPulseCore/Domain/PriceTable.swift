public struct ModelPrice: Codable, Equatable, Sendable {
    public var input: Double
    public var output: Double
    public var cacheCreation: Double
    public var cacheRead: Double

    public init(input: Double, output: Double, cacheCreation: Double, cacheRead: Double) {
        self.input = input
        self.output = output
        self.cacheCreation = cacheCreation
        self.cacheRead = cacheRead
    }

    public func cost(of t: TokenCounts) -> Double {
        Double(t.input) * input
            + Double(t.output) * output
            + Double(t.cacheCreation) * cacheCreation
            + Double(t.cacheRead) * cacheRead
    }
}

public struct PriceTable: Equatable, Sendable {
    private let prices: [String: ModelPrice]

    public init(prices: [String: ModelPrice]) {
        self.prices = prices
    }

    public func price(for model: String) -> ModelPrice? {
        prices[model] ?? prices["anthropic/" + model]
    }
}
