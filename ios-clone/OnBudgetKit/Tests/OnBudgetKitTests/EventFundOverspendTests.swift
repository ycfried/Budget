import XCTest
@testable import OnBudgetKit

/// Event fund overspend (owner, Dec 9, 2026 — the Chanuka card
/// hid a $104.08 overspend: $500 cap, $604.08 spent, card read
/// "$0.00 left"). The overspend must be stated, never clamped
/// away — on the card face and in a Home banner — and the banner
/// is driven from the fund state, not a one-time event.
final class EventFundOverspendTests: XCTestCase {
    private let fundId = UUID()
    private let householdId = UUID()

    private func fund(
        name: String = "Chanuka",
        amountCents: Int = 50000,
        durationType: String = "days",
        durationDays: Int? = 14,
        startsOn: String = "2026-11-29",
        endsOn: String? = "2026-12-13",
        status: String = "active"
    ) -> EventFund {
        EventFund(id: fundId, householdId: householdId, name: name,
                  amountCents: amountCents, durationType: durationType, durationDays: durationDays,
                  startsOn: startsOn, endsOn: endsOn, status: status)
    }

    // MARK: - EventFund.overspendCents / isOverCap

    func testOverspendIsZeroUnderCap() {
        XCTAssertEqual(fund().overspendCents(spent: 37500), 0)
        XCTAssertFalse(fund().isOverCap(spent: 37500))
    }

    func testOverspendIsZeroExactlyAtCap() {
        XCTAssertEqual(fund().overspendCents(spent: 50000), 0)
        XCTAssertFalse(fund().isOverCap(spent: 50000))
    }

    func testOverspendIsSpentMinusCapWhenOver() {
        // The owner's live figures: $500 cap, $604.08 spent.
        XCTAssertEqual(fund().overspendCents(spent: 60408), 10408)
        XCTAssertTrue(fund().isOverCap(spent: 60408))
    }

    // MARK: - EventFund.cardHeadline

    func testCardHeadlineUnderCapShowsLeft() {
        let headline = fund().cardHeadline(spent: 37500)
        XCTAssertEqual(headline.amountText, "$125.00")
        XCTAssertEqual(headline.suffix, "left of $500.00")
        XCTAssertFalse(headline.isOver)
    }

    func testCardHeadlineExactlyAtCapShowsZeroLeftNotOver() {
        let headline = fund().cardHeadline(spent: 50000)
        XCTAssertEqual(headline.amountText, "$0.00")
        XCTAssertEqual(headline.suffix, "left of $500.00")
        XCTAssertFalse(headline.isOver)
    }

    func testCardHeadlineOverCapStatesOverspend() {
        // The owner's live figures: $500 cap, $604.08 spent.
        // Owner, Dec 14, 2026: just the number in red with a
        // minus sign, not an "over by".
        let headline = fund().cardHeadline(spent: 60408)
        XCTAssertEqual(headline.amountText, "-$104.08")
        XCTAssertEqual(headline.suffix, "of $500.00")
        XCTAssertTrue(headline.isOver)
    }

    func testCardHeadlineOverCapNegativeFormatting() {
        // One cent over is already a negative number, and a
        // large overspend keeps thousands separators after the
        // minus sign — same MoneyFormat spelling as every other
        // negative amount in the app.
        XCTAssertEqual(fund().cardHeadline(spent: 50001).amountText, "-$0.01")
        XCTAssertEqual(fund().cardHeadline(spent: 50000 + 123456).amountText, "-$1,234.56")
    }

    // MARK: - Over-cap banner wording

    func testOverCapBannerTitleIsPlainNegativeAmount() {
        // Owner, Dec 14, 2026: no "over by" wording — just the
        // fund name and the negative amount in red.
        XCTAssertEqual(
            fund().overCapBannerTitle(spent: 60408),
            "Chanuka -$104.08")
    }

    func testOverCapBannerDetailShowsSpentCapAndDuration() {
        XCTAssertEqual(
            fund().overCapBannerDetail(spent: 60408),
            "Spent $604.08 of $500.00 cap · 14 days")
    }

