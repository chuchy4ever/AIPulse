import Foundation
import XCTest
@testable import AIPulseCore

final class TokenTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var marker: URL!

    override func setUpWithError() throws {
        marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("aipulse-token-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(".token-dead")
        StubURLProtocol.install { request in
            StubURLProtocol.reply(500, Data(), for: request)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: marker.deletingLastPathComponent())
    }

    private func credentials(expiresIn: TimeInterval, refreshToken: String? = "rt-old") -> OAuthCredentials {
        OAuthCredentials(
            accessToken: "at-old",
            refreshToken: refreshToken,
            expiresAt: (now.timeIntervalSince1970 + expiresIn) * 1000,
            scopes: ["user:profile"],
            subscriptionType: "max",
            rateLimitTier: "default_claude_max_5x",
            refreshTokenExpiresAt: nil
        )
    }

    private func response(_ json: String) throws -> TokenResponse {
        try JSONDecoder().decode(TokenResponse.self, from: Data(json.utf8))
    }

    func testDecideCoversEveryBranch() {
        XCTAssertEqual(TokenPolicy.decide(nil, now: now, deadFingerprint: nil), .noCredentials)
        XCTAssertEqual(TokenPolicy.decide(credentials(expiresIn: 3600), now: now, deadFingerprint: nil), .valid)
        XCTAssertEqual(TokenPolicy.decide(credentials(expiresIn: 60, refreshToken: nil), now: now, deadFingerprint: nil), .noRefreshToken)
        XCTAssertEqual(TokenPolicy.decide(credentials(expiresIn: 60), now: now, deadFingerprint: TokenPolicy.fingerprint("rt-old")), .dead)
        XCTAssertEqual(TokenPolicy.decide(credentials(expiresIn: 60), now: now, deadFingerprint: nil), .refresh)
    }

    func testFingerprintIsSha256Hex() {
        XCTAssertEqual(TokenPolicy.fingerprint("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testMergedRotatesRefreshTokenAndSplitsScopes() throws {
        let json = """
        {"access_token":"at-new","refresh_token":"rt-new","expires_in":600,"refresh_expires_in":2592000,"scope":"user:profile  user:inference"}
        """
        let merged = TokenPolicy.merged(credentials(expiresIn: 60), with: try response(json), now: now)
        XCTAssertEqual(merged, OAuthCredentials(
            accessToken: "at-new",
            refreshToken: "rt-new",
            expiresAt: (now.timeIntervalSince1970 + 600) * 1000,
            scopes: ["user:profile", "user:inference"],
            subscriptionType: "max",
            rateLimitTier: "default_claude_max_5x",
            refreshTokenExpiresAt: (now.timeIntervalSince1970 + 2_592_000) * 1000
        ))
    }

    func testMergedKeepsOldValuesWhenResponseOmitsThem() throws {
        let merged = TokenPolicy.merged(credentials(expiresIn: 60), with: try response(#"{"access_token":"at-new"}"#), now: now)
        XCTAssertEqual(merged, OAuthCredentials(
            accessToken: "at-new",
            refreshToken: "rt-old",
            expiresAt: (now.timeIntervalSince1970 + 3600) * 1000,
            scopes: ["user:profile"],
            subscriptionType: "max",
            rateLimitTier: "default_claude_max_5x",
            refreshTokenExpiresAt: nil
        ))
    }

    func testRefreshRetriesOn429ThenSucceeds() async throws {
        var statuses = [429, 429, 200]
        var lastBody: [String: String] = [:]
        var lastUserAgent: String?
        StubURLProtocol.install { request in
            lastUserAgent = request.value(forHTTPHeaderField: "User-Agent")
            lastBody = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String]) ?? [:]
            let status = statuses.removeFirst()
            return StubURLProtocol.reply(status, Data(#"{"access_token":"at-new","refresh_token":"rt-new"}"#.utf8), for: request)
        }
        let client = OAuthTokenClient(session: StubURLProtocol.session(), retryDelay: .zero)
        let result = await client.refresh(refreshToken: "rt-old")
        XCTAssertEqual(result, .refreshed(try response(#"{"access_token":"at-new","refresh_token":"rt-new"}"#)))
        XCTAssertEqual(StubURLProtocol.requestCount, 3)
        XCTAssertEqual(lastBody, ["grant_type": "refresh_token", "refresh_token": "rt-old", "client_id": OAuthTokenClient.clientID])
        XCTAssertEqual(lastUserAgent, OAuthTokenClient.userAgent)
    }

    func testRefreshReturnsRejectedOn400() async {
        StubURLProtocol.install { request in StubURLProtocol.reply(400, Data("{}".utf8), for: request) }
        let result = await OAuthTokenClient(session: StubURLProtocol.session(), retryDelay: .zero).refresh(refreshToken: "rt-old")
        XCTAssertEqual(result, .rejected)
    }

    func testRefreshReturnsRejectedWhenAccessTokenMissing() async {
        StubURLProtocol.install { request in StubURLProtocol.reply(200, Data(#"{"expires_in":3600}"#.utf8), for: request) }
        let result = await OAuthTokenClient(session: StubURLProtocol.session(), retryDelay: .zero).refresh(refreshToken: "rt-old")
        XCTAssertEqual(result, .rejected)
    }

    func testRefreshReturnsFailedOn503() async {
        StubURLProtocol.install { request in StubURLProtocol.reply(503, Data("{}".utf8), for: request) }
        let result = await OAuthTokenClient(session: StubURLProtocol.session(), retryDelay: .zero).refresh(refreshToken: "rt-old")
        XCTAssertEqual(result, .failed)
    }

    func testConcurrentCallsShareOneRefresh() async throws {
        let store = InMemoryCredentialStore(credentials: credentials(expiresIn: 60))
        StubURLProtocol.install { request in
            StubURLProtocol.reply(200, Data(#"{"access_token":"at-new","refresh_token":"rt-new","expires_in":3600}"#.utf8), for: request)
        }
        let keeper = TokenKeeper(store: store, client: OAuthTokenClient(session: StubURLProtocol.session(), retryDelay: .zero), deadMarker: marker, now: { self.now })
        let results = await withTaskGroup(of: Result<String, LimitsStale>.self) { group in
            for _ in 0..<5 {
                group.addTask { await keeper.validAccessToken() }
            }
            var collected: [Result<String, LimitsStale>] = []
            for await result in group {
                collected.append(result)
            }
            return collected
        }
        XCTAssertEqual(StubURLProtocol.requestCount, 1)
        XCTAssertEqual(results, Array(repeating: .success("at-new"), count: 5))
        XCTAssertEqual(try store.load()?.refreshToken, "rt-new")
    }

    func testRejectedWritesMarkerAndNextCallDoesNotReachServer() async throws {
        let store = InMemoryCredentialStore(credentials: credentials(expiresIn: 60))
        StubURLProtocol.install { request in StubURLProtocol.reply(401, Data("{}".utf8), for: request) }
        let keeper = TokenKeeper(store: store, client: OAuthTokenClient(session: StubURLProtocol.session(), retryDelay: .zero), deadMarker: marker, now: { self.now })
        let first = await keeper.validAccessToken()
        XCTAssertEqual(first, .failure(.authExpired))
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), TokenPolicy.fingerprint("rt-old"))
        let second = await keeper.validAccessToken()
        XCTAssertEqual(second, .failure(.authExpired))
        XCTAssertEqual(StubURLProtocol.requestCount, 1)
    }

    func testInMemoryStoreRoundTrip() throws {
        let store = InMemoryCredentialStore()
        XCTAssertNil(try store.load())
        let saved = credentials(expiresIn: 3600)
        try store.save(saved)
        XCTAssertEqual(try store.load(), saved)
    }

    func testInMemoryStoreDeleteClearsCredentials() throws {
        let store = InMemoryCredentialStore(credentials: credentials(expiresIn: 3600))
        try store.delete()
        XCTAssertNil(try store.load())
    }

    func testFailedSaveKeepsRefreshedTokenWithoutSecondRefresh() async throws {
        let store = FailingSaveStore(credentials: credentials(expiresIn: 60))
        StubURLProtocol.install { request in
            StubURLProtocol.reply(200, Data(#"{"access_token":"at-new","refresh_token":"R2","expires_in":3600}"#.utf8), for: request)
        }
        let keeper = TokenKeeper(store: store, client: OAuthTokenClient(session: StubURLProtocol.session(), retryDelay: .zero), deadMarker: marker, now: { self.now })
        let first = await keeper.validAccessToken()
        let second = await keeper.validAccessToken()
        XCTAssertEqual(first, .success("at-new"))
        XCTAssertEqual(second, .success("at-new"))
        XCTAssertEqual(StubURLProtocol.requestCount, 1)
    }

    func testForgetDropsUnsavedTokenSoNextCallRefreshesAgain() async throws {
        let store = FailingSaveStore(credentials: credentials(expiresIn: 60))
        StubURLProtocol.install { request in
            StubURLProtocol.reply(200, Data(#"{"access_token":"at-new","refresh_token":"R2","expires_in":3600}"#.utf8), for: request)
        }
        let keeper = TokenKeeper(store: store, client: OAuthTokenClient(session: StubURLProtocol.session(), retryDelay: .zero), deadMarker: marker, now: { self.now })
        let first = await keeper.validAccessToken()
        await keeper.forget()
        let second = await keeper.validAccessToken()
        XCTAssertEqual(first, .success("at-new"))
        XCTAssertEqual(second, .success("at-new"))
        XCTAssertEqual(StubURLProtocol.requestCount, 2)
    }
}

private final class FailingSaveStore: CredentialStore, @unchecked Sendable {
    private let inner: InMemoryCredentialStore

    init(credentials: OAuthCredentials) {
        inner = InMemoryCredentialStore(credentials: credentials)
    }

    func load() throws -> OAuthCredentials? {
        try inner.load()
    }

    func save(_ credentials: OAuthCredentials) throws {
        throw CredentialStoreError.unreadable
    }

    func delete() throws {
        try inner.delete()
    }
}
