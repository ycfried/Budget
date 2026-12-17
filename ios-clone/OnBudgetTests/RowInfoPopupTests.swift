import XCTest
@testable import OnBudget
import OnBudgetKit

/// The row-info popups (owner, Dec 9, 2026): every Weekly
/// Allowance / Funds breakdown row carries an ⓘ that opens a
/// short popup — bigger than the old system alert, the figures
/// large and coloured, the calculation easy to read, the
/// explanation one short line. These tests pin the popup
/// content with the owner's live figures, so the popup can
/// never disagree with its row. The row HEIGHT itself (the
/// fix that prompted this) has no unit-testable seam — it is
/// SwiftUI layout — so it is covered by the device check, not
/// by a test here.
final class RowInfoPopupTests: XCTestCase {

    // MARK: - Owner's live week (Dec 9, 2026)

    /// The owner's exact figures, Dec 14, 2026: Weekly Allowance
    /// $400.00, Added Allowance +$215.81 (fund return), Set Aside
    /// −$203.95 (Debt $78.95 + Extra Spending $125.00 — $75.00
    /// weekly target + $50.00 moved by hand), Available to Spend
    /// $411.86, Spent $435.40, Balance −$23.54, Purchases 17.
    private func ownersLiveWeek() -> WeekResult {
        WeekResult(
            weekStart: "2026-12-06", baseAvailableCents: 19605, tempCents: 0,
            carriedDebtCents: 0, chargesCents: 43540, availableCents: -2354,
            weekLocked: false, pendingRefundExcludedCents: 0,
            unlinkedExcessCents: 0, overrideCents: nil,
            debtPaymentCents: 7895,
            weeklySetAsideCents: 7500, allowanceOutCents: 5000,
            allowanceToFundCents: 5000, setAsideRemainingCents: 0,
            setAsideCreditedCents: 7500, fundReturnsCents: 21581,
            baseCents: 40000
        )
    }

    // MARK: - Set Aside: the breakdown shows the math

    func testSetAsideOwnersLiveWeekShowsTheMath() {
        let content = RowInfo.content(label: "Set Aside", value: "-$203.95", week: ownersLiveWeek())
        XCTAssertEqual(content.title, "Set Aside")
        // One short line, not the old paragraph.
        XCTAssertFalse(content.explanation.contains("\n"))
        XCTAssertEqual(content.explanation, "This left at the start of the week. It's already gone from what you can spend.")
        XCTAssertEqual(content.lines, [
            RowInfoLine(label: "Overspent (Past) Payment", value: "$78.95"),
            RowInfoLine(label: "Extra Spending", value: "$125.00",
                        detail: "= $75.00 weekly target + $50.00 moved by hand"),
        ])
        XCTAssertEqual(content.total, RowInfoLine(label: "Total set aside", value: "$203.95"))
    }

    func testSetAsideDebtOnlyOmitsExtraSpending() {
        // Debt with no Extra Spending: the popup names only the
        // destination that actually took money.
        let week = WeekResult(
            weekStart: "2026-12-06", baseAvailableCents: 19605, tempCents: 0,
            carriedDebtCents: 0, chargesCents: 43540, availableCents: -2354,
            weekLocked: false, pendingRefundExcludedCents: 0,
            unlinkedExcessCents: 0, overrideCents: nil,
            debtPaymentCents: 7895,
            weeklySetAsideCents: 0, allowanceOutCents: 0,
            allowanceToFundCents: 0, setAsideRemainingCents: 0,
            setAsideCreditedCents: 0, fundReturnsCents: 0
        )
        let content = RowInfo.content(label: "Set Aside", value: "-$78.95", week: week)
        XCTAssertEqual(content.lines, [RowInfoLine(label: "Overspent (Past) Payment", value: "$78.95")])
        XCTAssertEqual(content.total, RowInfoLine(label: "Total set aside", value: "$78.95"))
    }

    func testSetAsideExtraOnlyWithoutManualMovesHasNoMathDetail() {
        // Extra Spending from the target alone: no "moved by
        // hand" to show, so no detail line.
        let week = WeekResult(
            weekStart: "2026-12-06", baseAvailableCents: 19605, tempCents: 0,
            carriedDebtCents: 0, chargesCents: 43540, availableCents: -2354,
            weekLocked: false, pendingRefundExcludedCents: 0,
            unlinkedExcessCents: 0, overrideCents: nil,
            debtPaymentCents: 0,
            weeklySetAsideCents: 7500, allowanceOutCents: 0,
            allowanceToFundCents: 0, setAsideRemainingCents: 0,
            setAsideCreditedCents: 7500, fundReturnsCents: 0
        )
        let content = RowInfo.content(label: "Set Aside", value: "-$75.00", week: week)
        XCTAssertEqual(content.lines, [RowInfoLine(label: "Extra Spending", value: "$75.00")])
        XCTAssertEqual(content.total, RowInfoLine(label: "Total set aside", value: "$75.00"))
    }

    func testSetAsideWithoutWeekFallsBackToSingleLine() {
        // Defensive: no week data, the popup still shows the
        // row's own figure rather than nothing.
        let content = RowInfo.content(label: "Set Aside", value: "-$203.95", week: nil)
        XCTAssertEqual(content.lines, [RowInfoLine(label: "Set Aside", value: "-$203.95")])
        XCTAssertNil(content.total)
    }

    // MARK: - Every other row: short copy, figure matches the row

    func testSimpleRowsExplainInOneShortLineAndMatchTheRowFigure() {
        let week = ownersLiveWeek()
        let cases: [(label: String, value: String, explanation: String)] = [
            ("Weekly Allowance", "$400.00", "Your set weekly allowance."),
            ("Added Allowance", "+$215.81", "Money added this week, returned from funds or added one time."),
            ("Available to Spend", "$411.86", "Your allowance, plus additions, minus what was set aside."),
            ("Spent", "$435.40", "What you spent this week."),
            ("Balance", "-$23.54", "What is left to spend."),
            ("Purchases", "17", "How many purchases you made this week."),
        ]
        for (label, value, explanation) in cases {
            let content = RowInfo.content(label: label, value: value, week: week)
            XCTAssertEqual(content.title, label, label)
            XCTAssertEqual(content.explanation, explanation, label)
            XCTAssertFalse(content.explanation.contains("\n"), label)
            // The popup figure is the row's own displayed value.
            XCTAssertEqual(content.lines, [RowInfoLine(label: label, value: value)], label)
            XCTAssertNil(content.total, label)
        }
    }
}
