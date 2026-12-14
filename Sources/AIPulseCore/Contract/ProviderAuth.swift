import Foundation

public struct ProviderAuth: Codable, Equatable, Sendable {
    public var loggedIn: Bool
    public var email: String?
    public var subscriptionType: String?
    public var method: String?
    public var account: String?
}
