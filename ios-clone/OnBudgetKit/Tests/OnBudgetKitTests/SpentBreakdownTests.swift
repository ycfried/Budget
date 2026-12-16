import XCTest
@testable import OnBudgetKit

/// Owner, Dec 15, 2026: "why does my account say zero spend so
/// far, balance $325 and zero spent?" An unlinked $148.28 Amazon
/// refund netted against $61.74 of charges, so net Spent read
/// $0.00 and hid the purchases. Home and the Weekly Allowance
/// sheet now show gross spent, refund applied, and net, with
/// the $86.54 held remainder named.
final class SpentBreakdownTests: XCTestCase {
    private func week(
        charges: Int, available: Int, excess: Int = 0,
        gross: Int? = nil, applied: Int? = nil
    ) -> WeekResult {
        WeekResult(
            weekStart: "2026-12-13", baseAvailableCents: 32500, tempCents: 0,
            carriedDebtCents: 0, chargesCents: charges, availableCents: available,
            weekLocked: false, pendingRefundExcludedCents: 0,
            unlinkedExcessCents: excess,
            debtPaymentCents: 0, weeklySetAsideCents: 7500,
            baseCents: 40000, grossChargesCents: gross, refundAppliedCents: applied
        )
    }

    func testOwnerUnlinkedRefundCoversSpending() {
        // $61.74 spent, $148.28 unlinked refund: $61.74 applied,
        // $86.54 held, net $0, balance back to the full $325 pool.
        let w = week(charges: 0, available: 32500, excess: 8654, gross: 6174, applied: 6174)
        let b = w.spentBreakdown
        XCTAssertEqual(b?.grossCents, 6174)
        XCTAssertEqual(b?.refundAppliedCents, 6174)
        XCTAssertEqual(b?.netCents, 0)
        XCTAssertEqual(b?.heldExcessCents, 8654)
        XCTAssertEqual(w.spentBreakdownLine, "Spent $61.74 · Refund −$61.74 · Net $0.00")
    }

    func testSheetRowsGrossRefundNetHeldReconcile() {
        let w = week(charges: 0, available: 32500, excess: 8654, gross: 6174, applied: 6174)
        let rows = w.sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label), [
            "Weekly Allowance", "Set Aside", "Available to Spend",
            "Spent", "Refund Applied", "Net Spent", "Balance", "Refund Held",
        ])
        XCTAssertEqual(rows.map(\.displayValue), [
            "$400.00", "-$75.00", "$325.00",
            "$61.74", "-$61.74", "$0.00", "$325.00", "$86.54",
        ])
    }

    func testPartialRefundStillShowsBreakdown() {
        // $100 spent, $30 refund applied: net $70, no held excess.
        let w = week(charges: 7000, available: 25500, gross: 10000, applied: 3000)
        XCTAssertEqual(w.spentBreakdownLine, "Spent $100.00 · Refund −$30.00 · Net $70.00")
        XCTAssertFalse(w.sheetRows(baseAllowanceCents: 40000).contains { $0.label == "Refund Held" })
    }

    func testNoRefundKeepsPlainSpentRow() {
        let w = week(charges: 6174, available: 26326, gross: 6174, applied: 0)
        XCTAssertNil(w.spentBreakdown)
        XCTAssertNil(w.spentBreakdownLine)
        let rows = w.sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.filter { $0.label == "Spent" }.map(\.cents), [6174])
        XCTAssertFalse(rows.contains { $0.label == "Net Spent" })
    }

    func testOlderServerWithoutFieldsFallsBack() {
        // No gross/applied keys: no breakdown invented from net
        // alone, but held excess still gets its named row.
        let w = week(charges: 0, available: 32500, excess: 8654)
        XCTAssertNil(w.spentBreakdown)
        XCTAssertTrue(w.sheetRows(baseAllowanceCents: 40000).contains { $0.label == "Refund Held" && $0.cents == 8654 })
    }

    func testGrossOnlyDerivesApplied() {
        let w = week(charges: 0, available: 32500, excess: 8654, gross: 6174)
        XCTAssertEqual(w.spentBreakdown?.refundAppliedCents, 6174)
    }

    func testDecodesGrossAndAppliedFields() throws {
        let json = """
        {"week_start":"2026-12-13","base_cents":40000,"base_available_cents":32500,
         "temp_cents":0,"carried_debt_cents":0,"debt_payment_cents":0,
         "charges_cents":0,"available_cents":32500,"weekly_set_aside_cents":7500,
         "week_locked":false,"pending_refund_excluded_cents":0,
         "unlinked_excess_cents":8654,"gross_charges_cents":6174,
         "refund_applied_cents":6174}
        """
        let w = try JSONDecoder().decode(WeekResult.self, from: Data(json.utf8))
        XCTAssertEqual(w.grossChargesCents, 6174)
        XCTAssertEqual(w.refundAppliedCents, 6174)
        XCTAssertEqual(w.spentBreakdown?.heldExcessCents, 8654)
    }
}
