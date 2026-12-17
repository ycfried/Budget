// OnBudgetKitTests — RefundDestinationTests.swift
//
// Refund choose-category (owner, Dec 9, 2026): when a refund is
// dismissed (Leave Unlinked), the user picks where the money goes
// from all funds on the account. The decision is final; a
// non-Spending destination moves the money there and stops it
// netting against week charges, so it cannot count twice.

import Foundation
import XCTest
@testable import OnBudgetKit

final class RefundDestinationTests: XCTestCase {
    private func txn(
        kind: TransactionKind,
        amount: Int,
        date: String,
        state: TransactionState = .verified,
        originalPurchaseId: UUID? = nil
    ) -> Transaction {
        Transaction(id: UUID(), householdId: UUID(), date: date, merchant: "STORE",
                    amountCents: amount, cardSuffix: "1005", source: .plaid, state: state,
                    kind: kind, fundAllocationCents: 0, excluded: false, excludeReason: "",
                    late: false, externalId: nil, dedupeHash: "h", originalPurchaseId: originalPurchaseId,
                    preExclusionState: nil, plaidPendingTransactionId: nil,
                    plaidTransactionId: nil, createdAt: "\(date)T00:00:00Z")
    }

    // MARK: - Destination labels and money-effect notes

    func testDestinationLabels() {
        XCTAssertEqual(RefundDestination.spending.label, "Spending")
        XCTAssertEqual(RefundDestination.tzedaka.label, "Tzedaka")
        XCTAssertEqual(RefundDestination.extraSpending.label, "Extra Spending")
        XCTAssertEqual(RefundDestination.debt.label, "Pay Overspent (Past)")
    }

    func testDestinationRawValuesMatchServer() {
        // The server CHECK is spending/tzedaka/extra_spending/
        // event_fund/debt — the raw values must match exactly.
        XCTAssertEqual(RefundDestination.spending.rawValue, "spending")
        XCTAssertEqual(RefundDestination.tzedaka.rawValue, "tzedaka")
        XCTAssertEqual(RefundDestination.extraSpending.rawValue, "extra_spending")
        XCTAssertEqual(RefundDestination.eventFund.rawValue, "event_fund")
        XCTAssertEqual(RefundDestination.debt.rawValue, "debt")
    }

    func testEffectNotesNameTheMoneyEffect() {
        // Every destination names what happens to the money in
        // plain words — the picker shows this under the label.
        XCTAssertFalse(RefundDestination.spending.effectNote.isEmpty)
        XCTAssertFalse(RefundDestination.tzedaka.effectNote.isEmpty)
        XCTAssertFalse(RefundDestination.extraSpending.effectNote.isEmpty)
        XCTAssertFalse(RefundDestination.eventFund.effectNote.isEmpty)
        XCTAssertFalse(RefundDestination.debt.effectNote.isEmpty)
    }

    // MARK: - Decision decoding

