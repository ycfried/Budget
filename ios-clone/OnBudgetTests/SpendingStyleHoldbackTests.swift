import XCTest
@testable import OnBudget

/// The Spending Style holdback (owner, Dec 9, 2026 — "It should
/// reflect what kind of spender you are"): the Calculator's old
/// "Lifestyle" section renamed, and the stops relabelled so the
/// word and the % agree — "Min. 10%" / "Max. 0%" pointed in
/// opposite directions (Min. was the biggest holdback, Max. none
/// at all). These tests pin the new labels, the dollar effect
/// ("Keeps back $X/week"), and that the stored raw values still
/// load — the math itself is unchanged.
final class SpendingStyleHoldbackTests: XCTestCase {
    // MARK: - Labels read as keep-back, never inverted

    /// Every preset stop states its keep-back % in its label,
    /// and no label carries the old inverted Min./Max. wording.
    func testStopLabelsStateTheKeepBack() {
        XCTAssertEqual(LifestyleHoldback.minimalist.displayName, "Careful — keeps 10% back")
        XCTAssertEqual(LifestyleHoldback.regular.displayName, "Regular — keeps 5% back")
        XCTAssertEqual(LifestyleHoldback.loose.displayName, "Big spender — keeps 0% back")
        XCTAssertEqual(LifestyleHoldback.custom.displayName, "Custom")
        for stop in LifestyleHoldback.allCases {
            XCTAssertFalse(stop.displayName.contains("Min."), "\(stop) still says Min.")
            XCTAssertFalse(stop.displayName.contains("Max."), "\(stop) still says Max.")
        }
    }

    /// Each preset's label carries the % its case actually holds
    /// back — the word and the number point the same way.
    func testLabelPercentMatchesCasePercent() {
        XCTAssertTrue(LifestyleHoldback.minimalist.displayName.contains("10%"))
        XCTAssertTrue(LifestyleHoldback.regular.displayName.contains("5%"))
        XCTAssertTrue(LifestyleHoldback.loose.displayName.contains("0%"))
        XCTAssertEqual(LifestyleHoldback.minimalist.percent, 10)
        XCTAssertEqual(LifestyleHoldback.regular.percent, 5)
        XCTAssertEqual(LifestyleHoldback.loose.percent, 0)
    }

    // MARK: - Dollar effect: kept-back = weekly before × holdback%

    /// Careful (10%) on a $600/week amount before holdback keeps
    /// back $60.00/week.
    func testKeptBackAtTenPercent() {
        XCTAssertEqual(
            LifestyleHoldback.weeklyKeptBackCents(weeklyBeforeHoldbackCents: 60000, holdbackPercent: 10),
            6000
        )
    }

    /// Regular (5%) on a $600/week amount before holdback keeps
    /// back $30.00/week.
    func testKeptBackAtFivePercent() {
        XCTAssertEqual(
            LifestyleHoldback.weeklyKeptBackCents(weeklyBeforeHoldbackCents: 60000, holdbackPercent: 5),
            3000
        )
    }

    /// Big spender (0%) keeps back nothing, whatever the amount.
    func testKeptBackAtZeroPercent() {
        XCTAssertEqual(
            LifestyleHoldback.weeklyKeptBackCents(weeklyBeforeHoldbackCents: 60000, holdbackPercent: 0),
            0
        )
        XCTAssertEqual(
            LifestyleHoldback.weeklyKeptBackCents(weeklyBeforeHoldbackCents: 12345, holdbackPercent: 0),
            0
        )
    }

    /// A custom % works the same way: 7.5% of $600/week keeps
    /// back $45.00/week.
    func testKeptBackAtCustomPercent() {
        XCTAssertEqual(
            LifestyleHoldback.weeklyKeptBackCents(weeklyBeforeHoldbackCents: 60000, holdbackPercent: 7.5),
            4500
        )
    }

    /// Rounding matches the suggestion's rounding, so kept-back +
    /// suggestion = the amount before holdback, exactly: 5% of
    /// $591.45/week keeps back $29.57 (not $29.58 — the same
    /// nearest-cent rounding the suggestion uses).
    func testKeptBackRoundingMatchesSuggestion() {
        XCTAssertEqual(
            LifestyleHoldback.weeklyKeptBackCents(weeklyBeforeHoldbackCents: 59145, holdbackPercent: 5),
            2957
        )
    }

    /// Nothing before holdback means nothing kept back.
    func testKeptBackAtZeroAmount() {
        XCTAssertEqual(
            LifestyleHoldback.weeklyKeptBackCents(weeklyBeforeHoldbackCents: 0, holdbackPercent: 10),
            0
        )
    }

    // MARK: - Stored preferences still load

    /// The raw values are unchanged, so a preference saved under
    /// the old "Lifestyle" name still loads — and now reads as
    /// the spender type.
    func testSavedRawValuesStillLoad() {
        XCTAssertEqual(LifestyleHoldback(rawValue: "minimalist"), .minimalist)
        XCTAssertEqual(LifestyleHoldback(rawValue: "regular"), .regular)
        XCTAssertEqual(LifestyleHoldback(rawValue: "loose"), .loose)
        XCTAssertEqual(LifestyleHoldback(rawValue: "custom"), .custom)
        XCTAssertNil(LifestyleHoldback(rawValue: "min"))
        XCTAssertNil(LifestyleHoldback(rawValue: "max"))
    }
}
