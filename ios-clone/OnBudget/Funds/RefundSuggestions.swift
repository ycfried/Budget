import Foundation
import OnBudgetKit

/// Client-side refund-link suggestions — a direct port of
/// `refundSuggestions.mjs` (live web v66) plus its `REFUND_SUGGESTION_REASONS`.
///
/// Matching mirrors the server matcher (`supabase/refund-linking.sql`):
/// same card suffix (a missing suffix never matches), purchase on or
/// before the refund, within 90 days, and the refund must fit in what
/// the purchase has left to refund (linked live refunds count against
/// it — a fully refunded purchase is never suggested). Merchant
/// matching: normalized names equal, one contains the other, or a
/// confirmed alias pair. A dismissed (refund, purchase) pair never
/// reappears.
///
/// NO PARTIAL SUGGESTIONS (owner, Dec 2, 2026 — redirect after
/// the Refund Links flood): a smaller refund against a bigger
/// purchase is never suggested. Only exact-amount matches are
/// suggested (same merchant, or a different merchant with its
/// warning). A refund with no exact match gets a "Link to a
/// purchase" picker instead: same-merchant charges the refund
/// could belong to, newest first — tapping one links it, and a
/// bigger purchase just counts as a partial (the server fit check
/// is the guard).
///
/// Suggestions are GROUPED by refund — one card per refund, not one
/// card per (refund, purchase) pair — so the Review count counts
/// refunds with suggestions, not pairs.
///
/// NOTHING here links anything — Link calls the `link_refund` RPC,
/// whose server-side fit check stays the guard.

public enum RefundSuggestionReason: String, Equatable, CaseIterable {
    case onlyMatch = "only-match"
    case exactMulti = "exact-multi"
    case differentMerchant = "different-merchant"

    /// Exact reason strings from `REFUND_SUGGESTION_REASONS`
    /// (`refundSuggestions.mjs`).
    public var text: String {
        switch self {
        case .onlyMatch:
            return "Only one purchase matches — same amount, card, and place."
        case .exactMulti:
            return "Same amount, card, and place on more than one purchase — the app can't tell them apart."
        case .differentMerchant:
            return "Same amount and card, different place — check this is the right purchase before linking."
        }
    }
}

public struct RefundSuggestion: Equatable, Identifiable {
    public let refund: Transaction
    public let purchase: Transaction
    public let reason: RefundSuggestionReason

    public var id: String { "\(refund.id.uuidString)|\(purchase.id.uuidString)" }

    public init(refund: Transaction, purchase: Transaction, reason: RefundSuggestionReason) {
        self.refund = refund
        self.purchase = purchase
        self.reason = reason
    }
}

/// One refund already linked to its purchase (owner, Dec 2, 2026
/// — Linked Refunds on Review): read-only history for the Decided
/// tab. The purchase is looked up from the same whole-history load;
/// a missing purchase (deleted) still shows the refund, with no
/// purchase line — a linked refund is never hidden.
public struct LinkedRefund: Equatable, Identifiable {
    public let refund: Transaction
    public let purchase: Transaction?

    public var id: UUID { refund.id }

    public init(refund: Transaction, purchase: Transaction?) {
        self.refund = refund
        self.purchase = purchase
    }

    /// How much of the purchase the refund covers (Dec 4, 2026 —
    /// owner, vacation fix; Dec 5, 2026 — audit P3, three-way):
    /// "Partial refund" when the refund is less than the purchase,
    /// "Full refund" when it covers the whole purchase, "More than
    /// the purchase" when it is larger. The refund amount is
    /// negative, the purchase positive. Nil when the purchase is
    /// gone (deleted) — the row shows no purchase line then.
    public var coverageLabel: String? {
        guard let purchase else { return nil }
        let refundCents = abs(refund.amountCents)
        if refundCents < purchase.amountCents { return "Partial refund" }
        if refundCents == purchase.amountCents { return "Full refund" }
        return "More than the purchase"
    }
}

public enum LinkedRefunds {
    /// Linked refunds from the whole-history load, newest refund
    /// first. A refund counts when it is live (not excluded,
    /// reversed, or trashed) and carries `originalPurchaseId` —
    /// the same live-row filter `loadRefundSuggestions` applies to
    /// unlinked refunds. The purchase is whatever row the link
    /// points at, even if it has since been excluded — the link is
    /// history, and the row still says what it was linked to.
    public static func compute(transactions: [Transaction]) -> [LinkedRefund] {
        let byId = Dictionary(uniqueKeysWithValues: transactions.map { ($0.id, $0) })
        return transactions
            .filter {
                $0.kind == .refund && $0.originalPurchaseId != nil && !$0.excluded
                    && $0.state != .excluded && $0.state != .reversed
            }
            .sorted {
                if $0.date != $1.date { return $0.date > $1.date }
                return $0.id.uuidString < $1.id.uuidString
            }
            .map { refund in
                LinkedRefund(refund: refund, purchase: refund.originalPurchaseId.flatMap { byId[$0] })
            }
    }
}

