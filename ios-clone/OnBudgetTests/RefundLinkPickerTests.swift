import XCTest
@testable import OnBudget
import OnBudgetKit

/// Refund-link picker (owner, Dec 15, 2026 — "the link to
/// purchase only shows a limited amount of transaction from that
/// merchant, you should be able to search other transactions or
/// load more or filter"): exact-amount candidates pin first,
/// the rest newest first; search is the shared substring-AND
/// matcher over merchant/amount/date; the pinned fetch dedupes
/// against the paged fetch.
final class RefundLinkPickerTests: XCTestCase {
    private func txn(
        merchant: String,
        amount: Int,
        date: String,
        createdAt: String = "2026-12-01T00:00:00Z"
    ) throws -> Transaction {
        let json: [String: Any] = [
            "id": UUID().uuidString,
            "household_id": UUID().uuidString,
            "date": date,
            "merchant": merchant,
            "amount_cents": amount,
            "card_suffix": "1005",
            "source": "plaid",
            "state": "verified",
            "kind": "charge",
            "fund_allocation_cents": 0,
            "excluded": false,
            "exclude_reason": "",
            "late": false,
            "external_id": NSNull(),
            "dedupe_hash": UUID().uuidString,
            "original_purchase_id": NSNull(),
            "pre_exclusion_state": NSNull(),
            "plaid_pending_transaction_id": NSNull(),
            "plaid_transaction_id": NSNull(),
            "created_at": createdAt,
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(Transaction.self, from: data)
    }

    /// Owner's case: AMAZON refund $148.28 — the $148.28 purchase
    /// pins first even when older than every other candidate.
    func testExactAmountPinsFirstThenNewestFirst() throws {
        let exact = try txn(merchant: "AMAZON", amount: 14828, date: "2026-11-20")
        let newer = try txn(merchant: "AMAZON", amount: 341, date: "2026-12-14")
        let older = try txn(merchant: "AMAZON", amount: 10599, date: "2026-12-10")
        let sorted = RefundLinkCandidates.sorted(
            [older, newer, exact], refundAmountCents: -14828)
        XCTAssertEqual(sorted.map(\.id), [exact.id, newer.id, older.id])
        XCTAssertTrue(RefundLinkCandidates.isExactAmount(exact, refundAmountCents: -14828))
        XCTAssertFalse(RefundLinkCandidates.isExactAmount(newer, refundAmountCents: -14828))
    }

    /// Search: every word must match somewhere (merchant, amount,
    /// ISO date) as a substring — "amazon 148" and "2026-11-20"
    /// find the purchase, a stray word kills the match.
    func testSearchSubstringAndAcrossFields() throws {
        let purchase = try txn(merchant: "AMAZON", amount: 14828, date: "2026-11-20")
        XCTAssertTrue(RefundLinkCandidates.matches(
            purchase, query: "amazon 148", displayName: "AMAZON"))
        XCTAssertTrue(RefundLinkCandidates.matches(
            purchase, query: "2026-11-20", displayName: "AMAZON"))
        XCTAssertTrue(RefundLinkCandidates.matches(
            purchase, query: "$148.28", displayName: "AMAZON"))
        XCTAssertFalse(RefundLinkCandidates.matches(
            purchase, query: "amazon walmart", displayName: "AMAZON"))
        XCTAssertFalse(RefundLinkCandidates.matches(
            purchase, query: "amazons", displayName: "AMAZON"))
    }

    /// The pinned exact-amount fetch overlaps the paged fetch —
    /// visible rows dedupe by id and keep exact-first order.
    func testVisibleDedupesPinnedOverlap() throws {
        let exact = try txn(merchant: "AMAZON", amount: 14828, date: "2026-11-20")
        let other = try txn(merchant: "WALMART", amount: 5000, date: "2026-12-01")
        let visible = RefundLinkCandidates.visible(
            [exact, other, exact], query: "", refundAmountCents: -14828
        ) { $0.merchant }
        XCTAssertEqual(visible.map(\.id), [exact.id, other.id])
    }

    /// Same merchant scope stems on the first word; All
    /// merchants is the nil-stem fetch (view model side).
    func testMerchantStemFirstWord() {
        XCTAssertEqual(
            RefundLinkCandidates.merchantStem(for: "AMAZON MKTPL*AB12"),
            "AMAZON")
        XCTAssertNil(RefundLinkCandidates.merchantStem(for: "  "))
    }
}
