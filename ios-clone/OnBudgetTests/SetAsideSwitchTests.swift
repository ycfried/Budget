import XCTest
@testable import OnBudget

/// The set-aside takes-effect line (owner, Dec 3, 2026 — "Should
/// be indicated when setting it"): a change takes effect from NEXT
/// week, so the line names what this week keeps. The Funds page's
/// set-aside editor, the Calculator's set-aside section, and the
/// Extra Spending fund card's set-aside section (owner, Dec 9,
/// 2026 — "where is the switch?") render the SAME line from the
/// shared `SetAsideTakesEffectLine` helper — these tests pin it
/// with the owner's live figures ($75.00, Extra Spending), so the
/// three can never disagree again.
///
/// What this pins, in the owner's words: turning the switch OFF
/// pauses the automatic amount but the amount stays saved — the
/// off line still names the $75.00, it never reads as zeroed — and
/// a flip takes effect next week, never mid-week.
final class SetAsideSwitchTests: XCTestCase {

    private let fund = "Extra Spending"
    private let saved = 7500

    // MARK: - No change, no line

    func testNoChangeShowsNoLine() {
        XCTAssertNil(SetAsideTakesEffectLine.line(
            pendingCents: 7500, pendingOn: true, savedCents: saved, savedOn: true, fundName: fund
        ))
    }

    func testOffWithNoChangeShowsNoLine() {
        XCTAssertNil(SetAsideTakesEffectLine.line(
            pendingCents: 7500, pendingOn: false, savedCents: saved, savedOn: false, fundName: fund
        ))
    }

    func testSavedUnknownShowsNoLine() {
        XCTAssertNil(SetAsideTakesEffectLine.line(
            pendingCents: 7500, pendingOn: false, savedCents: nil, savedOn: true, fundName: fund
        ))
    }

    // MARK: - The switch flip

    /// Turning OFF while on: this week's $75.00 still goes to the
    /// fund — the amount is paused, not wiped. The line names the
    /// amount, so the switch can never silently read as zeroing it.
    func testTurningOffKeepsThisWeeksAmount() {
        XCTAssertEqual(
            SetAsideTakesEffectLine.line(
                pendingCents: 7500, pendingOn: false, savedCents: saved, savedOn: true, fundName: fund
            ),
            "Takes effect next week — this week's $75.00 still goes to Extra Spending."
        )
    }

    /// Turning ON while off: this week nothing is set aside
    /// automatically — the switch only bites from next week.
    func testTurningOnLeavesThisWeekAlone() {
        XCTAssertEqual(
            SetAsideTakesEffectLine.line(
                pendingCents: 7500, pendingOn: true, savedCents: saved, savedOn: false, fundName: fund
            ),
            "Takes effect next week — this week nothing is set aside automatically."
        )
    }

    /// Turning ON while off with a new amount typed as well: the
    /// week still gets nothing automatically — the on-branch wins
    /// over the amount change.
    func testTurningOnWithNewAmountStillLeavesThisWeekAlone() {
        XCTAssertEqual(
            SetAsideTakesEffectLine.line(
                pendingCents: 5000, pendingOn: true, savedCents: saved, savedOn: false, fundName: fund
            ),
            "Takes effect next week — this week nothing is set aside automatically."
        )
    }

    /// Off while already off, amount changed: the week stays off —
    /// and the saved amount is still there to come back to.
    func testOffStaysOffWhenAmountChanges() {
        XCTAssertEqual(
            SetAsideTakesEffectLine.line(
                pendingCents: 5000, pendingOn: false, savedCents: saved, savedOn: false, fundName: fund
            ),
            "Saved — this week stays off."
        )
    }

    // MARK: - Amount-only change

    /// Amount changed, switch untouched: this week's amount stays
    /// what it was — the new amount bites from next week.
    func testAmountOnlyChangeKeepsThisWeeksAmount() {
        XCTAssertEqual(
            SetAsideTakesEffectLine.line(
                pendingCents: 5000, pendingOn: true, savedCents: saved, savedOn: true, fundName: fund
            ),
            "Takes effect next week — this week's amount stays $75.00."
        )
    }

    // MARK: - Empty field

    /// Empty field (nil pending amount) with a mode flip: the flip
    /// alone is a change, so the line still shows — an empty field
    /// can never swallow a switch flip.
    func testEmptyFieldWithModeFlipStillShowsLine() {
        XCTAssertEqual(
            SetAsideTakesEffectLine.line(
                pendingCents: nil, pendingOn: false, savedCents: saved, savedOn: true, fundName: fund
            ),
            "Takes effect next week — this week's $75.00 still goes to Extra Spending."
        )
    }
}
