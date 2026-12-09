import XCTest
@testable import OnBudget
import OnBudgetKit

/// The set-aside this-week status line (owner, Dec 3, 2026 —
/// Model B; Dec 9, 2026 — P1, shared with the Calculator): the
/// target and what already moved toward it, so the amount reads
/// as a target, not a second deduction. The Funds page's editor
/// and the Calculator's set-aside section render the SAME line
/// from the shared `SetAsideStatusLine` helper — these tests pin
/// it with the owner's live figures, so the two can never
/// disagree again.
final class SetAsideStatusLineTests: XCTestCase {

    private func week(
        target: Int, moved: Int?, remaining: Int?, credited: Int? = 0
    ) -> WeekResult {
        WeekResult(
            weekStart: "2026-12-06", baseAvailableCents: 41186, tempCents: 0,
            carriedDebtCents: 0, chargesCents: 38650, availableCents: 2536,
            weekLocked: false, pendingRefundExcludedCents: 0,
            unlinkedExcessCents: 0, overrideCents: nil,
            debtPaymentCents: 7895,
            weeklySetAsideCents: target, allowanceOutCents: moved ?? 0,
            allowanceToFundCents: moved, setAsideRemainingCents: remaining,
            setAsideCreditedCents: credited, fundReturnsCents: 0
        )
    }

    // MARK: - Owner's live week (Dec 9, 2026)

    /// $75 target, $50 already moved, $25 more at the close —
    /// the line the task names: the Calculator used to show none
    /// of this.
    func testOwnersWeekTargetMovedAndRemaining() {
        XCTAssertEqual(
            SetAsideStatusLine.line(savedCents: 7500, setAsideOn: true, week: week(target: 7500, moved: 5000, remaining: 2500)),
            "$75.00 target, $50.00 already moved, $25.00 more at the close."
        )
    }

    /// Nothing moved yet: the target line says so, instead of
    /// reading as if the week were done.
    func testNothingMovedYet() {
        XCTAssertEqual(
            SetAsideStatusLine.line(savedCents: 7500, setAsideOn: true, week: week(target: 7500, moved: 0, remaining: 7500)),
            "$75.00 target each week — nothing moved yet this week."
        )
    }

    // MARK: - Week not loaded yet

    /// No week yet: the target falls back to the saved amount and
    /// the moved figure is unknown, so the line reads target-only.
    func testWeekNotLoadedReadsTargetOnly() {
        XCTAssertEqual(
            SetAsideStatusLine.line(savedCents: 7500, setAsideOn: true, week: nil),
            "$75.00 target each week."
        )
    }

    /// No saved amount yet (refresh still landing): no line at
    /// all — never a target invented from nothing.
    func testNoSavedAmountShowsNoLine() {
        XCTAssertNil(
            SetAsideStatusLine.line(savedCents: nil, setAsideOn: true, week: nil)
        )
        XCTAssertNil(
            SetAsideStatusLine.line(savedCents: nil, setAsideOn: true, week: week(target: 7500, moved: 5000, remaining: 2500))
        )
    }

    // MARK: - Off

    /// Off with a saved amount: nothing moves automatically, and
    /// the amount stays saved.
    func testOffKeepsSavedAmount() {
        XCTAssertEqual(
            SetAsideStatusLine.line(savedCents: 7500, setAsideOn: false, week: nil),
            "Off — nothing is set aside automatically. The $75.00 stays saved."
        )
    }

    /// Off with nothing saved: the stays-saved tail drops off.
    func testOffWithNothingSaved() {
        XCTAssertEqual(
            SetAsideStatusLine.line(savedCents: 0, setAsideOn: false, week: nil),
            "Off — nothing is set aside automatically."
        )
    }

    /// Mid-week flip to OFF: this week's target is locked when the
    /// week starts, so a stored OFF with a live $75 week target
    /// still shows this week as on.
    func testMidWeekFlipKeepsThisWeekOn() {
        XCTAssertEqual(
            SetAsideStatusLine.line(savedCents: 7500, setAsideOn: false, week: week(target: 7500, moved: nil, remaining: nil)),
            "$75.00 target each week."
        )
    }

    // MARK: - Credited + older server

    /// The credit already in the fund counts (owner, Dec 5,
    /// 2026): $50 moved by hand + a $25 credit already in the
    /// fund reads "$75 already moved, $0 more at the close", not
    /// "$50 moved, $25 more".
    func testCreditedAmountCountsAsMoved() {
        XCTAssertEqual(
            SetAsideStatusLine.line(savedCents: 7500, setAsideOn: true, week: week(target: 7500, moved: 5000, remaining: 0, credited: 2500)),
            "$75.00 target, $75.00 already moved, $0.00 more at the close."
        )
    }

    /// Older server (no `set_aside_remaining_cents`): the line
    /// computes the same max(0, target − moved) itself.
    func testOlderServerComputesRemaining() {
        XCTAssertEqual(
            SetAsideStatusLine.line(savedCents: 7500, setAsideOn: true, week: week(target: 7500, moved: 5000, remaining: nil, credited: nil)),
            "$75.00 target, $50.00 already moved, $25.00 more at the close."
        )
    }
}
