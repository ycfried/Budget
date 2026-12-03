import XCTest
@testable import OnBudgetKit

/// Owner, Dec 2, 2026 — two Calculator fixes:
/// (1) Recurring Expenses grouped by frequency, longest first;
/// (2) first-keystroke wipe on $ fields.
/// The live case for (1): BGE $292/mo, ERIE INSURANCE $1,986/yr,
/// MORTGAGE $3,000/mo, T-Mobile $17.60/mo, TIDEWATER $160/mo — the
/// yearly row sat in the middle of the monthlies. For (2): typing
/// 292 into the BGE amount field left "$0.00292".
final class CalculatorFixesTests: XCTestCase {
    private func expense(name: String, amount: Int, frequency: ExpenseFrequency) -> RecurringExpense {
        RecurringExpense(id: UUID(), householdId: UUID(), transactionId: nil,
                         name: name, amountCents: amount, frequency: frequency)
    }

    // MARK: - Item 1: expenses grouped by frequency

    func testExpensesGroupedYearlyFirstThenMonthlyAmountDescending() {
        let rows = [
            expense(name: "BGE", amount: 29200, frequency: .monthly),
            expense(name: "ERIE INSURANCE", amount: 198600, frequency: .yearly),
            expense(name: "MORTGAGE", amount: 300000, frequency: .monthly),
            expense(name: "T-Mobile", amount: 1760, frequency: .monthly),
            expense(name: "TIDEWATER PROPERTY MANAGEMENT", amount: 16000, frequency: .monthly),
        ]
        let groups = ExpenseFrequency.grouped(rows)
        XCTAssertEqual(groups.map(\.frequency), [.yearly, .monthly])
        XCTAssertEqual(groups[0].expenses.map(\.name), ["ERIE INSURANCE"])
        // Owner, Dec 2, 2026 — FIX 6: amount high-to-low inside
        // each group (was alphabetical).
        XCTAssertEqual(groups[1].expenses.map(\.name),
                       ["MORTGAGE", "BGE", "TIDEWATER PROPERTY MANAGEMENT", "T-Mobile"])
        // The sort is order-only: the monthly total is unchanged.
        XCTAssertEqual(rows.reduce(0) { $0 + $1.monthlyCents }, 363510)
        XCTAssertEqual(groups.flatMap(\.expenses).reduce(0) { $0 + $1.monthlyCents }, 363510)
    }

    func testExpensesGroupedSameAmountFallsBackToName() {
        // The tiebreak: equal amounts in a group stay alphabetical,
        // so the order is deterministic.
        let rows = [
            expense(name: "BETA", amount: 10000, frequency: .monthly),
            expense(name: "ALPHA", amount: 10000, frequency: .monthly),
            expense(name: "GAMMA", amount: 20000, frequency: .monthly),
        ]
        let groups = ExpenseFrequency.grouped(rows)
        XCTAssertEqual(groups.map(\.frequency), [.monthly])
        XCTAssertEqual(groups[0].expenses.map(\.name), ["GAMMA", "ALPHA", "BETA"])
    }

    func testExpensesGroupedAllFrequenciesInOrder() {
        let rows = [
            expense(name: "ONCE", amount: 5000, frequency: .oneTime),
            expense(name: "WEEKLY", amount: 1000, frequency: .weekly),
            expense(name: "QUARTER", amount: 30000, frequency: .quarterly),
            expense(name: "MONTH", amount: 10000, frequency: .monthly),
            expense(name: "YEAR", amount: 120000, frequency: .yearly),
        ]
        let groups = ExpenseFrequency.grouped(rows)
        XCTAssertEqual(groups.map(\.frequency), [.yearly, .monthly, .quarterly, .weekly, .oneTime])
        XCTAssertEqual(groups.map { $0.expenses.map(\.name) },
                       [["YEAR"], ["MONTH"], ["QUARTER"], ["WEEKLY"], ["ONCE"]])
    }

    func testExpensesGroupedSkipsEmptyFrequencies() {
        XCTAssertTrue(ExpenseFrequency.grouped([]).isEmpty)
        let groups = ExpenseFrequency.grouped([expense(name: "SOLO", amount: 100, frequency: .quarterly)])
        XCTAssertEqual(groups.map(\.frequency), [.quarterly])
        XCTAssertEqual(groups[0].expenses.map(\.name), ["SOLO"])
    }

    // MARK: - Audit follow-up, Dec 2, 2026: grouped order is
    // derived, never hardcoded — a frequency added to the enum
    // later must still appear instead of silently vanishing.