    // MARK: - Banner window after the fund ends (owner, Dec 14, 2026)
    // The card leaves Home the day after the end date; the
    // popup may stay for a week. Chanuka ends Dec 13, 2026:
    // eligible through Dec 20 inclusive, gone Dec 21.

    func testBannerEligibleWhileActiveAndOnEndDate() {
        XCTAssertTrue(fund().isOverCapBannerEligible(asOf: "2026-12-10"))
        XCTAssertTrue(fund().isOverCapBannerEligible(asOf: "2026-12-13"))
    }

    func testBannerEligibleOneDayAfterEnd() {
        XCTAssertTrue(fund().isOverCapBannerEligible(asOf: "2026-12-14"))
    }

    func testBannerEligibleOnSeventhDayAfterEnd() {
        XCTAssertTrue(fund().isOverCapBannerEligible(asOf: "2026-12-20"))
    }

    func testBannerGoneOnEighthDayAfterEnd() {
        XCTAssertFalse(fund().isOverCapBannerEligible(asOf: "2026-12-21"))
        XCTAssertFalse(fund().isOverCapBannerEligible(asOf: "2027-01-13"))
    }

    func testDismissedBannerStaysHiddenInsideWindowUntilFurtherOver() {
        // Dismissal is respected inside the post-end window;
        // only going further over brings the popup back.
        XCTAssertTrue(fund().isOverCapBannerEligible(asOf: "2026-12-14"))
        XCTAssertFalse(EventFund.shouldShowOverCapBanner(overspendCents: 10408, dismissedOverspendCents: 10408))
        XCTAssertTrue(EventFund.shouldShowOverCapBanner(overspendCents: 12000, dismissedOverspendCents: 10408))
    }

    func testManuallyEndedFundWithNoPastEndDateGetsNoLingeringBanner() {
        // Ended by status, lifetime (no end date): no week to
        // count from, so no popup after the card leaves.
        let lifetime = fund(durationType: "lifetime", durationDays: nil, endsOn: nil, status: "ended")
        XCTAssertFalse(lifetime.isOverCapBannerEligible(asOf: "2026-12-14"))
        // Ended early, end date still in the future: same.
        let early = fund(status: "ended")
        XCTAssertFalse(early.isOverCapBannerEligible(asOf: "2026-12-10"))
    }

    func testSavingsFundNeverBannerEligible() {
        let savings = EventFund(id: fundId, householdId: householdId, name: "Savings",
                                amountCents: 50000, durationType: "lifetime",
                                startsOn: "2026-11-29", endsOn: "2026-12-13",
                                status: "active", kind: "savings")
        XCTAssertFalse(savings.isOverCapBannerEligible(asOf: "2026-12-13"))
        XCTAssertFalse(savings.isOverCapBannerEligible(asOf: "2026-12-14"))
    }

    // MARK: - EventFund.shouldShowOverCapBanner

    func testBannerShowsWhenOverAndNeverDismissed() {
        XCTAssertTrue(EventFund.shouldShowOverCapBanner(overspendCents: 10408, dismissedOverspendCents: nil))
    }

    func testBannerNeverShowsAtOrUnderCap() {
        XCTAssertFalse(EventFund.shouldShowOverCapBanner(overspendCents: 0, dismissedOverspendCents: nil))
        XCTAssertFalse(EventFund.shouldShowOverCapBanner(overspendCents: 0, dismissedOverspendCents: 10408))
    }

    func testBannerHiddenWhenDismissedAtTheSameOverage() {
        XCTAssertFalse(EventFund.shouldShowOverCapBanner(overspendCents: 10408, dismissedOverspendCents: 10408))
    }

    func testBannerReturnsWhenFundGoesFurtherOver() {
        XCTAssertTrue(EventFund.shouldShowOverCapBanner(overspendCents: 12000, dismissedOverspendCents: 10408))
    }

    func testBannerStaysHiddenWhenOverageIsBelowTheDismissedOne() {
        XCTAssertFalse(EventFund.shouldShowOverCapBanner(overspendCents: 5000, dismissedOverspendCents: 10408))
    }
}
