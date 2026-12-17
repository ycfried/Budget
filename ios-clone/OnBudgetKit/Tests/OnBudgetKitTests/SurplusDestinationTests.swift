// OnBudgetKitTests — SurplusDestinationTests.swift
//
// Surplus destination (owner, Dec 9, 2026): the user can choose
// where a week-close surplus remainder goes when it releases, but
// the automatic/default destination is to pay down debt — and it
// can never happen silently: Home shows one banner per released
// week naming the amount and where it went. The close-time
// surplus-to-debt step is unchanged; the setting governs only
// where the REMAINDER goes. Tzedaka has no server money row, so
// the app credits Tzedaka Available from the surplus notices.

import Foundation
import XCTest
@testable import OnBudgetKit

final class SurplusDestinationTests: XCTestCase {
    private func notice(
        surplus: Int = 1581,
        amount: Int = 1581,
        shortfall: Int = 0,
        destination: SurplusDestination = .extraSpending,
        fundId: UUID? = nil,
        destinationName: String = "Extra Spending",
        fellBack: Bool = false,
        fallbackReason: String? = nil,
        dismissedAt: String? = nil,
        weekStart: String = "2026-11-22"
    ) -> SurplusNotice {
        SurplusNotice(
            id: UUID(), householdId: UUID(), weekStart: weekStart,
            surplusCents: surplus, amountCents: amount, shortfallCents: shortfall,
            destination: destination, destinationFundId: fundId,
            destinationName: destinationName, fellBack: fellBack,
            fallbackReason: fallbackReason, dismissedAt: dismissedAt,
            createdAt: "2026-12-06T00:00:00Z")
    }

    // MARK: - Destination raw values and labels

    func testDestinationRawValuesMatchServer() {
        // The server CHECK is debt/extra_spending/tzedaka/
        // event_fund — the raw values must match exactly.
        XCTAssertEqual(SurplusDestination.debt.rawValue, "debt")
        XCTAssertEqual(SurplusDestination.extraSpending.rawValue, "extra_spending")
        XCTAssertEqual(SurplusDestination.tzedaka.rawValue, "tzedaka")
        XCTAssertEqual(SurplusDestination.eventFund.rawValue, "event_fund")
    }

    func testDestinationLabels() {
        XCTAssertEqual(SurplusDestination.debt.label, "Overspent (Past)")
        XCTAssertEqual(SurplusDestination.extraSpending.label, "Extra Spending")
        XCTAssertEqual(SurplusDestination.tzedaka.label, "Tzedaka")
        XCTAssertEqual(SurplusDestination.eventFund.label, "Event Fund")
    }

    func testEffectNotesNameTheMoneyEffect() {
        // Every destination names what happens to the money in
        // plain words — the picker shows this under the label.
        XCTAssertFalse(SurplusDestination.debt.effectNote.isEmpty)
        XCTAssertFalse(SurplusDestination.extraSpending.effectNote.isEmpty)
        XCTAssertFalse(SurplusDestination.tzedaka.effectNote.isEmpty)
        XCTAssertFalse(SurplusDestination.eventFund.effectNote.isEmpty)
    }

    // MARK: - Default is debt

    func testDefaultIsDebtWhenUnset() {
        // The server DEFAULTs the column to 'debt'; an unset (nil)
        // or unknown stored value reads as debt, never blank.
        XCTAssertEqual(SurplusDestination.fromServerValue(nil), .debt)
        XCTAssertEqual(SurplusDestination.fromServerValue("debt"), .debt)
        XCTAssertEqual(SurplusDestination.fromServerValue("extra_spending"), .extraSpending)
        XCTAssertEqual(SurplusDestination.fromServerValue("tzedaka"), .tzedaka)
        XCTAssertEqual(SurplusDestination.fromServerValue("event_fund"), .eventFund)
        XCTAssertEqual(SurplusDestination.fromServerValue("something_new"), .debt)
    }

