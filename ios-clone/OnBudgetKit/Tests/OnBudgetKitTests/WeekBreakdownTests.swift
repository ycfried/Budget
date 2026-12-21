import XCTest
@testable import OnBudgetKit

/// Week breakdown (owner, Dec 2, 2026): the owner wants to check
/// the week math himself in the app — one screen showing how a
/// week added up (start − payment − clears + overspent = end).
/// These tests pin the derivation against the live household's
/// real figures, Dec 2, 2026:
///   Current week Nov 29: start $236.57, rule %100 pays $236.57,
///     spent $206.53 of a $400 allowance → overspent $43.10,
///     ends $43.10 (the Home card's −$43.10 Available, same
///     $43.10 as new debt).
///   Last week Nov 22: start $1,110.93, clear $1,127.96, counted
///     spending $476.57 (charges $636.57 minus the $160
///     Tidewater expense) → overspent $76.57, ends $76.57; with
///     the Tidewater row as a charge, spending $636.57 →
///     overspent $236.57, ends $236.57 (the recomputed close).
final class WeekBreakdownTests: XCTestCase {
    private let householdId = UUID(uuidString: "647d1f23-606f-43af-92e5-1de2f1f34377")!

    private func close(
        weekStart: String, outgoingDebtCents: Int, createdAt: String,
        debtPaymentCents: Int? = nil
    ) -> WeekClose {
        WeekClose(
            id: UUID(), householdId: householdId, weekStart: weekStart,
            surplusCents: 0, outgoingDebtCents: outgoingDebtCents, outgoingCreditCents: 0,
            baseAllowanceCents: 40000, tempIncreaseCents: 0, lateAdjustmentCents: 0,
            debtPaymentCents: debtPaymentCents, createdAt: createdAt
        )
    }

    private func payment(amountCents: Int, source: String, weekStart: String, createdAt: String) -> DebtPayment {
        DebtPayment(
            id: UUID(), householdId: householdId, amountCents: amountCents,
            source: source, weekStart: weekStart, note: "", createdAt: createdAt
        )
    }

    private func week(
        weekStart: String, baseAvailableCents: Int, tempCents: Int,
        carriedDebtCents: Int, chargesCents: Int, availableCents: Int,
        debtPaymentCents: Int?, weeklySetAsideCents: Int = 0,
        allowanceOutCents: Int = 0, allowanceToFundCents: Int? = nil
    ) -> WeekResult {
        WeekResult(
            weekStart: weekStart, baseAvailableCents: baseAvailableCents, tempCents: tempCents,
            carriedDebtCents: carriedDebtCents, chargesCents: chargesCents, availableCents: availableCents,
            weekLocked: false, pendingRefundExcludedCents: 0, unlinkedExcessCents: 0,
            debtPaymentCents: debtPaymentCents, weeklySetAsideCents: weeklySetAsideCents,
            allowanceOutCents: allowanceOutCents, allowanceToFundCents: allowanceToFundCents
        )
    }

