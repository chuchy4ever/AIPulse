import Foundation
import XCTest
import AIPulseCore

final class ClaudeUsageTests: XCTestCase {
    private var root: URL!
    private let utc = TimeZone(identifier: "UTC")!
    private let pricing = PriceTable(prices: [
        "claude-opus-5-5": ModelPrice(input: 0.00001, output: 0.00005, cacheCreation: 0.0000125, cacheRead: 0.000001),
    ])
    private let usageA: [String: Any] = ["input_tokens": 1000, "output_tokens": 200, "cache_creation_input_tokens": 3000, "cache_read_input_tokens": 10000]
    private let usageB: [String: Any] = ["input_tokens": 500, "output_tokens": 100, "cache_read_input_tokens": 2000]

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("aipulse-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("claude/projects/p1/subagents"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testSumsAndCostFromSmallPricing() throws {
        try write("p1/main.jsonl",
                  record("2026-12-10T12:00:00Z", "claude-opus-5-5", usageA, id: "m1", requestId: "r1"),
                  record("2026-12-11T12:00:00Z", "claude-opus-5-5", usageB, id: "m2", requestId: "r2"),
                  record("2026-11-30T12:00:00Z", "claude-opus-5-5", ["input_tokens": 9999], id: "m0", requestId: "r0"))
        let out = try daily()
        assertDays(out, [
            DailyUsage(day: "2026-12-10", models: [
                ModelUsage(model: "claude-opus-5-5", tokens: TokenCounts(input: 1000, output: 200, cacheCreation: 3000, cacheRead: 10000), cost: 0.0675),
            ]),
            DailyUsage(day: "2026-12-11", models: [
                ModelUsage(model: "claude-opus-5-5", tokens: TokenCounts(input: 500, output: 100, cacheCreation: 0, cacheRead: 2000), cost: 0.012),
            ]),
        ])
    }

    func testDeduplicatesSameMessageAndRequestAcrossFiles() throws {
        try write("p1/main.jsonl",
                  record("2026-12-10T12:00:00Z", "claude-opus-5-5", usageA, id: "m1", requestId: "r1"),
                  record("2026-12-10T12:00:00Z", "claude-opus-5-5", usageA, id: "m1", requestId: "r1"))
        try write("p1/subagents/agent-1.jsonl",
                  record("2026-12-10T12:00:00Z", "claude-opus-5-5", usageA, id: "m1", requestId: "r1"),
                  record("2026-12-10T12:01:00Z", "claude-opus-5-5", ["input_tokens": 50, "output_tokens": 5], id: "m3", requestId: "r3"))
        try write("p1/main.jsonl",
                  record("2026-12-10T12:02:00Z", "claude-opus-5-5", ["input_tokens": 7]),
                  record("2026-12-10T12:02:00Z", "claude-opus-5-5", ["input_tokens": 7]))
        let out = try daily()
        assertDays(out, [
            DailyUsage(day: "2026-12-10", models: [
                ModelUsage(model: "claude-opus-5-5", tokens: TokenCounts(input: 1064, output: 205, cacheCreation: 3000, cacheRead: 10000), cost: 0.06839),
            ]),
        ])
    }

    func testIncrementalCountsOnlyNewCompleteLines() throws {
        try write("p1/main.jsonl", record("2026-12-10T12:00:00Z", "claude-opus-5-5", usageA, id: "m1", requestId: "r1"))
        let first = try daily()
        XCTAssertEqual(first.first?.tokens.input, 1000)
        assertDays(try daily(), first)

        try write("p1/main.jsonl", record("2026-12-10T13:00:00Z", "claude-opus-5-5", ["input_tokens": 7, "output_tokens": 3], id: "m4", requestId: "r4"))
        let third = try daily()
        assertDays(third, [
            DailyUsage(day: "2026-12-10", models: [
                ModelUsage(model: "claude-opus-5-5", tokens: TokenCounts(input: 1007, output: 203, cacheCreation: 3000, cacheRead: 10000), cost: 0.06772),
            ]),
        ])

        let partial = record("2026-12-10T14:00:00Z", "claude-opus-5-5", ["input_tokens": 100], id: "m5", requestId: "r5")
        try appendRaw(partial, to: "p1/main.jsonl")
        assertDays(try daily(), third)

        try appendRaw("\n", to: "p1/main.jsonl")
        assertDays(try daily(), [
            DailyUsage(day: "2026-12-10", models: [
                ModelUsage(model: "claude-opus-5-5", tokens: TokenCounts(input: 1107, output: 203, cacheCreation: 3000, cacheRead: 10000), cost: 0.06872),
            ]),
        ])
    }

