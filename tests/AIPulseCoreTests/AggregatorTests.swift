import Foundation
import XCTest
@testable import AIPulseCore

final class AggregatorTests: XCTestCase {
    private struct Fixture: Decodable {
        struct Day: Decodable {
            struct Model: Decodable {
                let modelName: String
                let inputTokens: Int
                let outputTokens: Int
                let cacheCreationTokens: Int
                let cacheReadTokens: Int
                let cost: Double
            }

            let date: String
            let modelBreakdowns: [Model]
        }

        let daily: [Day]
    }

    private let periods = Periods(timeZone: TimeZone(identifier: "Europe/Prague")!)
    private let today = "2026-10-05"

    private func days() throws -> [DailyUsage] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "daily", withExtension: "json", subdirectory: "Fixtures/collect"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        return fixture.daily.map { day in
            DailyUsage(day: day.date, models: day.modelBreakdowns.map { model in
                ModelUsage(
                    model: model.modelName,
                    tokens: TokenCounts(
                        input: model.inputTokens,
                        output: model.outputTokens,
                        cacheCreation: model.cacheCreationTokens,
                        cacheRead: model.cacheReadTokens
                    ),
                    cost: model.cost
                )
            })
        }
    }

    private func provider(resetsAt: String? = nil, weeks: Int = 12) throws -> ProviderUsage {
        UsageAggregator.provider(
            daily: try days(),
            today: today,
            weeklyResetsAt: resetsAt,
            periods: periods,
            weeks: weeks
        )
    }

    func testWeeklyKeysAndTotals() throws {
        let result = try provider()
        XCTAssertEqual(result.weekly.map(\.key), ["2026-W35", "2026-W36", "2026-W37", "2026-W38", "2026-W39", "2026-W40", "2026-W41"])
        XCTAssertEqual(result.weekly.map(\.totals.total), [1012800, 1526495, 742175, 474635, 592535, 371870, 654275])
    }

    func testMonthlyKeysTotalsAndGrandTotal() throws {
        let result = try provider()
        XCTAssertEqual(result.monthly.map(\.key), ["2026-08", "2026-09", "2026-10"])
        XCTAssertEqual(result.monthly.map(\.totals.total), [1686350, 2662290, 1026145])
        XCTAssertEqual(result.totals.total, 5374785)
        XCTAssertEqual(result.totals.cost, 31.26, accuracy: 1e-9)
    }

    func testDailyIsAscendingWithCost() throws {
        let result = try provider()
        XCTAssertEqual(result.daily.map(\.key), ["2026-08-29", "2026-08-30", "2026-08-31", "2026-09-02", "2026-09-06", "2026-09-07", "2026-09-15", "2026-09-21", "2026-10-03", "2026-10-05"])
        XCTAssertEqual(result.daily.first?.totals.total, 575530)
        XCTAssertEqual(result.daily.first?.totals.cost ?? 0, 3.26, accuracy: 1e-9)
        XCTAssertEqual(result.daily.last?.totals.total, 654275)
    }

    func testByModelSortedByTotal() throws {
        let result = try provider()
        XCTAssertEqual(result.byModel.map(\.model), ["claude-opus-5-5", "claude-haiku-5-5"])
        XCTAssertEqual(result.byModel.map(\.totals.total), [4229740, 1145045])
        XCTAssertEqual(result.byModel[0].totals.cost, 27.02, accuracy: 1e-9)
        XCTAssertEqual(result.byModel[1].totals.cost, 4.24, accuracy: 1e-9)
    }

    func testByWeekdayHasSevenEntries() throws {
        let result = try provider()
        XCTAssertEqual(result.byWeekday.map(\.weekday), [1, 2, 3, 4, 5, 6, 7])
        XCTAssertEqual(result.byWeekday.map(\.totals.total), [2662535, 474635, 528615, 0, 0, 947400, 761600])
        XCTAssertEqual(result.byWeekday.map(\.days), [4, 1, 1, 0, 0, 2, 2])
    }

    func testCurrentWeekByModelOnlyUsesTodayIsoWeek() throws {
        let result = try provider()
        XCTAssertEqual(result.currentWeekByModel.map(\.model), ["claude-opus-5-5", "claude-haiku-5-5"])
        XCTAssertEqual(result.currentWeekByModel.map(\.totals.total), [508795, 145480])
        XCTAssertEqual(result.currentWeekByModel[0].totals.cost, 3.27, accuracy: 1e-9)
        XCTAssertEqual(result.currentWeekByModel[1].totals.cost, 0.55, accuracy: 1e-9)
    }

    func testWeeksTrimKeepsLastThree() throws {
        let result = try provider(weeks: 3)
        XCTAssertEqual(result.weekly.map(\.key), ["2026-W39", "2026-W40", "2026-W41"])
        XCTAssertEqual(result.weekly.map(\.totals.total), [592535, 371870, 654275])
    }

    func testPeriodsIsoKeysAndWeekday() {
        XCTAssertEqual(periods.isoWeekKey("2027-01-01"), "2026-W53")
        XCTAssertEqual(periods.isoWeekKey("2026-12-28"), "2026-W53")
        XCTAssertEqual(periods.isoWeekday("2026-12-13"), 7)
    }

    func testLimitWindowCountsOnlyDaysInsideResetWindow() throws {
        let result = try provider(resetsAt: "2026-10-06T09:00:00+00:00")
        let window = try XCTUnwrap(result.limitWindowByWeekday)
        XCTAssertEqual(window.map(\.weekday), [1, 2, 3, 4, 5, 6, 7])
        XCTAssertEqual(window.map(\.totals.total), [654275, 0, 0, 0, 0, 371870, 0])
        XCTAssertEqual(window.map(\.days), [1, 0, 0, 0, 0, 1, 0])
        XCTAssertEqual(window[0].totals.cost, 3.82, accuracy: 1e-9)
        XCTAssertEqual(window[5].totals.cost, 2.19, accuracy: 1e-9)
    }

    func testLimitWindowDayRangeFromResetsAt() throws {
        let resetsAt = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-06T09:00:00+00:00"))
        XCTAssertEqual(periods.daysInWindow(resetsAt: resetsAt), "2026-09-29"..."2026-10-06")
    }

    func testLimitWindowNilForMissingOrInvalidResetsAt() throws {
        XCTAssertNil(try provider(resetsAt: nil).limitWindowByWeekday)
        XCTAssertNil(try provider(resetsAt: "nesmysl").limitWindowByWeekday)
    }
}
