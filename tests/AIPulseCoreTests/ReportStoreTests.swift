import Foundation
import XCTest
@testable import AIPulseCore

final class ReportStoreTests: XCTestCase {
    private var directory: URL!
    private var file: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aipulse-report-\(UUID().uuidString)", isDirectory: true)
        file = directory.appendingPathComponent("report-v1.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func provider(model: String, day: String, tokens: TokenCounts, cost: Double) -> ProviderUsage {
        UsageAggregator.provider(
            daily: [DailyUsage(day: day, models: [ModelUsage(model: model, tokens: tokens, cost: cost)])],
            today: day,
            weeklyResetsAt: "2026-10-06T09:00:00+00:00",
            periods: Periods(timeZone: TimeZone(identifier: "Europe/Prague")!)
        )
    }

    private func report(schemaVersion: Int = UsageReport.schemaVersion) -> UsageReport {
        UsageReport(
            schemaVersion: schemaVersion,
            generatedAt: "2026-10-05T08:00:00.123Z",
            claude: provider(
                model: "claude-opus-5-5",
                day: "2026-10-05",
                tokens: TokenCounts(input: 1400, output: 395, cacheCreation: 58000, cacheRead: 449000),
                cost: 3.27
            ),
            codex: provider(
                model: "gpt-5",
                day: "2026-10-04",
                tokens: TokenCounts(input: 900, output: 120, cacheCreation: 0, cacheRead: 5000),
                cost: 0.12
            ),
            limits: LimitsState(
                session: LimitWindow(percent: 30, resetsAt: "2026-10-05T12:00:00Z"),
                weekly: LimitWindow(percent: 6, resetsAt: "2026-10-06T09:00:00+00:00"),
                fetchedAt: "2026-10-05T08:00:00Z",
                lastTryAt: "2026-10-05T08:00:00Z",
                stale: nil
            ),
            services: [
                "anthropic": ServiceStatus(
                    indicator: "none",
                    description: "All Systems Operational",
                    components: [ServiceComponent(id: "c1", name: "API", status: "operational")],
                    incidents: []
                ),
                "openai": ServiceStatus(
                    indicator: "minor",
                    description: "Degraded",
                    components: [],
                    incidents: [ServiceIncident(name: "Pomalé odpovědi", status: "investigating", impact: "minor")]
                ),
            ],
            auth: [
                "claude": ProviderAuth(loggedIn: true, email: "user@example.com", subscriptionType: "max", method: "oauth", account: nil),
                "codex": ProviderAuth(loggedIn: false, email: nil, subscriptionType: nil, method: nil, account: nil),
            ],
            errors: [ReportError(source: "codex", message: "načtení selhalo")]
        )
    }

    func testRoundTripKeepsFullReport() throws {
        let store = ReportStore(file: file)
        let original = report()
        try store.save(original)
        XCTAssertEqual(store.load(), original)
    }

    func testMissingFileLoadsNil() {
        XCTAssertNil(ReportStore(file: file).load())
    }

    func testCorruptedFileLoadsNil() throws {
        try Data("{nope".utf8).write(to: file)
        XCTAssertNil(ReportStore(file: file).load())
    }

    func testOtherSchemaVersionLoadsNil() throws {
        let store = ReportStore(file: file)
        try store.save(report(schemaVersion: 2))
        XCTAssertNil(store.load())
    }
}
