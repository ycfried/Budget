// OnBudgetKitTests — DebtRuleTests.swift
//
// Carried Debt fund (build 29, Nov 15, 2026): the repayment rule,
// the Weekly sheet's Set Aside row (owner, Dec 9, 2026 — the debt
// payment folds into it), the Home math line, and the debt row
// decoding. No network.

import Foundation
import XCTest
@testable import OnBudgetKit

final class DebtRuleTests: XCTestCase {
    private func decode<T: Decodable>(_ json: String, as type: T.Type = T.self) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func weekResult(
        baseAvailable: Int, temp: Int = 0,
        debt: Int = 0, debtPayment: Int? = nil,
        charges: Int = 0, available: Int = 0,
        locked: Bool = false,
        weeklySetAsideCents: Int = 0, allowanceOutCents: Int = 0,
        allowanceToFundCents: Int? = nil
    ) -> WeekResult {
        WeekResult(
            weekStart: "2026-11-15", baseAvailableCents: baseAvailable, tempCents: temp,
            carriedDebtCents: debt, chargesCents: charges, availableCents: available,
            weekLocked: locked, pendingRefundExcludedCents: 0,
            unlinkedExcessCents: 0, debtPaymentCents: debtPayment,
            weeklySetAsideCents: weeklySetAsideCents, allowanceOutCents: allowanceOutCents,
            allowanceToFundCents: allowanceToFundCents
        )
    }

    // MARK: - The rule

    func testDebtRulePercentPaysTwentyFivePercentOfBase() {
        let rule = DebtRule(mode: .percent, percentBp: 2500)
        XCTAssertEqual(rule.rulePaymentCents(baseCents: 40000), 10000)
        // The owner's numbers: $400 base, $3,485.46 debt — the week
        // starts at $300 and the debt clears in ~35 weeks.
        XCTAssertEqual(DebtRule.paymentCents(baseCents: 40000, debtCents: 348546, rule: rule), 10000)
    }

    func testDebtRuleFixedAndOff() {
        XCTAssertEqual(DebtRule(mode: .fixed, fixedCents: 5000).rulePaymentCents(baseCents: 40000), 5000)
        XCTAssertEqual(DebtRule(mode: .off).rulePaymentCents(baseCents: 40000), 0)
        XCTAssertEqual(DebtRule(mode: .percent, percentBp: 0).rulePaymentCents(baseCents: 40000), 0)
        XCTAssertEqual(DebtRule(mode: .percent, percentBp: 10000).rulePaymentCents(baseCents: 40000), 40000)
    }

    func testDebtRulePaymentNeverExceedsDebtOrBase() {
        // Fixed $500 rule on a $400 base: the base is the only
        // money, so at most $400 is paid.
        XCTAssertEqual(
            DebtRule.paymentCents(baseCents: 40000, debtCents: 348546, rule: DebtRule(mode: .fixed, fixedCents: 50000)),
            40000
        )
        // Small debt: the payment stops at the debt.
        XCTAssertEqual(
            DebtRule.paymentCents(baseCents: 40000, debtCents: 3000, rule: DebtRule(mode: .fixed, fixedCents: 10000)),
            3000
        )
    }

    func testDebtRuleAllPaysWholeDebtEvenAboveBase() {
        // ALL (owner, Dec 2, 2026): the payment is the whole
        // remaining debt — the base does NOT cap it. The live
        // household's numbers: $400 base, $76.57 debt → $76.57
        // paid, $0 remaining after this week.
        XCTAssertEqual(
            DebtRule.paymentCents(baseCents: 40000, debtCents: 7657, rule: DebtRule(mode: .all)),
            7657
        )
        // Debt above the base: the full debt is the payment, so
        // the week's Available goes negative and the excess
        // returns as new debt at the close — never silently
        // capped at the base (the old fixed-$ behaviour).
        XCTAssertEqual(
            DebtRule.paymentCents(baseCents: 40000, debtCents: 405816, rule: DebtRule(mode: .all)),
            405816
        )
        // The rule amount itself is unbounded, not base-derived.
        XCTAssertEqual(DebtRule(mode: .all).rulePaymentCents(baseCents: 40000), .max)
    }

    func testDebtRuleAllDecodes() throws {
        let rule: DebtRule = try decode("""
        {"mode": "all", "percent_bp": 0, "fixed_cents": 0}
        """)
        XCTAssertEqual(rule.mode, .all)
    }

    func testDebtRuleDefaultIsTwentyFivePercent() {
        XCTAssertEqual(DebtRule.default.mode, .percent)
        XCTAssertEqual(DebtRule.default.percentBp, 2500)
    }

    // MARK: - Weekly sheet rows

