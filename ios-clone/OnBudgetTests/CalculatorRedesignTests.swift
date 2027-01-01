import XCTest
@testable import OnBudget
import OnBudgetKit

/// The Calculator redesign breakdown (owner, Dec 14, 2026 —
/// separate branch, droppable): one answer on top, "Needed
/// each month" instead of Bank, a "How we got there" breakdown
/// whose lines reconcile, and "Your numbers" rows opening
/// per-thing editors. Presentation only — these tests pin the
/// derivation to the owner's figures and to the pre-redesign
/// formula, so the redesign can never change the math.
final class CalculatorRedesignTests: XCTestCase {

    /// Owner's figures: $7,800 income, Tzedaka 10% ($780),
    /// $3,659 bills, $75 set aside, $100 savings, Regular 5%,
    /// household of 3.
    private func ownersBreakdown() -> CalculatorBreakdown {
        CalculatorBreakdown.make(
            monthlyIncomeCents: 780_000,
            charityCents: 78_000,
            monthlyChargesCents: 365_895,
            holdbackPercent: 5,
            setAsideWeeklyCents: 7_500,
            savingsPlanWeeklyCents: 10_000,
            householdSize: 3
        )
    }

    func testOwnersFiguresReconcile() {
        let b = ownersBreakdown()
        XCTAssertEqual(b.monthlyRemainderCents, 336_105)
        // Tzedaka off first (owner voice, Jan 1, 2027).
        XCTAssertEqual(b.afterCharityMonthlyCents, 780_000 - 78_000)
        XCTAssertEqual(b.leftoverWeeklyCents, 77_563)
        XCTAssertEqual(b.keptBackWeeklyCents, 3_878)
        // Weekly spending INCLUDES the $75 Extra set-aside
        // (owner voice, Jan 1, 2027): total $636.85, of
        // which Extra $75 and regular $561.85.
        XCTAssertEqual(b.suggestedWeeklyCents, 63_685)
        XCTAssertEqual(b.extraPortionWeeklyCents, 7_500)
        XCTAssertEqual(b.regularWeeklyCents, 56_185)
        // The breakdown rows sum top-to-bottom.
        XCTAssertEqual(
            b.leftoverWeeklyCents
                - b.savingsPlanWeeklyCents - b.keptBackWeeklyCents,
            b.suggestedWeeklyCents
        )
        XCTAssertEqual(b.perPersonWeeklyCents, 21_228)
        XCTAssertEqual(b.monthlySpendingCents, 275_968)
        // Needed = Tzedaka + bills + savings + total
        // spending (Extra once, inside spending). Kept back
        // is NOT needed
        // (owner, Jan 1, 2027), so Needed sits below income
        // by the monthly kept-back amount.
        XCTAssertEqual(b.neededMonthlyCents, 763_196)
        XCTAssertLessThanOrEqual(b.neededMonthlyCents, b.monthlyIncomeCents)
        XCTAssertEqual(b.shortfallMonthlyCents, 0)
        XCTAssertEqual(b.charityPercentText, "10%")
    }

    func testHeadlineWholeDollars() {
        let b = ownersBreakdown()
        XCTAssertEqual(CalculatorBreakdown.wholeDollars(b.suggestedWeeklyCents), "$637")
        XCTAssertEqual(CalculatorBreakdown.wholeDollars(b.perPersonWeeklyCents), "$212")
        XCTAssertEqual(CalculatorBreakdown.wholeDollars(b.neededMonthlyCents), "$7,632")
        XCTAssertEqual(CalculatorBreakdown.wholeDollars(b.monthlySpendingCents), "$2,760")
        XCTAssertEqual(CalculatorBreakdown.wholeDollars(b.monthlyChargesCents), "$3,659")
        XCTAssertEqual(CalculatorBreakdown.wholeDollars(0), "$0")
        XCTAssertEqual(CalculatorBreakdown.wholeDollars(-12_340), "-$123")
    }

