import XCTest
@testable import OnBudgetKit

/// Owner, Dec 14, 2026: Adjust This Week's Allowance headlined
/// "Current Total $196.05" — the set allowance minus debt and
/// set-aside, excluding money added back. Neither the $400
/// allowance he set nor the $411.86 available to spend. These
/// tests pin the reconciling figures and both mode previews.
final class AdjustAllowanceFiguresTests: XCTestCase {

    private func week(
        baseAvailable: Int, temp: Int = 0, returns: Int = 0,
        override: Int? = nil, debtPayment: Int? = nil,
        setAside: Int = 0, allowanceOut: Int = 0, toFund: Int? = nil,
        charges: Int = 0, available: Int
    ) -> WeekResult {
        WeekResult(
            weekStart: "2026-12-06", baseAvailableCents: baseAvailable,
            tempCents: temp, carriedDebtCents: 0, chargesCents: charges,
            availableCents: available, weekLocked: false,
            pendingRefundExcludedCents: 0, unlinkedExcessCents: 0,
            overrideCents: override, debtPaymentCents: debtPayment,
            weeklySetAsideCents: setAside, allowanceOutCents: allowanceOut,
            allowanceToFundCents: toFund, fundReturnsCents: returns
        )
    }

    /// The owner's Dec 10 screenshot week: $400 set, $215.81 added
    /// back, $203.95 set aside ($78.95 debt + $75 target + $50
    /// manual), $411.86 available to spend, $435.40 spent.
    func testOwnerScreenshotWeekReconciles() {
        let figures = week(
            baseAvailable: 19605, returns: 21581, debtPayment: 7895,
            setAside: 7500, allowanceOut: 5000, toFund: 5000,
            charges: 43540, available: -2354
        ).adjustAllowanceFigures(baseAllowanceCents: 40000)
        XCTAssertEqual(figures?.allowanceCents, 40000)
        XCTAssertEqual(figures?.addedCents, 21581)
        XCTAssertEqual(figures?.temporaryDecreaseCents, 0)
        XCTAssertEqual(figures?.setAsideCents, 20395)
        XCTAssertEqual(figures?.availableToSpendCents, 41186)
        // The card adds up in plain sight.
        if let figures {
            XCTAssertEqual(
                figures.allowanceCents + figures.addedCents
                    - figures.temporaryDecreaseCents - figures.setAsideCents,
                figures.availableToSpendCents
            )
        }
    }

    func testAddPreviewRaisesAvailableByAmount() {
        let figures = week(
            baseAvailable: 19605, returns: 21581, debtPayment: 7895,
            setAside: 7500, allowanceOut: 5000, toFund: 5000,
            charges: 43540, available: -2354
        ).adjustAllowanceFigures(baseAllowanceCents: 40000)
        XCTAssertEqual(figures?.availableAfterAdding(5000), 46186)
    }

    /// Set Total sets the allowance itself; set-aside still comes
    /// off it and returns already added stay added.
    func testSetTotalPreviewStillSubtractsSetAside() {
        let figures = week(
            baseAvailable: 19605, returns: 21581, debtPayment: 7895,
            setAside: 7500, allowanceOut: 5000, toFund: 5000,
            charges: 43540, available: -2354
        ).adjustAllowanceFigures(baseAllowanceCents: 40000)
        XCTAssertEqual(figures?.availableAfterSettingTotal(50000), 51186)
        XCTAssertEqual(figures?.availableAfterSettingTotal(40000), 41186)
    }

    func testTemporaryIncreaseCountsAsAdded() {
        let figures = week(
            baseAvailable: 50000, override: 50000, available: 50000
        ).adjustAllowanceFigures(baseAllowanceCents: 40000)
        XCTAssertEqual(figures?.addedCents, 10000)
        XCTAssertEqual(figures?.availableToSpendCents, 50000)
        // Setting a new total replaces the temporary increase.
        XCTAssertEqual(figures?.availableAfterSettingTotal(45000), 45000)
    }

    func testTemporaryDecreaseIsItsOwnDeduction() {
        let figures = week(
            baseAvailable: 30000, override: 30000, available: 30000
        ).adjustAllowanceFigures(baseAllowanceCents: 40000)
        XCTAssertEqual(figures?.addedCents, 0)
        XCTAssertEqual(figures?.temporaryDecreaseCents, 10000)
        XCTAssertEqual(figures?.availableToSpendCents, 30000)
    }

    func testUnknownBaseIsNil() {
        let figures = week(baseAvailable: 40000, available: 40000)
            .adjustAllowanceFigures(baseAllowanceCents: nil)
        XCTAssertNil(figures)
    }
}
