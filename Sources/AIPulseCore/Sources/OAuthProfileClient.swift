import Foundation

public struct ClaudeProfile: Equatable, Sendable {
    public let email: String?
    public let plan: String?
}

public struct OAuthProfileClient: Sendable {
    public static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/profile")!

    private struct Response: Decodable {
        struct Account: Decodable {
            let email: String?
        }

        struct Organization: Decodable {
            let plan_display_name: String?
            let organization_type: String?
        }

        let account: Account?
        let organization: Organization?
    }

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetch(accessToken: String) async -> ClaudeProfile? {
        var request = URLRequest(url: Self.endpoint, timeoutInterval: 15)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue(OAuthTokenClient.userAgent, forHTTPHeaderField: "User-Agent")

        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: request)
        } catch {
            return nil
        }
        guard let http = result.1 as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return nil
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: result.0) else {
            return nil
        }
        return ClaudeProfile(
            email: response.account?.email,
            plan: response.organization?.plan_display_name ?? response.organization?.organization_type
        )
    }
}
