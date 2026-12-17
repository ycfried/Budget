// OnBudgetKitTests — MoneyMoveNoticeTests.swift
//
// Automatic money movement notices (owner, Dec 15, 2026 — no
// silent moves): every automatic event (surplus, shortfall cover,
// debt payment, set-aside, fund return, late adjustment) banners
// on Home, grouped by week into one banner/popup. Decoding from
// the PostgREST row shape, grouping, wording (amount, from/to,
// week), $0/dismissed suppression, and popup action routing.
// No network.

import Foundation
import XCTest
@testable import OnBudgetKit

final class MoneyMoveNoticeTests: XCTestCase {
    private let householdId = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

    private func notice(
        kind: MoneyMoveKind, week: String = "2026-12-06", amount: Int,
        from: String, to: String, detail: MoneyMoveDetail? = nil,
        dismissedAt: String? = nil
    ) -> MoneyMoveNotice {
        MoneyMoveNotice(
            id: UUID(), householdId: householdId,
            eventKey: "\(kind.rawValue):\(week):\(amount)",
            kind: kind, weekStart: week, amountCents: amount,
            fromName: from, toName: to, detail: detail,
            createdAt: "2026-12-13T00:00:00Z", dismissedAt: dismissedAt)
    }

    private func fullWeek() -> [MoneyMoveNotice] {
        [
            notice(kind: .surplus, amount: 3000, from: "Weekly leftover", to: "Extra Spending",
                   detail: MoneyMoveDetail(destination: "extra_spending", surplusCents: 5000, shortfallCents: 2000)),
            notice(kind: .shortfallCover, amount: 2000, from: "Weekly leftover", to: "Extra Spending shortfall"),
            notice(kind: .debtPayment, amount: 2500, from: "Weekly allowance", to: "Debt"),
            notice(kind: .setAside, week: "2026-12-13", amount: 7500, from: "Weekly allowance", to: "Extra Spending"),
            notice(kind: .fundReturn, week: "2026-12-13", amount: 1200, from: "Extra Spending", to: "Spending"),
            notice(kind: .lateAdjustment, amount: 1800, from: "Closed week", to: "Debt and allowance",
                   detail: MoneyMoveDetail(
                       oldOutgoingDebtCents: 1000, newOutgoingDebtCents: 2800,
                       lateCharges: [LateChargeItem(
                           id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
                           merchant: "MC KENZIE", amountCents: 1800,
                           date: "2026-12-10", kind: "charge")])),
        ]
    }

    // MARK: - Decoding

    func testDecodesFromPostgrestRowShape() throws {
        let json = """
        {
          "id": "33333333-3333-3333-3333-333333333333",
          "household_id": "22222222-2222-2222-2222-222222222222",
          "event_key": "surplus:2026-12-06:3000:extra_spending",
          "kind": "surplus",
          "week_start": "2026-12-06",
          "amount_cents": 3000,
          "from_name": "Weekly leftover",
          "to_name": "Extra Spending",
          "detail": {"destination": "extra_spending", "surplus_cents": 5000,
                     "shortfall_cents": 2000, "fell_back": false},
          "source_id": "44444444-4444-4444-4444-444444444444",
          "created_at": "2026-12-13T00:00:00Z",
          "dismissed_at": null
        }
        """
        let decoded = try JSONDecoder().decode(MoneyMoveNotice.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.kind, .surplus)
        XCTAssertEqual(decoded.amountCents, 3000)
        XCTAssertEqual(decoded.detail?.destination, "extra_spending")
        XCTAssertEqual(decoded.sentence, "$30.00 leftover went to Extra Spending.")
    }

    // MARK: - Grouping

