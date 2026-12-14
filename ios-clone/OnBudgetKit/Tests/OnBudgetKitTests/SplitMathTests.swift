import XCTest
@testable import OnBudgetKit

/// Split transactions (owner, Dec 1, 2026 — Purchases & Tzedaka
/// only): when parts exist the parts decide what a purchase
/// counts as; unsplit rows behave exactly as before. A pending
/// split-refund affects no totals yet.
final class SplitMathTests: XCTestCase {
    private func txn(
        kind: TransactionKind,
        amount: Int,
        date: String,
        state: TransactionState = .verified,
        excluded: Bool = false,
        fundAllocationCents: Int = 0,
        originalPurchaseId: UUID? = nil
    ) -> Transaction {
        Transaction(id: UUID(), householdId: UUID(), date: date, merchant: "WALMART",
                    amountCents: amount, cardSuffix: "1005", source: .plaid, state: state,
                    kind: kind, fundAllocationCents: fundAllocationCents, excluded: excluded, excludeReason: "",
                    late: false, externalId: nil, dedupeHash: "h", originalPurchaseId: originalPurchaseId,
                    preExclusionState: nil, plaidPendingTransactionId: nil,
                    plaidTransactionId: nil, createdAt: "\(date)T00:00:00Z")
    }

    private func part(_ destination: SplitDestination, _ cents: Int, order: Int = 0) -> SplitAllocation {
        SplitAllocation(id: UUID(), transactionId: UUID(), householdId: UUID(),
                        destination: destination, amountCents: cents, sortOrder: order,
                        createdAt: "2026-12-01T00:00:00Z")
    }

    func testSplitChargeCountsOnlyItsSpendingPart() {
        let charge = txn(kind: .charge, amount: 5000, date: "2026-12-01")
        let parts = [part(.spending, 3000, order: 0), part(.tzedaka, 2000, order: 1)]
        XCTAssertEqual(SplitMath.spendingCents(for: charge, parts: parts), 3000)
        XCTAssertEqual(SplitMath.charityCents(for: charge, parts: parts), 2000)
    }

    func testUnsplitRowsBehaveExactlyAsBefore() {
        let charge = txn(kind: .charge, amount: 5000, date: "2026-12-01")
        XCTAssertEqual(SplitMath.spendingCents(for: charge, parts: []), 5000)
        XCTAssertEqual(SplitMath.charityCents(for: charge, parts: []), 0)
        let gift = txn(kind: .charity, amount: 2000, date: "2026-12-01")
        XCTAssertEqual(SplitMath.charityCents(for: gift, parts: []), 2000)
        XCTAssertEqual(SplitMath.spendingCents(for: gift, parts: []), 0)
    }

    func testCharityTotalsSplitPendingCountsImmediately() {
        let posted = txn(kind: .charge, amount: 5000, date: "2026-12-01", state: .verified)
        let pending = txn(kind: .charge, amount: 4000, date: "2026-12-01", state: .provisional)
        let old = txn(kind: .charge, amount: 9000, date: "2026-10-15", state: .verified)
        let splits: [UUID: [SplitAllocation]] = [
            posted.id: [part(.tzedaka, 2000)],
            pending.id: [part(.tzedaka, 1000)],
            old.id: [part(.tzedaka, 8000)],
        ]
        let totals = SplitMath.charityTotals(transactions: [posted, pending, old], splits: splits)
        XCTAssertEqual(totals.givenCents, 2000)
        XCTAssertEqual(totals.pendingCents, 1000)
    }

    func testTwoPartsAlwaysSumToTheTotal() {
        let parts = SplitMath.twoParts(totalCents: 5000, firstAmountCents: 2000, firstDestination: .tzedaka)
        XCTAssertEqual(parts.map(\.amountCents).reduce(0, +), 5000)
        XCTAssertEqual(parts[0].destination, .tzedaka)
        XCTAssertEqual(parts[1].destination, .spending)
        // Over-splitting is impossible: the first part clamps to
        // leave at least 1¢ for the remainder.
        let clamped = SplitMath.twoParts(totalCents: 5000, firstAmountCents: 9999, firstDestination: .spending)
        XCTAssertEqual(clamped.map(\.amountCents).reduce(0, +), 5000)
        XCTAssertEqual(clamped[1].amountCents, 1)
        // A 1¢ charge cannot split into two positive parts.
        XCTAssertTrue(SplitMath.twoParts(totalCents: 1, firstAmountCents: 1, firstDestination: .spending).isEmpty)
    }

    func testSpendingTotalUsesOnlyTheSpendingPart() {
        let charge = txn(kind: .charge, amount: 5000, date: "2026-12-01")
        let splits: [UUID: [SplitAllocation]] = [charge.id: [part(.spending, 3000), part(.tzedaka, 2000)]]
        XCTAssertEqual(WeekTransactionsNetting.spendingTotal(shown: [charge], splitParts: splits), 3000)
    }

    func testPendingSplitRefundNetsNothingYet() {
        let charge = txn(kind: .charge, amount: 5000, date: "2026-12-01")
        let refund = txn(kind: .refund, amount: -1000, date: "2026-12-02", originalPurchaseId: charge.id)
        let splits: [UUID: [SplitAllocation]] = [charge.id: [part(.spending, 3000), part(.tzedaka, 2000)]]
        let loaded = [charge, refund]
        let hidden = WeekTransactionsNetting.hiddenLinkedRefundAmounts(
            loaded: loaded, shown: [charge], excludingRefundIds: [refund.id])
        XCTAssertTrue(hidden.isEmpty)
        XCTAssertEqual(
            WeekTransactionsNetting.spendingTotal(shown: [charge], splitParts: splits, nonSpendingRefundIds: [refund.id]),
            3000
        )
    }

