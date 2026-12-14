import XCTest
@testable import OnBudgetKit

/// Event spending funds (owner, Nov 28, 2026 — core): a purchase
/// tagged to an event fund counts against the fund, NOT against
/// weekly spending and NOT against charity. The client rule must
/// agree with the server engine (supabase/tests/event-funds.test.mjs
/// is the shared fixture: chargeContribution returns 0 for tagged
/// rows, and a refund on a tagged purchase nets 0 against the week).
final class EventFundTests: XCTestCase {
    private let fundId = UUID()
    private let householdId = UUID()

    private func txn(
        kind: TransactionKind = .charge, state: TransactionState = .verified,
        amount: Int = 1000, eventFundId: UUID? = nil, originalPurchaseId: UUID? = nil,
        excluded: Bool = false
    ) -> Transaction {
        Transaction(id: UUID(), householdId: householdId, date: "2026-11-09", merchant: "TEST",
                    amountCents: amount, cardSuffix: "1005", source: .plaid, state: state,
                    kind: kind, fundAllocationCents: 0, excluded: excluded, excludeReason: "",
                    late: false, externalId: nil, dedupeHash: "h", originalPurchaseId: originalPurchaseId,
                    eventFundId: eventFundId,
                    preExclusionState: nil, plaidPendingTransactionId: nil,
                    plaidTransactionId: nil, createdAt: "2026-11-09T00:00:00Z")
    }

    private func fund(
        amountCents: Int = 100000, durationType: String = "lifetime",
        durationDays: Int? = nil, startsOn: String = "2026-11-08",
        endsOn: String? = nil, status: String = "active"
    ) -> EventFund {
        EventFund(id: fundId, householdId: householdId, name: "Anniversary",
                  amountCents: amountCents, durationType: durationType, durationDays: durationDays,
                  startsOn: startsOn, endsOn: endsOn, status: status)
    }

    // MARK: - countsAsPurchase

    func testTaggedPurchaseDoesNotCountAsPurchase() {
        XCTAssertFalse(txn(eventFundId: fundId).countsAsPurchase)
    }

    func testUntaggedPurchaseStillCounts() {
        XCTAssertTrue(txn().countsAsPurchase)
    }

    // MARK: - WeekTransactionsNetting.spendingTotal

    func testTaggedChargeContributesZeroToSpendingTotal() {
        let rows = [txn(amount: 1000), txn(amount: 2500, eventFundId: fundId)]
        XCTAssertEqual(WeekTransactionsNetting.spendingTotal(shown: rows), 1000)
    }

    func testRefundOnTaggedPurchaseNetsZeroAgainstSpending() {
        let purchase = txn(amount: 10000, eventFundId: fundId)
        let refund = txn(kind: .refund, amount: -5000, originalPurchaseId: purchase.id)
        // The refund is linked to a tagged purchase, so it nets 0 —
        // and the tagged purchase itself contributes 0, so the total
        // is 0, not -5000 (the floor is a backstop, not the rule).
        XCTAssertEqual(
            WeekTransactionsNetting.spendingTotal(shown: [purchase, refund]),
            0)
    }

    func testRefundOnUntaggedPurchaseStillNets() {
        let purchase = txn(amount: 10000)
        let refund = txn(kind: .refund, amount: -5000, originalPurchaseId: purchase.id)
        XCTAssertEqual(
            WeekTransactionsNetting.spendingTotal(shown: [purchase, refund]),
            5000)
    }

    // MARK: - EventFund.spentCents

    func testFundSpentIsTaggedChargesMinusLinkedRefunds() {
        let purchase = txn(amount: 10000, eventFundId: fundId)
        let refund = txn(kind: .refund, amount: -3000, originalPurchaseId: purchase.id)
        let other = txn(amount: 5000)
        XCTAssertEqual(
            EventFund.spentCents(transactions: [purchase, refund, other], fundId: fundId),
            7000)
    }

    func testFundSpentIgnoresTrashedAndReversedRows() {
        let live = txn(amount: 10000, eventFundId: fundId)
        let trashed = txn(amount: 10000, eventFundId: fundId, excluded: true)
        let reversed = txn(state: .reversed, amount: 10000, eventFundId: fundId)
        XCTAssertEqual(
            EventFund.spentCents(transactions: [live, trashed, reversed], fundId: fundId),
            10000)
    }

    func testFundLeftIsCapMinusSpentFlooredAtZero() {
        XCTAssertEqual(fund(amountCents: 10000).leftCents(spent: 2500), 7500)
        XCTAssertEqual(fund(amountCents: 10000).leftCents(spent: 15000), 0)
    }

    // MARK: - EventFund.isActive

    func testLifetimeFundIsAlwaysActiveWhileStatusActive() {
        XCTAssertTrue(fund().isActive(asOf: "2026-11-28"))
        XCTAssertTrue(fund().isActive(asOf: "2027-06-01"))
    }

    func testDatedFundEndsAfterEndsOn() {
        let dated = fund(durationType: "dates", endsOn: "2026-11-14")
        XCTAssertTrue(dated.isActive(asOf: "2026-11-14"))
        XCTAssertFalse(dated.isActive(asOf: "2026-11-15"))
    }

    func testEndedFundIsNeverActive() {
        XCTAssertFalse(fund(status: "ended").isActive(asOf: "2026-11-08"))
    }

    // MARK: - Previous funds partition (owner, Dec 14, 2026)

