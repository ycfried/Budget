// TransactionDedupe.swift — build 58 (owner, Nov 22, 2026).
//
// Two rules, pinned here so the app and the server cannot drift
// apart again:
//
// 1. PENDING COUNTS TOWARD TOTALS (owner, Nov 22 ~12:20: "pending
//    transactions should count towards the totals.. people want the
//    total to be as accurate as possible to the minute.. most
//    pending transactions post after a day, two three.. people need
//    to know this minute what to expect.. if a pending transaction
//    ever disappears then it should be auto reversed.. I notice
//    charity doesn't count something pending").
//    The server already counts provisional charges in week math
//    (compute-week chargeContribution — provisional charges count;
//    only provisional REFUNDS are excluded, and only until they
//    post). The charity side was the gap: the ingest hook
//    (accrueCharityForIncomeTx) and the charity trigger
//    (reclassify-income-accrual.sql) were verified-only, so a
//    pending income row accrued nothing. Both are widened in build
//    58 to accrue for provisional income too, and the existing
//    reverse branches (exclude / reclassify-away) deduct it when
//    the pending income disappears — the auto-reverse.
//    `countsTowardSpending` and `accruesCharity` below are the
//    client-side mirror of those server rules, so the list and the
//    feed can be reasoned about (and tested) without a live DB.
//
// 2. SAME-SOURCE DUPLICATES NEVER SHOW TWICE (owner, Nov 22 ~12:21:
//    "The code/system should automatically pick this up and avoid
//    it from showing up to begin with"). Two Amazon pairs in the
//    live household were the same alert ingested twice — both rows
//    source amex_alert, identical dedupe_hash, no bank row. The
//    ingestion guard (canonical.ts findExistingSameHash) stops new
//    ones; `byHash` is the display safety net: even if two rows
//    with one dedupe_hash exist in the database, the list shows
//    one. The bank+email merge rule is untouched (same date +
//    amount + similar merchant, one EMAIL + one BANK = one
//    transaction, bank row kept) and so is the TOIREMORG
//    never-merge rule (different merchants, different hashes —
//    never one group).

import Foundation

public extension Transaction {
    /// Whether this row counts toward the week's spending total.
    /// Mirrors compute-week (engine.mjs isExcludedFromMath /
    /// chargeContribution): a charge / fund charge that is not
    /// excluded and not reversed counts — INCLUDING provisional
    /// (pending) charges. A provisional REFUND counts nothing
    /// (it restores nothing until it posts), and neither do
    /// payments, cashback, transfers, income, or charity rows.
    var countsTowardSpending: Bool {
        guard !excluded, !isInTrash, state != .reversed else { return false }
        return kind == .charge || kind == .fundCharge
    }

    /// Whether this row accrues charity at the household rate.
    /// Mirrors the charity trigger (reclassify-income-accrual.sql
    /// v4) and the ingest hook (accrueCharityForIncomeTx): kind
    /// income, not excluded, state verified OR provisional (v4 —
    /// pending income accrues immediately), dated on/after
    /// 2026-11-01, with a nonzero amount. A row that stops
    /// matching (excluded, reclassified away) has its accrual
    /// reversed by the trigger — the auto-reverse.
    var accruesCharity: Bool {
        guard kind == .income else { return false }
        guard !excluded, !isInTrash else { return false }
        guard state == .verified || state == .provisional else { return false }
        guard date >= "2026-11-01" else { return false }
        return amountCents != 0
    }
}

