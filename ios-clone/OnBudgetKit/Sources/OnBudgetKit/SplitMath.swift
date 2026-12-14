// OnBudgetKit — SplitMath.swift
//
// Split transactions (owner, Dec 1, 2026; Exclude added Dec 14):
// a purchase can be split between Spending, Tzedaka and Exclude.
// The parent row stays ONE row with its full amount; the parts
// are allocations, not transactions. Pure functions over the
// loaded rows + the loaded parts — no network, no UI — so they
// have unit tests.
//
// The one rule, everywhere: when parts exist for a transaction,
// the parts decide what it counts as — the transaction's own
// single kind is ignored for math. A Tzedaka part counts as a
// gift exactly like a charity-gift transaction does (reduces
// owed, counts as given, pending counts immediately). A Spending
// part counts against the weekly allowance with the same rules
// as a plain charge. Transactions without parts behave exactly
// as before — no migration of existing data.
//
// A pending (undecided) split-refund affects NO totals yet: the
// week netting skips refunds whose id is in
// `pendingSplitRefundIds` (see WeekTransactionsNetting).

import Foundation

public enum SplitMath {
    /// The data floor (MoneyFormat.dataFloor): charity math only
    /// counts gifts from Nov 1, 2026 onward.
    public static let dataFloorDate = "2026-11-01"

    /// The parts for one transaction, in sort order. Empty when
    /// the transaction is not split.
    public static func parts(for transactionId: UUID, in splits: [UUID: [SplitAllocation]]) -> [SplitAllocation] {
        (splits[transactionId] ?? []).sorted { $0.sortOrder < $1.sortOrder }
    }

    /// True when the transaction has split parts.
    public static func isSplit(_ transactionId: UUID, in splits: [UUID: [SplitAllocation]]) -> Bool {
        !(splits[transactionId] ?? []).isEmpty
    }

    /// What one transaction contributes to weekly spending: the
    /// Spending part when split, else the plain-charge rule
    /// (amount − fund allocation, floored at 0; an event-fund
    /// charge contributes 0). A charity / income / transfer row
    /// contributes 0, split or not — splits exist on purchases
    /// only, so a part on any other kind is ignored.
    public static func spendingCents(for transaction: Transaction, parts: [SplitAllocation]) -> Int {
        guard transaction.kind == .charge, !transaction.isInTrash, transaction.state != .reversed else { return 0 }
        guard transaction.eventFundId == nil else { return 0 }
        if !parts.isEmpty {
            let spending = parts.filter { $0.destination == .spending }.reduce(0) { $0 + $1.amountCents }
            return max(0, spending - transaction.fundAllocationCents)
        }
        return max(0, transaction.amountCents - transaction.fundAllocationCents)
    }

    /// What one transaction contributes to Tzedaka given: the
    /// Tzedaka part when split, else the whole amount for a
    /// charity-gift row, else 0. The caller decides given vs
    /// pending from the row's state — a pending gift counts
    /// immediately (owner, Nov 22, 2026).
    public static func charityCents(for transaction: Transaction, parts: [SplitAllocation]) -> Int {
        guard !transaction.isInTrash, transaction.state != .reversed else { return 0 }
        guard transaction.date >= dataFloorDate else { return 0 }
        if !parts.isEmpty {
            return parts.filter { $0.destination == .tzedaka }.reduce(0) { $0 + $1.amountCents }
        }
        guard transaction.kind == .charity else { return 0 }
        return transaction.amountCents
    }

    /// Tzedaka given + pending over a set of transactions with
    /// their parts: verified rows count as given, provisional
    /// rows as pending (same rule as the whole-history server
    /// queries — Given = verified gifts, Pending = provisional
    /// gifts — plus the split Tzedaka parts, which those queries
    /// cannot see because they live on charge rows).
    public static func charityTotals(
        transactions: [Transaction],
        splits: [UUID: [SplitAllocation]]
    ) -> (givenCents: Int, pendingCents: Int) {
        var given = 0
        var pending = 0
        for transaction in transactions {
            let parts = parts(for: transaction.id, in: splits)
            let cents = charityCents(for: transaction, parts: parts)
            guard cents > 0 else { continue }
            switch transaction.state {
            case .verified: given += cents
            case .provisional: pending += cents
            default: break
            }
        }
        return (given, pending)
    }

    /// What one transaction contributes to Excluded: the excluded
    /// part when split, else 0. It counts nowhere else — spending
    /// reads only the Spending part, charity only the Tzedaka part.
    public static func excludedCents(parts: [SplitAllocation]) -> Int {
        parts.filter { $0.destination == .excluded }.reduce(0) { $0 + $1.amountCents }
    }

    /// The editor's three-way rule (Dec 14, 2026): the user enters
    /// the Tzedaka and Exclude amounts (either may be 0); Spending
    /// is the remainder, so the parts always sum exactly to the
    /// total and every combination works — Spending+Tzedaka,
    /// Spending+Exclude, Tzedaka+Exclude, or all three. Nil when
    /// invalid: negative entry, entries over the total, nothing
    /// entered (that is no split), or a single part covering the
    /// whole purchase (that is a reclassify/exclude, not a split).
    public static func parts(
        totalCents: Int,
        tzedakaCents: Int,
        excludedCents: Int
    ) -> [(destination: SplitDestination, amountCents: Int)]? {
        guard totalCents > 1, tzedakaCents >= 0, excludedCents >= 0 else { return nil }
        let entered = tzedakaCents + excludedCents
        guard entered > 0, entered <= totalCents else { return nil }
        let spending = totalCents - entered
        var parts: [(destination: SplitDestination, amountCents: Int)] = []
        if spending > 0 { parts.append((.spending, spending)) }
        if tzedakaCents > 0 { parts.append((.tzedaka, tzedakaCents)) }
        if excludedCents > 0 { parts.append((.excluded, excludedCents)) }
        guard parts.count >= 2 else { return nil }
        return parts
    }

    /// The editor's remainder rule: the parts must always sum
    /// exactly to the transaction total, so the editor never has
    /// a free total field — the user enters one part and the other
    /// is the remainder. The entered part must leave at least 1¢
    /// for the other part (both parts are > 0 server-side).
    public static func clampedFirstPartCents(enteredCents: Int, totalCents: Int) -> Int {
        min(max(enteredCents, 1), max(totalCents - 1, 1))
    }

    /// The two parts for a total, given the first part's amount
    /// and destination: the first part as entered (clamped), the
    /// second the remainder in the other destination. Empty when
    /// the total cannot split (≤ 1¢ — a 1¢ charge has no two
    /// positive parts).
    public static func twoParts(totalCents: Int, firstAmountCents: Int, firstDestination: SplitDestination) -> [(destination: SplitDestination, amountCents: Int)] {
        guard totalCents > 1 else { return [] }
        let first = clampedFirstPartCents(enteredCents: firstAmountCents, totalCents: totalCents)
        let other: SplitDestination = firstDestination == .tzedaka ? .spending : .tzedaka
        return [(firstDestination, first), (other, totalCents - first)]
    }
}
