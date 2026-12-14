import Foundation

struct Config: Codable {
    var activeProvider: String = "claude"
    var barMetric: String = "weekly"
    var workDays: Int = 5
    var refreshMinutes: Int = 5
    var barStyle: String = "percentage"
    var language: String = "cs"
    var historyPeriod: String = "week"
    var notifyServices: [String] = []

    init(activeProvider: String = "claude", barMetric: String = "weekly", workDays: Int = 5,
         refreshMinutes: Int = 5, barStyle: String = "percentage", language: String = "cs", historyPeriod: String = "week", notifyServices: [String] = []) {
        self.activeProvider = activeProvider
        self.barMetric = barMetric
        self.workDays = workDays
        self.refreshMinutes = refreshMinutes
        self.barStyle = barStyle
        self.language = language
        self.historyPeriod = historyPeriod
        self.notifyServices = notifyServices
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        activeProvider = try container.decodeIfPresent(String.self, forKey: .activeProvider) ?? "claude"
        barMetric = try container.decodeIfPresent(String.self, forKey: .barMetric) ?? "weekly"
        workDays = try container.decodeIfPresent(Int.self, forKey: .workDays) ?? 5
        refreshMinutes = try container.decodeIfPresent(Int.self, forKey: .refreshMinutes) ?? 5
        barStyle = try container.decodeIfPresent(String.self, forKey: .barStyle) ?? "percentage"
        language = try container.decodeIfPresent(String.self, forKey: .language) ?? "cs"
        historyPeriod = try container.decodeIfPresent(String.self, forKey: .historyPeriod) ?? "week"
        notifyServices = try container.decodeIfPresent([String].self, forKey: .notifyServices) ?? []
    }
}
