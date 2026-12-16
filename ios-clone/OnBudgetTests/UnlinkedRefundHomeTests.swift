import XCTest
@testable import OnBudget
import OnBudgetKit

/// Unlinked-refund Home banner + popup (owner, Dec 15, 2026,
/// 9:51 PM): the $148.28 Amazon refund silently covering the
/// week's spending must surface on Home with Link to Purchase /
/// Choose Where It Goes / Later. Later snoozes a week, never
/// permanently. Pure logic, no network.
final class UnlinkedRefundHomeTests: XCTestCase {
    private func txn(
        date: String = "2026-12-14", merchant: String = "AMAZON", amount: Int = -14828,
        kind: String = "refund", state: String = "verified",
        excluded: Bool = false, originalPurchaseId: UUID? = nil
    ) throws -> Transaction {
        let json: [String: Any] = [
            "id": UUID().uuidString,
            "household_id": UUID().uuidString,
            "date": date,
            "merchant": merchant,
            "amount_cents": amount,
            "card_suffix": "1005",
            "source": "plaid",
            "state": state,
            "kind": kind,
            "fund_allocation_cents": 0,
            "excluded": excluded,
            "exclude_reason": "",
            "late": false,
            "external_id": NSNull(),
            "dedupe_hash": "h",
            "original_purchase_id": originalPurchaseId?.uuidString ?? NSNull(),
            "pre_exclusion_state": NSNull(),
            "plaid_pending_transaction_id": NSNull(),
            "plaid_transaction_id": NSNull(),
            "created_at": "2026-12-15T00:00:00Z",
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(Transaction.self, from: data)
    }

    func testEligibleExcludesDecidedLinkedExcludedAndCharges() throws {
        let live = try txn()
        let decided = try txn(date: "2026-12-13", amount: -500)
        let linked = try txn(date: "2026-12-12", amount: -600, originalPurchaseId: UUID())
        let excluded = try txn(date: "2026-12-11", amount: -700, excluded: true)
        let charge = try txn(date: "2026-12-10", amount: 800, kind: "charge")
        let result = UnlinkedRefundHome.eligible(
            refunds: [decided, linked, excluded, charge, live],
            decidedRefundIds: [decided.id])
        XCTAssertEqual(result.map(\.id), [live.id])
    }

    func testBannerTitleNamesMerchantAmountAndCount() throws {
        let refund = try txn()
        XCTAssertEqual(
            UnlinkedRefundHome.bannerTitle(refund: refund, totalCount: 1),
            "Refund needs a home — AMAZON $148.28")
        XCTAssertEqual(
            UnlinkedRefundHome.bannerTitle(refund: refund, totalCount: 3),
            "3 refunds need a home — AMAZON $148.28 first")
    }

    func testSnoozeHidesForAWeekThenReturns() throws {
        let first = try txn()
        let second = try txn(date: "2026-12-13", merchant: "WALMART", amount: -2000)
        let now = Date(timeIntervalSince1970: 1_766_000_000)
        let snoozed = [first.id: now.addingTimeInterval(7 * 24 * 3600)]
        // Snoozed: the next refund shows instead.
        XCTAssertEqual(
            UnlinkedRefundHome.bannerRefund(from: [first, second], snoozedUntil: snoozed, now: now)?.id,
            second.id)
        // A week later it is back — Later is never permanent.
        let later = now.addingTimeInterval(7 * 24 * 3600 + 1)
        XCTAssertEqual(
            UnlinkedRefundHome.bannerRefund(from: [first, second], snoozedUntil: snoozed, now: later)?.id,
            first.id)
    }
}