    /// The derivation: (income − charity − recurring)
    /// × 12/52 × (1 − holdback) − savings. The set-aside is
    /// a portion of the result, never subtracted from it.
    func testMatchesPreRedesignFormula() {
        let cases: [(income: Int, charity: Int, charges: Int, pct: Double, setAside: Int, savings: Int)] = [
            (780_000, 78_000, 365_895, 5, 7_500, 10_000),
            (500_000, 25_000, 200_000, 10, 0, 0),
            (1_200_000, 240_000, 600_000, 0, 15_000, 20_000),
            (300_000, 30_000, 290_000, 7.5, 5_000, 5_000),
            (0, 0, 100_000, 5, 7_500, 0),
        ]
        for c in cases {
            let weeklyBefore = Int((Double(c.income - c.charity - c.charges) * 12.0 / 52.0).rounded())
            let expected = max(0, Int((Double(weeklyBefore) * (1.0 - c.pct / 100.0)).rounded())
                - c.savings)
            let b = CalculatorBreakdown.make(
                monthlyIncomeCents: c.income,
                charityCents: c.charity,
                monthlyChargesCents: c.charges,
                holdbackPercent: c.pct,
                setAsideWeeklyCents: c.setAside,
                savingsPlanWeeklyCents: c.savings,
                householdSize: 1
            )
            XCTAssertEqual(b.suggestedWeeklyCents, expected)
            XCTAssertEqual(b.leftoverWeeklyCents, weeklyBefore)
        }
    }

    /// Editor value round-trips: changing one "Your numbers"
    /// input moves the answer by exactly that change, and
    /// changing it back restores the original figures.
    func testEditorValueRoundTrips() {
        let base = ownersBreakdown()
        // Savings plan $100 → $150: suggestion drops $50.
        let moreSavings = CalculatorBreakdown.make(
            monthlyIncomeCents: 780_000, charityCents: 78_000,
            monthlyChargesCents: 365_895, holdbackPercent: 5,
            setAsideWeeklyCents: 7_500, savingsPlanWeeklyCents: 15_000,
            householdSize: 3
        )
        XCTAssertEqual(moreSavings.suggestedWeeklyCents, base.suggestedWeeklyCents - 5_000)
        // Set-aside off: total spending is unchanged — the
        // $75 just becomes regular spending instead of the
        // Extra portion.
        let setAsideOff = CalculatorBreakdown.make(
            monthlyIncomeCents: 780_000, charityCents: 78_000,
            monthlyChargesCents: 365_895, holdbackPercent: 5,
            setAsideWeeklyCents: 0, savingsPlanWeeklyCents: 10_000,
            householdSize: 3
        )
        XCTAssertEqual(setAsideOff.suggestedWeeklyCents, base.suggestedWeeklyCents)
        XCTAssertEqual(setAsideOff.extraPortionWeeklyCents, 0)
        XCTAssertEqual(setAsideOff.regularWeeklyCents, base.suggestedWeeklyCents)
        XCTAssertEqual(setAsideOff.neededMonthlyCents, base.neededMonthlyCents)
        // Household size only moves the per-person figure.
        let biggerHousehold = CalculatorBreakdown.make(
            monthlyIncomeCents: 780_000, charityCents: 78_000,
            monthlyChargesCents: 365_895, holdbackPercent: 5,
            setAsideWeeklyCents: 7_500, savingsPlanWeeklyCents: 10_000,
            householdSize: 4
        )
        XCTAssertEqual(biggerHousehold.suggestedWeeklyCents, base.suggestedWeeklyCents)
        XCTAssertEqual(biggerHousehold.perPersonWeeklyCents, 15_921)
        // Back to the original inputs: identical breakdown.
        XCTAssertEqual(ownersBreakdown(), base)
    }

