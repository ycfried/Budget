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
        // server reports it, and the sheet folds it into the one
        // combined Set Aside row (owner, Dec 9, 2026).
        let week: WeekResult = try decode("""
        {"result": {"week_start": "2026-11-08", "base_available_cents": 32500,
         "temp_cents": 0, "carried_debt_cents": 0, "debt_payment_cents": 0,
         "charges_cents": 2000, "available_cents": 30500,
         "weekly_set_aside_cents": 5000, "week_locked": false,
         "pending_refund_excluded_cents": 0, "unlinked_excess_cents": 0}}
        """)
        XCTAssertEqual(week.weeklySetAsideCents, 5000)
        XCTAssertEqual(week.sheetRows(baseAllowanceCents: 37500).map(\.label),
                       ["Weekly Allowance", "Set Aside", "Available to Spend", "Spent", "Balance"])
    }

    func testWeekResultDecodesFundReturnsCents() throws {
        // Fund returns (owner, Dec 6, 2026 — Take Money Out
        // destination choice, PR #161): a new server reports the
        // money returned from the Extra Spending fund to Spending
        // this week, and the sheet folds it into the one Added
        // Allowance row (owner, Dec 9, 2026). An old-server payload
        // carries no `fund_returns_cents` key — it still decodes,
        // with no return in effect.
        let week: WeekResult = try decode("""
        {"week_start": "2026-11-08", "base_available_cents": 40000,
         "temp_cents": 0, "carried_debt_cents": 0,
         "charges_cents": 1000, "available_cents": 41500,
         "fund_returns_cents": 2500, "week_locked": false,
         "pending_refund_excluded_cents": 0, "unlinked_excess_cents": 0}
        """)
        XCTAssertEqual(week.fundReturnsCents, 2500)
        XCTAssertEqual(week.sheetRows(baseAllowanceCents: 40000).map(\.label),
                       ["Weekly Allowance", "Added Allowance", "Available to Spend", "Spent", "Balance"])
        let oldWeek: WeekResult = try decode("""
        {"week_start": "2026-11-08", "base_available_cents": 37500,
         "temp_cents": 0, "carried_debt_cents": 0, "charges_cents": 1059,
         "available_cents": 36441, "week_locked": false,
         "pending_refund_excluded_cents": 0, "unlinked_excess_cents": 0}
        """)
        XCTAssertEqual(oldWeek.fundReturnsCents, 0)
    }

    // MARK: - Weekly sheet rows (rebuilt, owner, Dec 9, 2026 —
    // six simple rows: Weekly Allowance / Added Allowance /
    // Set Aside / Spent / Balance, plus Purchases appended by the
    // sheet itself; the old reconciliation rows — Base / Returned /
    // Debt Payment / Set Aside for Extra Spending / From Allowance /
    // Allowance / Debt Remaining / Unlinked Refunds — are gone)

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
                       ["Weekly Allowance", "Available to Spend", "Spent", "Balance"])
    }

    private func weekResult(
        baseAvailable: Int, temp: Int = 0, override: Int? = nil,
        debt: Int = 0, charges: Int = 0, available: Int = 0,
        locked: Bool = false, unlinkedExcess: Int = 0,
        setAside: Int = 0, allowanceOut: Int = 0,
        toFund: Int? = nil, remaining: Int? = nil, credited: Int? = nil,
        returns: Int = 0, debtPayment: Int? = nil, base: Int? = nil
    ) -> WeekResult {
        WeekResult(
            weekStart: "2026-11-08", baseAvailableCents: baseAvailable, tempCents: temp,
            carriedDebtCents: debt, chargesCents: charges, availableCents: available,
            weekLocked: locked, pendingRefundExcludedCents: 0,
            unlinkedExcessCents: unlinkedExcess, overrideCents: override,
            debtPaymentCents: debtPayment,
            weeklySetAsideCents: setAside, allowanceOutCents: allowanceOut,
            allowanceToFundCents: toFund, setAsideRemainingCents: remaining,
            setAsideCreditedCents: credited, fundReturnsCents: returns,
            baseCents: base
        )
    }

    // Owner, Dec 9, 2026 (six simple rows): in a plain week the
    // sheet reads Weekly Allowance / Spent / Balance.
    func testWeekSheetRowsNormalWeekIsThreeRows() throws {
        let rows = weekResult(baseAvailable: 37500, charges: 1059, available: 36441)
            .sheetRows(baseAllowanceCents: 37500)
        XCTAssertEqual(rows, [
            WeekSheetRow(label: "Weekly Allowance", cents: 37500),
            WeekSheetRow(label: "Available to Spend", cents: 37500, isSubtotal: true),
            WeekSheetRow(label: "Spent", cents: 1059),
            WeekSheetRow(label: "Balance", cents: 36441),
        ])
    }

    func testWeekSheetRowsFundReturnAddsUp() throws {
        // $25.00 returned from Extra Spending to Spending: the
        // return is folded into the one Added Allowance row, and
        // the Weekly Allowance is still the amount available to
        // spend (41500 + 1000 = 42500).
        let rows = weekResult(baseAvailable: 40000, charges: 1000, available: 41500, returns: 2500)
            .sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows, [
            WeekSheetRow(label: "Weekly Allowance", cents: 40000),
            WeekSheetRow(label: "Added Allowance", cents: 2500, showsPlusSign: true),
            WeekSheetRow(label: "Available to Spend", cents: 42500, isSubtotal: true),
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
        // the increase comes from the override delta (PR #65) — it
        // folds into the one Added Allowance row.
        let rows = weekResult(baseAvailable: 47500, override: 47500, available: 47500)
            .sheetRows(baseAllowanceCents: 37500)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows[0].cents, 47500)
        XCTAssertEqual(rows[1].cents, 47500)
        XCTAssertEqual(rows[3].cents, 47500)
    }

    func testWeekSheetRowsOverrideDecrease() throws {
        // $275 override on a $375 base: a Temporary decrease — it is
        // baked into the Weekly Allowance, never its own row.
        let rows = weekResult(baseAvailable: 27500, override: 27500, available: 27500)
            .sheetRows(baseAllowanceCents: 37500)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows[0].cents, 27500)
    }

    func testWeekSheetRowsCarriedDebt() throws {
        // Old server (no debt payment reported): the carried debt is
        // baked into the Weekly Allowance — there is no Carried Debt
        // row any more, and the week still reads Weekly Allowance /
        // Spent / Balance.
        let rows = weekResult(baseAvailable: 0, debt: 34810, charges: 12169, available: -9479)
            .sheetRows(baseAllowanceCents: 37500)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows[0].cents, 2690)
        XCTAssertEqual(rows[3].cents, -9479)
    }

    func testWeekSheetRowsLegacyTempIncrease() throws {
        // No override in effect: the legacy temp_cents sum is the
        // adjustment, as before — it folds into Added Allowance.
        let rows = weekResult(baseAvailable: 37500, temp: 5000, available: 42500)
            .sheetRows(baseAllowanceCents: 37500)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Added Allowance", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows[0].cents, 37500)
        XCTAssertEqual(rows[1].cents, 5000)
        XCTAssertEqual(rows[2].cents, 42500)
    }

    func testWeekSheetRowsLockedWeekIgnoresOverride() throws {
        // A closed week is explained by its snapshot, never
        // re-explained from a later override.
        let rows = weekResult(baseAvailable: 37500, override: 47500, available: 37500, locked: true)
            .sheetRows(baseAllowanceCents: 37500)
        XCTAssertEqual(rows.map(\.label), ["Weekly Allowance", "Available to Spend", "Spent", "Balance"])
    }

    func testWeekSheetRowsWithoutBaseShowsNoBaseRow() throws {
        // Stored base unknown (household read failed): no override
        // line, exactly as the web — the week still reads Weekly
        // Allowance / Spent / Balance.
        let rows = weekResult(baseAvailable: 47500, override: 47500, available: 47500)
            .sheetRows(baseAllowanceCents: nil)
        XCTAssertEqual(rows.map(\.label), ["Weekly Allowance", "Available to Spend", "Spent", "Balance"])
    }

    // MARK: - Weekly sheet, one combined Set Aside row (owner,
    // Dec 9, 2026): the debt payment, the set-aside target and the
    // allowance outflows are ONE deduction — the sheet never lists
    // them separately, and the popup breaks the total down by
    // destination (Debt / Extra Spending).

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
        // #164): $75 target plus $50 moved by hand — ONE combined
        // Set Aside row for the $125 total. The rows add up:
        // Weekly Allowance $275.00, Spent $342.46, Balance −$67.46.
        let week = weekResult(baseAvailable: 27500, charges: 34246, available: -6746,
                              setAside: 7500, allowanceOut: 5000, toFund: 5000, remaining: 7500)
        let rows = week.sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Set Aside", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows[1], WeekSheetRow(label: "Set Aside", cents: 12500, isDeduction: true))
        XCTAssertEqual(rows[0].cents, 40000)
        XCTAssertEqual(rows[2].cents, 27500)
        XCTAssertEqual(rows[4].cents, -6746)
        XCTAssertEqual(week.setAsideDebtCents, 0)
        XCTAssertEqual(week.setAsideExtraSpendingCents, 12500)
        XCTAssertEqual(week.setAsideTotalCents, 12500)
    }

    func testWeekSheetRowsSetAsideMovesPastTargetAdditive() throws {
        // $100 moved by hand on top of a $75 target: the fund gets
        // $175, no top-up — the row reads the $175 total, not the
        // $75 target.
        let week = weekResult(baseAvailable: 22500, charges: 0, available: 22500,
                              setAside: 7500, allowanceOut: 10000, toFund: 10000, remaining: 7500)
        let rows = week.sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Set Aside", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows[1], WeekSheetRow(label: "Set Aside", cents: 17500, isDeduction: true))
        XCTAssertEqual(rows[0].cents, 40000)
        XCTAssertEqual(rows[2].cents, 22500)
        XCTAssertEqual(week.setAsideExtraSpendingCents, 17500)
        XCTAssertEqual(week.setAsideTotalCents, 17500)
    }

    // Owner, Dec 5, 2026 — the "already moved" fix, as amended
    // Dec 7–8, 2026 (additive): the owner's live week, $75 target
    // with $50 moved by hand and a $25 set-aside credit already in
    // the fund. The credit is part of the $75 target already in
    // the fund, so the Set Aside row is the full $125 deduction
    // ($75 target + $50 moved) — the credit never enters it.
    func testWeekSheetRowsSetAsideWithCreditAlreadyInFund() throws {
        let week = weekResult(baseAvailable: 27500, charges: 34246, available: -6746,
                              setAside: 7500, allowanceOut: 5000, toFund: 5000, remaining: 5000,
                              credited: 2500)
        let rows = week.sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Set Aside", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows[1], WeekSheetRow(label: "Set Aside", cents: 12500, isDeduction: true))
        XCTAssertEqual(rows[0].cents, 40000)
        XCTAssertEqual(rows[2].cents, 27500)
        XCTAssertEqual(rows[4].cents, -6746)
    }

    func testWeekSheetRowsSetAsideWithDebtManualAdditive() throws {
        // $50 moved to the fund plus a $20 manual debt payment
        // from the allowance: the Set Aside row is $145 — the $125
        // for Extra Spending plus the $20 for debt, in ONE line.
        // The popup breaks it down: Debt $20.00, Extra Spending
        // $125.00, Total $145.00.
        let week = weekResult(baseAvailable: 25500, charges: 0, available: 25500,
                              setAside: 7500, allowanceOut: 7000, toFund: 5000, remaining: 7500)
        let rows = week.sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Set Aside", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows[1], WeekSheetRow(label: "Set Aside", cents: 14500, isDeduction: true))
        XCTAssertEqual(rows[0].cents, 40000)
        XCTAssertEqual(rows[2].cents, 25500)
        XCTAssertEqual(week.setAsideDebtCents, 2000)
        XCTAssertEqual(week.setAsideExtraSpendingCents, 12500)
        XCTAssertEqual(week.setAsideTotalCents, 14500)
    }

    func testWeekSheetRowsSetAsideNoMoves() throws {
        // $75 target, nothing moved yet: the row is the $75 total.
        let rows = weekResult(baseAvailable: 32500, charges: 0, available: 32500,
                              setAside: 7500, allowanceOut: 0, toFund: 0, remaining: 7500)
            .sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Set Aside", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows[1], WeekSheetRow(label: "Set Aside", cents: 7500, isDeduction: true))
    }

    // Owner, Dec 8, 2026 — the live week that proved the $75 row
    // confusing, rebuilt Dec 9, 2026: $400 base, $150 returned
    // from Extra Spending, $78.95 debt payment, $75 set-aside
    // target, $50 moved by hand ("To cover Chanukah"), $452.31
    // spent. The sheet is five rows now — Weekly Allowance
    // $346.05, Added Allowance $150.00, Set Aside $203.95, Spent
    // $452.31, Balance −$106.26 — and the Balance always adds up:
    // Weekly Allowance − Spent = Balance.
    func testWeekSheetRowsSetAsideOwnersLiveWeekDec8() throws {
        let week = weekResult(baseAvailable: 34605, charges: 45231, available: -10626,
                              setAside: 7500, allowanceOut: 5000, toFund: 5000, remaining: 0,
                              credited: 7500, returns: 15000, debtPayment: 7895)
        let rows = week.sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Added Allowance", "Set Aside", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows[0], WeekSheetRow(label: "Weekly Allowance", cents: 40000))
        XCTAssertEqual(rows[1], WeekSheetRow(label: "Added Allowance", cents: 15000, showsPlusSign: true))
        XCTAssertEqual(rows[2], WeekSheetRow(label: "Set Aside", cents: 20395, isDeduction: true))
        XCTAssertEqual(rows[3], WeekSheetRow(label: "Available to Spend", cents: 34605, isSubtotal: true))
        XCTAssertEqual(rows[4], WeekSheetRow(label: "Spent", cents: 45231))
        XCTAssertEqual(rows[5], WeekSheetRow(label: "Balance", cents: -10626))
        // The calculation adds up: $400 + $150 − $203.95 = $346.05,
        // and Available − Spent = Balance.
        XCTAssertEqual(rows[0].cents + rows[1].cents - rows[2].cents, rows[3].cents)
        XCTAssertEqual(rows[3].cents - rows[4].cents, rows[5].cents)
        // The Set Aside popup breaks the $203.95 down by destination.
        XCTAssertEqual(week.setAsideDebtCents, 7895)
        XCTAssertEqual(week.setAsideExtraSpendingCents, 12500)
        XCTAssertEqual(week.setAsideTotalCents, 20395)
    }

    func testWeekSheetRowsOldServerStillModelA() throws {
        // No `allowance_to_fund_cents` key (pre-PR #153 server):
        // the Set Aside row is still the one $125 total (target +
        // outflows) — the new structure needs no Model A split for
        // the row values. The popup split reads the $50 outflow
        // under Debt on an old server (the transfers figure is
        // missing, so the fund moves cannot be split out) — the
        // total stays correct.
        let week = weekResult(baseAvailable: 27500, charges: 34246, available: -6746,
                              setAside: 7500, allowanceOut: 5000)
        let rows = week.sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Set Aside", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows[1], WeekSheetRow(label: "Set Aside", cents: 12500, isDeduction: true))
        XCTAssertEqual(week.setAsideTotalCents, 12500)
    }

    // MARK: - Weekly sheet, owner Dec 9, 2026 — the rebuilt sheet

    // Owner, Dec 9, 2026 — the live week from his screenshot: $400
    // base, $215.81 returned from Extra Spending, $78.95 debt
    // payment, $75 set-aside target, $50 moved by hand, $386.50
    // spent. The sheet is exactly the six rows he approved:
    // Weekly Allowance $411.86, Added Allowance $215.81, Set Aside
    // $203.95, Spent $386.50, Balance $25.36, Purchases 15
    // (Purchases is appended by the sheet itself, so sheetRows
    // returns the five money rows).
    func testWeekSheetRowsOwnersLiveWeekDec9() throws {
        let week = weekResult(baseAvailable: 41186, charges: 38650, available: 2536,
                              setAside: 7500, allowanceOut: 5000, toFund: 5000, remaining: 0,
                              credited: 7500, returns: 21581, debtPayment: 7895)
        let rows = week.sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Added Allowance", "Set Aside", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows[0], WeekSheetRow(label: "Weekly Allowance", cents: 40000))
        XCTAssertEqual(rows[1], WeekSheetRow(label: "Added Allowance", cents: 21581, showsPlusSign: true))
        XCTAssertEqual(rows[2], WeekSheetRow(label: "Set Aside", cents: 20395, isDeduction: true))
        XCTAssertEqual(rows[3], WeekSheetRow(label: "Available to Spend", cents: 41186, isSubtotal: true))
        XCTAssertEqual(rows[4], WeekSheetRow(label: "Spent", cents: 38650))
        XCTAssertEqual(rows[5], WeekSheetRow(label: "Balance", cents: 2536))
        // The calculation adds up: $400 + $215.81 − $203.95 =
        // $411.86, and $411.86 − $386.50 = $25.36.
        XCTAssertEqual(rows[0].cents + rows[1].cents - rows[2].cents, rows[3].cents)
        XCTAssertEqual(rows[3].cents - rows[4].cents, rows[5].cents)
        // The Set Aside popup: Debt $78.95, Extra Spending $125.00
        // ($75.00 weekly target + $50.00 moved by hand), Total $203.95.
        XCTAssertEqual(week.setAsideDebtCents, 7895)
        XCTAssertEqual(week.setAsideExtraSpendingCents, 12500)
        XCTAssertEqual(week.setAsideMovedCents, 5000)
        XCTAssertEqual(week.setAsideTotalCents, 20395)
    }

    // Owner, Dec 14, 2026 — the seven-row sheet, his exact
    // screenshot figures: set allowance $400.00, Added +$215.81,
    // Set Aside −$203.95, Available to Spend $411.86, Spent
    // $435.40, Balance −$23.54 (Purchases 17 is appended by the
    // sheet). The rows reconcile top-to-bottom, the subtotal is
    // bold, and the negative Balance is flagged red.
    func testWeekSheetRowsOwnersExactDec14() throws {
        let week = weekResult(baseAvailable: 19605, charges: 43540, available: -2354,
                              setAside: 7500, allowanceOut: 5000, toFund: 5000, remaining: 0,
                              credited: 7500, returns: 21581, debtPayment: 7895, base: 40000)
        let rows = week.sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Added Allowance", "Set Aside",
                        "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows.map(\.displayValue),
                       ["$400.00", "+$215.81", "-$203.95", "$411.86", "$435.40", "-$23.54"])
        XCTAssertTrue(rows[3].isSubtotal)
        XCTAssertFalse(rows[3].isNegative)
        XCTAssertTrue(rows[5].isNegative)
        XCTAssertFalse(rows[2].isNegative)
        XCTAssertEqual(rows[0].cents + rows[1].cents - rows[2].cents, rows[3].cents)
        XCTAssertEqual(rows[3].cents - rows[4].cents, rows[5].cents)
    }

    // Zero Added: the row is omitted, not shown as $0.00 — the
    // calculation reads the same without it.
    func testWeekSheetRowsZeroAddedOmitted() throws {
        let rows = weekResult(baseAvailable: 32500, charges: 0, available: 32500,
                              setAside: 7500, allowanceOut: 0, toFund: 0, remaining: 7500,
                              debtPayment: 0, base: 40000)
            .sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Set Aside", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows.map(\.displayValue),
                       ["$400.00", "-$75.00", "$325.00", "$0.00", "$325.00"])
    }

    // Temporary decrease: Added goes negative so the rows still
    // reconcile from the set allowance, and it is flagged red.
    func testWeekSheetRowsTemporaryDecreaseNegativeAdded() throws {
        let rows = weekResult(baseAvailable: 40000, temp: -5000, charges: 0, available: 35000,
                              debtPayment: 0, base: 40000)
            .sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Added Allowance", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows[1].displayValue, "-$50.00")
        XCTAssertTrue(rows[1].isNegative)
        XCTAssertEqual(rows[0].cents + rows[1].cents, rows[2].cents)
    }

    // Debt ALL: the whole debt leaves at the start of the week,
    // so Available to Spend and Balance go deeply negative and
    // are flagged red (owner's Dec 13 screenshot shape).
    func testWeekSheetRowsDebtAllNegativeAvailable() throws {
        let rows = weekResult(baseAvailable: -435705, charges: 0, available: -435705,
                              setAside: 7500, allowanceOut: 0, toFund: 0, remaining: 7500,
                              debtPayment: 468205, base: 40000)
            .sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.displayValue),
                       ["$400.00", "-$4,757.05", "-$4,357.05", "$0.00", "-$4,357.05"])
        XCTAssertTrue(rows[2].isSubtotal)
        XCTAssertTrue(rows[2].isNegative)
        XCTAssertTrue(rows[4].isNegative)
    }

    // base_cents (owner, Dec 14, 2026): the server's effective
    // base — snapshot/override-aware — decodes and drives the
    // first row even when the stored household base differs (a
    // temporary override week: base_cents is the override).
    func testWeekResultDecodesBaseCents() throws {
        let week: WeekResult = try decode("""
        {"week_start": "2026-12-06", "base_cents": 47500,
         "base_available_cents": 47500, "temp_cents": 0,
         "carried_debt_cents": 0, "debt_payment_cents": 0,
         "charges_cents": 0, "available_cents": 47500,
         "week_locked": false, "pending_refund_excluded_cents": 0,
         "unlinked_excess_cents": 0}
        """)
        XCTAssertEqual(week.baseCents, 47500)
        let rows = week.sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows[0], WeekSheetRow(label: "Weekly Allowance", cents: 47500))
        // An older server sends no base_cents — nil, and the sheet
        // falls back to the stored base / derivation.
        let oldWeek: WeekResult = try decode("""
        {"week_start": "2026-12-06", "base_available_cents": 40000,
         "temp_cents": 0, "carried_debt_cents": 0,
         "charges_cents": 0, "available_cents": 40000,
         "week_locked": false, "pending_refund_excluded_cents": 0,
         "unlinked_excess_cents": 0}
        """)
        XCTAssertNil(oldWeek.baseCents)
    }

    // Owner, Dec 9, 2026 — netting, not a transaction log: the
    // sheet has a FIXED set of rows, each a NET total, so a manual
    // move and its reversal never add rows. A $50 move to the fund
    // and a $50 return back cancel in the headline: the Weekly
    // Allowance and the Balance are identical to a week with
    // neither move, and the row count is fixed.
    func testWeekSheetRowsOppositeMovesCancelInHeadline() throws {
        let moved = weekResult(baseAvailable: 40000, charges: 0, available: 40000,
                               allowanceOut: 5000, toFund: 5000, returns: 5000)
        let movedRows = moved.sheetRows(baseAllowanceCents: 40000)
        let plain = weekResult(baseAvailable: 40000, charges: 0, available: 40000)
        let plainRows = plain.sheetRows(baseAllowanceCents: 40000)
        // The headline nets to the same figures.
        XCTAssertEqual(movedRows[0], plainRows[0])
        XCTAssertEqual(movedRows.last, plainRows.last)
        // The reversal added no rows: the structure is fixed.
        XCTAssertEqual(movedRows.map(\.label),
                       ["Weekly Allowance", "Added Allowance", "Set Aside", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(plainRows.map(\.label),
                       ["Weekly Allowance", "Available to Spend", "Spent", "Balance"])
    }

    // Owner, Dec 9, 2026 — the Set Aside total is the debt half
    // plus the Extra Spending half, always: a week with only a
    // debt payment has no Extra Spending line, and a week with
    // only a set-aside has no Debt line.
    func testWeekSheetRowsSetAsideBreakdownHalves() throws {
        let debtOnly = weekResult(baseAvailable: 32105, charges: 0, available: 32105, debtPayment: 7895)
        XCTAssertEqual(debtOnly.setAsideDebtCents, 7895)
        XCTAssertEqual(debtOnly.setAsideExtraSpendingCents, 0)
        XCTAssertEqual(debtOnly.setAsideTotalCents, 7895)
        XCTAssertEqual(debtOnly.sheetRows(baseAllowanceCents: 40000).map(\.label),
                       ["Weekly Allowance", "Set Aside", "Available to Spend", "Spent", "Balance"])
        let extraOnly = weekResult(baseAvailable: 32500, charges: 0, available: 32500,
                                   setAside: 7500, allowanceOut: 0, toFund: 0, remaining: 7500)
        XCTAssertEqual(extraOnly.setAsideDebtCents, 0)
        XCTAssertEqual(extraOnly.setAsideExtraSpendingCents, 7500)
        XCTAssertEqual(extraOnly.setAsideTotalCents, 7500)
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
