import Foundation

public struct ReportStore {
    private let file: URL

    public init(file: URL) {
        self.file = file
    }

    public func load() -> UsageReport? {
        guard
            let data = try? Data(contentsOf: file),
            let report = try? JSONDecoder().decode(UsageReport.self, from: data),
            report.schemaVersion == UsageReport.schemaVersion
        else {
            return nil
        }
        return report
    }

    public func save(_ report: UsageReport) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try AtomicWrite.write(encoder.encode(report), to: file)
    }
}