    func testCharityPercentText() {
        XCTAssertEqual(ownersBreakdown().charityPercentText, "10%")
        let fractional = CalculatorBreakdown.make(
            monthlyIncomeCents: 780_000, charityCents: 80_000,
            monthlyChargesCents: 0, holdbackPercent: 0,
            setAsideWeeklyCents: 0, savingsPlanWeeklyCents: 0,
            householdSize: 1
        )
        XCTAssertEqual(fractional.charityPercentText, "10.3%")
        let noIncome = CalculatorBreakdown.make(
            monthlyIncomeCents: 0, charityCents: 0,
            monthlyChargesCents: 0, holdbackPercent: 0,
            setAsideWeeklyCents: 0, savingsPlanWeeklyCents: 0,
            householdSize: 1
        )
        XCTAssertNil(noIncome.charityPercentText)
    }

    /// A non-positive suggestion still reconciles in the
    /// breakdown, and needed-monthly never drops below bills.
    func testNegativeSuggestion() {
        let b = CalculatorBreakdown.make(
            monthlyIncomeCents: 100_000, charityCents: 10_000,
            monthlyChargesCents: 200_000, holdbackPercent: 5,
            setAsideWeeklyCents: 7_500, savingsPlanWeeklyCents: 0,
            householdSize: 2
        )
        XCTAssertEqual(b.suggestedWeeklyCents, 0)
        XCTAssertEqual(b.monthlySpendingCents, 0)
        // Fixed allocations exceed income: Needed > income
        // (red problem), shortfall named, spending $0.
        XCTAssertEqual(b.neededMonthlyCents, 242_500)
        XCTAssertGreaterThan(b.neededMonthlyCents, b.monthlyIncomeCents)
        XCTAssertEqual(b.shortfallMonthlyCents, 142_500)
        XCTAssertEqual(b.keptBackWeeklyCents, 0)
    }

    /// Build 164 (owner, Dec 14, 2026): short editor popups
    /// size to content; list editors scroll in detents.
    func testEditorSizingSeam() {
        for editor in [CalculatorEditor.charity, .household, .style, .extraSpending, .savings] {
            XCTAssertTrue(editor.sizesToContent, "\(editor) should size to content")
        }
        for editor in [CalculatorEditor.income, .expenses] {
            XCTAssertFalse(editor.sizesToContent, "\(editor) is a list editor")
        }
    }

    /// B5 (audit, Dec 14, 2026): side by side keyed on the
    /// ACTUAL content width only (>= 560) — no screen or
    /// regular-size-class override, so a narrow split view /
    /// sheet stacks even on a wide screen.
    func testTwinCardsLayoutSeam() {
        XCTAssertTrue(CalculatorTwinCardsLayout.usesSideBySide(contentWidth: 820))
        XCTAssertTrue(CalculatorTwinCardsLayout.usesSideBySide(contentWidth: 560))
        XCTAssertFalse(CalculatorTwinCardsLayout.usesSideBySide(contentWidth: 559))
        XCTAssertFalse(CalculatorTwinCardsLayout.usesSideBySide(contentWidth: 393))
        XCTAssertFalse(CalculatorTwinCardsLayout.usesSideBySide(contentWidth: 0))
    }

    /// B1 (audit, Dec 14, 2026): the breakdown face label is
    /// the charity name only — no "(10%)"; the percent lives
    /// in the tap explanation.
    func testCharityBreakdownLabelIsNameOnlyPercentInExplanation() {
        let detail = ownersBreakdown().charityBreakdownDetail(name: "Tzedaka")
        XCTAssertEqual(detail.label, "Tzedaka")
        XCTAssertTrue(detail.explanation.contains("10%"), detail.explanation)
        XCTAssertEqual(detail.weeklyCents, -18_000)
        XCTAssertEqual(detail.monthlyCents, -78_000)
        // No income: still the name only, no percent anywhere.
        let noIncome = CalculatorBreakdown.make(
            monthlyIncomeCents: 0, charityCents: 0,
            monthlyChargesCents: 0, holdbackPercent: 0,
            setAsideWeeklyCents: 0, savingsPlanWeeklyCents: 0,
            householdSize: 1
        ).charityBreakdownDetail(name: "Tzedaka")
        XCTAssertEqual(noIncome.label, "Tzedaka")
        XCTAssertFalse(noIncome.explanation.contains("%"), noIncome.explanation)
    }

