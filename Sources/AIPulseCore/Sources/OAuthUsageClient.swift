import Foundation

public enum UsageFetchError: Error, Equatable {
    case unauthorized
    case http(Int)
    case network
    case invalidJSON
}

public struct OAuthUsageClient: Sendable {
    public static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetch(accessToken: String) async throws -> Data {
        var request = URLRequest(url: Self.endpoint, timeoutInterval: 15)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")

        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: request)
        } catch {
            throw UsageFetchError.network
        }
        guard let http = result.1 as? HTTPURLResponse else {
            throw UsageFetchError.network
        }
        if http.statusCode == 401 {
            throw UsageFetchError.unauthorized
        }
        guard (200..<300).contains(http.statusCode) else {
            throw UsageFetchError.http(http.statusCode)
        }
        do {
            _ = try JSONSerialization.jsonObject(with: result.0)
        } catch {
            throw UsageFetchError.invalidJSON
        }
        return result.0
    }
}