    func testDisplayNameResolvesEventFundName() {
        let fundId = UUID()
        let funds = [
            EventFund(id: fundId, householdId: UUID(), name: "Chanuka",
                      amountCents: 50000, durationType: "dates",
                      startsOn: "2026-12-01", endsOn: "2026-12-31"),
        ]
        XCTAssertEqual(
            SurplusDestination.eventFund.displayName(fundId: fundId, eventFunds: funds),
            "Chanuka")
        XCTAssertEqual(
            SurplusDestination.debt.displayName(fundId: nil, eventFunds: funds),
            "Overspent (Past)")
        // A choice whose fund is gone falls back to the plain label.
        XCTAssertEqual(
            SurplusDestination.eventFund.displayName(fundId: UUID(), eventFunds: funds),
            "Event Fund")
        XCTAssertEqual(
            SurplusDestination.eventFund.displayName(fundId: nil, eventFunds: funds),
            "Event Fund")
    }

    // MARK: - Notice decoding

    func testNoticeDecodesFromPostgrestRowShape() throws {
        let json = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "household_id": "22222222-2222-2222-2222-222222222222",
          "week_start": "2026-11-22",
          "surplus_cents": 1581,
          "amount_cents": 1581,
          "shortfall_cents": 0,
          "destination": "extra_spending",
          "destination_fund_id": null,
          "destination_name": "Extra Spending",
          "fell_back": false,
          "fallback_reason": null,
          "dismissed_at": null,
          "created_at": "2026-12-06T00:00:00Z"
        }
        """
        let decoded = try JSONDecoder().decode(SurplusNotice.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.weekStart, "2026-11-22")
        XCTAssertEqual(decoded.surplusCents, 1581)
        XCTAssertEqual(decoded.amountCents, 1581)
        XCTAssertEqual(decoded.destination, .extraSpending)
        XCTAssertEqual(decoded.destinationName, "Extra Spending")
        XCTAssertFalse(decoded.fellBack)
        XCTAssertNil(decoded.fallbackReason)
        XCTAssertNil(decoded.dismissedAt)
    }

    // MARK: - Banner sentences

    func testBannerNamesAmountAndDestinationForEachDestination() {
        // The $15.81 from the week of Nov 22, 2026 — the surplus
        // that slid into Extra Spending on Dec 6, 2026 without
        // notice. Every destination names the amount and where
        // it went.
        XCTAssertEqual(
            notice(destination: .extraSpending, destinationName: "Extra Spending").bannerText,
            "Your $15.81 surplus from the week of Nov 22, 2026 went to Extra Spending.")
        XCTAssertEqual(
            notice(destination: .debt, destinationName: "Debt").bannerText,
            "Your $15.81 surplus from the week of Nov 22, 2026 went to Debt.")
        XCTAssertEqual(
            notice(destination: .tzedaka, destinationName: "Tzedaka").bannerText,
            "Your $15.81 surplus from the week of Nov 22, 2026 went to Tzedaka.")
        let fundId = UUID()
        XCTAssertEqual(
            notice(destination: .eventFund, fundId: fundId, destinationName: "Chanuka").bannerText,
            "Your $15.81 surplus from the week of Nov 22, 2026 went to Chanuka.")
    }

    func testBannerNoDebtFallbackLine() {
        // Chose debt, but there was no debt left to pay — the
        // remainder fell back to Extra Spending.
        let fallen = notice(
            destination: .extraSpending, destinationName: "Extra Spending",
            fellBack: true, fallbackReason: "no_debt")
        XCTAssertEqual(
            fallen.bannerText,
            "Your $15.81 surplus from the week of Nov 22, 2026 went to Extra Spending. There was no debt left to pay.")
    }

    func testBannerFundGoneFallbackLine() {
        // Chose an event fund, but that fund is gone — the
        // remainder fell back to Extra Spending instead.
        let fallen = notice(
            destination: .extraSpending, destinationName: "Extra Spending",
            fellBack: true, fallbackReason: "fund_gone")
        XCTAssertEqual(
            fallen.bannerText,
            "Your $15.81 surplus from the week of Nov 22, 2026 went to Extra Spending. That fund is gone, so it went to Extra Spending instead.")
    }

    func testBannerPartialFallbackNamesAmountThatArrived() {
        // Server (PR #169): `amount_cents` is what arrived at the
        // FINAL destination. When a debt payment fell back in part,
        // the debt-paid part is (surplus − shortfall) − amount — so
        // the banner must name the $10.00 that arrived at Extra
        // Spending, never the $15.81 total surplus, when fell_back
        // is true and the amount is smaller.
        let fallen = notice(
            surplus: 1581, amount: 1000, shortfall: 0,
            destination: .extraSpending, destinationName: "Extra Spending",
            fellBack: true, fallbackReason: "no_debt")
        XCTAssertEqual(
            fallen.bannerText,
            "Your $10.00 surplus from the week of Nov 22, 2026 went to Extra Spending. There was no debt left to pay.")
    }

    func testBannerAllShortfallLine() {
        // Nothing arrived at the destination — all of it covered
        // the Extra Spending shortfall. The sentence names the
        // TOTAL surplus, not the $0 that arrived.
        let covered = notice(surplus: 1581, amount: 0, shortfall: 1581)
        XCTAssertEqual(
            covered.bannerText,
            "Your $15.81 surplus from the week of Nov 22, 2026 covered the Extra Spending shortfall.")
    }

    // MARK: - Tzedaka credit

    func testTzedakaCreditSumsTzedakaNoticesIncludingDismissed() {
        // Dismissal only hides the banner — the credit must
        // survive it, so dismissed notices count too.
        let notices = [
            notice(amount: 2000, destination: .tzedaka, destinationName: "Tzedaka"),
            notice(amount: 1500, destination: .tzedaka, destinationName: "Tzedaka",
                   dismissedAt: "2026-12-07T00:00:00Z"),
            notice(amount: 9999, destination: .extraSpending, destinationName: "Extra Spending"),
            notice(amount: 500, destination: .debt, destinationName: "Debt"),
        ]
        XCTAssertEqual(SurplusNotice.tzedakaCreditCents(notices), 3500)
    }

    func testTzedakaCreditIsZeroWithoutTzedakaNotices() {
        XCTAssertEqual(SurplusNotice.tzedakaCreditCents([]), 0)
        XCTAssertEqual(
            SurplusNotice.tzedakaCreditCents([
                notice(amount: 1000, destination: .extraSpending, destinationName: "Extra Spending"),
            ]), 0)
    }

    // MARK: - CharitySummary surplus credit

    func testCharitySummarySurplusCreditIncreasesAvailable() {
        let householdId = UUID()
        let income = [
            CharityIncome(id: UUID(), householdId: householdId, sourceLabel: "Pay",
                          amountCents: 50000, incomeDate: "2026-11-01", rateBp: 1000,
                          status: "active", replacesId: nil, note: "", createdBy: nil, createdAt: nil),
        ]
        let summary = CharitySummary.compute(
            activeIncome: income, charityTransactions: [], defaultRateBp: 1000,
            surplusCreditCents: 1581)
        // Committed 5000, given 0, pending 0, surplus credit 1581 → 6581.
        XCTAssertEqual(summary.remainingCents, 6581)
        XCTAssertEqual(summary.surplusCreditCents, 1581)
        XCTAssertEqual(summary.refundCreditCents, 0)
    }

    func testCharitySummaryWithoutSurplusCreditIsUnchanged() {
        let householdId = UUID()
        let income = [
            CharityIncome(id: UUID(), householdId: householdId, sourceLabel: "Pay",
                          amountCents: 50000, incomeDate: "2026-11-01", rateBp: 1000,
                          status: "active", replacesId: nil, note: "", createdBy: nil, createdAt: nil),
        ]
        let summary = CharitySummary.compute(activeIncome: income, charityTransactions: [], defaultRateBp: 1000)
        XCTAssertEqual(summary.remainingCents, 5000)
        XCTAssertEqual(summary.surplusCreditCents, 0)
    }
}