    func testWeekSheetRowsDebtPaymentFoldsIntoSetAside() {
        // Owner, Dec 9, 2026 — the six-row sheet: the debt payment
        // is folded into the single Set Aside line (with the Extra
        // Spending half), not its own row, and there is no Debt
        // Remaining trailing row. Weekly Allowance is the amount
        // available to spend (available + charges).
        let rows = weekResult(baseAvailable: 30000, debt: 348546, debtPayment: 10000, charges: 5000, available: 25000)
            .sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Set Aside", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows[0].cents, 40000)
        XCTAssertEqual(rows[1].cents, 10000)
        XCTAssertTrue(rows[1].isDeduction)
        XCTAssertEqual(rows[2].cents, 30000)
        XCTAssertEqual(rows[3].cents, 5000)
        XCTAssertEqual(rows[4].cents, 25000)
    }

    func testWeekSheetRowsRuleOffShowsNoSetAside() {
        // Rule off: nothing is deducted this week, so there is no
        // Set Aside line and no debt row at all — the week reads
        // Weekly Allowance / Spent / Balance (owner, Dec 9, 2026).
        let rows = weekResult(baseAvailable: 40000, debt: 348546, debtPayment: 0, charges: 0, available: 40000)
            .sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows[0].cents, 40000)
        XCTAssertEqual(rows[3].cents, 40000)
    }

    func testWeekSheetRowsOldServerShowsSimpleRows() {
        // Nil payment means the old server: no Set Aside line and
        // no Carried Debt row any more — the week reads Weekly
        // Allowance / Spent / Balance, with Weekly Allowance =
        // available + charges (owner, Dec 9, 2026).
        let rows = weekResult(baseAvailable: 0, debt: 34810, charges: 12169, available: -9479)
            .sheetRows(baseAllowanceCents: 37500)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Available to Spend", "Spent", "Balance"])
        XCTAssertEqual(rows[0].cents, 2690)
    }

    func testWeekSheetRowsNoDebtShowsNoDebtRows() {
        let rows = weekResult(baseAvailable: 40000, debt: 0, debtPayment: 0, charges: 0, available: 40000)
            .sheetRows(baseAllowanceCents: 40000)
        XCTAssertEqual(rows.map(\.label), ["Weekly Allowance", "Available to Spend", "Spent", "Balance"])
    }

    // MARK: - Home math line

    func testDebtMathLine() {
        let week = weekResult(baseAvailable: 30000, debt: 348546, debtPayment: 10000, available: 30000)
        XCTAssertEqual(
            week.debtMathLine(baseAllowanceCents: 40000),
            "Base $400.00 − Debt $100.00 = $300.00"
        )
    }

    func testDebtMathLineNilWhenNothingToExplain() {
        // Old server: no payment reported.
        XCTAssertNil(weekResult(baseAvailable: 0, debt: 34810, available: 0)
            .debtMathLine(baseAllowanceCents: 37500))
        // Rule off: the week keeps the full base.
        XCTAssertNil(weekResult(baseAvailable: 40000, debt: 348546, debtPayment: 0, available: 40000)
            .debtMathLine(baseAllowanceCents: 40000))
        // Stored base unknown.
        XCTAssertNil(weekResult(baseAvailable: 30000, debt: 348546, debtPayment: 10000, available: 30000)
            .debtMathLine(baseAllowanceCents: nil))
    }

    // MARK: - Home set-aside line (owner, Dec 6, 2026)

    func testSetAsideLine() {
        // The owner's week: $400 base, $75 set-aside target, $50
        // moved by hand — additive (owner, Dec 7, 2026 — PR #164):
        // the manual move is ADDITIONAL to the target, so the
        // deduction is $125, not $75.
        let week = weekResult(baseAvailable: 27500, charges: 0, available: 27500,
                              weeklySetAsideCents: 7500, allowanceOutCents: 5000,
                              allowanceToFundCents: 5000)
        XCTAssertEqual(
            week.setAsideLine(baseAllowanceCents: 40000),
            "Base $400.00 − Set Aside $125.00 = $275.00"
        )
    }

    func testSetAsideLineMovesPastTarget() {
        // $100 moved by hand on top of a $75 target: the deduction
        // is $175, so the line reads $175.
        let week = weekResult(baseAvailable: 22500, charges: 0, available: 22500,
                              weeklySetAsideCents: 7500, allowanceOutCents: 10000,
                              allowanceToFundCents: 10000)
        XCTAssertEqual(
            week.setAsideLine(baseAllowanceCents: 40000),
            "Base $400.00 − Set Aside $175.00 = $225.00"
        )
    }

    func testSetAsideLineFallsBackToBaseWhenMathWouldNotFit() {
        // A debt payment also applies: the full math has three
        // terms, so the line is just the starting allowance —
        // never a partial sum.
        let week = weekResult(baseAvailable: 27500, debt: 10000, debtPayment: 5000,
                              charges: 0, available: 27500,
                              weeklySetAsideCents: 7500, allowanceOutCents: 5000,
                              allowanceToFundCents: 5000)
        XCTAssertEqual(week.setAsideLine(baseAllowanceCents: 40000), "Base $400.00")
        // A manual debt payment from the allowance also applies.
        let manual = weekResult(baseAvailable: 27500, charges: 0, available: 27500,
                                weeklySetAsideCents: 7500, allowanceOutCents: 10000,
                                allowanceToFundCents: 5000)
        XCTAssertEqual(manual.setAsideLine(baseAllowanceCents: 40000), "Base $400.00")
    }

    func testSetAsideLineNilWhenNothingToExplain() {
        // No set-aside set: the slot stays blank, as before.
        XCTAssertNil(weekResult(baseAvailable: 40000, charges: 0, available: 40000)
            .setAsideLine(baseAllowanceCents: 40000))
        // Stored base unknown.
        XCTAssertNil(weekResult(baseAvailable: 32500, charges: 0, available: 32500,
                                weeklySetAsideCents: 7500, allowanceOutCents: 5000,
                                allowanceToFundCents: 5000)
            .setAsideLine(baseAllowanceCents: nil))
    }

    func testSetAsideLineOldServer() {
        // No transfers figure (old server): the set-aside is the
        // only deduction, so the two-term line still reads true.
        let week = weekResult(baseAvailable: 32500, charges: 0, available: 32500,
                              weeklySetAsideCents: 7500)
        XCTAssertEqual(
            week.setAsideLine(baseAllowanceCents: 40000),
            "Base $400.00 − Set Aside $75.00 = $325.00"
        )
        // But an allowance outflow on the old server is stacked on
        // top of the set-aside, so the line falls back to the base.
        let stacked = weekResult(baseAvailable: 27500, charges: 0, available: 27500,
                                 weeklySetAsideCents: 7500, allowanceOutCents: 5000)
        XCTAssertEqual(stacked.setAsideLine(baseAllowanceCents: 40000), "Base $400.00")
    }

    // MARK: - Decoding

    func testWeekResultDecodesDebtPaymentCents() throws {
        let week: WeekResult = try decode("""
        {"week_start": "2026-11-15", "base_available_cents": 30000,
         "temp_cents": 0, "carried_debt_cents": 348546,
         "debt_payment_cents": 10000, "charges_cents": 0,
         "available_cents": 30000, "week_locked": false,
         "pending_refund_excluded_cents": 0, "unlinked_excess_cents": 0}
        """)
        XCTAssertEqual(week.debtPaymentCents, 10000)
        XCTAssertEqual(week.debtMathLine(baseAllowanceCents: 40000),
                       "Base $400.00 − Debt $100.00 = $300.00")
    }

    func testWeekResultDecodesWithoutDebtPaymentCents() throws {
        // Responses from before build 29 carry no `debt_payment_cents`
        // key — they still decode, and the sheet shows the new
        // simple rows (owner, Dec 9, 2026): no Set Aside, no
        // Carried Debt row.
        let week: WeekResult = try decode("""
        {"week_start": "2026-11-08", "base_available_cents": 0,
         "temp_cents": 0, "carried_debt_cents": 34810, "charges_cents": 12169,
         "available_cents": -9479, "week_locked": false,
         "pending_refund_excluded_cents": 0, "unlinked_excess_cents": 0}
        """)
        XCTAssertNil(week.debtPaymentCents)
        XCTAssertEqual(week.sheetRows(baseAllowanceCents: 37500).map(\.label),
                       ["Weekly Allowance", "Available to Spend", "Spent", "Balance"])
    }

    func testDebtRuleDecodes() throws {
        let rule: DebtRule = try decode("""
        {"mode": "percent", "percent_bp": 2500, "fixed_cents": 0}
        """)
        XCTAssertEqual(rule, .default)
        let fixed: DebtRule = try decode("""
        {"mode": "fixed", "percent_bp": 0, "fixed_cents": 5000}
        """)
        XCTAssertEqual(fixed.mode, .fixed)
        XCTAssertEqual(fixed.fixedCents, 5000)
    }

    func testDebtPaymentDecodes() throws {
        let payment: DebtPayment = try decode("""
        {"id": "33333333-3333-3333-3333-333333333333",
         "household_id": "22222222-2222-2222-2222-222222222222",
         "amount_cents": 10000, "source": "extra_fund",
         "week_start": "2026-11-15", "note": "",
         "created_at": "2026-11-15T12:00:00Z"}
        """)
        XCTAssertEqual(payment.amountCents, 10000)
        XCTAssertEqual(payment.source, "extra_fund")
        XCTAssertEqual(payment.weekStart, "2026-11-15")
    }

    func testFundDescriptorBuiltIns() {
        // The model that anticipates custom funds: exactly one
        // spending fund, one debt fund tied to it, plus the two
        // existing funds — no hard-coded "exactly three funds".
        XCTAssertEqual(FundDescriptor.debt.kind, .debt)
        XCTAssertEqual(FundDescriptor.debt.name, "Carried Debt")
        XCTAssertEqual(FundDescriptor.spending.kind, .spending)
        XCTAssertEqual(FundDescriptor.charity.kind, .charity)
        XCTAssertEqual(FundDescriptor.extraFund.kind, .savings)
    }
}
