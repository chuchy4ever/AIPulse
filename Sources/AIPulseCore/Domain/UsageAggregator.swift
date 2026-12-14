import Foundation

public enum UsageAggregator {
    public static func provider(
        daily: [DailyUsage],
        today: String,
        weeklyResetsAt: String?,
        periods: Periods,
        weeks: Int = 12
    ) -> ProviderUsage {
        let days = daily.sorted { $0.day < $1.day }
        let currentWeek = periods.isoWeekKey(today)
        let currentWeekDays = currentWeek.map { week in
            days.filter { periods.isoWeekKey($0.day) == week }
        } ?? []
        return ProviderUsage(
            totals: days.reduce(UsageTotals.zero) { $0 + totals($1) },
            daily: days.map { PeriodUsage(key: $0.day, totals: totals($0)) },
            weekly: Array(group(days, key: periods.isoWeekKey).suffix(weeks)),
            monthly: group(days, key: periods.monthKey),
            byModel: byModel(days),
            byWeekday: byWeekday(days, periods: periods),
            currentWeekByModel: byModel(currentWeekDays),
            limitWindowByWeekday: limitWindowByWeekday(days, resetsAt: weeklyResetsAt, periods: periods)
        )
    }

    private static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plainFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static func totals(_ day: DailyUsage) -> UsageTotals {
        UsageTotals(tokens: day.tokens, cost: day.cost)
    }

    private static func group(_ days: [DailyUsage], key: (String) -> String?) -> [PeriodUsage] {
        var sums: [String: UsageTotals] = [:]
        for day in days {
            guard let period = key(day.day) else {
                continue
            }
            sums[period] = (sums[period] ?? .zero) + totals(day)
        }
        return sums.keys.sorted().map { PeriodUsage(key: $0, totals: sums[$0] ?? .zero) }
    }

    private static func byModel(_ days: [DailyUsage]) -> [ModelTotal] {
        var sums: [String: UsageTotals] = [:]
        for day in days {
            for usage in day.models {
                sums[usage.model] = (sums[usage.model] ?? .zero) + UsageTotals(tokens: usage.tokens, cost: usage.cost)
            }
        }
        return sums
            .map { ModelTotal(model: $0.key, totals: $0.value) }
            .sorted { left, right in
                left.totals.total != right.totals.total
                    ? left.totals.total > right.totals.total
                    : left.model < right.model
            }
    }

    private static func byWeekday(_ days: [DailyUsage], periods: Periods) -> [WeekdayTotal] {
        (1...7).map { weekday in
            let matching = days.filter { periods.isoWeekday($0.day) == weekday }
            return WeekdayTotal(
                weekday: weekday,
                totals: matching.reduce(UsageTotals.zero) { $0 + totals($1) },
                days: matching.count
            )
        }
    }

    private static func limitWindowByWeekday(_ days: [DailyUsage], resetsAt: String?, periods: Periods) -> [WeekdayTotal]? {
        guard let resetsAt = resetsAt, let end = parseDate(resetsAt) else {
            return nil
        }
        let window = periods.daysInWindow(resetsAt: end)
        return byWeekday(days.filter { window.contains($0.day) }, periods: periods)
    }

    private static func parseDate(_ text: String) -> Date? {
        fractionalFormatter.date(from: text) ?? plainFormatter.date(from: text)
    }
}