    func testDecisionDecodes() throws {
        let json = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "household_id": "22222222-2222-2222-2222-222222222222",
          "refund_id": "33333333-3333-3333-3333-333333333333",
          "destination": "extra_spending",
          "fund_id": null,
          "decided_by": "44444444-4444-4444-4444-444444444444",
          "decided_at": "2026-12-09T16:09:03Z"
        }
        """
        let decision = try JSONDecoder().decode(RefundDestinationDecision.self, from: Data(json.utf8))
        XCTAssertEqual(decision.destination, .extraSpending)
        XCTAssertNil(decision.fundId)
        XCTAssertTrue(decision.isNonSpending)
    }

    func testEventFundDecisionCarriesFundId() throws {
        let json = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "household_id": "22222222-2222-2222-2222-222222222222",
          "refund_id": "33333333-3333-3333-3333-333333333333",
          "destination": "event_fund",
          "fund_id": "55555555-5555-5555-5555-555555555555",
          "decided_by": null,
          "decided_at": "2026-12-09T16:09:03Z"
        }
        """
        let decision = try JSONDecoder().decode(RefundDestinationDecision.self, from: Data(json.utf8))
        XCTAssertEqual(decision.destination, .eventFund)
        XCTAssertEqual(decision.fundId?.uuidString, "55555555-5555-5555-5555-555555555555")
        XCTAssertTrue(decision.isNonSpending)
    }

    func testSpendingDecisionIsNotNonSpending() {
        let decision = RefundDestinationDecision(
            id: UUID(), householdId: UUID(), refundId: UUID(),
            destination: .spending, fundId: nil, decidedBy: nil,
            decidedAt: "2026-12-09T16:09:03Z")
        XCTAssertFalse(decision.isNonSpending)
    }

    // MARK: - CharitySummary refund credit

    func testCharitySummaryRefundCreditIncreasesAvailable() {
        let householdId = UUID()
        let income = [
            CharityIncome(id: UUID(), householdId: householdId, sourceLabel: "Pay",
                          amountCents: 50000, incomeDate: "2026-11-01", rateBp: 1000,
                          status: "active", replacesId: nil, note: "", createdBy: nil, createdAt: nil),
        ]
        let summary = CharitySummary.compute(
            activeIncome: income, charityTransactions: [], defaultRateBp: 1000,
            refundCreditCents: 2000)
        // Committed 5000, given 0, pending 0, credit 2000 → 7000.
        XCTAssertEqual(summary.remainingCents, 7000)
        XCTAssertEqual(summary.refundCreditCents, 2000)
    }

    func testCharitySummaryWithoutCreditIsUnchanged() {
        let householdId = UUID()
        let income = [
            CharityIncome(id: UUID(), householdId: householdId, sourceLabel: "Pay",
                          amountCents: 50000, incomeDate: "2026-11-01", rateBp: 1000,
                          status: "active", replacesId: nil, note: "", createdBy: nil, createdAt: nil),
        ]
        let summary = CharitySummary.compute(activeIncome: income, charityTransactions: [], defaultRateBp: 1000)
        XCTAssertEqual(summary.remainingCents, 5000)
        XCTAssertEqual(summary.refundCreditCents, 0)
    }

    // MARK: - FundSummary with a 'refund' ledger entry

    func testFundSummaryRefundKindRaisesAvailable() {
        let householdId = UUID()
        let ledger = [
            FundLedgerEntry(id: UUID(), householdId: householdId, kind: "set_aside",
                            amountCents: 7500, weekStart: "2026-12-06", requestId: nil,
                            note: "", createdBy: nil, createdAt: nil),
            FundLedgerEntry(id: UUID(), householdId: householdId, kind: "refund",
                            amountCents: 3000, weekStart: "2026-12-06", requestId: nil,
                            note: "Refund to Extra Spending.", createdBy: nil, createdAt: nil),
        ]
        let summary = FundSummary.compute(ledger: ledger, releases: [], shortfallCents: 0)
        // Available sums ALL ledger kinds — the refund credit lands.
        XCTAssertEqual(summary.availableCents, 10500)
        // Spent counts only allocations — the refund is not spending.
        XCTAssertEqual(summary.spentCents, 0)
    }

    // MARK: - WeekTransactionsNetting with a decided refund

    func testNonSpendingDecidedRefundDoesNotNet() {
        // A $100 charge and a $40 unlinked refund in the same week:
        // undecided, the refund nets to $60. Decided to Extra
        // Spending, it nets nothing — the money went to the fund.
        let charge = txn(kind: .charge, amount: 10000, date: "2026-12-07")
        let refund = txn(kind: .refund, amount: -4000, date: "2026-12-07", originalPurchaseId: nil)
        let shown = [charge, refund]
        XCTAssertEqual(WeekTransactionsNetting.spendingTotal(shown: shown), 6000)
        XCTAssertEqual(
            WeekTransactionsNetting.spendingTotal(shown: shown, nonSpendingRefundIds: [refund.id]),
            10000
        )
    }

    func testSpendingDecidedRefundStillNets() {
        // A Spending decision keeps the refund netting as today —
        // it is NOT in nonSpendingRefundIds, so the total is $60.
        let charge = txn(kind: .charge, amount: 10000, date: "2026-12-07")
        let refund = txn(kind: .refund, amount: -4000, date: "2026-12-07", originalPurchaseId: nil)
        let shown = [charge, refund]
        XCTAssertEqual(
            WeekTransactionsNetting.spendingTotal(shown: shown, nonSpendingRefundIds: []),
            6000
        )
    }
}
