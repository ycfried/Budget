// OnBudgetKit — WeekTransactionsNetting.swift
//
// Build 53 (audit C6, Nov 21, 2026): the week-mode refund netting,
// extracted from TransactionsViewModel / TransactionFormatting so
// it has unit tests. Pure functions over the loaded rows — no
// network, no UI. The callers decide WHEN to use them (week mode
// only); these functions only decide WHAT the rows say.
//
// Build 64 (owner rule, Nov 23, 2026 — supersedes the audit's
// fund-first logic): a refund restores to the CLASSIFICATION of
// the charge it links to — a refund on a spending charge reduces
// the week's spending; a refund on a fund charge goes back to the
// fund and never touches spending. Cover with Savings is always
// the WHOLE charge, never part of it, so a split purchase cannot
// happen and "fund-first" is moot: a charge counts at gross
// (amount − fund_allocation, allocation 0), a fund charge counts
// 0 toward spending (amount − fund_allocation, allocation the
// whole amount). A PENDING refund counts RIGHT AWAY, same as a
// pending charge (owner, Nov 22, 2026 — pending transactions
// count toward the totals immediately); it auto-reverses if it
// disappears, via the Plaid-removed path. The total is floored
// at 0, and each charge's netting is capped at that charge, so a
// refund larger than its purchase can never drive the total
// negative. Home (compute-week C) and Transactions must compute
// the same total under this rule.
//
// Dec 3, 2026 — T-19: the old NOTE here claimed the server
// engine "still excludes provisional refunds from C" — the
// `10c16ee` engine counts them (the F-1 rule: pending refunds
// count right away, same as pending charges), so Home and
// Transactions agree on a week with a pending refund. The NOTE
// is gone, not updated — there is no server/client difference
// left to warn about.

import Foundation

public enum WeekTransactionsNetting {
    /// Charges in `shown` that have a live linked refund in
    /// `loaded`: a refund that is not trashed and not reversed,
    /// pointing at the charge. A refund pointing at a row that is
    /// not shown marks nothing. A refund dated in a LATER week
    /// still marks its charge — the week fetch pulls those refunds
    /// in on purpose (see PostgrestClient.refundsFromDate).
    /// Build 64 (owner rule): a PENDING refund marks its charge
    /// too — pending refunds count right away, same as pending
    /// charges. Dec 3, 2026 — T-08: a refund in
    /// `spendingSplitRefundIds` marks its charge only when the
    /// two share a week — a decided-to-spending split refund nets
    /// in the REFUND's dated week, like an unlinked refund, never
    /// against the purchase, so a cross-week one must not mark
    /// the purchase's week (the mark must agree with the total);
    /// a same-week one nets in this week, so it marks as usual.
    public static func refundedChargeIds(
        loaded: [Transaction],
        shown: [Transaction],
        spendingSplitRefundIds: Set<UUID> = []
    ) -> Set<UUID> {
        let shownById = Dictionary(uniqueKeysWithValues: shown.map { ($0.id, $0) })
        let refunded = Set(loaded.compactMap { tx -> UUID? in
            guard tx.kind == .refund, !tx.isInTrash, tx.state != .reversed,
                  let purchaseId = tx.originalPurchaseId,
                  let charge = shownById[purchaseId] else { return nil }
            if spendingSplitRefundIds.contains(tx.id) {
                guard MoneyFormat.sunday(for: tx.date) == MoneyFormat.sunday(for: charge.date) else { return nil }
            }
            return purchaseId
        })
        return Set(shown.map(\.id)).intersection(refunded)
    }

    /// Refund amounts linked to the shown charges, for refunds that
    /// are NOT themselves in the shown list: the week list is
    /// spending-only, so a linked refund is not a row, but the
    /// week's total must still net it out. Keyed by the charge's
    /// id. Only refunds not in `shown` are included — a refund
    /// that IS shown is already subtracted by `spendingTotal`'s
    /// refund arm, so nothing is subtracted twice.
    /// Build 64 (owner rule): PENDING refunds are included —
    /// they count right away. Only trashed and reversed refunds
    /// are left out. Whether the amount actually nets against
    /// spending is decided by `spendingTotal` (a refund on a
    /// fund charge goes back to the fund, never to spending),
    /// which clamps each charge's hidden amount to that charge's
    /// net contribution.
    /// Split purchases (owner, Dec 1, 2026): refunds in
    /// `excludingRefundIds` — a split-refund still pending review,
    /// decided to come off Tzedaka, or decided to spending (which
    /// nets in its own dated week, never here — Dec 3, 2026,
    /// T-08) — net nothing against spending here, so they are left
    /// out (the shown-refund arm in `spendingTotal` skips the same
    /// ids, except the decided-spending ones, which it nets as
    /// unlinked).
    public static func hiddenLinkedRefundAmounts(
        loaded: [Transaction],
        shown: [Transaction],
        excludingRefundIds: Set<UUID> = []
    ) -> [UUID: Int] {
        let shownIds = Set(shown.map(\.id))
        var byPurchase: [UUID: Int] = [:]
        for tx in loaded where tx.kind == .refund && !tx.isInTrash && tx.state != .reversed {
            guard !shownIds.contains(tx.id), !excludingRefundIds.contains(tx.id), let purchaseId = tx.originalPurchaseId else { continue }
            byPurchase[purchaseId, default: 0] += abs(tx.amountCents)
        }
        return byPurchase.filter { shownIds.contains($0.key) }
    }