/// One unlinked refund and all of its candidate purchases, shown as
/// a single card in Review. The section count and the Review badge
/// count groups, not pairs.
public struct RefundSuggestionGroup: Equatable, Identifiable {
    public let refund: Transaction
    /// Exact first, then different-merchant; newest purchase first
    /// within each kind.
    public let candidates: [RefundSuggestion]
    /// "Link to a purchase" picker: same-merchant charges this refund
    /// could belong to, newest first. Only filled when there is no
    /// same-merchant exact match — a refund with an exact match has
    /// nothing to pick from.
    public let pickerCandidates: [Transaction]

    public var id: UUID { refund.id }

    public var exactMatches: [RefundSuggestion] {
        candidates.filter { $0.reason == .onlyMatch || $0.reason == .exactMulti }
    }

    public var differentMerchantMatches: [RefundSuggestion] {
        candidates.filter { $0.reason == .differentMerchant }
    }

    /// More than one exact purchase matches — the candidates are
    /// identical in every way the app can see, so the card must say
    /// so plainly and offer Leave Unlinked instead of presenting
    /// "pick the right one" as if the answer were visible.
    public var hasExactMulti: Bool { exactMatches.count > 1 }

    public init(refund: Transaction, candidates: [RefundSuggestion], pickerCandidates: [Transaction] = []) {
        self.refund = refund
        self.candidates = candidates
        self.pickerCandidates = pickerCandidates
    }
}