    func testGroupedOrderCoversEveryCase() {
        // Every case in the enum is in the render order, exactly
        // once — no case can vanish from grouped lists.
        XCTAssertEqual(Set(ExpenseFrequency.groupedOrder), Set(ExpenseFrequency.allCases))
        XCTAssertEqual(ExpenseFrequency.groupedOrder.count, ExpenseFrequency.allCases.count)
    }

    func testGroupedOrderKeepsCanonicalOrderFirst() {
        // The owner's order is unchanged for the known cases.
        XCTAssertEqual(
            ExpenseFrequency.groupedOrder,
            [.yearly, .monthly, .quarterly, .weekly, .oneTime]
        )
    }

    func testOrderedFrequenciesAppendsUnlistedCases() {
        // The append path, without adding a real frequency: a
        // case missing from the known order lands at the end, in
        // enum order, instead of vanishing.
        XCTAssertEqual(
            ExpenseFrequency.orderedFrequencies(
                known: [.yearly, .monthly],
                all: [.weekly, .monthly, .yearly, .quarterly, .oneTime]
            ),
            [.yearly, .monthly, .weekly, .quarterly, .oneTime]
        )
        XCTAssertEqual(
            ExpenseFrequency.orderedFrequencies(known: [], all: [.oneTime, .yearly]),
            [.oneTime, .yearly]
        )
    }

    // MARK: - Item 2: first-keystroke wipe

    func testWipeReplacesPrefilledAmountOnFirstDigit() {
        // The BGE case: field shows "292.00", the user types "2".
        XCTAssertEqual(FirstKeystrokeWipe.typedPortion(previous: "292.00", current: "292.002"), "2")
        // The exact screenshot: field shows "0.00", the user types "2".
        XCTAssertEqual(FirstKeystrokeWipe.typedPortion(previous: "0.00", current: "0.002"), "2")
        // A digit typed mid-text also replaces.
        XCTAssertEqual(FirstKeystrokeWipe.typedPortion(previous: "292.00", current: "2952.00"), "5")
        // A paste replaces too.
        XCTAssertEqual(FirstKeystrokeWipe.typedPortion(previous: "292.00", current: "292.00500"), "500")
    }

    func testWipeLeavesDeletionAndReplacementAlone() {
        // Backspace: a deletion is an edit, not a fresh number.
        XCTAssertNil(FirstKeystrokeWipe.typedPortion(previous: "292.00", current: "292.0"))
        // Select-all retype is already the replacement.
        XCTAssertNil(FirstKeystrokeWipe.typedPortion(previous: "292.00", current: "5"))
        // A programmatic replacement (old text not a subsequence).
        XCTAssertNil(FirstKeystrokeWipe.typedPortion(previous: "292.00", current: "300.00"))
        // Same-length edit (one digit swapped).
        XCTAssertNil(FirstKeystrokeWipe.typedPortion(previous: "292.00", current: "392.00"))
    }

    func testWipeStateMachineFullKeystrokeSequence() {
        // Typing 292 into a field pre-filled with "292.00": the
        // first digit wipes, the rest append normally.
        var state = AmountFieldWipeState()
        state.focusGained(currentText: "292.00")
        XCTAssertEqual(state.textChanged(to: "292.002"), "2")
        XCTAssertNil(state.textChanged(to: "29"))
        XCTAssertNil(state.textChanged(to: "292"))
        // Leaving and coming back does NOT re-arm: the user already
        // typed into this field, so typing appends from here on.
        state.focusGained(currentText: "292")
        XCTAssertNil(state.textChanged(to: "2920"))
        XCTAssertEqual(MoneyFormat.parseDollarsStrict("292"), 29200)
    }

    func testWipeStateMachineTapInAndOutWithoutTypingRearms() {
        // Tapping in and out without typing leaves the field
        // unedited, so the wipe still fires on the next visit.
        var state = AmountFieldWipeState()
        state.focusGained(currentText: "292.00")
        state.focusGained(currentText: "292.00")
        XCTAssertEqual(state.textChanged(to: "292.005"), "5")
    }

    func testWipeStateMachineBackspaceFirstDisarms() {
        // Deleting first means the user is editing, not replacing.
        var state = AmountFieldWipeState()
        state.focusGained(currentText: "292.00")
        XCTAssertNil(state.textChanged(to: "292.0"))
        XCTAssertNil(state.textChanged(to: "292.05"))
    }
}
