import XCTest
@testable import OnBudget
import OnBudgetKit

/// The bank total (owner, Dec 9, 2026): spending + recurring
/// expenses — one number that says how much needs to be in the
/// bank account at the beginning or end of each month. The
/// suggested weekly allowance is computed AFTER recurring
/// expenses come off, so allowance + expenses = the total
/// monthly outflow. These tests pin that total with the owner's
/// live figures from his Dec 9 screenshot.
final class CalculatorBankTotalTests: XCTestCase {
    private func expense(name: String, amount: Int, frequency: ExpenseFrequency) -> RecurringExpense {
        RecurringExpense(id: UUID(), householdId: UUID(), transactionId: nil,
                         name: name, amountCents: amount, frequency: frequency)
    }

    // MARK: - Owner's live figures (Dec 9, 2026 screenshot)

    /// The owner's expense rows sum to the Monthly Total the
    /// Calculator shows ($3,658.95), via the real
    /// RecurringExpense.monthlyCents — the figure the bank total
    /// builds on.
    func testOwnersExpenseRowsSumToMonthlyTotal() {
        let rows = [
            expense(name: "ERIE INSURANCE", amount: 198600, frequency: .yearly),
            expense(name: "MORTGAGE", amount: 300000, frequency: .monthly),
            expense(name: "BGE", amount: 29200, frequency: .monthly),
            expense(name: "TRANSFER", amount: 16000, frequency: .monthly),
            expense(name: "T-MOBILE", amount: 1760, frequency: .monthly),
            expense(name: "XFINITY", amount: 1495, frequency: .monthly),
            expense(name: "TELLO COM", amount: 890, frequency: .monthly),
        ]
        XCTAssertEqual(rows.reduce(0) { $0 + $1.monthlyCents }, 365895)
    }

    /// The monthly allowance equivalent is the weekly suggestion
    /// × 52 ÷ 12: $561.85/wk reads $2,434.68/mo.
    func testMonthlyEquivalentDerivation() {
        XCTAssertEqual(Int((Double(56185) * 52.0 / 12.0).rounded()), 243468)
    }

    /// Monthly bank total: spending + recurring expenses.
    /// $2,434.68 + $3,658.95 = $6,093.63 a month.
    func testBankTotalMonthlyOwnersFigures() {
        XCTAssertEqual(
            CalculatorBankTotal.monthlyCents(monthlyAllowanceCents: 243468, monthlyExpensesCents: 365895),
            609363
        )
    }

    /// Weekly bank total: the weekly allowance + the weekly
    /// equivalent of the monthly expenses ($3,658.95 × 12 ÷ 52
    /// = $844.37/wk). $561.85 + $844.37 = $1,406.22 a week.
    func testBankTotalWeeklyOwnersFigures() {
        XCTAssertEqual(
            CalculatorBankTotal.weeklyCents(weeklyAllowanceCents: 56185, monthlyExpensesCents: 365895),
            140622
        )
    }

    // MARK: - Edges

    /// No allowance left: the bank still needs the expenses.
    /// (The view clamps a non-positive suggestion to $0 before
    /// calling in, so the total never drops below the expenses.)
    func testZeroAllowanceLeavesOnlyExpenses() {
        XCTAssertEqual(
            CalculatorBankTotal.monthlyCents(monthlyAllowanceCents: 0, monthlyExpensesCents: 365895),
            365895
        )
        XCTAssertEqual(
            CalculatorBankTotal.weeklyCents(weeklyAllowanceCents: 0, monthlyExpensesCents: 365895),
            84437
        )
    }

    /// No recurring expenses: the bank total is just the
    /// allowance.
    func testZeroExpensesLeavesOnlyAllowance() {
        XCTAssertEqual(
            CalculatorBankTotal.monthlyCents(monthlyAllowanceCents: 243468, monthlyExpensesCents: 0),
            243468
        )
        XCTAssertEqual(
            CalculatorBankTotal.weeklyCents(weeklyAllowanceCents: 56185, monthlyExpensesCents: 0),
            56185
        )
    }

    /// The weekly-expenses rounding: monthly × 12 ÷ 52 rounds
    /// to the nearest cent (a $160/mo charge reads $36.92/wk,
    /// not $36.95 — the 4.33 divisor, owner Nov 26, 2026).
    func testWeeklyExpensesRounding() {
        XCTAssertEqual(
            CalculatorBankTotal.weeklyCents(weeklyAllowanceCents: 0, monthlyExpensesCents: 16000),
            3692
        )
    }
}
