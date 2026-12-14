import Foundation

public struct Periods: Sendable {
    private let timeZone: TimeZone

    public init(timeZone: TimeZone = .current) {
        self.timeZone = timeZone
    }

    public func date(_ day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else {
            return nil
        }
        var components = DateComponents()
        components.year = parts[0]
        components.month = parts[1]
        components.day = parts[2]
        guard let start = gregorian.date(from: components), dayKey(start) == day else {
            return nil
        }
        return start
    }

    public func dayKey(_ date: Date) -> String {
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public func isoWeekKey(_ day: String) -> String? {
        guard let start = date(day) else {
            return nil
        }
        let parts = isoCalendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: start)
        guard let year = parts.yearForWeekOfYear, let week = parts.weekOfYear else {
            return nil
        }
        return String(format: "%04d-W%02d", year, week)
    }

    public func monthKey(_ day: String) -> String? {
        guard date(day) != nil else {
            return nil
        }
        return String(day.prefix(7))
    }

    public func isoWeekday(_ day: String) -> Int? {
        guard let start = date(day) else {
            return nil
        }
        let weekday = gregorian.component(.weekday, from: start)
        return (weekday + 5) % 7 + 1
    }

    public func daysInWindow(resetsAt: Date, length: TimeInterval = 7 * 86400) -> ClosedRange<String> {
        dayKey(resetsAt.addingTimeInterval(-length))...dayKey(resetsAt.addingTimeInterval(-1))
    }

    private var gregorian: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private var isoCalendar: Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = timeZone
        return calendar
    }
}