    /// The spending total over `shown` (week mode's "Spent"
    /// header figure; the normal list Total is the plain
    /// signed sum of shown rows): the owner's
    /// rule (build 64, Nov 23, 2026), NOT the audit's fund-first
    /// logic:
    /// - A charge counts `amount − fund_allocation` (gross for a
    ///   plain charge; for a split charge, only its Spending part
    ///   — see below).
    /// - A fund charge counts `amount − fund_allocation` = 0: the
    ///   whole charge is covered by the fund, so it is not
    ///   weekly spending.
    /// - A refund linked to a charge nets against that charge's
    ///   contribution, CUMULATIVE and CAPPED at the charge — two
    ///   partial refunds ($30 + $30 on a $50 charge) net $50,
    ///   order-independent, never more. A refund on a fund
    ///   charge nets 0 (its contribution is 0): it goes back to
    ///   the fund, not to spending.
    /// - A refund with no linked charge in `shown` (unlinked, or
    ///   its purchase is not shown) nets in full, like the
    ///   server's unlinked-refund rule.
    /// - PENDING refunds count right away, same as pending
    ///   charges; trashed and reversed rows never count.
    /// - Split purchases (owner, Dec 1, 2026): a split charge
    ///   counts only its Spending part (see SplitMath) — the
    ///   Tzedaka part never touches spending. A refund on a split
    ///   charge in `nonSpendingRefundIds` — still pending review,
    ///   or decided to come off Tzedaka — nets NOTHING against
    ///   spending. A refund in `spendingSplitRefundIds` — decided
    ///   to spending — nets like an UNLINKED refund, in the
    ///   refund's dated week (Dec 3, 2026 — T-08, the server's
    ///   rule: the compute-week walk skips split purchases and
    ///   nets decided split refunds with the unlinked walk):
    ///   never against the purchase, never capped at the Spending
    ///   part — so in this week's list it nets in full when the
    ///   refund is shown here, and never when it is dated in a
    ///   later week (the hidden arm excludes it).
    /// - The total is floored at 0.
    public static func spendingTotal(
        shown: [Transaction],
        linkedRefundAmounts: [UUID: Int] = [:],
        splitParts: [UUID: [SplitAllocation]] = [:],
        nonSpendingRefundIds: Set<UUID> = [],
        spendingSplitRefundIds: Set<UUID> = []
    ) -> Int {
        /// A charge's net contribution to weekly spending:
        /// gross minus whatever the fund covers (0 for a plain
        /// charge, the whole amount for a fund charge).
        /// Event funds (owner, Nov 28, 2026 — core): a charge
        /// tagged to an event fund contributes 0 — it counts
        /// against the fund, not the week (same rule as the
        /// server engine's chargeContribution).
        /// Split purchases (owner, Dec 1, 2026): a split charge
        /// contributes only its Spending part.
        func netContribution(of tx: Transaction) -> Int {
            guard tx.eventFundId == nil else { return 0 }
            let parts = SplitMath.parts(for: tx.id, in: splitParts)
            if !parts.isEmpty {
                return SplitMath.spendingCents(for: tx, parts: parts)
            }
            return max(0, tx.amountCents - tx.fundAllocationCents)
        }
        let live = shown.filter {
            !$0.isInTrash && $0.state != .reversed
                && ($0.kind == .charge || $0.kind == .fundCharge || $0.kind == .refund)
        }
        // Each shown charge's contribution, and the running total.
        var contributionByPurchase: [UUID: Int] = [:]
        var total = 0
        for tx in live where tx.kind == .charge || tx.kind == .fundCharge {
            let contribution = netContribution(of: tx)
            contributionByPurchase[tx.id] = contribution
            total += contribution
        }
        // Linked refunds, cumulative per purchase: the hidden
        // amounts (refunds not themselves shown) plus the shown
        // refund rows linked to a shown charge. Each purchase
        // nets at most its own contribution. A refund on a split
        // charge whose review is still pending nets nothing yet.
        // A decided-to-spending split refund (Dec 3, 2026 — T-08)
        // never takes this arm: it nets as an unlinked refund in
        // the refund's dated week, in full, so it falls through
        // to `unlinkedRefundTotal` below.
        var refundedByPurchase: [UUID: Int] = [:]
        for (purchaseId, amount) in linkedRefundAmounts where contributionByPurchase[purchaseId] != nil {
            refundedByPurchase[purchaseId, default: 0] += amount
        }
        var unlinkedRefundTotal = 0
        for tx in live where tx.kind == .refund {
            guard !nonSpendingRefundIds.contains(tx.id) else { continue }
            if spendingSplitRefundIds.contains(tx.id) {
                // Decided to spending (T-08): net in full, like an
                // unlinked refund — in this week's total only when
                // the refund itself is shown here (i.e. dated in
                // this week); the hidden arm never feeds it.
                unlinkedRefundTotal += abs(tx.amountCents)
            } else if let purchaseId = tx.originalPurchaseId,
               contributionByPurchase[purchaseId] != nil {
                refundedByPurchase[purchaseId, default: 0] += abs(tx.amountCents)
            } else {
                // Unlinked, or its purchase is not shown: nets in
                // full (the server's unlinked-refund rule); the
                // floor at 0 below is the cap.
                unlinkedRefundTotal += abs(tx.amountCents)
            }
        }
        for (purchaseId, refunded) in refundedByPurchase {
            total -= min(refunded, contributionByPurchase[purchaseId] ?? 0)
        }
        total -= unlinkedRefundTotal
        return max(0, total)
    }
}
