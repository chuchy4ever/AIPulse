public struct TokenCounts: Codable, Equatable, Sendable {
    public var input: Int
    public var output: Int
    public var cacheCreation: Int
    public var cacheRead: Int

    public var total: Int { input + output + cacheCreation + cacheRead }

    public static let zero = TokenCounts(input: 0, output: 0, cacheCreation: 0, cacheRead: 0)

    public init(input: Int, output: Int, cacheCreation: Int, cacheRead: Int) {
        self.input = input
        self.output = output
        self.cacheCreation = cacheCreation
        self.cacheRead = cacheRead
    }

    public static func + (l: TokenCounts, r: TokenCounts) -> TokenCounts {
        TokenCounts(
            input: l.input + r.input,
            output: l.output + r.output,
            cacheCreation: l.cacheCreation + r.cacheCreation,
            cacheRead: l.cacheRead + r.cacheRead
        )
    }
}
