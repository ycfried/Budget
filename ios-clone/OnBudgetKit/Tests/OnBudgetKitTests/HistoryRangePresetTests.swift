import XCTest
@testable import OnBudgetKit

/// Plaid historical backfill (owner, Nov 29, 2026): the preset
/// choice at bank connect maps to Plaid's
/// `transactions.days_requested` (1–730). "Since the Start of
/// This Year" is first and the default.
final class HistoryRangePresetTests: XCTestCase {
    /// Fixed UTC Gregorian calendar so day counts are exact.
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    func testDefaultIsStartOfYearAndItIsFirst() {
        XCTAssertEqual(HistoryRangePreset.default, .startOfYear)
        XCTAssertEqual(HistoryRangePreset.allCases.first, .startOfYear)
        XCTAssertEqual(HistoryRangePreset.allCases.count, 4)
    }

    func testStartOfYearReachesJanuaryFirst() {
        // Nov 29, 2026: Jan 1 → Nov 29 is 332 days, + 1 buffer
        // so the boundary date is included = 333.
        XCTAssertEqual(
            HistoryRangePreset.startOfYear.daysRequested(on: date(2026, 11, 29), calendar: calendar),
            333
        )
        // Dec 1, 2027 (the owner's example): Jan 1 → Dec 1 is
        // 334 days, + 1 = 335 — reaches Jan 1, 2027.
        XCTAssertEqual(
            HistoryRangePreset.startOfYear.daysRequested(on: date(2027, 12, 1), calendar: calendar),
            335
        )
    }

    func testStartOfYearOnJanuaryFirstIsAtLeastOneDay() {
        // Jan 1 itself is 0 days back; Plaid rejects 0, so 1.
        XCTAssertEqual(
            HistoryRangePreset.startOfYear.daysRequested(on: date(2027, 1, 1), calendar: calendar),
            1
        )
    }

    func testLastTwelveMonthsIsAboutAYear() {
        // Nov 29, 2025 → Nov 29, 2026 is 365 days, + 1 = 366.
        XCTAssertEqual(
            HistoryRangePreset.last12Months.daysRequested(on: date(2026, 11, 29), calendar: calendar),
            366
        )
    }

    func testLastSixMonthsIsAboutHalfAYear() {
        // May 29 → Nov 29, 2026 is 184 days, + 1 = 185.
        XCTAssertEqual(
            HistoryRangePreset.last6Months.daysRequested(on: date(2026, 11, 29), calendar: calendar),
            185
        )
    }

    func testMaxIsPlaidMaximum() {
        XCTAssertEqual(
            HistoryRangePreset.max.daysRequested(on: date(2026, 11, 29), calendar: calendar),
            730
        )
        XCTAssertEqual(
            HistoryRangePreset.max.daysRequested(on: date(2027, 12, 1), calendar: calendar),
            730
        )
    }

    func testDaysNeverExceedPlaidMaximumOrDropBelowOne() {
        // A start-of-year pick on Dec 31 is the whole year: Jan 1 →
        // Dec 31, 2030 is 364 days, + 1 = 365 — a within-year pick
        // can never reach the 730 cap; only `.max` returns 730.
        XCTAssertEqual(
            HistoryRangePreset.startOfYear.daysRequested(on: date(2030, 12, 31), calendar: calendar),
            365
        )
        for preset in HistoryRangePreset.allCases {
            let days = preset.daysRequested(on: date(2026, 11, 29), calendar: calendar)
            XCTAssertGreaterThanOrEqual(days, 1)
            XCTAssertLessThanOrEqual(days, 730)
        }
    }
}