    private func linesDict(_ breakdown: WeekBreakdown) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: breakdown.lines.map { ($0.label, $0.amountCents) })
    }

    /// Current week, live Dec 2, 2026: the %100 rule pays the
    /// whole $236.57, $206.53 spent of the $163.43 left after the
    /// payment → $43.10 overspent → the week ends at $43.10.
    func testCurrentWeekLiveHousehold() {
        let result = week(
            weekStart: "2026-11-29", baseAvailableCents: 16343, tempCents: 0,
            carriedDebtCents: 23657, chargesCents: 20653, availableCents: -4310,
            debtPaymentCents: 23657
        )
        let breakdown = WeekBreakdownBuilder.currentWeek(
            week: result, startCents: 23657, payments: [], adjustments: []
        )
        XCTAssertNotNil(breakdown)
        let lines = linesDict(breakdown!)
        XCTAssertEqual(lines["Debt at Start of Week"], 23657)
        XCTAssertEqual(lines["This Week's Payment"], -23657)
        XCTAssertEqual(lines["Spending So Far"], 20653)
        XCTAssertEqual(lines["Base Allowance"], 40000)
        XCTAssertEqual(lines["Overspent"], 4310)
        XCTAssertEqual(lines["Debt at End of Week"], 4310)
        XCTAssertEqual(breakdown!.endCents, 4310)
        XCTAssertNil(lines["Cleared by Hand"])
        XCTAssertNil(lines["Debt After Payments"])
    }

    /// Last week as it closed Nov 29: the $1,127.96 clear wiped
    /// the $1,110.93, the rule was Off ($0 payment), counted
    /// spending $476.57 (Tidewater as an expense) → overspent
    /// $76.57 → ends $76.57.
    func testCurrentWeekNov22TidewaterAsExpense() {
        let result = week(
            weekStart: "2026-11-22", baseAvailableCents: 40000, tempCents: 0,
            carriedDebtCents: 0, chargesCents: 47657, availableCents: -7657,
            debtPaymentCents: 0
        )
        let payments = [
            payment(amountCents: 112796, source: "clear", weekStart: "2026-11-22", createdAt: "2026-11-25 13:35:54.858652+00"),
        ]
        let breakdown = WeekBreakdownBuilder.currentWeek(
            week: result, startCents: 111093, payments: payments, adjustments: []
        )
        XCTAssertNotNil(breakdown)
        let lines = linesDict(breakdown!)
        XCTAssertEqual(lines["Debt at Start of Week"], 111093)
        XCTAssertEqual(lines["Cleared by Hand"], -112796)
        XCTAssertEqual(lines["Debt After Payments"], 0)
        XCTAssertEqual(lines["This Week's Payment"], 0)
        XCTAssertEqual(lines["Spending So Far"], 47657)
        XCTAssertEqual(lines["Overspent"], 7657)
        XCTAssertEqual(lines["Debt at End of Week"], 7657)
    }

    /// The same week with the Tidewater row as a charge: spending
    /// $636.57 → overspent $236.57 → ends $236.57. The same
    /// inputs, the same builder — only the row's kind changed.
    func testCurrentWeekNov22TidewaterAsCharge() {
        let result = week(
            weekStart: "2026-11-22", baseAvailableCents: 40000, tempCents: 0,
            carriedDebtCents: 0, chargesCents: 63657, availableCents: -23657,
            debtPaymentCents: 0
        )
        let payments = [
            payment(amountCents: 112796, source: "clear", weekStart: "2026-11-22", createdAt: "2026-11-25 13:35:54.858652+00"),
        ]
        let breakdown = WeekBreakdownBuilder.currentWeek(
            week: result, startCents: 111093, payments: payments, adjustments: []
        )
        XCTAssertNotNil(breakdown)
        let lines = linesDict(breakdown!)
        XCTAssertEqual(lines["Spending So Far"], 63657)
        XCTAssertEqual(lines["Overspent"], 23657)
        XCTAssertEqual(lines["Debt at End of Week"], 23657)
    }

    /// The $50 fixed rule the owner had on the card: payment
    /// $50, $206.53 spent of the $350 left → no overspend →
    /// ends $186.57 (the card's "Remaining After This Week").
    func testCurrentWeekFixedFiftyRule() {
        let result = week(
            weekStart: "2026-11-29", baseAvailableCents: 35000, tempCents: 0,
            carriedDebtCents: 23657, chargesCents: 20653, availableCents: 14347,
            debtPaymentCents: 5000
        )
        let breakdown = WeekBreakdownBuilder.currentWeek(
            week: result, startCents: 23657, payments: [], adjustments: []
        )
        XCTAssertNotNil(breakdown)
        let lines = linesDict(breakdown!)
        XCTAssertEqual(lines["This Week's Payment"], -5000)
        XCTAssertEqual(lines["Overspent"], 0)
        XCTAssertEqual(lines["Debt at End of Week"], 18657)
    }

    /// A temporary increase covers the overspend first: $500
    /// spent of $400 with a $100 temp → no new debt.
    func testCurrentWeekTempCoversOverspend() {
        let result = week(
            weekStart: "2026-11-29", baseAvailableCents: 40000, tempCents: 10000,
            carriedDebtCents: 0, chargesCents: 50000, availableCents: 0,
            debtPaymentCents: 0
        )
        let breakdown = WeekBreakdownBuilder.currentWeek(
            week: result, startCents: 0, payments: [], adjustments: []
        )
        XCTAssertNotNil(breakdown)
        let lines = linesDict(breakdown!)
        XCTAssertEqual(lines["Temporary Increase"], 10000)
        XCTAssertEqual(lines["Overspent"], 0)
        XCTAssertEqual(lines["Debt at End of Week"], 0)
    }

    /// The set-aside is recovered into the base: baseAvailable
    /// $300 = $400 base − $50 payment − $50 set-aside, so the
    /// Base Allowance line still reads $400.
    func testCurrentWeekSetAsideRecoveredIntoBase() {
        let result = week(
            weekStart: "2026-11-29", baseAvailableCents: 30000, tempCents: 0,
            carriedDebtCents: 20000, chargesCents: 10000, availableCents: 20000,
            debtPaymentCents: 5000, weeklySetAsideCents: 5000
        )
        let breakdown = WeekBreakdownBuilder.currentWeek(
            week: result, startCents: 20000, payments: [], adjustments: []
        )
        XCTAssertNotNil(breakdown)
        let lines = linesDict(breakdown!)
        XCTAssertEqual(lines["Base Allowance"], 40000)
        XCTAssertEqual(lines["Set Aside for Extra Spending"], 5000)
        XCTAssertEqual(lines["Debt at End of Week"], 15000)
    }

    /// Additive (Dec 7, 2026 — PR #164, reversal of Model B):
    /// manual moves are ADDITIONAL to the target — $100 moved by
    /// hand on top of a $75 target deducts $175, so Base Allowance
    /// reads $400, and the Set Aside line reads the $175 total,
    /// not the $75 target.
    func testCurrentWeekBaseWithMovesPastTarget() {
        let result = week(
            weekStart: "2026-11-29", baseAvailableCents: 17500, tempCents: 0,
            carriedDebtCents: 20000, chargesCents: 10000, availableCents: 7500,
            debtPaymentCents: 5000, weeklySetAsideCents: 7500,
            allowanceOutCents: 10000, allowanceToFundCents: 10000
        )
        let breakdown = WeekBreakdownBuilder.currentWeek(
            week: result, startCents: 20000, payments: [], adjustments: []
        )
        XCTAssertNotNil(breakdown)
        let lines = linesDict(breakdown!)
        XCTAssertEqual(lines["Base Allowance"], 40000)
        XCTAssertEqual(lines["Set Aside for Extra Spending"], 17500)
    }

    /// Additive (Dec 7, 2026 — PR #164): a manual debt payment
    /// from the allowance is part of the deduction too — $50 moved
    /// by hand on top of a $75 target plus a $20 Pay-from-Allowance
    /// deducts $145, so Base Allowance reads $400. The Set Aside
    /// line reads the $125 set-aside part ($75 + $50).
    func testCurrentWeekBaseWithDebtPaymentFromAllowance() {
        let result = week(
            weekStart: "2026-11-29", baseAvailableCents: 20500, tempCents: 0,
            carriedDebtCents: 20000, chargesCents: 10000, availableCents: 10500,
            debtPaymentCents: 5000, weeklySetAsideCents: 7500,
            allowanceOutCents: 7000, allowanceToFundCents: 5000
        )
        let breakdown = WeekBreakdownBuilder.currentWeek(
            week: result, startCents: 20000, payments: [], adjustments: []
        )
        XCTAssertNotNil(breakdown)
        let lines = linesDict(breakdown!)
        XCTAssertEqual(lines["Base Allowance"], 40000)
        XCTAssertEqual(lines["Set Aside for Extra Spending"], 12500)
    }

    /// Model B (Dec 3, 2026 — H-N2): set-aside OFF — the $100
    /// manual move is still deducted (the whole allowanceOut),
    /// so Base Allowance reads $400, and no Set Aside line shows
    /// (the set-aside is off; the moves are plain outflows).
    func testCurrentWeekBaseWithSetAsideOff() {
        let result = week(
            weekStart: "2026-11-29", baseAvailableCents: 25000, tempCents: 0,
            carriedDebtCents: 20000, chargesCents: 10000, availableCents: 15000,
            debtPaymentCents: 5000, weeklySetAsideCents: 0,
            allowanceOutCents: 10000, allowanceToFundCents: 10000
        )
        let breakdown = WeekBreakdownBuilder.currentWeek(
            week: result, startCents: 20000, payments: [], adjustments: []
        )
        XCTAssertNotNil(breakdown)
        let lines = linesDict(breakdown!)
        XCTAssertEqual(lines["Base Allowance"], 40000)
        XCTAssertNil(lines["Set Aside for Extra Spending"])
    }

    /// Old server (no debt payment in the response): no
    /// current-week block rather than a wrong one.
    func testCurrentWeekNilWithoutPayment() {
        let result = week(
            weekStart: "2026-11-29", baseAvailableCents: 16343, tempCents: 0,
            carriedDebtCents: 23657, chargesCents: 20653, availableCents: -4310,
            debtPaymentCents: nil
        )
        XCTAssertNil(WeekBreakdownBuilder.currentWeek(
            week: result, startCents: 23657, payments: [], adjustments: []
        ))
    }

    /// Capacity rule (owner, Dec 20, 2026): week of Dec 13,
    /// $400 base, $110 set-aside slice ($75 target + $35 manual),
    /// $393.13 charges, $70.75 debt after payments. Capacity is
    /// $290, so Overspent is $103.13 and the week ends $173.88 —
    /// the projection must match how week-close now closes it.
    func testCurrentWeekCapacityRuleSetAsideFeedsOverspend() {
        let result = week(
            weekStart: "2026-12-13", baseAvailableCents: 29000, tempCents: 0,
            carriedDebtCents: 7075, chargesCents: 39313, availableCents: -10313,
            debtPaymentCents: 0, weeklySetAsideCents: 7500,
            allowanceOutCents: 3500, allowanceToFundCents: 3500
        )
        let breakdown = WeekBreakdownBuilder.currentWeek(
            week: result, startCents: 37787, payments: [], adjustments: []
        )
        XCTAssertNotNil(breakdown)
        let lines = linesDict(breakdown!)
        XCTAssertEqual(lines["Base Allowance"], 40000)
        XCTAssertEqual(lines["Set Aside for Extra Spending"], 11000)
        XCTAssertEqual(lines["Overspent"], 10313)
        XCTAssertEqual(lines["Debt at End of Week"], 17388)
    }

    /// Capacity gate moved to Nov 29 (owner, Dec 20, 2026):
    /// corrected live chain Nov 29 ends $153.95 (Model B slice
    /// $75 — $50 manual counted toward the target, Set Aside
    /// line $75 not $125), Dec 6 ends $577.87 (additive slice
    /// $125), Dec 13 ends $386.57 after $307.12 Extra payments
    /// (slice $110). Overspent lines carry each slice.
    func testPastWeeksCapacityGateNov29ModelB() {
        let closes = [
            close(weekStart: "2026-11-22", outgoingDebtCents: 0, createdAt: "2026-11-29 10:42:47.62306+00"),
            close(weekStart: "2026-11-29", outgoingDebtCents: 15395, createdAt: "2026-12-06 15:19:21.372057+00", debtPaymentCents: 0),
            close(weekStart: "2026-12-06", outgoingDebtCents: 57787, createdAt: "2026-12-13 10:46:11.183555+00", debtPaymentCents: 0),
            close(weekStart: "2026-12-13", outgoingDebtCents: 38657, createdAt: "2026-12-20 10:51:02.836664+00", debtPaymentCents: 0),
        ]
        let payments = [
            payment(amountCents: 30712, source: "extra_fund", weekStart: "2026-12-13", createdAt: "2026-12-20 04:09:56.558052+00"),
        ]
        let fundLedger = [
            ledger(kind: "allowance_transfer", amountCents: 5000, weekStart: "2026-11-29"),
            ledger(kind: "allowance_transfer", amountCents: 5000, weekStart: "2026-12-06"),
            ledger(kind: "allowance_transfer", amountCents: 3500, weekStart: "2026-12-13"),
        ]
        let weeks = WeekBreakdownBuilder.pastWeeks(
            closes: closes, payments: payments, adjustments: [],
            setAsideTargetByWeek: ["2026-11-29": 7500, "2026-12-06": 7500, "2026-12-13": 7500],
            fundLedger: fundLedger, currentWeekStart: "2026-12-20"
        )
        let dec13 = linesDict(weeks[0])
        XCTAssertEqual(dec13["Debt at Start of Week"], 57787)
        XCTAssertEqual(dec13["Paid from Extra Fund"], -30712)
        XCTAssertEqual(dec13["Set Aside for Extra Spending"], 11000)
        XCTAssertEqual(dec13["Overspent"], 11582)
        XCTAssertEqual(dec13["Debt at End of Week"], 38657)
        let dec6 = linesDict(weeks[1])
        XCTAssertEqual(dec6["Set Aside for Extra Spending"], 12500)
        XCTAssertEqual(dec6["Overspent"], 42392)
        XCTAssertEqual(dec6["Debt at End of Week"], 57787)
        let nov29 = linesDict(weeks[2])
        XCTAssertEqual(nov29["Set Aside for Extra Spending"], 7500)
        XCTAssertEqual(nov29["Spending So Far"], 47895)
        XCTAssertEqual(nov29["Overspent"], 15395)
        XCTAssertEqual(nov29["Debt at End of Week"], 15395)
    }

    /// Past weeks from the live stored closes (Dec 2, 2026):
    /// Nov 22 ends $236.57 (recomputed), Nov 15 ends $1,110.93,
    /// Nov 8 ends $3,878.17, Nov 1 ends $4,058.16. No payment
    /// entry anywhere (all four closes predate the stored
    /// payment) and no spending line (not exactly derivable
    /// without a stored payment).
    func testPastWeeksLiveHousehold() {
        let closes = [
            close(weekStart: "2026-11-22", outgoingDebtCents: 23657, createdAt: "2026-11-29 10:42:47.62306+00"),
            close(weekStart: "2026-11-15", outgoingDebtCents: 111093, createdAt: "2026-11-22 12:11:58.229044+00"),
            close(weekStart: "2026-11-08", outgoingDebtCents: 387817, createdAt: "2026-11-15 12:01:11.666838+00"),
            close(weekStart: "2026-11-01", outgoingDebtCents: 405816, createdAt: "2026-11-08 05:59:10.05102+00"),
        ]
        let payments = [
            payment(amountCents: 112796, source: "clear", weekStart: "2026-11-22", createdAt: "2026-11-25 13:35:54.858652+00"),
            payment(amountCents: 298824, source: "clear", weekStart: "2026-11-15", createdAt: "2026-11-16 16:37:46.621162+00"),
            payment(amountCents: 12999, source: "surplus", weekStart: "2026-11-08", createdAt: "2026-11-15 18:58:07.362463+00"),
        ]
        let weeks = WeekBreakdownBuilder.pastWeeks(closes: closes, payments: payments, adjustments: [])
        XCTAssertEqual(weeks.map(\.weekStart), ["2026-11-22", "2026-11-15", "2026-11-08", "2026-11-01"])

        let nov22 = linesDict(weeks[0])
        XCTAssertEqual(nov22["Debt at Start of Week"], 111093)
        XCTAssertEqual(nov22["Cleared by Hand"], -112796)
        XCTAssertEqual(nov22["Debt After Payments"], 0)
        XCTAssertEqual(nov22["Overspent"], 23657)
        XCTAssertEqual(nov22["Debt at End of Week"], 23657)
        XCTAssertNil(nov22["This Week's Payment"])
        XCTAssertNil(nov22["Spending So Far"])

        let nov15 = linesDict(weeks[1])
        XCTAssertEqual(nov15["Debt at Start of Week"], 387817)
        XCTAssertEqual(nov15["Cleared by Hand"], -298824)
        XCTAssertEqual(nov15["Debt After Payments"], 88993)
        XCTAssertEqual(nov15["Overspent"], 22100)
        XCTAssertEqual(nov15["Debt at End of Week"], 111093)

        let nov08 = linesDict(weeks[2])
        XCTAssertEqual(nov08["Debt at Start of Week"], 405816)
        XCTAssertEqual(nov08["Surplus Paid toward Debt"], -12999)
        XCTAssertNil(nov08["Overspent"])
        XCTAssertEqual(nov08["Debt at End of Week"], 387817)

        let nov01 = linesDict(weeks[3])
        XCTAssertEqual(nov01["Debt at Start of Week"], 0)
        XCTAssertEqual(nov01["Overspent"], 405816)
        XCTAssertEqual(nov01["Debt at End of Week"], 405816)
    }

    /// A past week with a stored payment and an overspend:
    /// spending is recovered exactly (base − payment + overspend
    /// + temp) and the lines add up.
    func testPastWeekSpendingRecoveredWhenPaymentStored() {
        let weekClose = WeekClose(
            id: UUID(), householdId: householdId, weekStart: "2026-11-22",
            surplusCents: 0, outgoingDebtCents: 20000, outgoingCreditCents: 0,
            baseAllowanceCents: 40000, tempIncreaseCents: 5000, lateAdjustmentCents: 0,
            debtPaymentCents: 5000, createdAt: "2026-11-29 10:42:47.62306+00"
        )
        let prior = close(weekStart: "2026-11-15", outgoingDebtCents: 10000, createdAt: "2026-11-22 12:11:58.229044+00")
        let weeks = WeekBreakdownBuilder.pastWeeks(closes: [weekClose, prior], payments: [], adjustments: [])
        XCTAssertEqual(weeks.count, 2)
        let lines = linesDict(weeks[0])
        XCTAssertEqual(lines["Debt at Start of Week"], 10000)
        XCTAssertEqual(lines["This Week's Payment"], -5000)
        XCTAssertEqual(lines["Spending So Far"], 55000)
        XCTAssertEqual(lines["Base Allowance"], 40000)
        XCTAssertEqual(lines["Temporary Increase"], 5000)
        XCTAssertEqual(lines["Overspent"], 15000)
        XCTAssertEqual(lines["Debt at End of Week"], 20000)
    }

    private func ledger(kind: String, amountCents: Int, weekStart: String) -> FundLedgerEntry {
        FundLedgerEntry(
            id: UUID(), householdId: householdId, kind: kind, amountCents: amountCents,
            weekStart: weekStart, requestId: nil, note: "", createdBy: nil, createdAt: nil
        )
    }

    /// FD-A8, overspent set-aside week: the old formula (base −
    /// payment + overspend + temp) overstated spending by the
    /// deduction. Base $400, payment $50, target $75, $50 moved
    /// to the fund, $20 paid to the debt from the allowance:
    /// deduction $95, true spending $455 (base-available $255 +
    /// overspend $150 + temp $50). The Set Aside line reads the
    /// $75 set-aside part, mirroring the current week.
    func testPastWeekSpendingWithSetAsideOverspent() {
        let weekClose = WeekClose(
            id: UUID(), householdId: householdId, weekStart: "2026-11-22",
            surplusCents: 0, outgoingDebtCents: 20000, outgoingCreditCents: 0,
            baseAllowanceCents: 40000, tempIncreaseCents: 5000, lateAdjustmentCents: 0,
            debtPaymentCents: 5000, createdAt: "2026-11-29 10:42:47.62306+00"
        )
        let prior = close(weekStart: "2026-11-15", outgoingDebtCents: 10000, createdAt: "2026-11-22 12:11:58.229044+00")
        let payments = [payment(amountCents: 2000, source: "allowance", weekStart: "2026-11-22", createdAt: "2026-11-25 13:35:54.858652+00")]
        let fundLedger = [ledger(kind: "allowance_transfer", amountCents: 5000, weekStart: "2026-11-22")]
        let weeks = WeekBreakdownBuilder.pastWeeks(
            closes: [weekClose, prior], payments: payments, adjustments: [],
            setAsideTargetByWeek: ["2026-11-22": 7500], fundLedger: fundLedger
        )
        let lines = linesDict(weeks[0])
        XCTAssertEqual(lines["Spending So Far"], 45500)
        XCTAssertEqual(lines["Set Aside for Extra Spending"], 7500)
        XCTAssertEqual(lines["Overspent"], 15000)
        XCTAssertEqual(lines["Debt at End of Week"], 20000)
    }

    /// FD-A8, non-overspent set-aside week: spending is recovered
    /// now (base − payment − deduction − earned surplus). Base
    /// $400, payment $50, target $75, $50 moved: base-available
    /// $275, true spending $200 → earned surplus $75, of which
    /// $50 left the allowance and $25 stayed stored.
    func testPastWeekSpendingWithSetAsideNotOverspent() {
        let weekClose = WeekClose(
            id: UUID(), householdId: householdId, weekStart: "2026-11-22",
            surplusCents: 2500, outgoingDebtCents: 15000, outgoingCreditCents: 0,
            baseAllowanceCents: 40000, tempIncreaseCents: 0, lateAdjustmentCents: 0,
            debtPaymentCents: 5000, createdAt: "2026-11-29 10:42:47.62306+00"
        )
        let prior = close(weekStart: "2026-11-15", outgoingDebtCents: 20000, createdAt: "2026-11-22 12:11:58.229044+00")
        let fundLedger = [ledger(kind: "allowance_transfer", amountCents: 5000, weekStart: "2026-11-22")]
        let weeks = WeekBreakdownBuilder.pastWeeks(
            closes: [weekClose, prior], payments: [], adjustments: [],
            setAsideTargetByWeek: ["2026-11-22": 7500], fundLedger: fundLedger
        )
        let lines = linesDict(weeks[0])
        XCTAssertEqual(lines["Spending So Far"], 20000)
        XCTAssertEqual(lines["Set Aside for Extra Spending"], 7500)
        XCTAssertNil(lines["Overspent"])
        XCTAssertEqual(lines["Debt at End of Week"], 15000)
    }

    /// FD-A8, clamped surplus: the stored surplus is $0 and the
    /// week's outflows ate the whole earned surplus, so the true
    /// spending cannot be recovered — the line stays omitted
    /// rather than guessed. (True spending $270, earned surplus
    /// $5, allowance-out $50 → stored $0; the naive recovery
    /// would read $225.)
    func testPastWeekSpendingOmittedWhenSurplusClamped() {
        let weekClose = WeekClose(
            id: UUID(), householdId: householdId, weekStart: "2026-11-22",
            surplusCents: 0, outgoingDebtCents: 15000, outgoingCreditCents: 0,
            baseAllowanceCents: 40000, tempIncreaseCents: 0, lateAdjustmentCents: 0,
            debtPaymentCents: 5000, createdAt: "2026-11-29 10:42:47.62306+00"
        )
        let prior = close(weekStart: "2026-11-15", outgoingDebtCents: 20000, createdAt: "2026-11-22 12:11:58.229044+00")
        let fundLedger = [ledger(kind: "allowance_transfer", amountCents: 5000, weekStart: "2026-11-22")]
        let weeks = WeekBreakdownBuilder.pastWeeks(
            closes: [weekClose, prior], payments: [], adjustments: [],
            setAsideTargetByWeek: ["2026-11-22": 7500], fundLedger: fundLedger
        )
        let lines = linesDict(weeks[0])
        XCTAssertNil(lines["Spending So Far"])
        XCTAssertEqual(lines["Set Aside for Extra Spending"], 7500)
    }

    /// FD-A8, pre-capacity-gate close that opens the current
    /// week (Nov 22, 2026 — before the Nov 29 capacity rule):
    /// week-close nets the NEW week's $75 set-aside top-up out
    /// of this week's surplus, so the recovery adds it back.
    /// Base $400, payment $50, target $75, $50 moved:
    /// base-available $275, true spending $125 → earned surplus
    /// $150, less the $75 new-week top-up and the $50
    /// allowance-out → $25 stored. Capacity-gate weeks net
    /// nothing (slice already inside earned surplus).
    func testPastWeekSpendingWithNewWeekTopUp() {
        let weekClose = WeekClose(
            id: UUID(), householdId: householdId, weekStart: "2026-11-22",
            surplusCents: 2500, outgoingDebtCents: 15000, outgoingCreditCents: 0,
            baseAllowanceCents: 40000, tempIncreaseCents: 0, lateAdjustmentCents: 0,
            debtPaymentCents: 5000, createdAt: "2026-11-29 10:42:47.62306+00"
        )
        let prior = close(weekStart: "2026-11-15", outgoingDebtCents: 20000, createdAt: "2026-11-22 12:11:58.229044+00")
        let fundLedger = [
            ledger(kind: "allowance_transfer", amountCents: 5000, weekStart: "2026-11-22"),
            ledger(kind: "set_aside", amountCents: 7500, weekStart: "2026-11-29"),
        ]
        let weeks = WeekBreakdownBuilder.pastWeeks(
            closes: [weekClose, prior], payments: [], adjustments: [],
            setAsideTargetByWeek: ["2026-11-22": 7500], fundLedger: fundLedger,
            currentWeekStart: "2026-11-29"
        )
        let lines = linesDict(weeks[0])
        XCTAssertEqual(lines["Spending So Far"], 12500)
        XCTAssertEqual(lines["Set Aside for Extra Spending"], 7500)
        XCTAssertEqual(lines["Debt at End of Week"], 15000)
    }
}
