import Foundation

public struct ClaudeUsageService {
    private let scanner: ClaudeLogScanner
    private let stateFile: URL

    public init(scanner: ClaudeLogScanner, stateFile: URL) {
        self.scanner = scanner
        self.stateFile = stateFile
    }

    public func daily(since: String, prices: PriceTable, rebuild: Bool = false) throws -> [DailyUsage] {
        var state = ScanState()
        if !rebuild {
            state = ScanState.load(from: stateFile)
            restoreFromBackupIfEmpty(&state)
        }
        scanner.scan(state: &state, since: since)
        try state.save(to: stateFile)
        backupStateIfStale(days: state.days.count)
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

    private func restoreFromBackupIfEmpty(_ state: inout ScanState) {
        let backup = stateFile.appendingPathExtension("bak")
        guard state.days.isEmpty, FileManager.default.fileExists(atPath: backup.path) else {
            return
        }
        let saved = ScanState.load(from: backup)
        state.days = saved.days
        state.seen = saved.seen
    }

    private func backupStateIfStale(days: Int) {
        let backup = stateFile.appendingPathExtension("bak")
        if let modified = (try? FileManager.default.attributesOfItem(atPath: backup.path))?[.modificationDate] as? Date,
           Date().timeIntervalSince(modified) < 86_400 {
            return
        }
        guard days >= ScanState.load(from: backup).days.count else {
            return
        }
        try? AtomicWrite.write(Data(contentsOf: stateFile), to: backup)
    }
}
