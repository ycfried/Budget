import XCTest
@testable import OnBudget
import OnBudgetKit

/// Linked refunds for the Decided tab (owner, Dec 2, 2026 —
/// Review tabs): every live refund already linked to a purchase,
/// newest refund first, with the purchase it points at. These
/// tests pin the derivation: only linked refunds, live rows only,
/// newest first, and a missing purchase never hides the refund.
///
/// NOTE: `Transaction` has no public memberwise init (the app
/// decodes rows from Supabase JSON), so the fixtures below decode
/// rows from JSON instead — the same shape the app receives
/// (mirrors RefundSuggestionTests).
final class LinkedRefundsTests: XCTestCase {
    private func txn(
        id: UUID? = nil,
        date: String,
        merchant: String,
        amount: Int,
        kind: String = "charge",
        state: String = "verified",
        excluded: Bool = false,
        originalPurchaseId: UUID? = nil
    ) throws -> Transaction {
        let json: [String: Any] = [
            "id": (id ?? UUID()).uuidString,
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
            "created_at": "2026-12-01T00:00:00Z",
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(Transaction.self, from: data)
    }

    /// The live Dec 2 shape: two Amazon refunds linked to their
    /// purchases — each pair shows, refund with its purchase.
    /// (Fixed refund ids: same-date refunds tie-break on the UUID
    /// string, so random ids flip the order run to run — the pair
    /// test flaked exactly that way. Fixed ids pin refund1 first.)
    func testLinkedRefundsPairWithPurchases() throws {
        let purchase1 = try txn(date: "2026-11-25", merchant: "AMAZON", amount: 3824)
        let purchase2 = try txn(date: "2026-11-25", merchant: "AMAZON", amount: 3399)
        let refund1 = try txn(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, date: "2026-12-01", merchant: "AMAZON", amount: -3824, kind: "refund", originalPurchaseId: purchase1.id)
        let refund2 = try txn(id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!, date: "2026-12-01", merchant: "AMAZON", amount: -3399, kind: "refund", originalPurchaseId: purchase2.id)
        let rows = LinkedRefunds.compute(transactions: [purchase1, refund2, purchase2, refund1])
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].refund.id, refund1.id)
        XCTAssertEqual(rows[0].purchase?.id, purchase1.id)
        XCTAssertEqual(rows[1].refund.id, refund2.id)
        XCTAssertEqual(rows[1].purchase?.id, purchase2.id)
    }

    /// Newest refund first — a Dec 2 refund outranks a Nov 30 one
    /// even when the purchases are older.
    func testNewestRefundFirst() throws {
        let oldPurchase = try txn(date: "2026-11-20", merchant: "AMAZON", amount: 1000)
        let newPurchase = try txn(date: "2026-11-28", merchant: "AMAZON", amount: 2000)
        let oldRefund = try txn(date: "2026-11-30", merchant: "AMAZON", amount: -1000, kind: "refund", originalPurchaseId: oldPurchase.id)
        let newRefund = try txn(date: "2026-12-02", merchant: "AMAZON", amount: -2000, kind: "refund", originalPurchaseId: newPurchase.id)
        let rows = LinkedRefunds.compute(transactions: [oldRefund, newRefund, oldPurchase, newPurchase])
        XCTAssertEqual(rows.map(\.refund.id), [newRefund.id, oldRefund.id])
    }

    /// Unlinked refunds stay on the Pending tab — they are not
    /// linked history.
    func testUnlinkedRefundExcluded() throws {
        let purchase = try txn(date: "2026-11-25", merchant: "AMAZON", amount: 1059)
        let unlinked = try txn(date: "2026-12-01", merchant: "AMAZON", amount: -1059, kind: "refund")
        let linked = try txn(date: "2026-12-01", merchant: "AMAZON", amount: -3399, kind: "refund", originalPurchaseId: purchase.id)
        let rows = LinkedRefunds.compute(transactions: [purchase, unlinked, linked])
        XCTAssertEqual(rows.map(\.refund.id), [linked.id])
    }

    /// A trashed or reversed linked refund is history in Trash, not
    /// on the Decided tab.
    func testExcludedAndReversedRefundsExcluded() throws {
        let purchase = try txn(date: "2026-11-25", merchant: "AMAZON", amount: 1059)
        let trashed = try txn(date: "2026-12-01", merchant: "AMAZON", amount: -1059, kind: "refund", excluded: true, originalPurchaseId: purchase.id)
        let reversed = try txn(date: "2026-12-01", merchant: "AMAZON", amount: -1059, kind: "refund", state: "reversed", originalPurchaseId: purchase.id)
        let live = try txn(date: "2026-12-01", merchant: "AMAZON", amount: -1059, kind: "refund", originalPurchaseId: purchase.id)
        let rows = LinkedRefunds.compute(transactions: [purchase, trashed, reversed, live])
        XCTAssertEqual(rows.map(\.refund.id), [live.id])
    }

    /// A linked refund whose purchase is gone still shows — the
    /// link is never hidden by a missing purchase.
    func testMissingPurchaseStillShowsRefund() throws {
        let refund = try txn(date: "2026-12-01", merchant: "AMAZON", amount: -1059, kind: "refund", originalPurchaseId: UUID())
        let rows = LinkedRefunds.compute(transactions: [refund])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].refund.id, refund.id)
        XCTAssertNil(rows[0].purchase)
    }

    // MARK: - Coverage label (audit P3, three-way)

    /// Dec 5, 2026 — audit P3: the label is three-way, not a
    /// two-way split — a refund larger than its purchase reads
    /// "More than the purchase", never "Full refund".
    func testCoverageLabelIsThreeWay() throws {
        let purchase = try txn(date: "2026-11-25", merchant: "AMAZON", amount: 10000)
        let partial = try txn(date: "2026-12-01", merchant: "AMAZON", amount: -5000, kind: "refund", originalPurchaseId: purchase.id)
        let full = try txn(date: "2026-12-01", merchant: "AMAZON", amount: -10000, kind: "refund", originalPurchaseId: purchase.id)
        let over = try txn(date: "2026-12-01", merchant: "AMAZON", amount: -15000, kind: "refund", originalPurchaseId: purchase.id)
        XCTAssertEqual(LinkedRefund(refund: partial, purchase: purchase).coverageLabel, "Partial refund")
        XCTAssertEqual(LinkedRefund(refund: full, purchase: purchase).coverageLabel, "Full refund")
        XCTAssertEqual(LinkedRefund(refund: over, purchase: purchase).coverageLabel, "More than the purchase")
        XCTAssertNil(LinkedRefund(refund: over, purchase: nil).coverageLabel)
    }
}
