import Foundation
import XCTest
@testable import AIPulseCore

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) {
        storage = value
    }

    var value: Value {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }

    func mutate<T>(_ body: (inout Value) -> T) -> T {
        lock.withLock { body(&storage) }
    }
}

private enum StubFailure: Error {
    case boom
}

final class CollectorTests: XCTestCase {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-10-05T10:00:00Z")!

    private static let anthropicStatus = ServiceStatus(
        indicator: "none",
        description: "All Systems Operational",
        components: [ServiceComponent(id: "a1", name: "claude.ai", status: "operational")],
        incidents: []
    )

    private static let openaiStatus = ServiceStatus(
        indicator: "minor",
        description: "Degraded performance",
        components: [],
        incidents: [ServiceIncident(name: "Slow responses", status: "investigating", impact: "minor")]
    )

    private static let claudeAuth = ProviderAuth(loggedIn: true, email: nil, subscriptionType: "max", method: "claude.ai", account: nil)

    private static let codexAuth = ProviderAuth(loggedIn: true, email: nil, subscriptionType: nil, method: "ChatGPT", account: "t***@example.com")

    private static let dailyUsage = [
        DailyUsage(
            day: "2026-10-05",
            models: [
                ModelUsage(
                    model: "claude-opus-5-5",
                    tokens: TokenCounts(input: 1000, output: 200, cacheCreation: 3000, cacheRead: 10000),
                    cost: 0.5
                ),
            ]
        ),
    ]

    private static let initialLimits = LimitsState(
        session: nil,
        weekly: LimitWindow(percent: 42, resetsAt: "2026-10-06T09:00:00Z")
    )

    private static let refreshedLimits = LimitsState(
        session: nil,
        weekly: LimitWindow(percent: 77, resetsAt: "2026-10-06T09:00:00Z")
    )