    func testLongLineWithoutUsageIsSkipped() throws {
        let blob = "{\"type\":\"attachment\",\"data\":\"" + String(repeating: "A", count: 1_100_000) + "\"}"
        try write("p1/main.jsonl", blob, record("2026-12-10T12:00:00Z", "claude-opus-5-5", usageA, id: "m1", requestId: "r1"))
        assertDays(try daily(), [
            DailyUsage(day: "2026-12-10", models: [
                ModelUsage(model: "claude-opus-5-5", tokens: TokenCounts(input: 1000, output: 200, cacheCreation: 3000, cacheRead: 10000), cost: 0.0675),
            ]),
        ])
    }

    func testSyntheticSkippedAndUnknownModelCostsZero() throws {
        try write("p1/main.jsonl",
                  record("2026-12-10T12:00:00Z", "<synthetic>", ["input_tokens": 999], id: "m9", requestId: "r9"),
                  record("2026-12-10T12:00:00Z", "claude-unknown-9", ["input_tokens": 100, "output_tokens": 100], id: "m8", requestId: "r8"))
        assertDays(try daily(), [
            DailyUsage(day: "2026-12-10", models: [
                ModelUsage(model: "claude-unknown-9", tokens: TokenCounts(input: 100, output: 100, cacheCreation: 0, cacheRead: 0), cost: 0),
            ]),
        ])
    }

    func testDayUsesLocalTimezone() throws {
        try write("p1/main.jsonl", record("2026-12-13T23:30:00Z", "claude-opus-5-5", ["input_tokens": 1], id: "m1", requestId: "r1"))
        let prague = TimeZone(identifier: "Europe/Prague")!
        let out = try daily(timeZone: prague)
        assertDays(out, [
            DailyUsage(day: "2026-12-14", models: [
                ModelUsage(model: "claude-opus-5-5", tokens: TokenCounts(input: 1, output: 0, cacheCreation: 0, cacheRead: 0), cost: 0.00001),
            ]),
        ])
    }

    func testMissingProjectsDirGivesEmptyOutput() throws {
        let out = try daily(projects: root.appendingPathComponent("none"))
        XCTAssertEqual(out, [])
    }

    func testPriceChangeAfterScanChangesCostWithoutRebuild() throws {
        try write("p1/main.jsonl", record("2026-12-10T12:00:00Z", "claude-opus-5-5", usageA, id: "m1", requestId: "r1"))
        let withoutPrices = try daily(prices: PriceTable(prices: [:]))
        XCTAssertEqual(withoutPrices.first?.cost, 0)
        assertDays(try daily(), [
            DailyUsage(day: "2026-12-10", models: [
                ModelUsage(model: "claude-opus-5-5", tokens: TokenCounts(input: 1000, output: 200, cacheCreation: 3000, cacheRead: 10000), cost: 0.0675),
            ]),
        ])
    }

    func testScanStateRoundTripThroughFile() throws {
        let file = root.appendingPathComponent("state.json")
        let state = ScanState(
            files: ["/a/b.jsonl": FileMark(size: 120, mtime: 1_765_000_000.5, offset: 100)],
            days: ["2026-12-10": ["claude-opus-5-5": TokenCounts(input: 1, output: 2, cacheCreation: 3, cacheRead: 4)]],
            seen: ["2026-12-10": ["m1:r1"]]
        )
        try state.save(to: file)
        XCTAssertEqual(ScanState.load(from: file), state)
    }

    func testCorruptStateFileLoadsAsEmpty() throws {
        let file = root.appendingPathComponent("state.json")
        try Data("not json {".utf8).write(to: file)
        XCTAssertEqual(ScanState.load(from: file), ScanState())
    }

    func testLocalDayFromZuluAndOffsetAndFractionalTimestamps() {
        let prague = TimeZone(identifier: "Europe/Prague")!
        XCTAssertEqual(LocalDay.from(timestamp: "2026-12-13T23:30:00Z", timeZone: prague), "2026-12-14")
        XCTAssertEqual(LocalDay.from(timestamp: "2026-12-13T23:30:00.123+00:00", timeZone: prague), "2026-12-14")
        XCTAssertNil(LocalDay.from(timestamp: "nesmysl", timeZone: prague))
    }

