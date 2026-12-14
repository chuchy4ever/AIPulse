import Foundation
import XCTest
@testable import AIPulseCore

final class LoginTests: XCTestCase {
    private final class BodyBox: @unchecked Sendable {
        var value: [String: String] = [:]
    }

    private let signedInAt = Date(timeIntervalSince1970: 1_800_000_000)
    private var dataDirectory: URL!

    override func setUpWithError() throws {
        dataDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aipulse-login-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        StubURLProtocol.install { request in
            StubURLProtocol.reply(500, Data(), for: request)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dataDirectory)
    }

    private func flow(store: CredentialStore = InMemoryCredentialStore(), timeout: Duration = .seconds(5)) -> OAuthLoginFlow {
        OAuthLoginFlow(
            store: store,
            client: OAuthTokenClient(session: StubURLProtocol.session(), retryDelay: .milliseconds(1)),
            dataDirectory: dataDirectory,
            timeout: timeout,
            now: { self.signedInAt }
        )
    }

    private func runLogin(store: CredentialStore = InMemoryCredentialStore(), callback: @escaping @Sendable (_ state: String) -> String) async -> LoginResult {
        await flow(store: store).run { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let redirect = items.first { $0.name == "redirect_uri" }?.value ?? ""
            let state = items.first { $0.name == "state" }?.value ?? ""
            let query = callback(state)
            Task {
                _ = try? await URLSession(configuration: .ephemeral).data(from: URL(string: "\(redirect)?\(query)")!)
            }
        }
    }

    func testPKCEMatchesRFC7636Vector() {
        XCTAssertEqual(
            PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        )
    }

    func testGenerateProducesURLSafeVerifier() {
        let pkce = PKCE.generate()
        XCTAssertEqual(pkce.verifier.count, 43)
        XCTAssertNil(pkce.verifier.rangeOfCharacter(from: CharacterSet(charactersIn: "=+/")))
        XCTAssertEqual(pkce.challenge, PKCE.challenge(for: pkce.verifier))
    }

