import Foundation

public struct ClaudeUsageService {
    private let scanner: ClaudeLogScanner
    private let stateFile: URL

    public init(scanner: ClaudeLogScanner, stateFile: URL) {
        self.scanner = scanner
        self.stateFile = stateFile
    }

    public func daily(since: String, prices: PriceTable, rebuild: Bool = false) throws -> [DailyUsage] {
        var state = rebuild ? ScanState() : ScanState.load(from: stateFile)
        scanner.scan(state: &state, since: since)
        try state.save(to: stateFile)
        return state.days
            .filter { $0.key >= since }
            .sorted { $0.key < $1.key }
            .map { entry in
                let models = entry.value
                    .sorted { $0.key < $1.key }
                    .map { model in
                        ModelUsage(
                            model: model.key,
                            tokens: model.value,
                            cost: prices.price(for: model.key)?.cost(of: model.value) ?? 0
                        )
                    }
                return DailyUsage(day: entry.key, models: models)
            }
    }
}