    func testOverwrittenFileWithoutNewlineAtOffsetRecountsWholeContent() throws {
        try write("p1/main.jsonl", record("2026-12-10T12:00:00Z", "claude-opus-5-5", usageA, id: "m1", requestId: "r1"))
        XCTAssertEqual(try daily().first?.tokens.input, 1000)
        let replacement = [
            record("2026-12-10T12:05:00Z", "claude-opus-5-5", ["input_tokens": 77], id: String(repeating: "x", count: 400), requestId: "r7"),
            record("2026-12-10T12:06:00Z", "claude-opus-5-5", usageB, id: "m2", requestId: "r2"),
        ].map { $0 + "\n" }.joined()
        try Data(replacement.utf8).write(to: root.appendingPathComponent("claude/projects/p1/main.jsonl"))
        XCTAssertEqual(try daily().first?.tokens, TokenCounts(input: 1577, output: 300, cacheCreation: 3000, cacheRead: 12000))
    }

    func testLineAboveSkipThresholdWithoutUsageIsSkippedAndNextUsageCounted() throws {
        let blob = "{\"type\":\"attachment\",\"data\":\"" + String(repeating: "A", count: 10 << 20) + "\"}"
        try write("p1/main.jsonl", blob, record("2026-12-10T12:00:00Z", "claude-opus-5-5", usageA, id: "m1", requestId: "r1"))
        XCTAssertEqual(try daily().first?.tokens, TokenCounts(input: 1000, output: 200, cacheCreation: 3000, cacheRead: 10000))
        let state = ScanState.load(from: root.appendingPathComponent("state.json"))
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("claude/projects/p1/main.jsonl").path)[.size] as? Int)
        XCTAssertEqual(state.files.values.first?.offset, size)
    }

    func testDailyWritesBackupOfStateAndKeepsItForADay() throws {
        try write("p1/main.jsonl", record("2026-12-10T12:00:00Z", "claude-opus-5-5", usageA, id: "m1", requestId: "r1"))
        _ = try daily()
        let stateFile = root.appendingPathComponent("state.json")
        let backup = root.appendingPathComponent("state.json.bak")
        let firstState = try Data(contentsOf: stateFile)
        XCTAssertEqual(try Data(contentsOf: backup), firstState)
        let backupDate = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: backup.path)[.modificationDate] as? Date)

        try write("p1/main.jsonl", record("2026-12-10T13:00:00Z", "claude-opus-5-5", ["input_tokens": 7], id: "m4", requestId: "r4"))
        _ = try daily()

        XCTAssertNotEqual(try Data(contentsOf: stateFile), firstState)
        XCTAssertEqual(try Data(contentsOf: backup), firstState)
        XCTAssertEqual(try XCTUnwrap(FileManager.default.attributesOfItem(atPath: backup.path)[.modificationDate] as? Date), backupDate)
    }

    func testLongAssistantLineWithUsageAtEndIsCounted() throws {
        let padding = String(repeating: "A", count: 10 << 20)
        let line = "{\"type\":\"assistant\",\"timestamp\":\"2026-12-10T12:00:00Z\",\"requestId\":\"r1\",\"message\":{\"id\":\"m1\",\"model\":\"claude-opus-5-5\",\"content\":\""
            + padding
            + "\",\"usage\":{\"input_tokens\":1000,\"output_tokens\":200,\"cache_creation_input_tokens\":3000,\"cache_read_input_tokens\":10000}}}"
        try write("p1/main.jsonl", line)
        XCTAssertEqual(try daily().first?.tokens, TokenCounts(input: 1000, output: 200, cacheCreation: 3000, cacheRead: 10000))
    }

    func testEmptyStateRestoresDaysFromBackupWithoutDoubleCounting() throws {
        try write("p1/main.jsonl", record("2026-12-10T12:00:00Z", "claude-opus-5-5", usageA, id: "m1", requestId: "r1"))
        let oneInput = TokenCounts(input: 1, output: 0, cacheCreation: 0, cacheRead: 0)
        let backup = ScanState(
            files: [:],
            days: [
                "2026-12-02": ["claude-opus-5-5": oneInput],
                "2026-12-03": ["claude-opus-5-5": oneInput],
                "2026-12-04": ["claude-opus-5-5": oneInput],
                "2026-12-05": ["claude-opus-5-5": oneInput],
                "2026-12-10": ["claude-opus-5-5": TokenCounts(input: 1000, output: 200, cacheCreation: 3000, cacheRead: 10000)],
            ],
            seen: ["2026-12-10": ["m1:r1"]]
        )
        try backup.save(to: root.appendingPathComponent("state.json.bak"))

        assertDays(try daily(), [
            DailyUsage(day: "2026-12-02", models: [ModelUsage(model: "claude-opus-5-5", tokens: oneInput, cost: 0.00001)]),
            DailyUsage(day: "2026-12-03", models: [ModelUsage(model: "claude-opus-5-5", tokens: oneInput, cost: 0.00001)]),
            DailyUsage(day: "2026-12-04", models: [ModelUsage(model: "claude-opus-5-5", tokens: oneInput, cost: 0.00001)]),
            DailyUsage(day: "2026-12-05", models: [ModelUsage(model: "claude-opus-5-5", tokens: oneInput, cost: 0.00001)]),
            DailyUsage(day: "2026-12-10", models: [
                ModelUsage(model: "claude-opus-5-5", tokens: TokenCounts(input: 1000, output: 200, cacheCreation: 3000, cacheRead: 10000), cost: 0.0675),
            ]),
        ])
    }

    func testStaleBackupWithMoreDaysIsNotOverwrittenByLessHistory() throws {
        let stateFile = root.appendingPathComponent("state.json")
        let backupFile = root.appendingPathComponent("state.json.bak")
        let oneInput = TokenCounts(input: 1, output: 0, cacheCreation: 0, cacheRead: 0)
        try ScanState(
            files: [:],
            days: [
                "2026-12-02": ["claude-opus-5-5": oneInput],
                "2026-12-03": ["claude-opus-5-5": oneInput],
                "2026-12-04": ["claude-opus-5-5": oneInput],
                "2026-12-05": ["claude-opus-5-5": oneInput],
                "2026-12-10": ["claude-opus-5-5": oneInput],
            ],
            seen: [:]
        ).save(to: backupFile)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-2 * 86_400)], ofItemAtPath: backupFile.path)
        let originalBackup = try Data(contentsOf: backupFile)
        try ScanState(files: [:], days: ["2026-12-10": ["claude-opus-5-5": oneInput]], seen: [:]).save(to: stateFile)

        _ = try daily()

        XCTAssertEqual(try Data(contentsOf: backupFile), originalBackup)
    }

    private func daily(
        prices: PriceTable? = nil,
        rebuild: Bool = false,
        timeZone: TimeZone? = nil,
        projects: URL? = nil
    ) throws -> [DailyUsage] {
        let projectsDirectory = projects ?? root.appendingPathComponent("claude/projects", isDirectory: true)
        let service = ClaudeUsageService(
            scanner: ClaudeLogScanner(projectsDirectory: projectsDirectory, timeZone: timeZone ?? utc),
            stateFile: root.appendingPathComponent("state.json")
        )
        return try service.daily(since: "2026-12-01", prices: prices ?? pricing, rebuild: rebuild)
    }

    private func record(_ stamp: String, _ model: String, _ usage: [String: Any], id: String? = nil, requestId: String? = nil) -> String {
        var message: [String: Any] = ["model": model, "usage": usage]
        if let id {
            message["id"] = id
        }
        var rec: [String: Any] = ["type": "assistant", "timestamp": stamp, "message": message]
        if let requestId {
            rec["requestId"] = requestId
        }
        let data = try! JSONSerialization.data(withJSONObject: rec, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private func write(_ relative: String, _ lines: String...) throws {
        try appendRaw(lines.map { $0 + "\n" }.joined(), to: relative)
    }

    private func appendRaw(_ text: String, to relative: String) throws {
        let url = root.appendingPathComponent("claude/projects/" + relative)
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    private func assertDays(_ actual: [DailyUsage], _ expected: [DailyUsage], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.count, expected.count, file: file, line: line)
        for (a, e) in zip(actual, expected) {
            XCTAssertEqual(a.day, e.day, file: file, line: line)
            XCTAssertEqual(a.tokens, e.tokens, file: file, line: line)
            XCTAssertEqual(a.cost, e.cost, accuracy: 1e-9, file: file, line: line)
            XCTAssertEqual(a.models.map(\.model), e.models.map(\.model), file: file, line: line)
            XCTAssertEqual(a.models.map(\.tokens), e.models.map(\.tokens), file: file, line: line)
            for (am, em) in zip(a.models, e.models) {
                XCTAssertEqual(am.cost, em.cost, accuracy: 1e-9, file: file, line: line)
            }
        }
    }
}
