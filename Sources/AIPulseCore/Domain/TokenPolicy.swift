import CryptoKit
import Foundation

public enum TokenDecision: Equatable, Sendable {
    case valid
    case refresh
    case dead
    case noCredentials
    case noRefreshToken
}

public enum TokenPolicy {
    public static let margin: TimeInterval = 600

    public static func decide(_ c: OAuthCredentials?, now: Date, deadFingerprint: String?) -> TokenDecision {
        guard let c else { return .noCredentials }
        let remaining = c.expiresAt / 1000 - now.timeIntervalSince1970
        if remaining >= margin {
            return .valid
        }
        guard let refreshToken = c.refreshToken, !refreshToken.isEmpty else {
            return .noRefreshToken
        }
        if deadFingerprint == fingerprint(refreshToken) {
            return .dead
        }
        return .refresh
    }

    public static func fingerprint(_ refreshToken: String) -> String {
        SHA256.hash(data: Data(refreshToken.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static let defaultScopes = "org:create_api_key user:profile user:inference user:sessions:claude_code user:mcp_servers user:file_upload"

    public static func credentials(from r: TokenResponse, previous: OAuthCredentials?, now: Date) -> OAuthCredentials {
        if let previous {
            return merged(previous, with: r, now: now)
        }
        let nowMs = Double(Int(now.timeIntervalSince1970 * 1000))
        return OAuthCredentials(
            accessToken: r.access_token,
            refreshToken: r.refresh_token,
            expiresAt: nowMs + Double((r.expires_in ?? 3600) * 1000),
            scopes: (r.scope ?? defaultScopes).split(whereSeparator: { $0.isWhitespace }).map(String.init),
            subscriptionType: nil,
            rateLimitTier: nil,
            refreshTokenExpiresAt: r.refresh_expires_in.map { nowMs + Double($0 * 1000) }
        )
    }

    public static func merged(_ old: OAuthCredentials, with r: TokenResponse, now: Date) -> OAuthCredentials {
        let nowMs = Double(Int(now.timeIntervalSince1970 * 1000))
        var updated = old
        updated.accessToken = r.access_token
        updated.refreshToken = r.refresh_token ?? old.refreshToken
        updated.expiresAt = nowMs + Double((r.expires_in ?? 3600) * 1000)
        if let scope = r.scope {
            updated.scopes = scope.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        }
        if let refreshExpiresIn = r.refresh_expires_in {
            updated.refreshTokenExpiresAt = nowMs + Double(refreshExpiresIn * 1000)
        }
        return updated
    }
}
