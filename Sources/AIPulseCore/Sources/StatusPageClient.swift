import Foundation

public struct StatusPageClient: Sendable {
    public static let anthropic = URL(string: "https://status.claude.com/api/v2/summary.json")!
    public static let openai = URL(string: "https://status.openai.com/api/v2/summary.json")!

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetch(_ url: URL) async -> ServiceStatus? {
        let request = URLRequest(url: url, timeoutInterval: 10)
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return Self.parse(data)
        } catch {
            return nil
        }
    }

    public static func parse(_ data: Data) -> ServiceStatus? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let status = root["status"] as? [String: Any] ?? [:]
        let components = (root["components"] as? [[String: Any]] ?? [])
            .filter { ($0["group"] as? Bool) != true }
            .map { component in
                ServiceComponent(
                    id: component["id"] as? String ?? "",
                    name: component["name"] as? String ?? "",
                    status: component["status"] as? String ?? "unknown"
                )
            }
        let incidents = (root["incidents"] as? [[String: Any]] ?? [])
            .map { incident in
                ServiceIncident(
                    name: incident["name"] as? String ?? "",
                    status: incident["status"] as? String ?? "",
                    impact: incident["impact"] as? String ?? ""
                )
            }
        return ServiceStatus(
            indicator: status["indicator"] as? String ?? "unknown",
            description: status["description"] as? String ?? "",
            components: components,
            incidents: incidents
        )
    }
}