    private var directory: URL!
    private var store: ReportStore!
    private let periods = Periods(timeZone: TimeZone(identifier: "Europe/Prague")!)
    private let clock = Locked(CollectorTests.fixedNow)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aipulse-collector-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = ReportStore(file: directory.appendingPathComponent("report-v1.json"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func dependencies(
        daily: @escaping @Sendable (String, PriceTable) throws -> [DailyUsage] = { _, _ in [] },
        prices: @escaping @Sendable () async -> (PriceTable, ReportError?) = { (PriceTable(prices: [:]), nil) },
        limits: @escaping @Sendable (LimitsState?) async -> LimitsState = { _ in LimitsState() },
        openai: ServiceStatus? = CollectorTests.openaiStatus,
        claudeAuth: ProviderAuth = CollectorTests.claudeAuth,
        claudeProfile: @escaping @Sendable () async -> ClaudeProfile? = { nil },
        signOut: @escaping @Sendable () async -> Bool = { true }
    ) -> CollectorDependencies {
        let anthropic = CollectorTests.anthropicStatus
        let clock = self.clock
        return CollectorDependencies(
            claudeDaily: daily,
            prices: prices,
            limits: limits,
            status: { url in
                url == StatusPageClient.anthropic ? anthropic : openai
            },
            claudeAuth: { claudeAuth },
            claudeProfile: claudeProfile,
            codexAuth: { CollectorTests.codexAuth },
            signOut: signOut,
            now: { clock.value }
        )
    }

    func testCollectBuildsAndSavesReport() async {
        let collector = Collector(dependencies: dependencies(daily: { _, _ in CollectorTests.dailyUsage }), store: store, periods: periods)

        let report = await collector.collect()

        XCTAssertEqual(
            report.claude.totals,
            UsageTotals(tokens: TokenCounts(input: 1000, output: 200, cacheCreation: 3000, cacheRead: 10000), cost: 0.5)
        )
        XCTAssertEqual(report.services, ["anthropic": CollectorTests.anthropicStatus, "openai": CollectorTests.openaiStatus])
        XCTAssertEqual(report.auth, [
            "claude": ProviderAuth(loggedIn: true, email: nil, subscriptionType: nil, method: "AIPulse", account: nil),
            "codex": CollectorTests.codexAuth,
        ])
        XCTAssertNil(report.codex)
        XCTAssertEqual(report.schemaVersion, 1)
        XCTAssertEqual(report.generatedAt, "2026-10-05T10:00:00.000Z")
        XCTAssertEqual(report.errors, [])
        XCTAssertEqual(store.load(), report)
    }

    func testDailyFailureIsReportedAndStillSaved() async {
        let collector = Collector(dependencies: dependencies(daily: { _, _ in throw StubFailure.boom }), store: store, periods: periods)

        let report = await collector.collect()

        XCTAssertEqual(report.errors, [ReportError(source: "claude", message: "boom")])
        XCTAssertEqual(report.claude.totals, .zero)
        XCTAssertEqual(store.load(), report)
    }

    func testClaudeLoggedOutWhenAIPulseHasNoToken() async {
        let collector = Collector(
            dependencies: dependencies(limits: { _ in LimitsState(stale: .noToken) }),
            store: store,
            periods: periods
        )

        let report = await collector.collect()

        XCTAssertEqual(
            report.auth["claude"],
            ProviderAuth(loggedIn: false, email: nil, subscriptionType: nil, method: "AIPulse", account: nil)
        )
    }

    func testLoggedInTakesEmailAndPlanFromProfile() async {
        let collector = Collector(
            dependencies: dependencies(claudeProfile: { ClaudeProfile(email: "p@example.com", plan: "Max") }),
            store: store,
            periods: periods
        )

        let report = await collector.collect()

        XCTAssertEqual(
            report.auth["claude"],
            ProviderAuth(loggedIn: true, email: "p@example.com", subscriptionType: "Max", method: "AIPulse", account: nil)
        )
    }

    func testLoggedOutSkipsProfileRequest() async {
        let profileCalls = Locked(0)
        let collector = Collector(
            dependencies: dependencies(
                limits: { _ in LimitsState(stale: .noToken) },
                claudeProfile: {
                    profileCalls.mutate { $0 += 1 }
                    return ClaudeProfile(email: "p@example.com", plan: "Max")
                }
            ),
            store: store,
            periods: periods
        )

        let report = await collector.collect()

        XCTAssertEqual(profileCalls.value, 0)
        XCTAssertNil(report.auth["claude"]?.email)
    }

    func testSignOutRunsDependencyAndReturnsLoggedOutReport() async {
        let signOutCalls = Locked(0)
        let collector = Collector(
            dependencies: dependencies(
                limits: { _ in LimitsState(stale: .noToken) },
                signOut: {
                    signOutCalls.mutate { $0 += 1 }
                    return true
                }
            ),
            store: store,
            periods: periods
        )

        let result = await collector.signOut()

        XCTAssertEqual(signOutCalls.value, 1)
        XCTAssertEqual(result.removed, true)
        XCTAssertEqual(
            result.report.auth["claude"],
            ProviderAuth(loggedIn: false, email: nil, subscriptionType: nil, method: "AIPulse", account: nil)
        )
        XCTAssertEqual(store.load(), result.report)
    }

    func testSignOutReportsNotRemovedWhenDependencyFails() async {
        let collector = Collector(
            dependencies: dependencies(limits: { _ in LimitsState(stale: .noToken) }, signOut: { false }),
            store: store,
            periods: periods
        )

        let result = await collector.signOut()

        XCTAssertEqual(result.removed, false)
    }

    func testCLIEmailIsIgnoredWhenProfileIsMissingAndPreviousLoggedOut() async {
        let limits = Locked(LimitsState(stale: .noToken))
        let collector = Collector(
            dependencies: dependencies(
                limits: { _ in limits.value },
                claudeAuth: ProviderAuth(loggedIn: true, email: "cli@x", subscriptionType: "max", method: "claude.ai", account: nil)
            ),
            store: store,
            periods: periods
        )
        _ = await collector.collect()
        limits.value = CollectorTests.initialLimits

        let report = await collector.collect()

        XCTAssertEqual(
            report.auth["claude"],
            ProviderAuth(loggedIn: true, email: nil, subscriptionType: nil, method: "AIPulse", account: nil)
        )
    }

    func testProfileIsFetchedOnceWithinADay() async {
        let profileCalls = Locked(0)
        let collector = Collector(
            dependencies: dependencies(claudeProfile: {
                profileCalls.mutate { $0 += 1 }
                return ClaudeProfile(email: "p@example.com", plan: "Max")
            }),
            store: store,
            periods: periods
        )

        _ = await collector.collect()
        let report = await collector.collect()

        XCTAssertEqual(profileCalls.value, 1)
        XCTAssertEqual(
            report.auth["claude"],
            ProviderAuth(loggedIn: true, email: "p@example.com", subscriptionType: "Max", method: "AIPulse", account: nil)
        )
    }

    func testRefreshLimitsRecomputesLoggedOutFromNewLimits() async {
        let limits = Locked(CollectorTests.initialLimits)
        let collector = Collector(
            dependencies: dependencies(
                limits: { _ in limits.value },
                claudeProfile: { ClaudeProfile(email: "p@example.com", plan: "Max") }
            ),
            store: store,
            periods: periods
        )
        _ = await collector.collect()
        limits.value = LimitsState(stale: .authExpired)

        let refreshed = await collector.refreshLimits()

        XCTAssertEqual(
            refreshed?.auth["claude"],
            ProviderAuth(loggedIn: false, email: nil, subscriptionType: nil, method: "AIPulse", account: nil)
        )
    }

    func testClaudeLoggedInFollowsAIPulseWhenCLIProbeSaysOut() async {
        let collector = Collector(
            dependencies: dependencies(
                limits: { _ in CollectorTests.initialLimits },
                claudeAuth: ProviderAuth(loggedIn: false, email: nil, subscriptionType: nil, method: nil, account: nil)
            ),
            store: store,
            periods: periods
        )

        let report = await collector.collect()

        XCTAssertEqual(
            report.auth["claude"],
            ProviderAuth(loggedIn: true, email: nil, subscriptionType: nil, method: "AIPulse", account: nil)
        )
    }

    func testMissingOpenAIStatusIsReported() async {
        let collector = Collector(dependencies: dependencies(daily: { _, _ in CollectorTests.dailyUsage }, openai: nil), store: store, periods: periods)

        let report = await collector.collect()

        XCTAssertEqual(report.services, ["anthropic": CollectorTests.anthropicStatus])
        XCTAssertEqual(report.errors, [ReportError(source: "status.openai", message: "unavailable")])
    }

    func testConcurrentCollectsShareOneRun() async {
        let calls = Locked(0)
        let collector = Collector(
            dependencies: dependencies(daily: { _, _ in
                calls.mutate { $0 += 1 }
                Thread.sleep(forTimeInterval: 0.2)
                return CollectorTests.dailyUsage
            }),
            store: store,
            periods: periods
        )

        async let first = collector.collect()
        async let second = collector.collect()
        async let third = collector.collect()
        let reports = await [first, second, third]

        XCTAssertEqual(calls.value, 1)
        XCTAssertEqual(reports[0], reports[1])
        XCTAssertEqual(reports[1], reports[2])
    }

    func testSecondCollectGetsPreviousLimits() async {
        let seen = Locked<[LimitsState?]>([])
        let collector = Collector(
            dependencies: dependencies(limits: { previous in
                seen.mutate { $0.append(previous) }
                return CollectorTests.initialLimits
            }),
            store: store,
            periods: periods
        )

        _ = await collector.collect()
        _ = await collector.collect()

        XCTAssertEqual(seen.value, [nil, CollectorTests.initialLimits])
    }

    func testRefreshLimitsWithoutReportIsNil() async {
        let collector = Collector(dependencies: dependencies(), store: store, periods: periods)

        let refreshed = await collector.refreshLimits()

        XCTAssertNil(refreshed)
    }

    func testRefreshLimitsChangesOnlyLimitsAndGeneratedAt() async {
        let limitCalls = Locked(0)
        let collector = Collector(
            dependencies: dependencies(
                daily: { _, _ in CollectorTests.dailyUsage },
                limits: { _ in
                    let call = limitCalls.mutate { (count: inout Int) -> Int in
                        count += 1
                        return count
                    }
                    return call == 1 ? CollectorTests.initialLimits : CollectorTests.refreshedLimits
                }
            ),
            store: store,
            periods: periods
        )
        let first = await collector.collect()
        clock.value = CollectorTests.fixedNow.addingTimeInterval(60)

        let refreshed = await collector.refreshLimits()

        var expected = first
        expected.limits = CollectorTests.refreshedLimits
        expected.generatedAt = "2026-10-05T10:01:00.000Z"
        XCTAssertEqual(refreshed, expected)
        XCTAssertEqual(store.load(), expected)
    }

    func testRefreshLimitsWaitsForRunningCollect() async throws {
        let limitCalls = Locked(0)
        let collector = Collector(
            dependencies: dependencies(
                daily: { _, _ in
                    Thread.sleep(forTimeInterval: 0.2)
                    return CollectorTests.dailyUsage
                },
                limits: { _ in
                    let call = limitCalls.mutate { (count: inout Int) -> Int in
                        count += 1
                        return count
                    }
                    return call == 1 ? CollectorTests.initialLimits : CollectorTests.refreshedLimits
                }
            ),
            store: store,
            periods: periods
        )

        async let collected = collector.collect()
        try await Task.sleep(nanoseconds: 50_000_000)
        let refreshed = await collector.refreshLimits()
        let collectedReport = await collected

        XCTAssertEqual(refreshed?.limits, CollectorTests.refreshedLimits)
        XCTAssertEqual(refreshed?.claude, collectedReport.claude)
        XCTAssertEqual(store.load()?.limits, CollectorTests.refreshedLimits)
    }

    func testStuckCollectDoesNotBlockNextCollect() async {
        let entered = expectation(description: "first codexAuth call entered")
        let gate = Locked<CheckedContinuation<Void, Never>?>(nil)
        let calls = Locked(0)
        var deps = dependencies(daily: { _, _ in CollectorTests.dailyUsage })
        deps.codexAuth = {
            let call = calls.mutate { (count: inout Int) -> Int in
                count += 1
                return count
            }
            if call == 1 {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    gate.value = continuation
                    entered.fulfill()
                }
            }
            return CollectorTests.codexAuth
        }
        let collector = Collector(dependencies: deps, store: store, periods: periods, stepDeadline: .milliseconds(300))
        let stuck = Task { await collector.collect() }
        await fulfillment(of: [entered], timeout: 5)

        let second = await awaitWithin(3) { await collector.collect() }

        XCTAssertEqual(
            second?.claude.totals,
            UsageTotals(tokens: TokenCounts(input: 1000, output: 200, cacheCreation: 3000, cacheRead: 10000), cost: 0.5)
        )
        XCTAssertEqual(store.load(), second)

        gate.value?.resume()
        let finished = await awaitWithin(5) { await stuck.value }

        XCTAssertNotNil(finished)
        XCTAssertEqual(store.load(), second)
    }

    func testStaleRunDoesNotClearNewerRunningCollect() async {
        let enteredFirst = expectation(description: "first codexAuth call entered")
        let enteredSecond = expectation(description: "second codexAuth call entered")
        let gates = Locked<[CheckedContinuation<Void, Never>]>([])
        let calls = Locked(0)
        var deps = dependencies(daily: { _, _ in CollectorTests.dailyUsage })
        deps.codexAuth = {
            let call = calls.mutate { (count: inout Int) -> Int in
                count += 1
                return count
            }
            if call <= 2 {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    gates.mutate { $0.append(continuation) }
                    (call == 1 ? enteredFirst : enteredSecond).fulfill()
                }
            }
            return CollectorTests.codexAuth
        }
        let collector = Collector(dependencies: deps, store: store, periods: periods, stepDeadline: .seconds(1))

        let first = Task { await collector.collect() }
        await fulfillment(of: [enteredFirst], timeout: 5)
        let second = Task { await collector.collect() }
        await fulfillment(of: [enteredSecond], timeout: 5)

        gates.value[0].resume()
        let firstFinished = await awaitWithin(5) { await first.value }
        XCTAssertNotNil(firstFinished)

        let third = Task { await collector.collect() }
        try? await Task.sleep(for: .milliseconds(100))
        gates.value[1].resume()

        let secondReport = await awaitWithin(5) { await second.value }
        let thirdReport = await awaitWithin(5) { await third.value }

        XCTAssertEqual(calls.value, 2)
        XCTAssertNotNil(secondReport)
        XCTAssertEqual(thirdReport, secondReport)
        XCTAssertEqual(store.load(), secondReport)
    }

    private func awaitWithin<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async -> T) async -> T? {
        let box = Locked<T?>(nil)
        let done = expectation(description: "work finished")
        Task {
            box.value = await work()
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: seconds)
        return box.value
    }
}