    func testAuthorizationURLCarriesAllParameters() throws {
        let pkce = PKCE.generate()
        let url = flow().authorizationURL(port: 5555, pkce: pkce, state: "st")
        XCTAssertTrue(url.absoluteString.hasPrefix("https://claude.ai/oauth/authorize?"))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items, [
            "client_id": OAuthTokenClient.clientID,
            "response_type": "code",
            "redirect_uri": "http://localhost:5555/callback",
            "scope": OAuthLoginFlow.scopes,
            "code_challenge": pkce.challenge,
            "code_challenge_method": "S256",
            "state": "st",
        ])
    }

    func testServerRoutesCallbackAndTimesOut() async throws {
        let server = LoopbackCallbackServer(donePage: OAuthLoginFlow.DONE_PAGE, failPage: OAuthLoginFlow.FAIL_PAGE)
        let port = try await server.start()
        defer { server.stop() }
        XCTAssertGreaterThan(port, 0)

        let session = URLSession(configuration: .ephemeral)
        let (_, notFound) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/nope")!)
        XCTAssertEqual((notFound as? HTTPURLResponse)?.statusCode, 404)

        async let callback = server.waitForCallback(timeout: .seconds(5))
        let (body, response) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/callback?code=abc&state=s")!)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: body, as: UTF8.self).contains("Přihlášeno"))
        let received = await callback
        XCTAssertEqual(received, CallbackResult(query: ["code": "abc", "state": "s"]))

        let idle = LoopbackCallbackServer(donePage: "", failPage: "")
        _ = try await idle.start()
        defer { idle.stop() }
        let timedOut = await idle.waitForCallback(timeout: .milliseconds(200))
        XCTAssertNil(timedOut)
    }

    func testRunSignsInAndStoresCredentials() async throws {
        let store = InMemoryCredentialStore()
        let deadMarker = dataDirectory.appendingPathComponent(".token-dead")
        FileManager.default.createFile(atPath: deadMarker.path, contents: Data())
        StubURLProtocol.install { request in
            StubURLProtocol.reply(200, Data(#"{"access_token":"A","refresh_token":"R","expires_in":3600}"#.utf8), for: request)
        }

        let result = await runLogin(store: store) { state in "code=xyz&state=\(state)" }
        XCTAssertEqual(result, .success)
        XCTAssertEqual(try store.load()?.accessToken, "A")
        XCTAssertEqual(try store.load()?.refreshToken, "R")
        let signedIn = try String(contentsOf: dataDirectory.appendingPathComponent(".signed-in-at"), encoding: .utf8)
        XCTAssertEqual(signedIn, "1800000000")
        XCTAssertFalse(FileManager.default.fileExists(atPath: deadMarker.path))
    }

    func testRunReportsFailureOutcomes() async throws {
        let mismatch = await runLogin { _ in "code=xyz&state=wrong" }
        XCTAssertEqual(mismatch, .stateMismatch)

        let refused = await runLogin { _ in "error=access_denied&error_description=Ne" }
        XCTAssertEqual(refused, .refused("Ne"))

        StubURLProtocol.install { request in
            StubURLProtocol.reply(400, Data(#"{"error":"invalid_grant"}"#.utf8), for: request)
        }
        let exchangeFailed = await runLogin { state in "code=xyz&state=\(state)" }
        XCTAssertEqual(exchangeFailed, .exchangeFailed)

        let timedOut = await flow(timeout: .milliseconds(200)).run { _ in }
        XCTAssertEqual(timedOut, .timedOut)
    }

    func testDecideAlertTransitions() {
        let now = signedInAt
        let day: TimeInterval = 86400

        let (expiredAlerts, expiredState) = TokenAlertPolicy.decide(
            signedOut: true,
            state: TokenAlertState(alertShown: false, signedInAt: nil, reminderShown: false),
            now: now
        )
        XCTAssertEqual(expiredAlerts, [.expired])
        XCTAssertEqual(expiredState, TokenAlertState(alertShown: true, signedInAt: nil, reminderShown: false))

        let (repeatAlerts, _) = TokenAlertPolicy.decide(signedOut: true, state: expiredState, now: now)
        XCTAssertEqual(repeatAlerts, [])

        let (restoredAlerts, restoredState) = TokenAlertPolicy.decide(signedOut: false, state: expiredState, now: now)
        XCTAssertEqual(restoredAlerts, [.restored])
        XCTAssertEqual(restoredState, TokenAlertState(alertShown: false, signedInAt: nil, reminderShown: false))

        let young = TokenAlertState(alertShown: false, signedInAt: now.addingTimeInterval(-23 * day), reminderShown: false)
        let (youngAlerts, youngState) = TokenAlertPolicy.decide(signedOut: false, state: young, now: now)
        XCTAssertEqual(youngAlerts, [])
        XCTAssertEqual(youngState, young)

        let old = TokenAlertState(alertShown: false, signedInAt: now.addingTimeInterval(-24 * day), reminderShown: false)
        let (reminderAlerts, reminderState) = TokenAlertPolicy.decide(signedOut: false, state: old, now: now)
        XCTAssertEqual(reminderAlerts, [.reminder])
        XCTAssertEqual(reminderState, TokenAlertState(alertShown: false, signedInAt: old.signedInAt, reminderShown: true))

        let (secondAlerts, _) = TokenAlertPolicy.decide(signedOut: false, state: reminderState, now: now)
        XCTAssertEqual(secondAlerts, [])

        let unknown = TokenAlertState(alertShown: false, signedInAt: nil, reminderShown: false)
        let (unknownAlerts, _) = TokenAlertPolicy.decide(signedOut: false, state: unknown, now: now)
        XCTAssertEqual(unknownAlerts, [])
    }

    func testStateRoundTripsThroughMarkers() throws {
        let signedInFile = dataDirectory.appendingPathComponent(".signed-in-at")
        try "1700000000".write(to: signedInFile, atomically: true, encoding: .utf8)

        let state = TokenAlertState(alertShown: true, signedInAt: Date(timeIntervalSince1970: 1_700_000_000), reminderShown: true)
        TokenAlertPolicy.save(state, dataDirectory: dataDirectory)
        XCTAssertEqual(TokenAlertPolicy.loadState(dataDirectory: dataDirectory), state)

        TokenAlertPolicy.save(TokenAlertState(alertShown: false, signedInAt: nil, reminderShown: false), dataDirectory: dataDirectory)
        XCTAssertEqual(
            TokenAlertPolicy.loadState(dataDirectory: dataDirectory),
            TokenAlertState(alertShown: false, signedInAt: Date(timeIntervalSince1970: 1_700_000_000), reminderShown: false)
        )
        XCTAssertEqual(try String(contentsOf: signedInFile, encoding: .utf8), "1700000000")
    }

    func testExchangeSendsAuthorizationCodeGrant() async throws {
        let box = BodyBox()
        StubURLProtocol.install { request in
            box.value = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String]) ?? [:]
            return StubURLProtocol.reply(200, Data(#"{"access_token":"A"}"#.utf8), for: request)
        }
        let client = OAuthTokenClient(session: StubURLProtocol.session(), retryDelay: .milliseconds(1))

        let result = await client.exchange(code: "c", verifier: "v", redirectURI: "http://localhost:1/callback", state: "s")

        XCTAssertEqual(result, .refreshed(TokenResponse(access_token: "A", refresh_token: nil, expires_in: nil, refresh_expires_in: nil, scope: nil)))
        XCTAssertEqual(box.value, [
            "grant_type": "authorization_code",
            "code": "c",
            "redirect_uri": "http://localhost:1/callback",
            "client_id": OAuthTokenClient.clientID,
            "code_verifier": "v",
            "state": "s",
        ])
    }
}
