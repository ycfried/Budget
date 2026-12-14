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

    func testOverCapBannerTitleNamesFundAndOverage() {
        XCTAssertEqual(
            fund().overCapBannerTitle(spent: 60408),
            "Chanuka is $104.08 over its $500.00 cap")
    }

    func testOverCapBannerDetailShowsSpentAndDuration() {
        XCTAssertEqual(
            fund().overCapBannerDetail(spent: 60408),
            "Spent $604.08 · 14 days")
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
