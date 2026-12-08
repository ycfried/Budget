// OnBudgetKitTests — APIDecodingTests.swift
//
// Response decoding against fixtures copied from the real shapes in
// live.js (v66) and the Edge Function sources. No network.

import Foundation
import XCTest
@testable import OnBudgetKit

private func decode<T: Decodable>(_ json: String, as type: T.Type = T.self) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

final class APIDecodingTests: XCTestCase {
    func testTransactionDecodesFullRow() throws {
        let json = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "household_id": "22222222-2222-2222-2222-222222222222",
          "date": "2026-11-02",
          "merchant": "AMAZON MARKEPLACE NA PA",
          "amount_cents": 1059,
          "card_suffix": "1005",
          "source": "plaid",
          "state": "verified",
          "kind": "charge",
          "fund_allocation_cents": 0,
          "excluded": false,
          "exclude_reason": "",
          "late": false,
          "external_id": "plaid-txn-1",
          "dedupe_hash": "deadbeef",
          "original_purchase_id": null,
          "pre_exclusion_state": null,
          "created_at": "2026-11-02T12:00:00Z"
        }
        """
        let txn: Transaction = try decode(json)
        XCTAssertEqual(txn.merchant, "AMAZON MARKEPLACE NA PA")
        XCTAssertEqual(txn.amountCents, 1059)
        XCTAssertEqual(txn.cardSuffix, "1005")
        XCTAssertEqual(txn.source, .plaid)
        XCTAssertEqual(txn.state, .verified)
        XCTAssertEqual(txn.kind, .charge)
        XCTAssertFalse(txn.isInTrash)
        XCTAssertFalse(txn.isPendingRefund)
    }

    func testTransactionTrashAndPendingRefundFlags() throws {
        let trashed: Transaction = try decode("""
        {"id": "11111111-1111-1111-1111-111111111111",
         "household_id": "22222222-2222-2222-2222-222222222222",
         "date": "2026-11-03", "merchant": "X", "amount_cents": -200,
         "card_suffix": "1005", "source": "plaid", "state": "excluded",
         "kind": "refund", "fund_allocation_cents": 0, "excluded": true,
         "exclude_reason": "duplicate", "late": false,
         "dedupe_hash": "h", "created_at": "2026-11-03T00:00:00Z"}
        """)
        XCTAssertTrue(trashed.isInTrash)

        let pendingRefund: Transaction = try decode("""
        {"id": "11111111-1111-1111-1111-111111111111",
         "household_id": "22222222-2222-2222-2222-222222222222",
         "date": "2026-11-03", "merchant": "X", "amount_cents": -200,
         "card_suffix": "1005", "source": "amex_alert", "state": "provisional",
         "kind": "refund", "fund_allocation_cents": 0, "excluded": false,
         "exclude_reason": "", "late": false,
         "dedupe_hash": "h", "created_at": "2026-11-03T00:00:00Z"}
        """)
        XCTAssertTrue(pendingRefund.isPendingRefund)
    }

    func testUnknownKindDecodesWithoutFailing() throws {
        let txn: Transaction = try decode("""
        {"id": "11111111-1111-1111-1111-111111111111",
         "household_id": "22222222-2222-2222-2222-222222222222",
         "date": "2026-11-03", "merchant": "X", "amount_cents": 100,
         "card_suffix": "0000", "source": "manual", "state": "provisional",
         "kind": "mystery_kind", "fund_allocation_cents": 0, "excluded": false,
         "exclude_reason": "", "late": false,
         "dedupe_hash": "h", "created_at": "2026-11-03T00:00:00Z"}
        """)
        XCTAssertEqual(txn.kind, .other("mystery_kind"))
        XCTAssertEqual(txn.kind.rawValue, "mystery_kind")
    }

    func testWeekResultDecodesFlat() throws {
        let week: WeekResult = try decode("""
        {"week_start": "2026-11-08", "base_available_cents": 37500,
         "temp_cents": 0, "carried_debt_cents": 0, "charges_cents": 1059,
         "available_cents": 36441, "week_locked": false,
         "pending_refund_excluded_cents": 0, "unlinked_excess_cents": 0}
        """)
        XCTAssertEqual(week.weekStart, "2026-11-08")
        XCTAssertEqual(week.availableCents, 36441)
        XCTAssertFalse(week.weekLocked)
    }

    func testWeekResultToleratesWrappedResult() throws {
        // live.js reads `week.result ?? week` — both shapes decode.
        let week: WeekResult = try decode("""
        {"result": {"week_start": "2026-11-08", "base_available_cents": 37500,
         "temp_cents": 5000, "carried_debt_cents": 1000, "charges_cents": 2000,
         "available_cents": 40500, "week_locked": false,
         "pending_refund_excluded_cents": 0, "unlinked_excess_cents": 0}}
        """)
        XCTAssertEqual(week.tempCents, 5000)
        XCTAssertEqual(week.carriedDebtCents, 1000)
        // An old-server payload carries no `weekly_set_aside_cents`
        // key — it still decodes, with no set-aside in effect.
        XCTAssertEqual(week.weeklySetAsideCents, 0)
    }

    func testWeekResultDecodesWeeklySetAsideCents() throws {
        // Weekly set-aside (owner, Dec 2, 2026 — spec §3.9): a new
        // server reports it, and the sheet shows it as its own
        // deduction row after the Base Allowance row.
        let week: WeekResult = try decode("""
        {"result": {"week_start": "2026-11-08", "base_available_cents": 32500,
         "temp_cents": 0, "carried_debt_cents": 0, "debt_payment_cents": 0,
         "charges_cents": 2000, "available_cents": 30500,
         "weekly_set_aside_cents": 5000, "week_locked": false,
         "pending_refund_excluded_cents": 0, "unlinked_excess_cents": 0}}
        """)
        XCTAssertEqual(week.weeklySetAsideCents, 5000)
        XCTAssertEqual(week.sheetRows(baseAllowanceCents: 37500).map(\.label),
                       ["Base Allowance", "Set Aside for Extra Spending", "Allowance", "Spent", "Balance"])
    }

    func testWeekResultDecodesFundReturnsCents() throws {
        // Fund returns (owner, Dec 6, 2026 — Take Money Out
        // destination choice, PR #161): a new server reports the
        // money returned from the Extra Spending fund to Spending
        // this week, and the sheet shows it as its own addition
        // row. An old-server payload carries no
        // `fund_returns_cents` key — it still decodes, with no
        // return in effect.
        let week: WeekResult = try decode("""
        {"week_start": "2026-11-08", "base_available_cents": 40000,
         "temp_cents": 0, "carried_debt_cents": 0,
         "charges_cents": 1000, "available_cents": 41500,
         "fund_returns_cents": 2500, "week_locked": false,
         "pending_refund_excluded_cents": 0, "unlinked_excess_cents": 0}
        """)
        XCTAssertEqual(week.fundReturnsCents, 2500)
        XCTAssertEqual(week.sheetRows(baseAllowanceCents: 40000).map(\.label),
                       ["Base Allowance", "Returned from Extra Spending", "Allowance", "Spent", "Balance"])
        let oldWeek: WeekResult = try decode("""
        {"week_start": "2026-11-08", "base_available_cents": 37500,
         "temp_cents": 0, "carried_debt_cents": 0, "charges_cents": 1059,
         "available_cents": 36441, "week_locked": false,
         "pending_refund_excluded_cents": 0, "unlinked_excess_cents": 0}
        """)
        XCTAssertEqual(oldWeek.fundReturnsCents, 0)
    }

    // MARK: - Weekly sheet reconciliation (phone feedback, Nov 11, 2026;
    // web v69, PR #64 Fix 1 + PR #65)

    func testWeekResultDecodesOverrideCents() throws {
        let week: WeekResult = try decode("""
        {"week_start": "2026-11-08", "base_available_cents": 47500,
         "temp_cents": 0, "override_cents": 47500, "carried_debt_cents": 0,
         "charges_cents": 0, "available_cents": 47500, "week_locked": false,
         "pending_refund_excluded_cents": 0, "unlinked_excess_cents": 0}
        """)
        XCTAssertEqual(week.overrideCents, 47500)
    }

    func testWeekResultDecodesWithoutOverrideCents() throws {
        // Responses from before PR #65 carry no `override_cents` key —
        // they still decode, with no override in effect.
        let week: WeekResult = try decode("""
        {"week_start": "2026-11-08", "base_available_cents": 37500,
         "temp_cents": 0, "carried_debt_cents": 0, "charges_cents": 1059,
         "available_cents": 36441, "week_locked": false,
         "pending_refund_excluded_cents": 0, "unlinked_excess_cents": 0}
        """)
        XCTAssertNil(week.overrideCents)
        XCTAssertEqual(week.sheetRows(baseAllowanceCents: 37500).map(\.label),
                       ["Allowance", "Spent", "Balance"])
    }

    private func weekResult(
        baseAvailable: Int, temp: Int = 0, override: Int? = nil,
        debt: Int = 0, charges: Int = 0, available: Int = 0,
        locked: Bool = false, unlinkedExcess: Int = 0,
        setAside: Int = 0, allowanceOut: Int = 0,
        toFund: Int? = nil, remaining: Int? = nil, credited: Int? = nil,
        returns: Int = 0, debtPayment: Int? = nil
    ) -> WeekResult {
        WeekResult(
            weekStart: "2026-11-08", baseAvailableCents: baseAvailable, tempCents: temp,
            carriedDebtCents: debt, chargesCents: charges, availableCents: available,
            weekLocked: locked, pendingRefundExcludedCents: 0,
            unlinkedExcessCents: unlinkedExcess, overrideCents: override,
            debtPaymentCents: debtPayment,
            weeklySetAsideCents: setAside, allowanceOutCents: allowanceOut,
            allowanceToFundCents: toFund, setAsideRemainingCents: remaining,
            setAsideCreditedCents: credited, fundReturnsCents: returns
        )
    }

    // Owner, Dec 2, 2026 (reversing the Nov 25 "Allowance first"
    // call): the Allowance row follows the rows it is computed
    // from, so the math flows top to bottom — in a plain week
    // there are no component rows, so it stays first and the week
    // reads Allowance / Spent / Balance.
    func testWeekSheetRowsNormalWeekIsThreeRows() throws {
        let rows = weekResult(baseAvailable: 37500, charges: 1059, available: 36441)
            .sheetRows(baseAllowanceCents: 37500)
        XCTAssertEqual(rows, [
            WeekSheetRow(label: "Allowance", cents: 37500),
            WeekSheetRow(label: "Spent", cents: 1059),
            WeekSheetRow(label: "Balance", cents: 36441),
        ])
    }

    func testWeekSheetRowsFundReturnAddsUp() throws {
        // $25.00 returned from Extra Spending to Spending: the
        // base stays $400.00, the return is its own addition row,
        // and the rows add up to the Allowance row
        // (40000 + 2500 = 42500).
        let rows = weekResult(baseAvailable: 40000, charges: 1000, available: 41500, returns: 2500)
            .sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows, [
            WeekSheetRow(label: "Base Allowance", cents: 40000),
            WeekSheetRow(label: "Returned from Extra Spending", cents: 2500),
            WeekSheetRow(label: "Allowance", cents: 42500),
            WeekSheetRow(label: "Spent", cents: 1000),
            WeekSheetRow(label: "Balance", cents: 41500),
        ])
    }

    func testWeekHeroLinesWithFundReturn() throws {
        // A return in the week adds a term the two-term hero
        // lines cannot carry, so neither prints its "=
        // baseAvailable" math — the debt line is nil and the
        // set-aside line falls back to just the starting
        // allowance; the Weekly sheet's rows explain the week
        // instead.
        let debtWeek = weekResult(baseAvailable: 13855, debt: 26145, charges: 0, available: 16355, returns: 2500, debtPayment: 26145)
        XCTAssertNil(debtWeek.debtMathLine(baseAllowanceCents: 40000))
        let setAsideWeek = weekResult(baseAvailable: 32500, charges: 0, available: 35000, setAside: 7500, returns: 2500)
        XCTAssertEqual(setAsideWeek.setAsideLine(baseAllowanceCents: 40000), "Base $400.00")
    }

    func testWeekSheetRowsOverrideIncrease() throws {
        // $475 override on a $375 base: the server reports temp 0, so
        // the increase comes from the override delta (PR #65).
        let rows = weekResult(baseAvailable: 47500, override: 47500, available: 47500)
            .sheetRows(baseAllowanceCents: 37500)
        XCTAssertEqual(rows.map(\.label),
                       ["Base Allowance", "Temporary Increases", "Allowance", "Spent", "Balance"])
        XCTAssertEqual(rows[2].cents, 47500)
        XCTAssertEqual(rows[0].cents, 37500)
        XCTAssertEqual(rows[1].cents, 10000)
        XCTAssertEqual(rows[4].cents, 47500)
    }

    func testWeekSheetRowsOverrideDecrease() throws {
        // $275 override on a $375 base: a Temporary decrease line.
        let rows = weekResult(baseAvailable: 27500, override: 27500, available: 27500)
            .sheetRows(baseAllowanceCents: 37500)
        XCTAssertEqual(rows.map(\.label),
                       ["Base Allowance", "Temporary Decrease", "Allowance", "Spent", "Balance"])
        XCTAssertEqual(rows[2].cents, 27500)
        XCTAssertEqual(rows[1].cents, 10000)
    }

    func testWeekSheetRowsCarriedDebt() throws {
        let rows = weekResult(baseAvailable: 0, debt: 34810, charges: 12169, available: -9479)
            .sheetRows(baseAllowanceCents: 37500)
        XCTAssertEqual(rows.map(\.label),
                       ["Base Allowance", "Carried Debt", "Allowance", "Spent", "Balance"])
        XCTAssertEqual(rows[2].cents, 2690)
        XCTAssertEqual(rows[1].cents, 34810)
        XCTAssertEqual(rows[4].cents, -9479)
    }

    func testWeekSheetRowsLegacyTempIncrease() throws {
        // No override in effect: the legacy temp_cents sum is the
        // adjustment, as before.
        let rows = weekResult(baseAvailable: 37500, temp: 5000, available: 42500)
            .sheetRows(baseAllowanceCents: 37500)
        XCTAssertEqual(rows.map(\.label),
                       ["Base Allowance", "Temporary Increases", "Allowance", "Spent", "Balance"])
        XCTAssertEqual(rows[2].cents, 42500)
        XCTAssertEqual(rows[1].cents, 5000)
    }

    func testWeekSheetRowsLockedWeekIgnoresOverride() throws {
        // A closed week is explained by its snapshot, never
        // re-explained from a later override.
        let rows = weekResult(baseAvailable: 37500, override: 47500, available: 37500, locked: true)
            .sheetRows(baseAllowanceCents: 37500)
        XCTAssertEqual(rows.map(\.label), ["Allowance", "Spent", "Balance"])
    }

    func testWeekSheetRowsWithoutBaseShowsNoBaseRow() throws {
        // Stored base unknown (household read failed): no Base row and
        // no override line, exactly as the web.
        let rows = weekResult(baseAvailable: 47500, override: 47500, available: 47500)
            .sheetRows(baseAllowanceCents: nil)
        XCTAssertEqual(rows.map(\.label), ["Allowance", "Spent", "Balance"])
    }

    // MARK: - Weekly sheet, set-aside Model B (owner, Dec 3, 2026 —
    // set-aside redesign, PR #153): the set-aside is the WEEKLY
    // TARGET — manual "Add from Allowance" moves count toward it,
    // so the sheet shows ONE set-aside row for the target total
    // with the already-moved amount noted INSIDE it, and the From
    // Allowance row shows only the manual debt payments.

    func testWeekResultDecodesSetAsideModelBFields() throws {
        // PR #153's compute-week payload, as fixed Dec 5, 2026: the
        // target, the manual moves already counting toward it, the
        // set-aside already credited to the fund for the week, and
        // the top-up still to come at the close ($0 once the target
        // is met — the owner's live week: $50 moved by hand + a $25
        // credit already in the fund).
        let week: WeekResult = try decode("""
        {"result": {"week_start": "2026-11-29", "base_available_cents": 27500,
         "temp_cents": 0, "carried_debt_cents": 0, "debt_payment_cents": 0,
         "charges_cents": 34246, "available_cents": -6746,
         "weekly_set_aside_cents": 7500, "allowance_out_cents": 5000,
         "allowance_to_fund_cents": 5000, "set_aside_remaining_cents": 0,
         "set_aside_credited_cents": 2500,
         "week_locked": false,
         "pending_refund_excluded_cents": 0, "unlinked_excess_cents": 0}}
        """)
        XCTAssertEqual(week.weeklySetAsideCents, 7500)
        XCTAssertEqual(week.allowanceOutCents, 5000)
        XCTAssertEqual(week.allowanceToFundCents, 5000)
        XCTAssertEqual(week.setAsideRemainingCents, 0)
        XCTAssertEqual(week.setAsideCreditedCents, 2500)
        // An older server sends none of the new keys — all three read
        // nil and the sheet falls back to the Model A rows (below).
        let oldWeek: WeekResult = try decode("""
        {"result": {"week_start": "2026-11-29", "base_available_cents": 27500,
         "temp_cents": 0, "carried_debt_cents": 0, "debt_payment_cents": 0,
         "charges_cents": 34246, "available_cents": -6746,
         "weekly_set_aside_cents": 7500, "allowance_out_cents": 5000,
         "week_locked": false,
         "pending_refund_excluded_cents": 0, "unlinked_excess_cents": 0}}
        """)
        XCTAssertNil(oldWeek.allowanceToFundCents)
        XCTAssertNil(oldWeek.setAsideRemainingCents)
        XCTAssertNil(oldWeek.setAsideCreditedCents)
    }

    func testWeekSheetRowsSetAsideTargetPlusMoves() throws {
        // Additive (owner, Dec 7, 2026 — reversal of Model B, PR
        // #164; owner, Dec 8, 2026): $75 target plus $50 moved by
        // hand — ONE set-aside row for the $125 total, the split
        // noted inside it, no second deduction, no From Allowance
        // row (the moves are part of the set-aside row). The rows
        // add up to Allowance: $400 − $125 = $275.
        let rows = weekResult(baseAvailable: 27500, charges: 34246, available: -6746,
                              setAside: 7500, allowanceOut: 5000, toFund: 5000, remaining: 7500)
            .sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Base Allowance", "Set Aside for Extra Spending", "Allowance", "Spent", "Balance"])
        XCTAssertEqual(rows[1], WeekSheetRow(label: "Set Aside for Extra Spending", cents: 12500,
                                             isDeduction: true, detail: "$75.00 weekly target + $50.00 moved by hand"))
        XCTAssertEqual(rows[2].cents, 27500)
        XCTAssertEqual(rows[4].cents, -6746)
    }

    func testWeekSheetRowsSetAsideMovesPastTargetAdditive() throws {
        // $100 moved by hand on top of a $75 target: the fund gets
        // $175, no top-up — the row reads the $175 total, not the
        // $75 target, so the rows still add up to Allowance.
        let rows = weekResult(baseAvailable: 22500, charges: 0, available: 22500,
                              setAside: 7500, allowanceOut: 10000, toFund: 10000, remaining: 7500)
            .sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Base Allowance", "Set Aside for Extra Spending", "Allowance", "Spent", "Balance"])
        XCTAssertEqual(rows[1], WeekSheetRow(label: "Set Aside for Extra Spending", cents: 17500,
                                             isDeduction: true, detail: "$75.00 weekly target + $100.00 moved by hand"))
        XCTAssertEqual(rows[2].cents, 22500)
    }

    // Owner, Dec 5, 2026 — the "already moved" fix, as amended
    // Dec 7–8, 2026 (additive): the owner's live week, $75 target
    // with $50 moved by hand and a $25 set-aside credit already in
    // the fund. The credit is part of the $75 target already in
    // the fund, so the row is the full $125 deduction ($75 target
    // + $50 moved), with the split noted inside it — and the rows
    // still add up to Allowance.
    func testWeekSheetRowsSetAsideWithCreditAlreadyInFund() throws {
        let rows = weekResult(baseAvailable: 27500, charges: 34246, available: -6746,
                              setAside: 7500, allowanceOut: 5000, toFund: 5000, remaining: 5000,
                              credited: 2500)
            .sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Base Allowance", "Set Aside for Extra Spending", "Allowance", "Spent", "Balance"])
        XCTAssertEqual(rows[1], WeekSheetRow(label: "Set Aside for Extra Spending", cents: 12500,
                                             isDeduction: true, detail: "$75.00 weekly target + $50.00 moved by hand"))
        XCTAssertEqual(rows[2].cents, 27500)
        XCTAssertEqual(rows[4].cents, -6746)
    }

    func testWeekSheetRowsSetAsideWithDebtManualAdditive() throws {
        // $50 moved to the fund plus a $20 manual debt payment
        // from the allowance: the Set Aside row is $125 ($75 target
        // + $50 moved) and From Allowance shows only the $20 debt
        // payment. The rows add up: $400 − $125 − $20 = $255.
        let rows = weekResult(baseAvailable: 25500, charges: 0, available: 25500,
                              setAside: 7500, allowanceOut: 7000, toFund: 5000, remaining: 7500)
            .sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Base Allowance", "Set Aside for Extra Spending", "From Allowance",
                        "Allowance", "Spent", "Balance"])
        XCTAssertEqual(rows[1], WeekSheetRow(label: "Set Aside for Extra Spending", cents: 12500,
                                             isDeduction: true, detail: "$75.00 weekly target + $50.00 moved by hand"))
        XCTAssertEqual(rows[2], WeekSheetRow(label: "From Allowance", cents: 2000, isDeduction: true))
        XCTAssertEqual(rows[3].cents, 25500)
    }

    func testWeekSheetRowsSetAsideNoMoves() throws {
        // $75 target, nothing moved yet: the row is the $75 total
        // with no detail line.
        let rows = weekResult(baseAvailable: 32500, charges: 0, available: 32500,
                              setAside: 7500, allowanceOut: 0, toFund: 0, remaining: 7500)
            .sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Base Allowance", "Set Aside for Extra Spending", "Allowance", "Spent", "Balance"])
        XCTAssertEqual(rows[1], WeekSheetRow(label: "Set Aside for Extra Spending", cents: 7500,
                                             isDeduction: true, detail: nil))
    }

    // Owner, Dec 8, 2026 — the live week that proved the $75 row
    // confusing: $400 base, $150 returned from Extra Spending,
    // $78.95 debt payment, $75 set-aside target, $50 moved by
    // hand ("To cover Chanukah"), $452.31 spent. The Set Aside row
    // reads -$125.00 (not -$75.00) with the split noted inside it,
    // and every row adds up to the $346.05 Allowance:
    // $400 + $150 − $78.95 − $125 = $346.05.
    func testWeekSheetRowsSetAsideOwnersLiveWeekDec8() throws {
        let rows = weekResult(baseAvailable: 34605, charges: 45231, available: -10626,
                              setAside: 7500, allowanceOut: 5000, toFund: 5000, remaining: 0,
                              credited: 7500, returns: 15000, debtPayment: 7895)
            .sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Base Allowance", "Returned from Extra Spending", "Debt Payment",
                        "Set Aside for Extra Spending", "Allowance", "Spent", "Balance"])
        XCTAssertEqual(rows[0], WeekSheetRow(label: "Base Allowance", cents: 40000))
        XCTAssertEqual(rows[1], WeekSheetRow(label: "Returned from Extra Spending", cents: 15000))
        XCTAssertEqual(rows[2], WeekSheetRow(label: "Debt Payment", cents: 7895, isDeduction: true))
        XCTAssertEqual(rows[3], WeekSheetRow(label: "Set Aside for Extra Spending", cents: 12500,
                                             isDeduction: true, detail: "$75.00 weekly target + $50.00 moved by hand"))
        XCTAssertEqual(rows[4], WeekSheetRow(label: "Allowance", cents: 34605))
        XCTAssertEqual(rows[5], WeekSheetRow(label: "Spent", cents: 45231))
        XCTAssertEqual(rows[6], WeekSheetRow(label: "Balance", cents: -10626))
        // The rows add up to the Allowance.
        let deductionRows = rows[1...3].reduce(0) { $0 + ($1.isDeduction ? -$1.cents : $1.cents) }
        XCTAssertEqual(rows[0].cents + deductionRows, rows[4].cents)
    }

    func testWeekSheetRowsOldServerStillModelA() throws {
        // No `allowance_to_fund_cents` key (pre-PR #153 server):
        // the old stacked rows — Set Aside $75 AND From Allowance
        // $50 — which still add up under the old server's math.
        let rows = weekResult(baseAvailable: 27500, charges: 34246, available: -6746,
                              setAside: 7500, allowanceOut: 5000)
            .sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Base Allowance", "Set Aside for Extra Spending", "From Allowance",
                        "Allowance", "Spent", "Balance"])
        XCTAssertEqual(rows[1], WeekSheetRow(label: "Set Aside for Extra Spending", cents: 7500,
                                             isDeduction: true, detail: nil))
        XCTAssertEqual(rows[2], WeekSheetRow(label: "From Allowance", cents: 5000, isDeduction: true))
    }

    // MARK: - Display-name resolution (phone feedback, Nov 11, 2026)

    func testMemberDisplayNameNeverShowsFullEmail() throws {
        // The owner's own row: no stored name, no auth-metadata name.
        // The web falls back to the email PREFIX (live.js:490-505) —
        // never the full address. The native used to feed the full
        // email in as the metadata fallback, so the row read
        // "ycfried1@gmail.com (you)".
        let ownRow = MemberListRow(
            userId: UUID(), displayName: nil, role: .admin,
            createdAt: "2026-11-01T00:00:00Z", emailPrefix: "ycfried1"
        )
        XCTAssertEqual(ownRow.displayName(fallbackOwnMetadataName: nil, isOwnRow: true), "ycfried1")
        // Stored name wins over everything.
        let namedRow = MemberListRow(
            userId: UUID(), displayName: "Shuki Friedman", role: .admin,
            createdAt: "2026-11-01T00:00:00Z", emailPrefix: "ycfried1"
        )
        XCTAssertEqual(namedRow.displayName(fallbackOwnMetadataName: nil, isOwnRow: true), "Shuki Friedman")
        // Own metadata name wins over the prefix when one is set.
        XCTAssertEqual(ownRow.displayName(fallbackOwnMetadataName: "Shuki Friedman", isOwnRow: true), "Shuki Friedman")
        // Another member's row never uses the caller's metadata name.
        XCTAssertEqual(ownRow.displayName(fallbackOwnMetadataName: "Shuki Friedman", isOwnRow: false), "ycfried1")
        // Nothing at all: last resort, never a bare email or "Member".
        let bareRow = MemberListRow(
            userId: UUID(), displayName: nil, role: .member,
            createdAt: "2026-11-01T00:00:00Z", emailPrefix: nil
        )
        XCTAssertEqual(bareRow.displayName(fallbackOwnMetadataName: nil, isOwnRow: false), "Household member")
    }

    func testAuthUserDisplayNameIsMetadataOnly() throws {
        // A GoTrue user payload with a name: the metadata name is the
        // display name.
        let named: AuthUser = try decode("""
        {"id": "22222222-2222-2222-2222-222222222222",
         "email": "ycfried1@gmail.com",
         "user_metadata": {"full_name": "Shuki Friedman"}}
        """)
        XCTAssertEqual(named.displayName, "Shuki Friedman")
        // No metadata name: displayName is nil — the email is NOT a
        // display name (the old AppState fallback showed the full
        // email in the Profile Name field and the Members list).
        let unnamed: AuthUser = try decode("""
        {"id": "22222222-2222-2222-2222-222222222222",
         "email": "ycfried1@gmail.com",
         "user_metadata": {}}
        """)
        XCTAssertNil(unnamed.displayName)
        XCTAssertEqual(unnamed.email, "ycfried1@gmail.com")
    }

    func testWeekCloseResultDecodes() throws {
        // Real server payload (week-close/index.ts:1003-1004 in the
        // current server source): `unlinked_excess_by_week` is an
        // array of `{week_start, unlinked_excess_cents}` objects and
        // `restorations_skipped` is an array of objects. The old
        // fixture's `"unlinked_excess_by_week": {}` (a dictionary)
        // could never decode.
        let close: WeekCloseResult = try decode("""
        {"weeks_closed": 1, "releases": 1, "held_legacy": 0,
         "restorations": 0, "held_refunds_created": 0,
         "fund_available_cents": 12000, "shortfall_cents": 0,
         "pending_late_adjustment_cents": 0,
         "unlinked_excess_by_week": [{"week_start": "2026-11-01", "unlinked_excess_cents": 250}],
         "restorations_skipped": [{"purchase_transaction_id": "00000000-0000-0000-0000-000000000001", "reason": "purchase row not found"}]}
        """)
        XCTAssertEqual(close.weeksClosed, 1)
        XCTAssertEqual(close.fundAvailableCents, 12000)
        XCTAssertEqual(close.unlinkedExcessByWeek?.count, 1)
        XCTAssertEqual(close.unlinkedExcessByWeek?[0].unlinkedExcessCents, 250)
        XCTAssertEqual(close.restorationsSkipped.count, 1)
        XCTAssertEqual(close.restorationsSkipped[0].reason, "purchase row not found")
    }

    func testPlaidSyncResultDecodes() throws {
        let sync: PlaidSyncResult = try decode("""
        {"added": 3, "updated": 1, "reversed": 0, "skipped": 2,
         "skipped_by_reason": {"duplicate": 2},
         "minutes_since_previous_sync": 61, "stale": false,
         "duplicate_removed": [], "items": 1, "connected_items": 1,
         "skipped_disconnected": 0, "truncated": false}
        """)
        XCTAssertEqual(sync.added, 3)
        XCTAssertEqual(sync.skippedByReason?["duplicate"], 2)
        XCTAssertEqual(sync.stale, false)
    }

    func testGmailPollResultWithPerConnectionError() throws {
        let poll: GmailPollResult = try decode("""
        {"connections": 1, "checked": 5, "stored": 1, "duplicates": 4,
         "quarantined": 0, "unparseable": 0,
         "errors": [{"connection_id": "33333333-3333-3333-3333-333333333333",
                     "error": "reauthorization required"}],
         "minutes_since_previous_poll": 5, "stale": false}
        """)
        XCTAssertEqual(poll.stored, 1)
        XCTAssertTrue(poll.needsReauthorization)
        XCTAssertEqual(poll.firstError?.error, "reauthorization required")
    }

    func testPlaidItemAndEmailConnectionDecode() throws {
        let item: PlaidItemPublic = try decode("""
        {"id": "44444444-4444-4444-4444-444444444444",
         "household_id": "22222222-2222-2222-2222-222222222222",
         "plaid_item_id": "item-1", "institution_name": "American Express",
         "institution_id": "ins_1", "status": "active",
         "last_sync_at": "2026-11-09T12:00:00Z",
         "created_at": "2026-11-01T00:00:00Z"}
        """)
        XCTAssertTrue(item.isActive)
        XCTAssertEqual(item.institutionName, "American Express")

        let conn: EmailConnectionPublic = try decode("""
        {"id": "55555555-5555-5555-5555-555555555555",
         "household_id": "22222222-2222-2222-2222-222222222222",
         "provider": "gmail", "email_address": "owner@example.com",
         "status": "active", "last_poll_at": "2026-11-09T12:00:00Z",
         "last_error": null, "created_at": "2026-11-02T00:00:00Z",
         "connected_at": "2026-11-02T00:00:00Z"}
        """)
        XCTAssertEqual(conn.provider, "gmail")
        XCTAssertEqual(conn.connectedAt, "2026-11-02T00:00:00Z")
    }

    func testMemberListRowDisplayNameFallbacks() throws {
        let row: MemberListRow = try decode("""
        {"user_id": "66666666-6666-6666-6666-666666666666",
         "display_name": null, "role": "member",
         "created_at": "2026-11-01T00:00:00Z", "email_prefix": "spouse"}
        """)
        XCTAssertEqual(row.displayName(), "spouse")
        let named: MemberListRow = try decode("""
        {"user_id": "66666666-6666-6666-6666-666666666666",
         "display_name": "Shuki Friedman", "role": "admin",
         "created_at": "2026-11-01T00:00:00Z", "email_prefix": "ycfried1"}
        """)
        XCTAssertEqual(named.displayName(), "Shuki Friedman")
    }

    func testRPCJsonbReturnsDecode() throws {
        let topup: AddFundMoneyResult = try decode("""
        {"amount_cents": 10000, "shortfall_covered_cents": 4000,
         "fund_added_cents": 6000, "shortfall_after_cents": 0,
         "replayed": false}
        """)
        XCTAssertEqual(topup.shortfallCoveredCents, 4000)
        XCTAssertEqual(topup.fundAddedCents, 6000)

        let income: CharityIncomeResult = try decode("""
        {"income_id": "77777777-7777-7777-7777-777777777777",
         "rate_bp": 1000, "committed_cents": 5000}
        """)
        XCTAssertEqual(income.committedCents, 5000)

        let gift: CharityGiftResult = try decode("""
        {"transaction_id": "88888888-8888-8888-8888-888888888888",
         "replayed": true}
        """)
        XCTAssertTrue(gift.replayed)
    }

    func testAuthSessionDecodesGoTrueShape() throws {
        let session: AuthSession = try decode("""
        {"access_token": "acc", "refresh_token": "ref",
         "token_type": "bearer", "expires_in": 3600,
         "user": {"id": "99999999-9999-9999-9999-999999999999",
                  "email": "owner@example.com",
                  "user_metadata": {"full_name": "Shuki Friedman"}}}
        """)
        XCTAssertEqual(session.user.email, "owner@example.com")
        XCTAssertEqual(session.user.displayName, "Shuki Friedman")
        XCTAssertFalse(session.isExpired)
    }

    func testRenameTransactionResultDecodesCountAndRuleId() throws {
        // rename_transaction_and_apply_rule returns jsonb
        // {renamed_count, rule_id} (owner, Dec 2, 2026 — the
        // editor's follow-up update needs the rule id directly).
        let result: RenameTransactionResult = try decode("""
        {"renamed_count": 3,
         "rule_id": "66666666-6666-6666-6666-666666666666"}
        """)
        XCTAssertEqual(result.renamedCount, 3)
        XCTAssertEqual(result.ruleId.uuidString, "66666666-6666-6666-6666-666666666666")

        let zero: RenameTransactionResult = try decode("""
        {"renamed_count": 0,
         "rule_id": "66666666-6666-6666-6666-666666666666"}
        """)
        XCTAssertEqual(zero.renamedCount, 0)
    }
}