/// Display safety net for same-dedupe_hash duplicates: collapse
/// rows that share one dedupe_hash to a single row, so two rows for
/// one purchase never show as two rows in the list — even if both
/// still exist in the database (the server cleanup removes them;
/// this keeps the list correct meanwhile). The kept row is the
/// best one: a verified row over a provisional one, a bank (Plaid)
/// row over any other source, then the earliest created. Rows
/// without a hash (empty string) cannot be grouped, so they are
/// always kept. Input order is preserved — the kept row stays
/// where the first row of its group was.
///
/// Owner, Nov 29, 2026 — two identical Plaid purchases are two
/// REAL purchases: flag for review, never auto-resolve. Two rows
/// with the same hash are therefore NOT collapsed when they are
/// provably distinct provider records: same source, both carrying
/// a non-empty provider ID (`plaidTransactionId ?? externalId`),
/// and the IDs differ. That is the live AMAZON $9.53 pair (Nov 26,
/// 2026): same hash, two different `plaid_transaction_id`s, the
/// pair resolved Separate — the old collapse hid the second row
/// even after the resolution, so the feed showed one. When either
/// provider ID is missing, the rows may be the same ingestion, so
/// the old collapse applies (the Nov 22 safety net for the same
/// alert ingested twice and the email+bank pair).
public enum TransactionDedupe {
    public static func byHash(_ rows: [Transaction]) -> [Transaction] {
        // One subgroup per purchase, grouped by hash. A row joins
        // the first subgroup it is the same purchase as — i.e. it
        // is not a distinct purchase from ANY member of that
        // subgroup. A row distinct from every subgroup of its hash
        // starts its own subgroup and is kept too. Subgroups are
        // per-hash, so rows of different hashes never interact.
        // The kept row of a subgroup is its best row (see
        // `prefers`); the rest are hidden.
        var membersByHash: [String: [[Int]]] = [:]
        for (index, row) in rows.enumerated() {
            let hash = row.dedupeHash
            guard !hash.isEmpty else { continue }
            var subgroups = membersByHash[hash] ?? []
            if let at = subgroups.firstIndex(where: { members in
                members.allSatisfy { !isDistinctPurchase(row, rows[$0]) }
            }) {
                subgroups[at].append(index)
            } else {
                subgroups.append([index])
            }
            membersByHash[hash] = subgroups
        }
        var keptIndices = Set<Int>()
        for subgroups in membersByHash.values {
            for members in subgroups {
                let best = members.reduce(members[0]) { current, candidate in
                    prefers(rows[candidate], over: rows[current]) ? candidate : current
                }
                keptIndices.insert(best)
            }
        }
        return rows.enumerated().filter { index, row in
            row.dedupeHash.isEmpty || keptIndices.contains(index)
        }.map { $0.element }
    }

    /// True when `a` and `b` are provably two different purchases:
    /// same source, both carrying a non-empty provider record ID,
    /// and the IDs differ. A pending Plaid row and its posted
    /// version are one database row (the server updates the pending
    /// row in place on posting), so they never meet here as two
    /// rows. Cross-source pairs (email + bank) are never distinct
    /// by this test — they are one purchase seen twice, and the
    /// bank+email merge rule owns them.
    static func isDistinctPurchase(_ a: Transaction, _ b: Transaction) -> Bool {
        guard a.source == b.source else { return false }
        guard let idA = providerId(a), let idB = providerId(b) else { return false }
        return idA != idB
    }

    /// The provider's own record ID for this row: the Plaid
    /// transaction id for bank rows (`external_id` holds the same
    /// value), the alert id for email rows. Nil when the row
    /// carries no provider id (manual / CSV rows).
    static func providerId(_ row: Transaction) -> String? {
        let raw = row.plaidTransactionId ?? row.externalId
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return raw
    }

    /// True when `candidate` should replace `current` as the kept
    /// row for one dedupe_hash. Verified beats provisional;
    /// a bank row beats any other source; otherwise the earliest
    /// created wins (the original row, not the duplicate).
    static func prefers(_ candidate: Transaction, over current: Transaction) -> Bool {
        let candidateState = stateRank(candidate.state)
        let currentState = stateRank(current.state)
        if candidateState != currentState { return candidateState < currentState }
        let candidateSource = sourceRank(candidate.source)
        let currentSource = sourceRank(current.source)
        if candidateSource != currentSource { return candidateSource < currentSource }
        if candidate.createdAt != current.createdAt { return candidate.createdAt < current.createdAt }
        return candidate.id.uuidString < current.id.uuidString
    }

    private static func stateRank(_ state: TransactionState) -> Int {
        switch state {
        case .verified: return 0
        case .provisional: return 1
        case .excluded: return 2
        case .reversed: return 3
        }
    }

    private static func sourceRank(_ source: TransactionSource) -> Int {
        source == .plaid ? 0 : 1
    }
}
