import Foundation

public enum TokenRefreshResult: Equatable, Sendable {
    case refreshed(TokenResponse)
    case rejected
    case failed
}

public struct TokenResponse: Codable, Equatable, Sendable {
    public var access_token: String
    public var refresh_token: String?
    public var expires_in: Int?
    public var refresh_expires_in: Int?
    public var scope: String?
}

public struct OAuthTokenClient: Sendable {
    public static let tokenURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    public static let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    public static let userAgent = "claude-cli/2.1.210 (external, cli)"

    private static let maxAttempts = 4

    private let session: URLSession
    private let retryDelay: Duration

    public init(session: URLSession = .shared, retryDelay: Duration = .seconds(4)) {
        self.session = session
        self.retryDelay = retryDelay
    }

    public func refresh(refreshToken: String) async -> TokenRefreshResult {
        await post([
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": Self.clientID,
        ])
    }

    public func exchange(code: String, verifier: String, redirectURI: String, state: String) async -> TokenRefreshResult {
        await post([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI,
            "client_id": Self.clientID,
            "code_verifier": verifier,
            "state": state,
        ])
    }

    private func post(_ fields: [String: String]) async -> TokenRefreshResult {
        guard let body = try? JSONSerialization.data(withJSONObject: fields) else {
            return .failed
        }
        var request = URLRequest(url: Self.tokenURL, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        for attempt in 1...Self.maxAttempts {
            let result: (Data, URLResponse)
            do {
                result = try await session.data(for: request)
            } catch {
                return .failed
            }
            guard let http = result.1 as? HTTPURLResponse else {
                return .failed
            }
            switch http.statusCode {
            case 200..<300:
                guard let tokens = try? JSONDecoder().decode(TokenResponse.self, from: result.0) else {
                    return .rejected
                }
                return .refreshed(tokens)
            case 400, 401:
                return .rejected
            case 429:
                if attempt == Self.maxAttempts {
                    return .failed
                }
                do {
                    try await Task.sleep(for: retryDelay)
                } catch {
                    return .failed
                }
            default:
                return .failed
            }
        }
        return .failed
    }
}
