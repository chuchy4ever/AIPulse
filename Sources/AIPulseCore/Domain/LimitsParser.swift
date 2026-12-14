import Foundation

public enum LimitsParserError: Error, Equatable {
    case notObject
}

public enum LimitsParser {
    public static func parse(_ data: Data) throws -> (session: LimitWindow?, weekly: LimitWindow?) {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LimitsParserError.notObject
        }
        let entries = (root["limits"] as? [[String: Any]]) ?? []
        let weekly = entry(in: entries, kinds: ["weekly_all"]).flatMap(window(from:))
            ?? legacyWindow(root["seven_day"])
        let session = entry(in: entries, kinds: ["session", "five_hour"]).flatMap(window(from:))
            ?? legacyWindow(root["five_hour"])
        return (session, weekly)
    }

    private static func entry(in entries: [[String: Any]], kinds: [String]) -> [String: Any]? {
        entries.first { entry in
            guard let kind = entry["kind"] as? String else { return false }
            return kinds.contains(kind)
        }
    }

    private static func window(from entry: [String: Any]) -> LimitWindow? {
        guard let percent = (entry["percent"] as? NSNumber)?.intValue else { return nil }
        return LimitWindow(percent: percent, resetsAt: entry["resets_at"] as? String)
    }

    private static func legacyWindow(_ value: Any?) -> LimitWindow? {
        guard
            let object = value as? [String: Any],
            let utilization = (object["utilization"] as? NSNumber)?.doubleValue
        else {
            return nil
        }
        return LimitWindow(percent: Int(utilization.rounded()), resetsAt: object["resets_at"] as? String)
    }
}