public enum RefundSuggestions {
    /// Same normalization as `canonical.ts` normalizeMerchant: UPPER,
    /// trimmed, whitespace collapsed.
    public static func normalizeMerchant(_ merchant: String) -> String {
        merchant.uppercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Same rule as `canonical.ts` merchantsRelated: names that differ
    /// but one contains the other (and both are at least 4 chars).
    /// Identical names return false here — equality is checked separately.
    public static func merchantsRelated(_ a: String, _ b: String) -> Bool {
        let na = normalizeMerchant(a)
        let nb = normalizeMerchant(b)
        guard !na.isEmpty, !nb.isEmpty, na != nb else { return false }
        guard na.count >= 4, nb.count >= 4 else { return false }
        return na.contains(nb) || nb.contains(na)
    }

    /// Confirmed alias pairs, as read from `merchant_aliases`.
    public static func aliasSet(from rows: [MerchantAlias]) -> Set<String> {
        var set = Set<String>()
        for row in rows {
            let x = normalizeMerchant(row.nameA)
            let y = normalizeMerchant(row.nameB)
            guard !x.isEmpty, !y.isEmpty else { continue }
            set.insert("\(x)|\(y)")
            set.insert("\(y)|\(x)")
        }
        return set
    }

    public static func merchantMatches(_ a: String, _ b: String, aliasSet: Set<String>) -> Bool {
        let na = normalizeMerchant(a)
        let nb = normalizeMerchant(b)
        guard !na.isEmpty, !nb.isEmpty else { return false }
        if na == nb { return true }
        if merchantsRelated(a, b) { return true }
        return aliasSet.contains("\(na)|\(nb)")
    }

    /// What a purchase still has left to refund: its amount minus live
    /// refunds already linked to it. Only positive room is a candidate.
    public static func remainingRefundRoom(purchaseAmountCents: Int, linkedTotalCents: Int) -> Int {
        purchaseAmountCents - linkedTotalCents
    }

    private static func daysBefore(_ isoDate: String, _ days: Int) -> String? {
        guard let date = MoneyFormat.date(from: isoDate) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        guard let shifted = calendar.date(byAdding: .day, value: -days, to: date) else { return nil }
        return MoneyFormat.dateString(from: shifted)
    }

    /// Compute suggestion groups for unlinked refunds.
    /// - refunds: kind `refund`, `originalPurchaseId` nil, not
    ///   excluded/reversed (amount negative).
    /// - purchases: kind `charge` / `fund_charge`, not excluded/reversed.
    /// - linkedTotals: purchase id → sum of |amount| of live linked refunds.
    /// Groups sorted by refund date (newest first); inside a group,
    /// exact before different-merchant, then purchase date (newest
    /// first). A refund that never had a candidate or picker charge
    /// still produces a group (owner, Dec 15, 2026 — every unlinked
    /// refund surfaces for a destination choice); a refund whose
    /// every would-be candidate/picker pair was dismissed produces
    /// none — the dismissal was the user's decision, and a dismissed
    /// pair never reappears, fallback picker included. Only
    /// exact-amount matches are suggested — a smaller refund against
    /// a bigger purchase is picker material only, never a suggestion.
    public static func compute(
        refunds: [Transaction],
        purchases: [Transaction],
        aliases: [MerchantAlias],
        dismissals: [RefundLinkDismissal],
        linkedTotals: [UUID: Int]
    ) -> [RefundSuggestionGroup] {
        let aliasSet = aliasSet(from: aliases)
        let dismissed = Set(dismissals.map { "\($0.refundId.uuidString)|\($0.purchaseId.uuidString)" })
        var groups: [RefundSuggestionGroup] = []
        for refund in refunds {
            guard refund.amountCents < 0 else { continue }
            let refundAbs = abs(refund.amountCents)
            guard let since = daysBefore(refund.date, 90) else { continue }
            var exact: [Transaction] = []
            var differentMerchant: [Transaction] = []
            var picker: [Transaction] = []
            // A pair the user dismissed that WOULD have been a
            // candidate/picker charge: if nothing undismissed is
            // left, the refund stays off Review (the dismissal was
            // the decision) instead of resurfacing as a bare
            // destination card under the Dec 15 rule below.
            var dismissedWouldBeOption = false
            for purchase in purchases {
                guard purchase.amountCents > 0 else { continue }
                // Same card; a missing suffix on either side never matches
                // (same rule as link_refund P2-N8 / auto_link_refund).
                guard !refund.cardSuffix.isEmpty, !purchase.cardSuffix.isEmpty,
                      refund.cardSuffix == purchase.cardSuffix else { continue }
                guard purchase.date <= refund.date, purchase.date >= since else { continue }
                let isDismissed = dismissed.contains("\(refund.id.uuidString)|\(purchase.id.uuidString)")
                let room = remainingRefundRoom(
                    purchaseAmountCents: purchase.amountCents,
                    linkedTotalCents: linkedTotals[purchase.id] ?? 0
                )
                guard room > 0 else { continue }
                let namesMatch = merchantMatches(refund.merchant, purchase.merchant, aliasSet: aliasSet)
                if refundAbs == purchase.amountCents {
                    // An exact match is only suggested when the refund
                    // fits in what the purchase has left — a fully
                    // refunded purchase is never suggested.
                    guard refundAbs <= room else { continue }
                    if isDismissed { dismissedWouldBeOption = true }
                    else if namesMatch { exact.append(purchase) } else { differentMerchant.append(purchase) }
                } else if namesMatch, purchase.amountCents >= refundAbs {
                    // No partial suggestions: a smaller refund against
                    // a bigger purchase is picker material only, never
                    // a suggestion. The picker lists it; the server fit
                    // check stays the guard when it is tapped.
                    if isDismissed { dismissedWouldBeOption = true }
                    else { picker.append(purchase) }
                }
            }
            let newestFirst: (Transaction, Transaction) -> Bool = {
                if $0.date != $1.date { return $0.date > $1.date }
                return $0.id.uuidString < $1.id.uuidString
            }
            var candidates: [RefundSuggestion] = []
            if exact.count == 1 {
                candidates.append(RefundSuggestion(refund: refund, purchase: exact[0], reason: .onlyMatch))
            } else {
                for purchase in exact.sorted(by: newestFirst) {
                    candidates.append(RefundSuggestion(refund: refund, purchase: purchase, reason: .exactMulti))
                }
            }
            for purchase in differentMerchant.sorted(by: newestFirst) {
                candidates.append(RefundSuggestion(refund: refund, purchase: purchase, reason: .differentMerchant))
            }
            // The picker only appears when there is no same-merchant
            // exact match — including after every exact was dismissed.
            // A refund with an exact match has nothing to pick from.
            var pickerCandidates = exact.isEmpty ? picker.sorted(by: newestFirst) : []
            // Dec 15, 2026 ($148.28 Amazon): no exact match and no
            // same-merchant purchase big enough meant NO group at
            // all — the refund was silent in Review. Fall back to
            // same-card purchases big enough to hold it (manual
            // link), and surface the refund so the user can at
            // least choose where the money goes. Dismissed pairs
            // stay out of the fallback too, and when every option
            // the refund ever had was dismissed, no group surfaces
            // at all — dismissing everything was the user's
            // decision, not silence to break.
            if candidates.isEmpty && pickerCandidates.isEmpty {
                let fallback = purchases.filter {
                    $0.amountCents >= refundAbs && $0.cardSuffix == refund.cardSuffix
                        && !$0.cardSuffix.isEmpty && $0.date <= refund.date && $0.date >= since
                        && remainingRefundRoom(purchaseAmountCents: $0.amountCents, linkedTotalCents: linkedTotals[$0.id] ?? 0) >= refundAbs
                }
                pickerCandidates = fallback
                    .filter { !dismissed.contains("\(refund.id.uuidString)|\($0.id.uuidString)") }
                    .sorted(by: newestFirst)
                if pickerCandidates.isEmpty,
                   dismissedWouldBeOption || fallback.count != pickerCandidates.count {
                    continue
                }
            }
            groups.append(RefundSuggestionGroup(refund: refund, candidates: candidates, pickerCandidates: pickerCandidates))
        }
        groups.sort {
            if $0.refund.date != $1.refund.date { return $0.refund.date > $1.refund.date }
            return $0.refund.id.uuidString < $1.refund.id.uuidString
        }
        return groups
    }
}
