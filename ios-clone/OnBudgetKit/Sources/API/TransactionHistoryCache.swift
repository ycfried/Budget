// OnBudgetKit — TransactionHistoryCache.swift
//
// Speed (owner, Dec 15, 2026 — load only what's necessary): the
// whole transaction history was fetched once per screen — the
// Funds tab, the Review page (its own FundsViewModel instance) and
// the Transactions tab (filter-card list + search corpus) each ran
// their own `fetchAllPages` over the same rows, so a cold start
// paid for the same history up to three times and a tab switch
// inside a minute paid again. This cache is the ONE shared copy:
//
//   * Passive readers (Review entry, Transactions search corpus /
//     filter cards / Tzedaka list) reuse a copy younger than the
//     TTL (60s — the same window the Funds/Review re-entry guards
//     already use) and join a fetch already in flight instead of
//     starting a second one.
//   * Forced readers (Funds pull-to-refresh / full refresh, Review
//     post-resolve refresh, export) ignore the stored copy and
//     fetch fresh — but still join an in-flight fetch, so three
//     screens refreshing at once cost one history fetch, not three.
//   * `invalidate()` is called on every transaction mutation and
//     every bank/email sync: the stored copy drops and an
//     in-flight fetch is unregistered, so its (pre-mutation) rows
//     are never stored and never joined by a later reader. The
//     fetch's own waiters still receive its rows — they asked
//     before the mutation landed, and their screens' post-mutation
//     refreshes replace them (the Xfinity lesson: a post-mutation
//     reload must never READ a pre-mutation snapshot as fresh).
//
// The canonical row order is `allTransactions` order (date desc,
// created_at desc). A screen that historically sorted differently
// (Funds: date desc, id desc) re-sorts its copy — sorting a few
// hundred rows is free next to a network round trip, and the
// visible order never changes.
//
// MainActor-isolated like the view models that own it; the fetch
// itself suspends off-actor inside the supplied closure. A failed
// fetch stores nothing and every joiner sees the same error — a
// partial history is never cached as if it were whole.

import Foundation

@MainActor
public final class TransactionHistoryCache {
    /// The app-wide instance the Funds / Review / Transactions
    /// view models share. Tests build their own.
    public static let shared = TransactionHistoryCache()

    /// How long a stored copy counts as fresh for passive
    /// readers. 60s matches the Funds/Review re-entry guards:
    /// inside that window those screens already show last-known
    /// figures without refetching, so the cache never makes a
    /// screen staler than its own guard already allowed.
    public static let defaultTTL: TimeInterval = 60

    private let ttl: TimeInterval
    private let now: () -> Date

    /// One stored copy: rows plus the stamp identifying the fetch
    /// that produced them, so a screen holding an older copy can
    /// tell it apart from the current one without comparing rows.
    public struct Entry: Sendable {
        public let householdId: UUID
        public let rows: [Transaction]
        public let stamp: UUID
        public let fetchedAt: Date
    }

    private var entry: Entry?
    /// The fetch currently registered as joinable. `invalidate()`
    /// and a newer forced fetch unregister it; the task itself
    /// keeps running for its existing waiters.
    private var inFlight: (householdId: UUID, stamp: UUID, task: Task<[Transaction], Error>)?

    public init(ttl: TimeInterval = TransactionHistoryCache.defaultTTL, now: @escaping () -> Date = Date.init) {
        self.ttl = ttl
        self.now = now
    }

    /// The stored copy when it belongs to `householdId` and is
    /// still inside the TTL — no fetch, no waiting. Screens that
    /// have a cheaper dedicated query when cold (Trash) peek
    /// first and only fall back to that query on a miss.
    public func freshEntry(householdId: UUID) -> Entry? {
        guard let entry, entry.householdId == householdId,
              now().timeIntervalSince(entry.fetchedAt) < ttl else { return nil }
        return entry
    }

    /// The whole history for a household: the fresh stored copy
    /// for a passive reader, a joined in-flight fetch when one is
    /// registered for this household, or a new fetch through
    /// `fetch` (which must return the canonical
    /// `allTransactions` order). `forceRefresh` skips the stored
    /// copy — explicit refreshes and exports always read the
    /// server — but still joins an in-flight fetch.
    public func history(
        householdId: UUID,
        forceRefresh: Bool = false,
        fetch: @escaping @Sendable () async throws -> [Transaction]
    ) async throws -> Entry {
        if !forceRefresh, let fresh = freshEntry(householdId: householdId) {
            return fresh
        }
        if let inFlight, inFlight.householdId == householdId {
            let rows = try await inFlight.task.value
            // The fetch may have been unregistered mid-flight
            // (invalidate / a newer forced fetch): its rows are
            // still this caller's answer, but the stamp says
            // which fetch they came from, and nothing was stored
            // under it unless it stayed registered (see below).
            if let entry, entry.stamp == inFlight.stamp {
                return entry
            }
            return Entry(householdId: householdId, rows: rows, stamp: inFlight.stamp, fetchedAt: now())
        }
        let stamp = UUID()
        let task = Task { try await fetch() }
        inFlight = (householdId, stamp, task)
        do {
            let rows = try await task.value
            let fetched = Entry(householdId: householdId, rows: rows, stamp: stamp, fetchedAt: now())
            // Store only while still registered: an invalidate()
            // or a newer fetch during the flight means these rows
            // may predate a mutation and must not become the copy
            // later screens read as fresh.
            if inFlight?.stamp == stamp {
                entry = fetched
                inFlight = nil
            }
            return fetched
        } catch {
            if inFlight?.stamp == stamp {
                inFlight = nil
            }
            throw error
        }
    }

    /// Drop the stored copy and unregister any in-flight fetch.
    /// Called after every transaction mutation and every
    /// bank/email sync, before the mutating screen's own reload —
    /// so no screen can read pre-mutation rows as fresh, and the
    /// reload's forced fetch starts a new, joinable flight.
    public func invalidate() {
        entry = nil
        inFlight = nil
    }
}