    func testDecidedSpendingRefundNetsAgainstTheSpendingPartOnly() {
        let charge = txn(kind: .charge, amount: 5000, date: "2026-12-01")
        let refund = txn(kind: .refund, amount: -4000, date: "2026-12-02", originalPurchaseId: charge.id)
        let splits: [UUID: [SplitAllocation]] = [charge.id: [part(.spending, 3000), part(.tzedaka, 2000)]]
        // Decided 'spending': nets against the $30.00 part, capped
        // there — the $40.00 refund cannot eat the Tzedaka part.
        XCTAssertEqual(
            WeekTransactionsNetting.spendingTotal(
                shown: [charge, refund], splitParts: splits),
            0
        )
    }

    func testSplitAllocationDecodesFromTheServerRow() throws {
        let json = """
        {"id": "\(UUID().uuidString)", "transaction_id": "\(UUID().uuidString)", "household_id": "\(UUID().uuidString)", "destination": "tzedaka", "amount_cents": 2000, "sort_order": 1, "created_at": "2026-12-01T00:00:00Z"}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(SplitAllocation.self, from: json)
        XCTAssertEqual(row.destination, .tzedaka)
        XCTAssertEqual(row.amountCents, 2000)
    }

    func testSplitRefundReviewItemDecodesAndDecides() throws {
        let json = """
        {"id": "\(UUID().uuidString)", "household_id": "\(UUID().uuidString)", "refund_transaction_id": "\(UUID().uuidString)", "split_transaction_id": "\(UUID().uuidString)", "amount_cents": 1000, "status": "pending", "decided_destination": null, "decided_at": null, "created_at": "2026-12-01T00:00:00Z"}
        """.data(using: .utf8)!
        let item = try JSONDecoder().decode(SplitRefundReviewItem.self, from: json)
        XCTAssertTrue(item.isPending)
        let decided = item.decided(with: .tzedaka)
        XCTAssertEqual(decided.status, "decided")
        XCTAssertEqual(decided.decidedDestination, .tzedaka)
    }

    // MARK: - Exclude third option (owner, Dec 14, 2026)

    func testThreeWayPartsSumExactlyAndExcludedCountsNowhere() {
        let parts = SplitMath.parts(totalCents: 10000, tzedakaCents: 3000, excludedCents: 2000)
        XCTAssertEqual(parts?.map(\.amountCents).reduce(0, +), 10000)
        XCTAssertEqual(parts?.first { $0.destination == .spending }?.amountCents, 5000)
        let charge = txn(kind: .charge, amount: 10000, date: "2026-12-01")
        let allocations = [part(.spending, 5000), part(.tzedaka, 3000), part(.excluded, 2000)]
        XCTAssertEqual(SplitMath.spendingCents(for: charge, parts: allocations), 5000)
        XCTAssertEqual(SplitMath.charityCents(for: charge, parts: allocations), 3000)
        XCTAssertEqual(SplitMath.excludedCents(parts: allocations), 2000)
    }

    func testTwoWayCombinationsWithExclude() {
        // Spending + Exclude.
        let a = SplitMath.parts(totalCents: 8000, tzedakaCents: 0, excludedCents: 2000)
        XCTAssertEqual(a?.count, 2)
        XCTAssertEqual(a?.first { $0.destination == .spending }?.amountCents, 6000)
        // Tzedaka + Exclude (no Spending remainder).
        let b = SplitMath.parts(totalCents: 8000, tzedakaCents: 6000, excludedCents: 2000)
        XCTAssertEqual(b?.count, 2)
        XCTAssertNil(b?.first { $0.destination == .spending })
        // Classic Spending + Tzedaka still works.
        let c = SplitMath.parts(totalCents: 8000, tzedakaCents: 3000, excludedCents: 0)
        XCTAssertEqual(c?.first { $0.destination == .spending }?.amountCents, 5000)
    }

    func testInvalidThreeWayEntriesAreRefused() {
        XCTAssertNil(SplitMath.parts(totalCents: 8000, tzedakaCents: 0, excludedCents: 0))
        XCTAssertNil(SplitMath.parts(totalCents: 8000, tzedakaCents: 5000, excludedCents: 4000))
        XCTAssertNil(SplitMath.parts(totalCents: 8000, tzedakaCents: -1, excludedCents: 0))
        // Whole purchase to one destination is not a split.
        XCTAssertNil(SplitMath.parts(totalCents: 8000, tzedakaCents: 0, excludedCents: 8000))
        XCTAssertNil(SplitMath.parts(totalCents: 8000, tzedakaCents: 8000, excludedCents: 0))
    }

    func testExcludedDestinationDecodesFromTheServerRow() throws {
        let json = """
        {"id": "\(UUID().uuidString)", "transaction_id": "\(UUID().uuidString)", "household_id": "\(UUID().uuidString)", "destination": "excluded", "amount_cents": 2000, "sort_order": 2, "created_at": "2026-12-14T00:00:00Z"}
        """.data(using: .utf8)!
        let row = try JSONDecoder().decode(SplitAllocation.self, from: json)
        XCTAssertEqual(row.destination, .excluded)
        XCTAssertEqual(row.destination.label, "Excluded")
    }
}
