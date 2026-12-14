import Foundation

public struct LimitWindow: Codable, Equatable, Sendable {
    public var percent: Int
    public var resetsAt: String?
}

public enum LimitsStale: String, Codable, Sendable, Error {
    case noToken = "no_token"
    case authExpired = "auth_expired"
    case failed
}

public struct LimitsState: Codable, Equatable, Sendable {
    public var session: LimitWindow?
    public var weekly: LimitWindow?
    public var fetchedAt: String?
    public var lastTryAt: String?
    public var stale: LimitsStale?
}
