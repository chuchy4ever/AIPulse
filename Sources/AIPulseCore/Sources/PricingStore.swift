import Foundation

public enum PricingStore {
    public static let sourceURL = URL(string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")!

    public enum DownloadError: Error {
        case badResponse
        case noClaudeModels
    }

    public static func load(from file: URL) -> PriceTable {
        guard
            let data = try? Data(contentsOf: file),
            let entries = try? JSONDecoder().decode([String: Lenient<RawPrice>].self, from: data)
        else {
            return PriceTable(prices: [:])
        }
        var prices: [String: ModelPrice] = [:]
        for (name, entry) in entries {
            if let raw = entry.value {
                prices[name] = raw.price
            }
        }
        return PriceTable(prices: prices)
    }

    public static func download(to file: URL, session: URLSession = .shared) async throws {
        let request = URLRequest(url: sourceURL, timeoutInterval: 20)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw DownloadError.badResponse
        }
        let entries = try JSONDecoder().decode([String: Lenient<RawPrice>].self, from: data)
        var claude: [String: RawPrice] = [:]
        for (name, entry) in entries where name.contains("claude") {
            if let raw = entry.value {
                claude[name] = raw
            }
        }
        guard !claude.isEmpty else {
            throw DownloadError.noClaudeModels
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try AtomicWrite.write(encoder.encode(claude), to: file)
    }
}

struct RawPrice: Codable {
    var input: Double?
    var output: Double?
    var cacheCreation: Double?
    var cacheRead: Double?

    var price: ModelPrice {
        ModelPrice(
            input: input ?? 0,
            output: output ?? 0,
            cacheCreation: cacheCreation ?? 0,
            cacheRead: cacheRead ?? 0
        )
    }

    enum CodingKeys: String, CodingKey {
        case input = "input_cost_per_token"
        case output = "output_cost_per_token"
        case cacheCreation = "cache_creation_input_token_cost"
        case cacheRead = "cache_read_input_token_cost"
    }
}

struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