    /// One banner per week, newest week first, every move listed
    /// inside its week — routine weekly moves never spam a banner
    /// each, and none is dropped.
    func testGroupsByWeekNewestFirst() {
        let groups = MoneyMoveGroup.groups(from: fullWeek())
        XCTAssertEqual(groups.map(\.weekStart), ["2026-12-13", "2026-12-06"])
        XCTAssertEqual(groups[0].notices.map(\.kind), [.setAside, .fundReturn])
        XCTAssertEqual(groups[1].notices.map(\.kind),
                       [.debtPayment, .shortfallCover, .surplus, .lateAdjustment])
        XCTAssertEqual(groups[1].bannerTitle, "Money moved automatically")
        XCTAssertEqual(groups[1].bannerDetail, "4 moves · Week of Dec 6, 2026 · Tap to see them")
        XCTAssertEqual(groups[1].popupTitle, "Week of Dec 6, 2026")
    }

    /// A single move names itself on the banner, with its week.
    func testSingleMoveBannerNamesAmountAndWeek() {
        let groups = MoneyMoveGroup.groups(from: [
            notice(kind: .setAside, amount: 7500, from: "Weekly allowance", to: "Extra Spending"),
        ])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].bannerTitle,
                       "$75.00 was set aside from your weekly allowance to Extra Spending.")
        XCTAssertEqual(groups[0].bannerDetail, "Week of Dec 6, 2026")
    }

    /// $0 moves are never noticed and dismissed notices never
    /// resurrect — even if a stray row reaches the app.
    func testZeroAndDismissedNeverGroup() {
        let groups = MoneyMoveGroup.groups(from: [
            notice(kind: .debtPayment, amount: 0, from: "Weekly allowance", to: "Debt"),
            notice(kind: .setAside, amount: 7500, from: "Weekly allowance", to: "Extra Spending",
                   dismissedAt: "2026-12-14T00:00:00Z"),
        ])
        XCTAssertTrue(groups.isEmpty)
    }

    // MARK: - Wording

    func testSentencesNameAmountFromAndTo() {
        let byKind = Dictionary(uniqueKeysWithValues: fullWeek().map { ($0.kind, $0) })
        XCTAssertEqual(byKind[.shortfallCover]?.sentence,
                       "$20.00 leftover covered the Extra Spending shortfall.")
        XCTAssertEqual(byKind[.debtPayment]?.sentence,
                       "$25.00 was taken from your weekly allowance to pay debt.")
        XCTAssertEqual(byKind[.fundReturn]?.sentence,
                       "$12.00 came back from Extra Spending to Spending.")
        XCTAssertEqual(byKind[.lateAdjustment]?.sentence,
                       "MC KENZIE $18.00 arrived late and was posted to this week. Past overspend $10.00 → $28.00.")
    }

    func testSurplusFallbackSaysWhy() {
        let fellBack = notice(
            kind: .surplus, amount: 3000, from: "Weekly leftover", to: "Extra Spending",
            detail: MoneyMoveDetail(destination: "extra_spending", fellBack: true, fallbackReason: "no_debt"))
        XCTAssertEqual(fellBack.sentence,
                       "$30.00 leftover went to Extra Spending. There was no debt left to pay.")
    }

    // MARK: - Popup actions

    /// Each move routes to the existing rule setting that controls
    /// future occurrences; a group shows one button per setting.
    func testActionRouting() {
        let groups = MoneyMoveGroup.groups(from: fullWeek())
        XCTAssertEqual(groups[0].actions, [.setAside, .extraSpending])
        XCTAssertEqual(groups[1].actions, [.debtRule, .surplusDestination, .lateCharge])
        XCTAssertEqual(MoneyMoveAction.debtRule.buttonTitle, "Overspent (Past) Rule")
        XCTAssertEqual(MoneyMoveAction.surplusDestination.buttonTitle, "Change Leftover")
        XCTAssertEqual(MoneyMoveAction.setAside.buttonTitle, "Set-Aside Setting")
    }

    func testLateChargeIdForRouting() {
        let late = fullWeek().first { $0.kind == .lateAdjustment }
        XCTAssertEqual(late?.firstLateChargeId,
                       UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
    }
}
