import XCTest
@testable import OnBudget
import OnBudgetKit

/// The Funds Spending breakdown (owner, Dec 14, 2026 — Funds
/// seven-row alignment): the SAME seven rows as the Weekly Allowance
/// sheet, from the SAME `WeekResult.sheetRows` — so the two can
/// never disagree again. These tests pin the rows with the
/// owner's live figures, and the Purchases count rule the
/// breakdown shares with Home.
final class FundsSpendingBreakdownTests: XCTestCase {

    // MARK: - The seven rows, owner's exact figures (Dec 14, 2026)

    /// The owner's exact figures, Dec 14, 2026: Weekly Allowance
    /// $400.00 (the set allowance), Added Allowance +$215.81 (fund
    /// return), Set Aside −$203.95 (Debt $78.95 + Extra Spending
    /// $125.00 — $75.00 weekly target + $50.00 moved by hand),
    /// Available to Spend $411.86, Spent $435.40, Balance −$23.54,
    /// Purchases 17.
    private func ownersLiveWeek() -> WeekResult {
        WeekResult(
            weekStart: "2026-12-06", baseAvailableCents: 19605, tempCents: 0,
            carriedDebtCents: 0, chargesCents: 43540, availableCents: -2354,
            weekLocked: false, pendingRefundExcludedCents: 0,
            unlinkedExcessCents: 0, overrideCents: nil,
            debtPaymentCents: 7895,
            weeklySetAsideCents: 7500, allowanceOutCents: 5000,
            allowanceToFundCents: 5000, setAsideRemainingCents: 0,
            setAsideCreditedCents: 7500, fundReturnsCents: 21581,
            baseCents: 40000
        )
    }

    func testOwnersLiveWeekIsSevenRows() {
        let rows = FundsSpendingRows.rows(week: ownersLiveWeek(), baseAllowanceCents: 40000, purchases: 17)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Added Allowance", "Set Aside",
                        "Available to Spend", "Spent", "Balance", "Purchases"])
        XCTAssertEqual(rows.map(\.value),
                       ["$400.00", "+$215.81", "-$203.95", "$411.86", "$435.40", "-$23.54", "17"])
        // Available to Spend is the bold subtotal; the negative
        // Balance is flagged red; Set Aside is not.
        XCTAssertTrue(rows[3].isSubtotal)
        XCTAssertTrue(rows[5].isNegative)
        XCTAssertFalse(rows[2].isNegative)
    }

    func testBalanceAddsUp() {
        // $400.00 + $215.81 − $203.95 = $411.86 Available, and
        // Available − Spent = Balance, on the rendered rows.
        let rows = FundsSpendingRows.rows(week: ownersLiveWeek(), baseAllowanceCents: 40000, purchases: 17)
        XCTAssertEqual(rows[0].value, "$400.00")
        XCTAssertEqual(rows[3].value, "$411.86")
        XCTAssertEqual(rows[4].value, "$435.40")
        XCTAssertEqual(rows[5].value, "-$23.54")
    }

    func testPurchasesRowAbsentWhenCountUnknown() {
        // Nil count (week's figures unknown) leaves the Purchases
        // row off — the breakdown never shows a stale count.
        let rows = FundsSpendingRows.rows(week: ownersLiveWeek(), baseAllowanceCents: 40000, purchases: nil)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Added Allowance", "Set Aside",
                        "Available to Spend", "Spent", "Balance"])
    }

    func testPlainWeekHasNoAddedOrSetAsideRows() {
        // A plain week reads Weekly Allowance / Available to Spend
        // / Spent / Balance / Purchases — zero Added and zero Set
        // Aside rows are omitted, never shown as $0.00.
        let week = WeekResult(
            weekStart: "2026-12-06", baseAvailableCents: 37500, tempCents: 0,
            carriedDebtCents: 0, chargesCents: 1059, availableCents: 36441,
            weekLocked: false, pendingRefundExcludedCents: 0,
            unlinkedExcessCents: 0
        )
        let rows = FundsSpendingRows.rows(week: week, baseAllowanceCents: 37500, purchases: 3)
        XCTAssertEqual(rows.map(\.label),
                       ["Weekly Allowance", "Available to Spend", "Spent", "Balance", "Purchases"])
        XCTAssertEqual(rows.map(\.value), ["$375.00", "$375.00", "$10.59", "$364.41", "3"])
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

    /// Dec 16, 2026 (Spending card expand lag): the count's
    /// week test is a lexicographic YYYY-MM-DD range with the
    /// week end computed once (`AppDates.addingDays`), not a
    /// DateFormatter parse per transaction. Pin the range
    /// across a month/year boundary so the string compare can
    /// never drift from the old date-parsed week.
    func testCountWeekRangeCrossesYearBoundary() {
        // Week Sun 2026-12-27 to Sat 2027-01-02.
        let transactions = [
            txn(date: "2026-12-26", kind: .charge),
            txn(date: "2026-12-27", kind: .charge),
            txn(date: "2027-01-02", kind: .charge),
            txn(date: "2027-01-03", kind: .charge),
        ]
        XCTAssertEqual(FundsPurchasesCount.count(transactions: transactions, weekStart: "2026-12-27"), 2)
        XCTAssertEqual(AppDates.addingDays(7, to: "2026-12-27"), "2027-01-03")
        XCTAssertNil(AppDates.addingDays(7, to: "not-a-date"))
        XCTAssertEqual(FundsPurchasesCount.count(transactions: transactions, weekStart: "not-a-date"), 0)
    }

    /// Dec 16, 2026 (Spending card expand lag): the count is
    /// precomputed when its inputs land, not scanned from the
    /// whole history on every render read. Nil until the week
    /// is known; recomputed when the transactions or the week
    /// change; back to nil when the week clears — the exact
    /// semantics the old computed property had, paid at load
    /// time instead of inside the expand tap.
    @MainActor
    func testPurchasesThisWeekIsPrecomputedFromInputs() {
        let client = SupabaseClient(store: InMemorySessionStore())
        let viewModel = FundsViewModel(context: FundsContext(
            client: client, householdId: UUID(), role: .admin, userId: UUID()))
        XCTAssertNil(viewModel.purchasesThisWeek)

        viewModel.allTransactions = [txn(kind: .charge), txn(kind: .charge)]
        XCTAssertNil(viewModel.purchasesThisWeek, "no week yet — the row stays absent")

        viewModel.debtWeek = ownersLiveWeek()
        XCTAssertEqual(viewModel.purchasesThisWeek, 2)

        viewModel.allTransactions = [txn(kind: .charge)]
        XCTAssertEqual(viewModel.purchasesThisWeek, 1, "a transactions refresh recomputes")

        viewModel.debtWeek = nil
        XCTAssertNil(viewModel.purchasesThisWeek, "week cleared — never a stale count")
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
