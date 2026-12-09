import XCTest
@testable import OnBudget

/// The compact Calculator bar (owner, Dec 9, 2026): the top
/// section condensed to one bar — two headline figures on one
/// line, and the supporting calculations as a single compact
/// line. These tests pin that calculation line with the owner's
/// live figures from his Dec 9 screenshot: every figure from
/// the old ~7-line section is present, abbreviated but exact,
/// and the line is a single line (no newline).
final class CalculatorCompactBarTests: XCTestCase {

    // MARK: - Owner's live figures (Dec 9, 2026 screenshot)

    /// The owner's figures read as one compact line:
    /// per-person ≈$187.28 each/wk, the bank composition
    /// $2,434.68 + $3,658.95, and the bank per-week ≈$1,406.22/wk.
    func testCalcLineOwnersFigures() {
        XCTAssertEqual(
            CalculatorCompactBar.calcLine(
                perPersonCents: 18728,
                monthlyEquivalentCents: 243468,
                monthlyChargesCents: 365895,
                bankWeeklyCents: 140622
            ),
            "≈$187.28 each/wk · $2,434.68 + $3,658.95 · ≈$1,406.22/wk"
        )
    }

    /// The line is a single line — no newline, so it can sit
    /// on one line in the bar without wrapping.
    func testCalcLineIsSingleLine() {
        let line = CalculatorCompactBar.calcLine(
            perPersonCents: 18728,
            monthlyEquivalentCents: 243468,
            monthlyChargesCents: 365895,
            bankWeeklyCents: 140622
        )
        XCTAssertFalse(line.contains("\n"))
    }

    /// A $0 suggestion clamps the per-person figure to $0 (never
    /// negative); the composition and bank per-week still show.
    func testCalcLineZeroSuggestion() {
        XCTAssertEqual(
            CalculatorCompactBar.calcLine(
                perPersonCents: 0,
                monthlyEquivalentCents: 0,
                monthlyChargesCents: 365895,
                bankWeeklyCents: 84437
            ),
            "≈$0.00 each/wk · $0.00 + $3,658.95 · ≈$844.37/wk"
        )
    }

    /// A negative per-person input (defensive) clamps to $0.
    func testCalcLineNegativePerPersonClampsToZero() {
        let line = CalculatorCompactBar.calcLine(
            perPersonCents: -500,
            monthlyEquivalentCents: 243468,
            monthlyChargesCents: 365895,
            bankWeeklyCents: 140622
        )
        XCTAssertTrue(line.hasPrefix("≈$0.00 each/wk"))
    }
}
