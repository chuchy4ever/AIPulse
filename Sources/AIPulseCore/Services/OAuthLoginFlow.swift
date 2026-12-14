import Foundation

public enum LoginResult: Equatable, Sendable {
    case success
    case timedOut
    case refused(String)
    case stateMismatch
    case exchangeFailed
    case storeFailed
    case serverFailed
}

public struct OAuthLoginFlow: Sendable {
    public static let authorizeURL = URL(string: "https://claude.ai/oauth/authorize")!
    public static let scopes = TokenPolicy.defaultScopes

    public static let DONE_PAGE = """
<!doctype html><html lang="cs"><meta charset="utf-8">
<title>Přihlášeno</title>
<body style="font-family:-apple-system,system-ui,sans-serif;display:grid;
place-items:center;height:100vh;margin:0;background:#0b0b0d;color:#e8e8ea">
<div style="text-align:center">
<div style="font-size:44px">✓</div>
<h1 style="font-size:18px;font-weight:600">Přihlášeno</h1>
<p style="color:#9a9aa2;font-size:13px">Okno můžeš zavřít, zbytek doběhne v AIPulse.</p>
</div></body></html>
"""

    public static let FAIL_PAGE = """
<!doctype html><html lang="cs"><meta charset="utf-8">
<title>Nepovedlo se</title>
<body style="font-family:-apple-system,system-ui,sans-serif;display:grid;
place-items:center;height:100vh;margin:0;background:#0b0b0d;color:#e8e8ea">
<div style="text-align:center">
<div style="font-size:44px">✕</div>
<h1 style="font-size:18px;font-weight:600">Přihlášení se nepovedlo</h1>
<p style="color:#9a9aa2;font-size:13px">Vrať se do AIPulse, podrobnost je tam.</p>
</div></body></html>
"""

    private let store: CredentialStore
    private let client: OAuthTokenClient
    private let dataDirectory: URL
    private let timeout: Duration
    private let now: @Sendable () -> Date

    public init(store: CredentialStore, client: OAuthTokenClient, dataDirectory: URL, timeout: Duration = .seconds(300), now: @escaping @Sendable () -> Date = Date.init) {
        self.store = store
        self.client = client
        self.dataDirectory = dataDirectory
        self.timeout = timeout
        self.now = now
    }

    public func authorizationURL(port: Int, pkce: PKCE, state: String) -> URL {
        var components = URLComponents(url: Self.authorizeURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: OAuthTokenClient.clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI(port: port)),
            URLQueryItem(name: "scope", value: Self.scopes),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
        ]
        return components.url ?? Self.authorizeURL
    }

    public func run(openURL: @escaping @Sendable (URL) -> Void) async -> LoginResult {
        let pkce = PKCE.generate()
        let state = PKCE.randomState()
        let server = LoopbackCallbackServer(donePage: Self.DONE_PAGE, failPage: Self.FAIL_PAGE)
        defer { server.stop() }
        let port: Int
        do {
            port = try await server.start()
        } catch {
            return .serverFailed
        }
        openURL(authorizationURL(port: port, pkce: pkce, state: state))
        guard let callback = await server.waitForCallback(timeout: timeout) else {
            return .timedOut
        }
        guard let code = callback.query["code"] else {
            return .refused(callback.query["error_description"] ?? callback.query["error"] ?? "")
        }
        guard callback.query["state"] == state else {
            return .stateMismatch
        }
        let result = await client.exchange(code: code, verifier: pkce.verifier, redirectURI: Self.redirectURI(port: port), state: state)
        guard case .refreshed(let tokens) = result else {
            return .exchangeFailed
        }
        do {
            let previous = try store.load()
            try store.save(TokenPolicy.credentials(from: tokens, previous: previous, now: now()))
        } catch {
            return .storeFailed
        }
        markSignedIn()
        return .success
    }

    private static func redirectURI(port: Int) -> String {
        "http://localhost:\(port)/callback"
    }

    private func markSignedIn() {
        let signedInAt = Int(now().timeIntervalSince1970)
        try? AtomicWrite.write(Data(String(signedInAt).utf8), to: dataDirectory.appendingPathComponent(".signed-in-at"))
        for name in [".token-dead", ".token-reminder"] {
            try? FileManager.default.removeItem(at: dataDirectory.appendingPathComponent(name))
        }
    }
}
