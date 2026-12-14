import Foundation

public struct ServiceStatus: Codable, Equatable, Sendable {
    public var indicator: String
    public var description: String
    public var components: [ServiceComponent]
    public var incidents: [ServiceIncident]
}

public struct ServiceComponent: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var status: String
}

public struct ServiceIncident: Codable, Equatable, Sendable {
    public var name: String
    public var status: String
    public var impact: String
}
