import XCTest
@testable import OnBudget
import OnBudgetKit

/// The Funds Spending breakdown (owner, Dec 9, 2026 — Funds
/// six-row alignment): the SAME six rows as the Weekly Allowance
/// sheet, from the SAME `WeekResult.sheetRows` — so the two can
/// never disagree again. These tests pin the rows with the
/// owner's live figures, and the Purchases count rule the
/// breakdown shares with Home.
final class FundsSpendingBreakdownTests: XCTestCase {

    // MARK: - The six rows, owner's live week (Dec 9, 2026)

    /// The owner's live week, Dec 9, 2026: Weekly Allowance
    /// $411.86, Added Allowance $215.81 (fund return), Set Aside
    /// −$203.95 (Debt $78.95 + Extra Spending $125.00 — $75.00
    /// weekly target + $50.00 moved by hand), Spent $386.50,
    /// Balance $25.36, Purchases 15.
    private func ownersLiveWeek() -> WeekResult {
        WeekResult(
            weekStart: "2026-12-06", baseAvailableCents: 41186, tempCents: 0,
            carriedDebtCents: 0, chargesCents: 38650, availableCents: 2536,
            weekLocked: false, pendingRefundExcludedCents: 0,
            unlinkedExcessCents: 0, overrideCents: nil,
            debtPaymentCents: 7895,
            weeklySetAsideCents: 7500, allowanceOutCents: 5000,
            allowanceToFundCents: 5000, setAsideRemainingCents: 0,
            setAsideCreditedCents: 7500, fundReturnsCents: 21581
        )
    }

    func testOwnersLiveWeekIsSixRows() {
        let rows = FundsSpendingRows.rows(week: ownersLiveWeek(), baseAllowanceCents: 40000, purchases: 15)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Added Allowance", "Set Aside", "Spent", "Balance", "Purchases"])
        XCTAssertEqual(rows.map(\.value),
                       ["$411.86", "$215.81", "-$203.95", "$386.50", "$25.36", "15"])
    }

    func testBalanceAddsUp() {
        // Weekly Allowance − Spent = Balance, on the rendered rows.
        let rows = FundsSpendingRows.rows(week: ownersLiveWeek(), baseAllowanceCents: 40000, purchases: 15)
        XCTAssertEqual(rows[0].value, "$411.86")
        XCTAssertEqual(rows[3].value, "$386.50")
        XCTAssertEqual(rows[4].value, "$25.36")
    }

    func testPurchasesRowAbsentWhenCountUnknown() {
        // Nil count (week's figures unknown) leaves the Purchases
        // row off — the breakdown never shows a stale count.
        let rows = FundsSpendingRows.rows(week: ownersLiveWeek(), baseAllowanceCents: 40000, purchases: nil)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Added Allowance", "Set Aside", "Spent", "Balance"])
    }

    func testPlainWeekHasNoAddedOrSetAsideRows() {
        // A plain week reads Weekly Allowance / Spent / Balance /
        // Purchases — the same fixed structure, fewer rows.
        let week = WeekResult(
            weekStart: "2026-12-06", baseAvailableCents: 37500, tempCents: 0,
            carriedDebtCents: 0, chargesCents: 1059, availableCents: 36441,
            weekLocked: false, pendingRefundExcludedCents: 0,
            unlinkedExcessCents: 0
        )
        let rows = FundsSpendingRows.rows(week: week, baseAllowanceCents: 37500, purchases: 3)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Spent", "Balance", "Purchases"])
        XCTAssertEqual(rows.map(\.value), ["$375.00", "$10.59", "$364.41", "3"])
    }

    // MARK: - Purchases count (same rule as Home)

    private func txn(
        date: String = "2026-12-09", kind: TransactionKind, state: TransactionState = .verified,
        merchant: String = "AMAZON", amount: Int = 1000, excluded: Bool = false,
        eventFundId: UUID? = nil
    ) -> Transaction {
        Transaction(id: UUID(), householdId: UUID(), date: date, merchant: merchant,
                    amountCents: amount, cardSuffix: "1005", source: .plaid, state: state,
                    kind: kind, fundAllocationCents: 0, excluded: excluded, excludeReason: "",
                    late: false, externalId: nil, dedupeHash: "h", originalPurchaseId: nil,
                    eventFundId: eventFundId,
                    preExclusionState: nil, plaidPendingTransactionId: nil,
                    plaidTransactionId: nil, createdAt: "2026-12-09T00:00:00Z")
    }

    func testFifteenChargesInWeekCount() {
        let transactions = (0..<15).map { _ in txn(kind: .charge) }
        XCTAssertEqual(FundsPurchasesCount.count(transactions: transactions, weekStart: "2026-12-06"), 15)
    }

    func testTransferInWeekDoesNotCount() {
        let transactions = [txn(kind: .charge), txn(kind: .transfer, merchant: "INTERNAL TRANSFER")]
        XCTAssertEqual(FundsPurchasesCount.count(transactions: transactions, weekStart: "2026-12-06"), 1)
    }

    func testReversedChargeDoesNotCount() {
        let transactions = [txn(kind: .charge), txn(kind: .charge, state: .reversed)]
        XCTAssertEqual(FundsPurchasesCount.count(transactions: transactions, weekStart: "2026-12-06"), 1)
    }

    func testProvisionalChargeCounts() {
        // A pending (provisional) charge still counts — pending
        // counts immediately, the same as Home.
        let transactions = [txn(kind: .charge, state: .provisional)]
        XCTAssertEqual(FundsPurchasesCount.count(transactions: transactions, weekStart: "2026-12-06"), 1)
    }

    func testEventFundTaggedChargeDoesNotCount() {
        // A purchase tagged to an event fund counts against the
        // fund, not the week's Purchases — same rule as the server.
        let transactions = [txn(kind: .charge), txn(kind: .charge, eventFundId: UUID())]
        XCTAssertEqual(FundsPurchasesCount.count(transactions: transactions, weekStart: "2026-12-06"), 1)
    }

    func testTrashedChargeDoesNotCount() {
        let transactions = [txn(kind: .charge), txn(kind: .charge, excluded: true)]
        XCTAssertEqual(FundsPurchasesCount.count(transactions: transactions, weekStart: "2026-12-06"), 1)
    }

    func testChargeFromAnotherWeekDoesNotCount() {
        // The week is Sun 2026-12-06 to Sat 2026-12-12: the day
        // before and the day after are out.
        let transactions = [
            txn(kind: .charge),
            txn(date: "2026-12-05", kind: .charge),
            txn(date: "2026-12-13", kind: .charge),
        ]
        XCTAssertEqual(FundsPurchasesCount.count(transactions: transactions, weekStart: "2026-12-06"), 1)
    }

    func testNonPurchaseKindsDoNotCount() {
        let transactions = [
            txn(kind: .charge),
            txn(kind: .refund),
            txn(kind: .fundCharge),
            txn(kind: .payment),
            txn(kind: .income),
            txn(kind: .charity),
        ]
        XCTAssertEqual(FundsPurchasesCount.count(transactions: transactions, weekStart: "2026-12-06"), 1)
    }
}
