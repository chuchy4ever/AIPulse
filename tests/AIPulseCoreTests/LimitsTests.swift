import Foundation
import XCTest
@testable import AIPulseCore

final class LimitsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var marker: URL!

    override func setUpWithError() throws {
        marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("aipulse-limits-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(".token-dead")
        StubURLProtocol.install { request in StubURLProtocol.reply(500, Data(), for: request) }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: marker.deletingLastPathComponent())
    }

    private func fixture() throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "oauth-usage-weekly-only", withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    private func json(_ text: String) -> Data {
        Data(text.utf8)
    }

    func testFixtureWeeklyOnlyLeavesSessionNil() throws {
        let parsed = try LimitsParser.parse(fixture())
        XCTAssertEqual(parsed.weekly, LimitWindow(percent: 6, resetsAt: "2026-12-20T22:59:59.648588+00:00"))
        XCTAssertNil(parsed.session)
    }

    func testLegacyWindowsRoundUtilization() throws {
        let parsed = try LimitsParser.parse(json(#"{"five_hour":{"utilization":12.6,"resets_at":"2026-12-14T18:00:00Z"},"seven_day":{"utilization":40.2,"resets_at":"2026-12-20T00:00:00Z"}}"#))
        XCTAssertEqual(parsed.session, LimitWindow(percent: 13, resetsAt: "2026-12-14T18:00:00Z"))
        XCTAssertEqual(parsed.weekly, LimitWindow(percent: 40, resetsAt: "2026-12-20T00:00:00Z"))
    }

    func testLimitsEntryWinsOverFiveHourFallback() throws {
        let parsed = try LimitsParser.parse(json(#"{"limits":[{"kind":"session","percent":30,"resets_at":"2026-12-14T18:00:00Z"}],"five_hour":{"utilization":99,"resets_at":"2026-12-14T19:00:00Z"}}"#))
        XCTAssertEqual(parsed.session, LimitWindow(percent: 30, resetsAt: "2026-12-14T18:00:00Z"))
        XCTAssertNil(parsed.weekly)
    }

    func testInvalidJSONThrows() {
        XCTAssertThrowsError(try LimitsParser.parse(json("{nope")))
    }

    func testFailureKeepsPreviousValuesAndOriginalFetchedAt() {
        let previous = LimitsPolicy.success(
            session: LimitWindow(percent: 30, resetsAt: nil),
            weekly: LimitWindow(percent: 6, resetsAt: "2026-12-20T22:59:59.648588+00:00"),
            now: now
        )
        let later = now.addingTimeInterval(600)
        let failed = LimitsPolicy.failure(previous: previous, reason: .failed, now: later)
        XCTAssertEqual(failed, LimitsState(
            session: LimitWindow(percent: 30, resetsAt: nil),
            weekly: LimitWindow(percent: 6, resetsAt: "2026-12-20T22:59:59.648588+00:00"),
            fetchedAt: "2027-01-15T08:00:00.000Z",
            lastTryAt: "2027-01-15T08:10:00.000Z",
            stale: .failed
        ))
    }

    func testServiceSuccessWithFixture() async throws {
        let body = try fixture()
        StubURLProtocol.install { request in StubURLProtocol.reply(200, body, for: request) }
        let state = await makeService().refresh(previous: nil)
        XCTAssertEqual(state, LimitsState(
            session: nil,
            weekly: LimitWindow(percent: 6, resetsAt: "2026-12-20T22:59:59.648588+00:00"),
            fetchedAt: "2027-01-15T08:00:00.000Z",
            lastTryAt: "2027-01-15T08:00:00.000Z",
            stale: nil
        ))
        XCTAssertEqual(StubURLProtocol.requestCount, 1)
    }

    func testServiceUnauthorizedKeepsPrevious() async {
        let previous = LimitsState(
            session: nil,
            weekly: LimitWindow(percent: 5, resetsAt: nil),
            fetchedAt: "2027-01-15T07:00:00.000Z",
            lastTryAt: nil,
            stale: nil
        )
        StubURLProtocol.install { request in StubURLProtocol.reply(401, Data("{}".utf8), for: request) }
        let state = await makeService().refresh(previous: previous)
        XCTAssertEqual(state, LimitsState(
            session: nil,
            weekly: LimitWindow(percent: 5, resetsAt: nil),
            fetchedAt: "2027-01-15T07:00:00.000Z",
            lastTryAt: "2027-01-15T08:00:00.000Z",
            stale: .authExpired
        ))
    }

    func testServiceServerErrorReturnsFailed() async {
        StubURLProtocol.install { request in StubURLProtocol.reply(500, Data("{}".utf8), for: request) }
        let state = await makeService().refresh(previous: nil)
        XCTAssertEqual(state.stale, .failed)
        XCTAssertNil(state.fetchedAt)
    }

    func testLiveUsageReadOnly() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AIPULSE_LIVE"] == "1")
        let credentials = try XCTUnwrap(try KeychainCredentialStore().load())
        try XCTSkipUnless(credentials.expiresAt / 1000 - Date().timeIntervalSince1970 >= TokenPolicy.margin)
        let data = try await OAuthUsageClient().fetch(accessToken: credentials.accessToken)
        let parsed = try LimitsParser.parse(data)
        print("session \(parsed.session?.percent ?? -1) %, weekly \(parsed.weekly?.percent ?? -1) %")
    }

    private func makeService() -> LimitsService {
        let now = self.now
        let store = InMemoryCredentialStore(credentials: OAuthCredentials(
            accessToken: "at-valid",
            refreshToken: "rt-valid",
            expiresAt: (now.timeIntervalSince1970 + 3600) * 1000,
            scopes: nil,
            subscriptionType: nil,
            rateLimitTier: nil,
            refreshTokenExpiresAt: nil
        ))
        let keeper = TokenKeeper(
            store: store,
            client: OAuthTokenClient(session: StubURLProtocol.session(), retryDelay: .zero),
            deadMarker: marker,
            now: { now }
        )
        return LimitsService(keeper: keeper, client: OAuthUsageClient(session: StubURLProtocol.session()), now: { now })
    }
}