    private func namedFund(
        _ name: String, endsOn: String? = nil,
        status: String = "active", kind: String = "event"
    ) -> EventFund {
        EventFund(id: UUID(), householdId: householdId, name: name,
                  amountCents: 50000, durationType: endsOn == nil ? "lifetime" : "dates",
                  startsOn: "2026-11-29", endsOn: endsOn, status: status, kind: kind)
    }

    func testFundEndingTodayIsStillCurrent() {
        let chanuka = namedFund("Chanuka", endsOn: "2026-12-13")
        XCTAssertFalse(chanuka.isPrevious(asOf: "2026-12-13"))
        XCTAssertTrue(chanuka.isPrevious(asOf: "2026-12-14"))
    }

    func testPartitionSplitsCurrentAndPrevious() {
        let today = "2026-12-14"
        let current = namedFund("Current", endsOn: "2026-12-20")
        let endsToday = namedFund("EndsToday", endsOn: today)
        let lifetime = namedFund("Lifetime")
        let expired = namedFund("Expired", endsOn: "2026-12-13")
        let ended = namedFund("Ended", status: "ended")
        let savings = namedFund("Savings", kind: "savings")
        let parts = EventFund.partition(
            [expired, current, savings, endsToday, ended, lifetime], asOf: today)
        XCTAssertEqual(parts.current.map(\.name), ["Current", "EndsToday", "Lifetime"])
        XCTAssertEqual(parts.previous.map(\.name), ["Expired", "Ended"])
    }

    func testSavingsFundIsNeverPrevious() {
        let savings = namedFund("Savings", endsOn: "2026-01-01", status: "ended", kind: "savings")
        XCTAssertFalse(savings.isPrevious(asOf: "2026-12-14"))
        let parts = EventFund.partition([savings], asOf: "2026-12-14")
        XCTAssertTrue(parts.current.isEmpty)
        XCTAssertTrue(parts.previous.isEmpty)
    }

    // MARK: - EventFund.durationLabel

    func testDurationLabels() {
        XCTAssertEqual(fund(durationType: "lifetime").durationLabel, "Lifetime")
        XCTAssertEqual(fund(durationType: "days", durationDays: 10).durationLabel, "10 days")
        XCTAssertEqual(fund(durationType: "week").durationLabel, "1 week")
        XCTAssertEqual(fund(durationType: "month").durationLabel, "1 month")
        XCTAssertEqual(
            fund(durationType: "dates", startsOn: "2026-11-08", endsOn: "2026-11-14").durationLabel,
            "Nov 8 – Nov 14")
    }

    // MARK: - Decoding (fault-tolerant until the SQL lands)

    func testTransactionDecodesWithoutEventFundId() {
        let json = """
        {"id": "\(UUID())", "household_id": "\(householdId)", "date": "2026-11-09",
         "merchant": "TEST", "amount_cents": 1000, "card_suffix": "1005",
         "source": "plaid", "state": "verified", "kind": "charge",
         "fund_allocation_cents": 0, "excluded": false, "exclude_reason": "",
         "late": false, "external_id": null, "dedupe_hash": "h",
         "original_purchase_id": null, "pre_exclusion_state": null,
         "plaid_pending_transaction_id": null, "plaid_transaction_id": null,
         "created_at": "2026-11-09T00:00:00Z"}
        """.data(using: .utf8)!
        let decoded = try! JSONDecoder().decode(Transaction.self, from: json)
        XCTAssertNil(decoded.eventFundId)
        XCTAssertTrue(decoded.countsAsPurchase)
    }

    func testTransactionDecodesWithEventFundId() {
        let json = """
        {"id": "\(UUID())", "household_id": "\(householdId)", "date": "2026-11-09",
         "merchant": "TEST", "amount_cents": 1000, "card_suffix": "1005",
         "source": "plaid", "state": "verified", "kind": "charge",
         "fund_allocation_cents": 0, "excluded": false, "exclude_reason": "",
         "late": false, "external_id": null, "dedupe_hash": "h",
         "original_purchase_id": null, "event_fund_id": "\(fundId)",
         "pre_exclusion_state": null,
         "plaid_pending_transaction_id": null, "plaid_transaction_id": null,
         "created_at": "2026-11-09T00:00:00Z"}
        """.data(using: .utf8)!
        let decoded = try! JSONDecoder().decode(Transaction.self, from: json)
        XCTAssertEqual(decoded.eventFundId, fundId)
        XCTAssertFalse(decoded.countsAsPurchase)
    }

    // MARK: - RPC request shapes

    func testCreateEventFundRequestShape() throws {
        let client = RPCClient(
            configuration: testConfiguration(),
            tokenProvider: testTokenProvider(),
            transport: StubTransport(handler: { _ in StubTransport.json([:]) }))
        let request = try client.makeRequest(name: "create_event_fund", params: [
            "p_household_id": householdId.uuidString,
            "p_name": "Anniversary",
            "p_amount_cents": 100000,
            "p_duration_type": "week",
            "p_duration_days": NSNull(),
            "p_starts_on": NSNull(),
            "p_ends_on": NSNull(),
        ])
        XCTAssertEqual(request.url?.lastPathComponent, "create_event_fund")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        XCTAssertEqual(body["p_duration_type"] as? String, "week")
        XCTAssertTrue(body["p_duration_days"] is NSNull)
    }
}