    /// Build 164: breakdown face weekly only, monthly in
    /// the tap popup — conversions pinned to owner figures.
    func testBreakdownWeeklyMonthlyConversions() {
        let b = ownersBreakdown()
        XCTAssertEqual(b.incomeWeeklyCents, 180_000)
        XCTAssertEqual(b.charityWeeklyCents, 18_000)
        XCTAssertEqual(b.chargesWeeklyCents, 84_437)
        XCTAssertEqual(b.leftoverWeeklyCents, 77_563)
        XCTAssertEqual(CalculatorBreakdown.monthlyFromWeekly(b.suggestedWeeklyCents), 275_968)
        XCTAssertEqual(CalculatorBreakdown.weeklyFromMonthly(336_105), 77_563)
        XCTAssertEqual(CalculatorBreakdown.monthlyFromWeekly(7_500), 32_500)
    }

    /// Removing Tzedaka must not raise Needed (owner, Jan 1,
    /// 2027): it moves to spending (and a little more is
    /// kept back), so Needed holds or falls.
    func testRemovingCharityDoesNotRaiseNeeded() {
        let with = ownersBreakdown()
        let without = CalculatorBreakdown.make(
            monthlyIncomeCents: 780_000, charityCents: 0,
            monthlyChargesCents: 365_895, holdbackPercent: 5,
            setAsideWeeklyCents: 7_500, savingsPlanWeeklyCents: 10_000,
            householdSize: 3)
        XCTAssertLessThanOrEqual(without.neededMonthlyCents, with.neededMonthlyCents)
        XCTAssertGreaterThan(without.suggestedWeeklyCents, with.suggestedWeeklyCents)
    }

    /// Holding back more lowers spending AND Needed (owner,
    /// Jan 1, 2027 — "the holdback isn't needed on your
    /// account"): Regular 5% → Custom 20% on his figures.
    func testMoreHoldbackLowersSpendingAndNeeded() {
        let regular = ownersBreakdown()
        let custom = CalculatorBreakdown.make(
            monthlyIncomeCents: 780_000, charityCents: 78_000,
            monthlyChargesCents: 365_895, holdbackPercent: 20,
            setAsideWeeklyCents: 7_500, savingsPlanWeeklyCents: 10_000,
            householdSize: 3)
        XCTAssertEqual(custom.keptBackWeeklyCents, 15_513)
        XCTAssertEqual(custom.suggestedWeeklyCents, 52_050)
        XCTAssertEqual(custom.neededMonthlyCents, 712_778)
        XCTAssertLessThan(custom.suggestedWeeklyCents, regular.suggestedWeeklyCents)
        XCTAssertLessThan(custom.neededMonthlyCents, regular.neededMonthlyCents)
        XCTAssertEqual(custom.shortfallMonthlyCents, 0)
    }

    /// Extra counted once (owner voice, Jan 1, 2027):
    /// raising the set-aside moves money from regular
    /// spending into the Extra portion — total spending
    /// and Needed do not move.
    func testExtraSetAsideIsPortionNotOnTop() {
        let base = ownersBreakdown()
        let moreExtra = CalculatorBreakdown.make(
            monthlyIncomeCents: 780_000, charityCents: 78_000,
            monthlyChargesCents: 365_895, holdbackPercent: 5,
            setAsideWeeklyCents: 10_000, savingsPlanWeeklyCents: 10_000,
            householdSize: 3)
        XCTAssertEqual(moreExtra.suggestedWeeklyCents, base.suggestedWeeklyCents)
        XCTAssertEqual(moreExtra.extraPortionWeeklyCents, 10_000)
        XCTAssertEqual(moreExtra.regularWeeklyCents, base.regularWeeklyCents - 2_500)
        XCTAssertEqual(moreExtra.neededMonthlyCents, base.neededMonthlyCents)
    }
}
