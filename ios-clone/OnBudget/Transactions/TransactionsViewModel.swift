import Foundation
import SwiftUI
import OnBudgetKit

/// View model for the Transactions screens (list, filters, detail,
/// actions, Add Purchase / Add Donation, Trash).
///
/// Wiring — every call goes through the typed `OnBudgetKit` API client:
/// - List: `client.postgrest.transactionsPage(householdId:pageSize:)`
///   (fetch `limit + 1`; the probe row proves whether older rows exist).
/// - Manual sync (everyone, build 64 F-19): Plaid bank
///   (`client.functions.plaidSyncAllowingPartialFailure(householdId:)`)
///   AND Gmail email (`client.functions.gmailPoll(householdId:)`,
///   best-effort), one combined toast, then the list reloads.
/// - Charity: `client.rpcs.markTransactionCharity(pTransactionId:)`.
/// - Reclassify: `client.rpcs.reclassifyTransaction(txnId:newKind:reason:)`.
/// - Link / unlink refund: `client.rpcs.linkRefund(pRefundId:pPurchaseId:)`
///   / `client.rpcs.unlinkRefund(pRefundId:)`; candidates are read with
///   `client.postgrest.refundLinkCandidates(...)`.
/// - Delete (hand-written, permanent): `client.rpcs.deleteTransaction(pTransactionId:)`.
/// - Exclude (bank/email/file → Trash): `client.rpcs.excludeTransaction(txnId:reason:)`.
/// - Restore from Trash: `client.rpcs.restoreTransaction(txnId:)` —
///   or `forceRestoreTransaction(txnId:)` for a bank-dropped row
///   with no snapshot, only after the Trash confirm popup
///   (build 44, change 2).
/// - Manual purchase: `client.postgrest.insertTransactions([ManualTransactionInsert])`.
/// - Donation: `client.rpcs.recordCharityGift(...)` (8-arg, idempotent
///   via `p_client_key`; dedupe hash carries a fresh nonce per submit).
/// - Allowance-set state (sync-button treatment):
///   `client.postgrest.householdAllowance(householdId:)`.
///
/// Server refusals are shown through `error.displayMessage` — the
/// specific refusals (week-locked, admin-only, …) keep their plain
/// text; raw server/transport text is mapped to a generic line, never
/// shown (owner report, Nov 11, 2026). Two server defects that affected these
/// screens were fixed live in web PR #62 (Nov 9, 2026) and the native
/// was built to the intended behaviour from the start, so no clone
/// change was needed: (1) merged duplicates now record
/// `pre_exclusion_state` and can be restored from Trash; (2) held
/// refunds release on `status='held'`. A refusal surfaces verbatim.
///
/// All figures displayed are server figures; the client never
/// recomputes week math. The list total is a display sum over the
/// shown rows, but NOT a plain sum of them (Dec 3, 2026 — T-15:
/// the old "shown rows only" line hid the netting): a charge
/// tagged to an event fund contributes 0 (it counts against the
/// fund), a split charge contributes only its Spending part, and
/// in week mode linked refunds that are not themselves shown are
/// netted in through `linkedRefundAmounts` — see
/// `TransactionFilters.shownTotal` / `WeekTransactionsNetting.spendingTotal`.
@MainActor
@Observable
public final class TransactionsViewModel: ClosedWeekConfirming {

    // MARK: - Identity (supplied by the app shell — Auth/Home own them)

    public let client: SupabaseClient
    public let householdId: UUID
    public let isAdmin: Bool
    public let currentUserId: UUID?

    /// The shared whole-history cache (speed, Dec 15, 2026): the
    /// search corpus, filter-card list, Tzedaka list, Trash and
    /// export read the same history the Funds/Review screens
    /// already fetched, instead of each fetching it again.
    /// Injectable for tests; the app shares
    /// `TransactionHistoryCache.shared`.
    public var historyCache: TransactionHistoryCache = .shared

    /// Whole history through the shared cache, in the canonical
    /// `allTransactions` order every consumer here already used.
    private func wholeHistory(forceRefresh: Bool = false) async throws -> TransactionHistoryCache.Entry {
        try await historyCache.history(householdId: householdId, forceRefresh: forceRefresh) { [client, householdId] in
            try await client.postgrest.allTransactions(householdId: householdId)
        }
    }

    /// Called when the list load fails with a dead session — the shell
    /// signs the user out to the sign-in panel ("Sign In Again").
    public var onSignInAgain: (() -> Void)?

    /// Called after a mutation that can change week math succeeds
    /// (reclassify, exclude, delete, refund link, split, fund tag,
    /// expense tag, manual add, sync — owner, Dec 2, 2026: "It
    /// should recompute whenever a change happens, no?"). The shell
    /// wires it to `AppViewModel.requestWeekRecompute()`; nil in
    /// previews/tests, where no recompute runs. Display-only
    /// changes (renames, icon picks) never call it.
    public var onWeekMathChanged: (() -> Void)?

    /// The household's custom fund names (build 43, owner Nov 17,
    /// 2026 — item 16, fund rename propagation): the `fund_names`
    /// map, synced from `appState.fundNames` by the owning view
    /// (TransactionsView). [:] means the defaults. Every
    /// user-facing string below reads through the helpers, never a
    /// hardcoded default name.
    public var fundNames: [String: String] = [:]

    /// The household's event spending funds (owner, Nov 28, 2026 —
    /// core; supabase/event-funds.sql). Loaded best-effort with the
    /// other extras in load(): a failed read leaves the list empty
    /// (the table does not exist until the SQL lands) — the Actions
    /// sheet then simply offers no fund options, never an error.
    public var eventFunds: [EventFund] = []

    /// The funds that are live right now (active + not past their
    /// end date) — the only ones a purchase can be tagged to.
    /// The Savings fund is NOT here: it is not an event fund and
    /// never renders in the event-fund lists — it has its own
    /// card, and the picker offers it first (see
    /// `pickerEventFunds`).
    public var activeEventFunds: [EventFund] {
        let today = TransactionFormatting.nyTodayString()
        return eventFunds.filter { !$0.isSavings && $0.isActive(asOf: today) }
    }

    /// The permanent ledger-backed Savings fund (owner, Dec 1,
    /// 2026 — Savings is a spending fund): the one `kind ==
    /// "savings"` row, when the migration has created it.
    public var savingsFund: EventFund? {
        eventFunds.first(where: \.isSavings)
    }

    /// Extra Spending money left (owner, Dec 20, 2026 — the
    /// WHITE HOUSE $113.88 row): the Actions sheet ALWAYS shows
    /// the Extra Spending option for a purchase, with the
    /// balance and any shortfall in plain words — insufficient
    /// cap must never hide the option. Nil until the detached
    /// row-data load lands it (the sheet then shows the plain
    /// "against the fund" line, never a made-up $0).
    public var extraSpendingRemainingCents: Int?

    /// The funds the Actions sheet's Spending Fund picker offers:
    /// Savings first, then the active event funds. Admin-only and
    /// charge-only at the sheet (see `showEventFundSection`).
    public var pickerEventFunds: [EventFund] {
        var funds: [EventFund] = []
        if let savings = savingsFund { funds.append(savings) }
        funds.append(contentsOf: activeEventFunds)
        return funds
    }

    /// The event funds the Filters sheet offers (Dec 5, 2026 —
    /// Item C, Half 1): the active event funds — the same list a
    /// purchase can be tagged to — so a new fund's filter appears
    /// with no code change and an ended fund's entry drops off
    /// (its rows stay under All). The Savings fund is not here: it
    /// is not an event fund in the filter sense (its rows read
    /// under Extra Spending).
    public var filterableEventFunds: [EventFund] { activeEventFunds }

    /// The name of the event fund a row is tagged to, when it is.
    public func eventFundName(for transaction: Transaction) -> String? {
        guard let id = transaction.eventFundId else { return nil }
        return eventFunds.first(where: { $0.id == id })?.name
    }

    /// Split parts by transaction id (owner, Dec 1, 2026 —
    /// Purchases & Tzedaka only): the household's whole split
    /// list, loaded best-effort with the other extras in
    /// load(). A failed read leaves the map empty (the table
    /// does not exist until the server half lands) — rows then
    /// simply show unsplit, never an error.
    public var splitParts: [UUID: [SplitAllocation]] = [:]

    /// Refund ids that net NOTHING against spending (owner, Dec
    /// 1, 2026): a refund on a split charge whose review is
    /// still pending, or decided to come off Tzedaka. A decided-
    /// 'spending' refund is NOT here — it nets as an unlinked
    /// refund in its own dated week (see
    /// `spendingSplitRefundIds` below). Loaded with the splits above.
    public var nonSpendingRefundIds: Set<UUID> = []

    /// Decided refund destinations by refund id (owner, Dec 16,
    /// 2026 — traceability): the expanded refund row names where
    /// the money went instead of only "Not linked".
    public var refundDestinations: [UUID: RefundDestinationDecision] = [:]

    public func refundDestinationLabel(for transaction: Transaction) -> String? {
        guard let decision = refundDestinations[transaction.id] else { return nil }
        if decision.destination == .eventFund, let fundId = decision.fundId,
           let fund = eventFunds.first(where: { $0.id == fundId }) {
            return fund.name
        }
        return decision.destination.label
    }

    /// Refund ids that net as UNLINKED refunds, in the refund's
    /// dated week (Dec 3, 2026 — T-08, the server's rule): a
    /// refund on a split charge decided to spending. It never nets
    /// against its purchase — not in the shown-refund arm, not in
    /// the hidden arm — so the purchase's week total is untouched
    /// by it, and its Refunded mark shows only when the refund
    /// shares the purchase's week (then it nets in this week).
    /// The refund's own week nets it in full. Loaded with the
    /// splits above.
    public var spendingSplitRefundIds: Set<UUID> = []

    /// The split parts for one row, in sort order — empty when
    /// the row is not split.
    public func splitParts(for transaction: Transaction) -> [SplitAllocation] {
        SplitMath.parts(for: transaction.id, in: splitParts)
    }

    /// True when the row is split between Spending and Tzedaka.
    public func isSplit(_ transaction: Transaction) -> Bool {
        SplitMath.isSplit(transaction.id, in: splitParts)
    }

    /// The funds' CURRENT display names (build 43, item 16).
    public var fundName: String { FundSectionID.fund.displayName(customNames: fundNames) }
    public var charityName: String { FundSectionID.charity.displayName(customNames: fundNames) }
    public var debtName: String { FundSectionID.debt.displayName(customNames: fundNames) }

    // MARK: - List state

    /// Rows fetched so far, date desc, append-only: the first load
    /// fetches `pageSize` rows; each Load More appends the next
    /// `pageSize` via `offset` (owner, Nov 15, 2026 — the list
    /// loads 50 per page). Filters apply client-side to everything
    /// loaded, so a filter/search/sort change needs no refetch and
    /// no reset — the list re-filters from the rows already here.
    /// Memoized (speed, Dec 1, 2026 — the search-typing lag):
    /// `shownTransactions` used to re-run the whole filter +
    /// sort + dedupe pipeline on every access, so every keystroke
    /// (and every toast, sync tick, or logo arrival that
    /// re-rendered the page) paid for a full pass over the loaded
    /// page, several times per frame. The cache is dropped by
    /// the `didSet` on `filters` / `loadedPage` below — the only
    /// two inputs — so it can never go stale.
    public private(set) var loadedPage: [Transaction] = [] {
        didSet {
            invalidateShownCaches()
            // A row leaving the loaded page (delete / trash
            // purge) must not linger in the search corpus and
            // resurrect in search results.
            if loadedPage.count < oldValue.count {
                searchCorpus = nil
                searchCorpusStamp = nil
            }
        }
    }
    private var shownCache: [Transaction]? = nil
    private var allMatchesCache: [Transaction]? = nil
    /// Drop both list caches together — they share inputs
    /// (filters, loaded page, corpus, rules), so clearing
    /// one without the other could show rows the count
    /// disagrees with.
    private func invalidateShownCaches() {
        shownCache = nil
        allMatchesCache = nil
    }
    public private(set) var loadState: LoadState<[Transaction]> = .idle
    /// Per-page fetch AND render size: 25 (owner, Dec 15, 2026).
    /// The list renders exactly one page at first in every mode;
    /// only a manual Load More tap appends the next 25 (owner,
    /// Dec 16, 2026 — the Dec 15 infinite-scroll auto-load at the
    /// bottom looked laggy and could grow the list before the
    /// user asked, so it is gone; Load More is the only way the
    /// render cap grows, apart from a Home-row jump revealing its
    /// target row). Load More never refetches what is already
    /// loaded.
    public private(set) var pageSize: Int = 25
    /// True exactly when the probe row came back on the latest fetch
    /// (older rows exist on the server).
    public private(set) var hasMore: Bool = false

    /// Load More shows only when there is a list to extend (Dec 5,
    /// 2026 — owner: "load more should only exist if there's a long
    /// list and we can't show it all at once… if there are no
    /// transactions the load more button is funny"). An empty result
    /// — no rows at all, or a search/filter that matches nothing —
    /// never shows it, even when older rows are still unloaded:
    /// the probe row proves older rows exist, not that the shown
    /// list can grow. Without this the button sat under an empty
    /// list whenever a no-match search ran over a partially loaded
    /// page (`hasMore` true, `shownTransactions` empty).
    public var showsLoadMore: Bool {
        guard case .loaded = loadState else { return false }
        guard !shownTransactions.isEmpty else { return false }
        // Owner, Dec 15, 2026: the list RENDERS one page (25)
        // at a time in every mode. Rows already in hand beyond
        // the cap (accumulated pages, week/tzedaka sets, search
        // corpus) reveal from cache on Load More; only then
        // does a tap fetch the next server page.
        if allMatches.count > shownTransactions.count { return true }
        if isSearchOrFilterMatching {
            if isSearchingAllHistory { return true }
            if searchCorpus != nil { return false }
            return hasMore
        }
        return hasMore
    }

    /// Search/filter matching over the whole history applies
    /// (owner, Dec 14, 2026): a search or filter is active
    /// and the list is not in week/tzedaka mode (those lists
    /// are already whole).
    private var isSearchOrFilterMatching: Bool {
        filters.isSearchOrFilterActive && !isWeekMode && !isTzedakaMode
    }

    /// Every match for the active search/filter, over the
    /// whole-history corpus when it is in hand (merged with
    /// the loaded page, whose fresher copies win), else over
    /// the loaded page alone. Deduped by hash like the shown
    /// list, so count/total and rows can never disagree.
    public var allMatches: [Transaction] {
        if let cached = allMatchesCache { return cached }
        let source: [Transaction]
        if isSearchOrFilterMatching, let searchCorpus {
            var byId: [UUID: Transaction] = [:]
            for tx in searchCorpus { byId[tx.id] = tx }
            for tx in loadedPage { byId[tx.id] = tx }
            source = Array(byId.values)
        } else {
            source = loadedPage
        }
        // Speed (Dec 15, 2026): the display/fund maps cost a
        // merchant-rule scan per source row and are only read
        // when search text is present — skip building them
        // for plain filter/week/tzedaka lists.
        let searching = !filters.search.trimmingCharacters(in: .whitespaces).isEmpty
        let result = TransactionDedupe.byHash(filters.apply(
            to: source,
            displayNames: searching ? displayNameMap(for: source) : [:],
            fundNames: searching ? fundNameMap(for: source) : [:]))
        allMatchesCache = result
        return result
    }

    /// Fetch the whole history once for search/filter
    /// matching. No-op when no search/filter is active, in
    /// week/tzedaka mode, or the corpus is already in hand /
    /// on its way. A failed fetch leaves the loaded-page
    /// fallback (and raw Load More) in place and retries on
    /// the next search/filter change.
    private func ensureSearchCorpus() {
        guard isSearchOrFilterMatching, searchCorpusTask == nil else { return }
        // Already holding the cache's current copy: nothing to do.
        if searchCorpus != nil,
           let fresh = historyCache.freshEntry(householdId: householdId),
           fresh.stamp == searchCorpusStamp {
            return
        }
        // Warm cache, stale local copy (another screen fetched
        // after a mutation): adopt synchronously, no spinner.
        if let fresh = historyCache.freshEntry(householdId: householdId) {
            adoptSearchCorpus(fresh.rows, stamp: fresh.stamp)
            return
        }
        isSearchingAllHistory = true
        searchCorpusTask = Task { [weak self] in
            guard let self else { return }
            do {
                let entry = try await self.wholeHistory()
                guard !Task.isCancelled else { return }
                self.adoptSearchCorpus(entry.rows, stamp: entry.stamp)
            } catch {
                guard !Task.isCancelled else { return }
                // Fallback stays: loaded page + raw Load More.
            }
            self.isSearchingAllHistory = false
            self.searchCorpusTask = nil
        }
    }

    /// Install whole-history rows as the search corpus
    /// (internal so tests can drive the pagination rules
    /// without a network stub).
    func adoptSearchCorpus(_ rows: [Transaction], stamp: UUID? = nil) {
        searchCorpus = rows
        searchCorpusStamp = stamp
        invalidateShownCaches()
    }

    /// Test seam: put the list in its loaded state with the
    /// given page, as a finished load() would.
    func adoptLoadedPageForTesting(_ rows: [Transaction], hasMore: Bool) {
        loadedPage = rows
        self.hasMore = hasMore
        loadState = .loaded(rows)
        // A finished initial load renders exactly one page,
        // however many rows it brought in hand.
        matchLimit = pageSize
    }
    /// The server filters the currently loaded rows were fetched
    /// with. A filter change that moves this value must refetch —
    /// the loaded rows are the OLD filter's subset, so re-filtering
    /// them client-side would silently drop rows that match the new
    /// filter but were never fetched. Updated on every successful
    /// load (all three paths). Leaving week/tzedaka mode refetches
    /// page 1 (Dec 5, 2026 — audit S2) instead of slicing the
    /// loaded rows, so this is never reset by hand any more.
    private var loadedServerFilters: [PostgrestFilter] = []
    /// A filter-change refetch already queued (coalescing): the
    /// sheet Reset calls clearSearchAndFilters() then filterChanged()
    /// in one breath, and both would otherwise queue a load — the
    /// second load() would just cancel the first.
    private var serverRefetchTask: Task<Void, Never>?

    /// What an in-flight `loadTask` is loading (speed, Nov 30,
    /// 2026 — the week-load stall): a reload for the SAME content
    /// (same mode, same filters) attaches to the running task
    /// instead of cancelling it. Cancelling restarts the fetch
    /// from scratch, so a slow fetch plus two restarts — the
    /// pull-to-refresh and the auto-sync's trailing load, both
    /// firing while the week load was still out — chained into
    /// ~20s of skeletons in Abi's Nov 30 video. A load for
    /// DIFFERENT content still cancels (the old rows are the wrong
    /// data) — only the identical reload attaches. `loadGeneration`
    /// lets a finished task clear `loadTask` / `loadTaskKey` only
    /// when no newer load has taken over since.
    private struct LoadKey: Equatable {
        var weekMode: Bool
        var tzedakaMode: Bool
        var filters: TransactionFilters
    }
    private var loadTaskKey: LoadKey?
    private var loadGeneration = 0

    /// The server-side form of the list's discrete filters (speed,
    /// Nov 30, 2026): pushed into `transactionsPage` so a filtered
    /// page comes back already full of matching rows, instead of
    /// the auto-fill loop fetching up to 9 unfiltered pages to find
    /// 50 matches. Only the discrete filters map — search stays
    /// client-side (its merchant/date/amount/digits matching has no
    /// server equivalent), and the sort must be date-desc, because
    /// the page query orders date desc / created_at desc; any other
    /// sort falls back to unfiltered pages + client-side sort, as
    /// before. Every mapping below is EXACT except P2P, which is a
    /// deliberate SUPERSET (marker set OR name-keyword match — the
    /// caller re-filters with `filters.apply(to:)`, so over-matching
    /// is safe and under-matching would silently drop rows), and
    /// Spending, which is a superset in the same way: the server
    /// fetches all charges and the client drops the fund-tagged
    /// ones (owner, Dec 1, 2026 — a fund charge counts against
    /// its fund, not weekly spending, so it must not appear
    /// under the Spending filter even though the fetch brings
    /// it back).
    private func serverFilters(for f: TransactionFilters) -> [PostgrestFilter] {
        guard f.sort == .dateDesc else { return [] }
        var out: [PostgrestFilter] = []
        switch f.status {
        case .pending: out.append(.equal("state", TransactionState.provisional.rawValue))
        case .posted: out.append(.equal("state", TransactionState.verified.rawValue))
        case .refunds: out.append(.equal("kind", TransactionKind.refund.rawValue))
        case .charity, .tzedaka: out.append(.equal("kind", TransactionKind.charity.rawValue))
        // Build 155 (owner, Dec 8, 2026 — Income filter): exact —
        // kind income only; the client re-filters with apply(to:).
        case .income: out.append(.equal("kind", TransactionKind.income.rawValue))
        case .spending: out.append(.equal("kind", TransactionKind.charge.rawValue))
        case .extraFund: out.append(.equal("kind", TransactionKind.fundCharge.rawValue))
        // Build 140 (owner, Dec 2, 2026 — Excluded filter):
        // trash rows are excluded=true OR state='excluded'
        // (Transaction.isInTrash). No hardcoded excluded=false
        // sits on the page fetch, so this OR is all the server
        // side needs; the client re-filters with apply(to:).
        case .excluded: out.append(.or([
            .equal("excluded", "true"),
            .equal("state", "excluded"),
        ]))
        case .all: break
        }
        // Dec 5, 2026 (Item C — fund filter): the server fetches
        // only the fund's rows, so the page arrives full instead
        // of the auto-fill loop fetching unfiltered pages to find
        // a handful of tagged rows. The client re-filters with
        // `filters.apply(to:)` afterwards, so over-matching would
        // be safe — this is exact.
        if let fundId = f.eventFundId { out.append(.equal("event_fund_id", fundId.uuidString)) }
        if let kind = f.kind { out.append(.equal("kind", kind.rawValue)) }
        if f.month != "all" { out.append(.like("date", "\(f.month)*")) }
        if f.card != "all" { out.append(.equal("card_suffix", f.card)) }
        if f.weekOnly {
            let week = TransactionFormatting.currentWeekBounds()
            out.append(.greaterThanOrEqual("date", week.start))
            out.append(.lessThanOrEqual("date", week.end))
        }
        if !f.fromDate.isEmpty { out.append(.greaterThanOrEqual("date", f.fromDate)) }
        if !f.toDate.isEmpty { out.append(.lessThanOrEqual("date", f.toDate)) }
        if let minCents = f.minCents { out.append(.greaterThanOrEqual("amount_cents", String(minCents))) }
        if let maxCents = f.maxCents { out.append(.lessThanOrEqual("amount_cents", String(maxCents))) }
        if f.p2pOnly {
            out.append(.or([
                .isNull("p2p_method", false),
                .ilike("merchant", "*zelle*"),
                .ilike("merchant", "*paypal*"),
                .ilike("merchant", "*venmo*"),
                .ilike("merchant", "*cash app*"),
                .ilike("merchant", "*cashapp*"),
            ]))
        }
        return out
    }

    /// Refetch page 1 after leaving week/tzedaka mode (Dec 5,
    /// 2026 — audit S2): the old slice took the first page of the
    /// week's / gifts' rows and stood it in for the unfiltered
    /// page 1, so Load More then fetched at a wrong offset —
    /// duplicate rows appended, genuinely unloaded rows skipped.
    /// Correctness beats the no-refetch optimisation: the list
    /// refetches instead. The old rows stay visible until the
    /// refetch lands (the same no-blank pattern as
    /// `refetchIfServerFilterChanged`). Coalesced with it through
    /// `serverRefetchTask` — one Task, one load.
    private func refetchAfterModeExit() {
        guard serverRefetchTask == nil else { return }
        serverRefetchTask = Task { [weak self] in
            self?.serverRefetchTask = nil
            await self?.load()
        }
    }

    /// Refetch page 1 when the server-side part of the filters moved
    /// since the loaded rows were fetched. The old rows are the WRONG
    /// data for the new filter — but the list does NOT blank to the
    /// skeleton (speed, Dec 1, 2026): `filters` has already changed,
    /// so `shownTransactions` immediately re-filters the loaded rows
    /// client-side to the new filter (instant feedback, possibly a
    /// shorter list for a beat), and the refetch swaps in the full
    /// set when it lands. `load()` itself blanks only when nothing
    /// is loaded yet (first load / after a failure). No-op when only
    /// the client-side part changed (search text, or a sort the
    /// server cannot serve).
    private func refetchIfServerFilterChanged() {
        guard serverFilters(for: filters) != loadedServerFilters else { return }
        guard serverRefetchTask == nil else { return }
        serverRefetchTask = Task { [weak self] in
            self?.serverRefetchTask = nil
            await self?.load()
        }
    }
    /// The expense just tagged from the Actions sheet (build 67,
    /// owner Nov 23, 2026): `tagExpense` sets this to the created
    /// expense so the owning view can open the expense editor for
    /// it once the Actions sheet has dismissed. Nil otherwise;
    /// the editor clears it on dismiss.
    public var taggedExpense: RecurringExpense?
    /// The expense draft for the Actions sheet's Expense row
    /// (owner, Dec 1, 2026 — expense-label rule): the editor
    /// opens FIRST, with this draft (name + amount prefilled
    /// from the row, frequency unpicked), and Save tags the row
    /// with the frequency the user picked there. Waiting for the
    /// sheet to finish dismissing, like pendingTaggedExpense —
    /// the editor opens from the Actions sheet's onDismiss, not
    /// from a sleep. A plain close leaves it nil and tags nothing.
    public var pendingExpenseDraft: RecurringExpense?
    /// The draft the editor is showing now (the owning view moves
    /// pendingExpenseDraft here once the Actions sheet has
    /// dismissed); the editor clears it on dismiss.
    public var expenseDraft: RecurringExpense?
    /// The expense tagged in the Actions sheet, waiting for the
    /// sheet to finish dismissing (owner, Nov 25, 2026 — same
    /// fix as build 78 item 9): the editor opens from the
    /// Actions sheet's onDismiss, not from a sleep — presenting
    /// a sheet while another is still dismissing collides, so
    /// the editor waits until the sheet is fully gone. A plain
    /// close (no tag) leaves this nil and opens nothing.
    public var pendingTaggedExpense: RecurringExpense?
    /// Week mode (build 52, owner Nov 20, 2026): the list arrived
    /// from the Spending card / Weekly sheet for ONE week, so the
    /// whole week is loaded at once (no Load More), pre-filtered
    /// to spending, and the header count/total reflect the full
    /// week — the same whole-history principle as the Tzedaka $37
    /// fix. Cleared by "Clear Search and Filters" (back to the
    /// normal paged list).
    public private(set) var isWeekMode: Bool = false
    /// Tzedaka mode (build 65, owner Nov 23, 2026): the list
    /// arrived from the Home Tzedaka sheet, so the full history is
    /// loaded at once (no Load More), pre-filtered to the Tzedaka
    /// rows behind the sheet's numbers — gifts given (kind
    /// .charity), all time, not one week. Build 70 (owner, Nov 24,
    /// 2026): gifts ONLY — income rows that accrued charity no
    /// longer match. Cleared by "Clear Search and Filters" and by
    /// any filter change (back to the normal paged list), like
    /// week mode.
    public private(set) var isTzedakaMode: Bool = false
    /// A Load More fetch is in flight: the button disables while
    /// appending so a double-tap cannot fire two appends. The
    /// existing rows stay visible — Load More never blanks the list.
    public private(set) var isLoadingMore: Bool = false
    /// Whole-history rows for search/filter matching (owner,
    /// Dec 14, 2026 — a perfect "avraham" match sat behind
    /// Load More even though only ~4 matches existed, because
    /// search filtered only the loaded page). While a search
    /// or filter is active, matching runs over this corpus —
    /// fetched once via `allTransactions` (1000-row pages, no
    /// cap short of the whole history) and cached until the
    /// search clears or a row is deleted. Nil until fetched;
    /// the loaded page is the fallback while it loads or if
    /// the fetch fails. Week/tzedaka modes never use it —
    /// their lists are already whole.
    private var searchCorpus: [Transaction]?
    /// Which shared-cache fetch `searchCorpus` came from (speed,
    /// Dec 15, 2026): a mutation/sync invalidates the cache, so
    /// a corpus whose stamp no longer matches the cache's fresh
    /// entry is re-adopted instead of serving pre-mutation rows
    /// for the rest of the search session.
    private var searchCorpusStamp: UUID?
    private var searchCorpusTask: Task<Void, Never>?
    /// True while the whole-history fetch is out — the Load
    /// More button reads "Loading…" and disables, so the
    /// user never taps for matches that are already coming.
    public private(set) var isSearchingAllHistory: Bool = false
    /// How many matches RENDER, in every mode: exactly one page
    /// (25) at first, +25 per manual Load More tap — nothing
    /// else grows it (owner, Dec 16, 2026: no auto-load; the one
    /// exception is a Home-row jump, which reveals its target
    /// row). Every initial entry resets it to one page: tab
    /// return (`capVisibleRows`), a cold/mode-change `load()`,
    /// week/tzedaka/fund handoffs, a new search, a filter
    /// change, and clearing search/filters. The header count
    /// names rendered-of-all and its Total sums the rendered
    /// rows only. Internal-read
    /// so tests can pin the cap directly.
    private(set) var matchLimit: Int = 25 {
        // The shown list is `allMatches.prefix(matchLimit)`
        // behind a cache: changing the cap (tab re-entry
        // `capVisibleRows`, Load More, a new search) must drop
        // the cache or the list keeps rendering the old count
        // (build 166 layout pass).
        didSet { if matchLimit != oldValue { invalidateShownCaches() } }
    }
    /// Whether the $375 schema-default allowance was ever explicitly
    /// set — the sync button is primary blue only when it was set.
    /// Build 53 (owner, Nov 21, 2026 — the refresh-button flash):
    /// nil while the state is UNKNOWN, so the button never shows
    /// the "not set" grey on first paint for a household whose
    /// allowance IS set. The view treats nil like set (Home does
    /// the same, `allowanceSet != false`).
    public private(set) var allowanceSet: Bool?
    /// Card suffix → institution name (best-effort, for bank icons —
    /// the same map Home builds in `refresh()`). Nil suffixes fall
    /// back to the merchant icon.
    public private(set) var institutionBySuffix: [String: String] = [:]
    /// Merchant rules + confirmed aliases for DISPLAY names
    /// (owner, Dec 2, 2026 — display follows aliases): the list,
    /// Trash, export, and Actions sheet resolve row titles
    /// through these, so a merged bank row reads under its rule's
    /// display name. Best-effort, like the institution map —
    /// loaded detached behind the list (see refreshRuleIcons /
    /// loadMerchantAliases); empty until they land, and the rows
    /// then re-render with the resolved names. A failed load
    /// leaves the previous lists, and the rows read the stored
    /// merchant, as before. Either list changing clears the shown
    /// cache — a search can match a row only through its resolved
    /// display name, so the match set must be recomputed.
    public private(set) var merchantRules: [MerchantRule] = [] { didSet { invalidateShownCaches() } }
    public private(set) var merchantAliases: [MerchantAlias] = [] { didSet { invalidateShownCaches() } }

    public var filters = TransactionFilters() { didSet { invalidateShownCaches() } }
    /// Bumped whenever the search box must clear with the filters
    /// (T-P1-1): the box is local @State in TransactionsView, so the
    /// view watches this and clears it — the box and the list can
    /// never disagree after a clear, a Past Weeks jump, or a Home
    /// row jump.
    public var searchResetNonce: Int = 0
    public var expandedTransactionId: UUID?
    /// A Home-row jump waiting for its row to expand (owner,
    /// Nov 25, 2026 — the first jump after launch raced with the
    /// initial load and was lost). Set by applyTransactionJump
    /// and cleared ONLY when the expansion actually lands (or
    /// the row genuinely cannot be found). Every load() completion
    /// re-applies it (see tryExpandPendingJump), so a jump that
    /// arrived while the list was still loading — or whose load
    /// was cancelled by a competing load, e.g. the auto-sync's
    /// trailing reload — expands the moment the rows land instead
    /// of being dropped.
    private var pendingJumpId: UUID?
    public var isSyncing: Bool = false
    public var isSaving: Bool = false
    /// When the last sync (manual or automatic) STARTED (build 69,
    /// owner Nov 24, 2026 — auto-sync on open): the auto-sync
    /// throttle reads it, so opening the page re-syncs at most
    /// once per 5 minutes. Set at the start of every sync, so a
    /// failed sync still counts as "tried recently" and never
    /// retries on every tab switch.
    public private(set) var lastSyncAt: Date?

    /// Alert-style failures (the web's soft-red `showAlert`): title +
    /// server message, shown verbatim.
    public var alertTitle: String?
    public var alertMessage: String?
    public var showAlert: Bool = false

    /// Trash row awaiting force-restore confirmation (build 44,
    /// change 2): a row with NO `pre_exclusion_state` snapshot —
    /// the bank dropped it, so the normal restore has no prior
    /// state to put back. Set by `restore(_:)` (pre-check) or by
    /// the cannot-restore refusal; TrashView shows the confirm
    /// popup from this and calls `forceRestore(_:)` on confirm.
    /// Nil means no popup. Dismissing the popup nils this.
    public var pendingForceRestoreTransaction: Transaction?

    /// Closed-week confirm awaiting the admin's answer (owner,
    /// Dec 3, 2026 — closed-week guard, v1): set by a guarded
    /// mutation's pre-check (or the `closed_week` backstop) when
    /// the row's week is closed. TransactionsView, the Actions
    /// sheet and TrashView each render the native alert from this
    /// (T-P2-1: the alert must live on the presenting surface);
    /// Continue calls `confirmClosedWeek(_:)` with the presented
    /// pending, Cancel nils this.
    public var pendingClosedWeek: ClosedWeekConfirm?

    // MARK: - Closed-week guard (owner, Dec 3, 2026 — v1)

    /// The pre-check for one row: its closed week, if any
    /// (locked weeks included — they confirm, Dec 17, 2026).
    /// Nil when the week is open or unclosed.
    private func closedWeekFor(_ transaction: Transaction) async -> ClosedWeek? {
        await closedWeek(for: transaction.date, householdId: householdId, postgrest: client.postgrest)
    }

    /// The `closed_week` backstop: the server refused the RPC (race
    /// / no pre-check). Trust the server's verdict and store the
    /// pending confirm from the week the server named in its own
    /// message (Dec 3, 2026 — N-F2), falling back to the row's own
    /// week when the message carries no parseable week — no second
    /// read. Returns true when it handled the error (the caller
    /// must NOT also fail() — the alert is the feedback); false
    /// for any other error.
    private func handleClosedWeek(_ error: Error, transaction: Transaction, mutation: ClosedWeekMutation) -> Bool {
        guard let message = closedWeekRefusalMessage(error) else { return false }
        let week = ClosedWeek.fromServerMessage(message)
            ?? MoneyFormat.sunday(for: transaction.date).map { ClosedWeek(weekStart: $0) }
        guard let week else { return false }
        pendingClosedWeek = ClosedWeekConfirm(week: week, mutation: mutation)
        return true
    }

    public func confirmClosedWeek(_ pending: ClosedWeekConfirm) async -> Bool {
        // Dec 4, 2026 (owner — vacation fix): the pending comes in
        // as the argument (the value the alert presented) — the
        // published state may already be nil, because the alert's
        // dismissal clears it before the Continue Task runs. Clear
        // the state only if it still holds this same pending (a
        // newer guard may have replaced it while the alert was up).
        if pendingClosedWeek?.id == pending.id { pendingClosedWeek = nil }
        switch pending.mutation {
        case .reclassify(let transaction, let kind, let reason):
            return await reclassify(transaction, to: kind, reason: reason, confirmClosedWeek: true)
        case .exclude(let transaction, let reason):
            return await exclude(transaction, reason: reason, confirmClosedWeek: true)
        case .delete(let transaction, let reason):
            return await delete(transaction, reason: reason, confirmClosedWeek: true)
        case .restore(let transaction):
            return await restore(transaction, confirmClosedWeek: true)
        case .linkRefund(let refund, let purchase):
            return await linkRefund(refund, to: purchase, confirmClosedWeek: true)
        case .unlinkRefund(let refund):
            return await unlinkRefund(refund, confirmClosedWeek: true)
        case .restoreResolvedDuplicate:
            // Produced only by the Funds view model, never here.
            return false
        case .resolveDuplicate:
            // Produced only by the Funds view model, never here.
            return false
        case .decideRefundDestination:
            // Produced only by the Funds view model, never here.
            return false
        case .changeRefundDestination(let refund, let destination, let fundId):
            return await changeRefundDestination(refund, to: destination, fundId: fundId, confirmClosedWeek: true)
        }
    }

    public let toastManager = ToastManager()

    /// Build 64 (C-5): the app-shell toast sink. The shell
    /// (TransactionsView) wires this to `AppViewModel.showToast`,
    /// so confirmations render at app-shell level — ABOVE a
    /// presented sheet — instead of underneath it, where the
    /// local `toastManager` toast would be hidden by the Actions
    /// / export cover. Nil (e.g. in tests, or before the view
    /// wires it) falls back to the local `toastManager`, which
    /// TransactionsView renders with the shared top
    /// `.toastOverlay`. Every action confirmation in this file
    /// goes through `confirm`, never straight to `toastManager`.
    public var appToast: ((String, ToastStyle.Kind) -> Void)?

    /// Fire a C-5 confirmation — success or failure — via the
    /// app-shell toast when wired, else the local toast manager.
    private func confirm(_ message: String, kind: ToastStyle.Kind) {
        if let appToast {
            appToast(message, kind)
        } else {
            toastManager.show(message, kind: kind)
        }
    }

    /// `confirm` for a plain failure message (kind `.error`).
    private func confirmError(_ message: String) {
        confirm(message, kind: .error)
    }

    /// Fire a C-5 confirmation from a view that owns no toast
    /// state of its own (e.g. the Actions sheet's designate
    /// success, which used to call `toastManager.show` directly
    /// and so rendered underneath the sheet). Same funnel as
    /// `confirm`: app-shell toast when wired, local toast
    /// manager otherwise.
    public func showConfirmation(_ message: String, kind: ToastStyle.Kind) {
        confirm(message, kind: kind)
    }

    /// A failed action: the C-5 failure confirmation (app-shell
    /// toast) AND the detailed alert the sheet shows. The toast
    /// is the transient confirmation the owner asked for ("the
    /// success/failure toasts never landed"); the alert stays
    /// because it carries the title + full message on the sheet.
    private func fail(title: String, message: String) {
        confirm(message, kind: .error)
        showAlert(title: title, message: message)
    }

    private var searchTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?

    // MARK: - Persistence keys (live.js localStorage keys)

    private static let sortKey = "hb-tx-sort"
    private static let monthKey = "hb-tx-month"
    private static let cardKey = "hb-tx-card"
    /// Last-4s added from the Card / Account dropdown (owner,
    /// Nov 15, 2026) — per household, survives restarts.
    private static let customCardsKeyPrefix = "hb-custom-cards-"

    /// Last-4s the user typed in from the Card / Account dropdown.
    /// The dropdown's options are the union of the linked accounts
    /// (`institutionBySuffix`), the suffixes in the loaded page, and
    /// these custom additions.
    public private(set) var customCardSuffixes: [String] = []

    /// Default card for a new manual row: the first connected
    /// account (lowest mask, stable order), Cash ("0000") when none
    /// is known yet.
    public var defaultCardSuffix: String {
        institutionBySuffix.keys.sorted().first ?? "0000"
    }

    /// The Card / Account dropdown options (suffix, label): Cash
    /// first, then every known suffix — linked accounts labelled
    /// with their institution ("Chase ••1005"), the rest bare
    /// ("••1005").
    public var cardAccountOptions: [(suffix: String, label: String)] {
        var suffixes = Set(institutionBySuffix.keys)
        suffixes.formUnion(cardsPresent)
        suffixes.formUnion(customCardSuffixes)
        suffixes.insert("0000")
        return suffixes.sorted().map { suffix in
            if suffix == "0000" { return (suffix, "Cash") }
            if let name = institutionBySuffix[suffix] { return (suffix, "\(name) ••\(suffix)") }
            return (suffix, "••\(suffix)")
        }
    }

    /// Add a hand-typed last-4 from the dropdown: exactly 4 digits,
    /// deduped, persisted per household. Returns false when the value
    /// is not 4 digits (the form shows its own error then).
    @discardableResult
    public func addCustomCardSuffix(_ suffix: String) -> Bool {
        guard suffix.count == 4, suffix.allSatisfy(\.isNumber) else { return false }
        if customCardSuffixes.contains(suffix) { return true }
        customCardSuffixes.append(suffix)
        UserDefaults.standard.set(
            customCardSuffixes,
            forKey: Self.customCardsKey(for: householdId)
        )
        return true
    }

    private static func customCardsKey(for householdId: UUID) -> String {
        customCardsKeyPrefix + householdId.uuidString
    }

    public init(
        client: SupabaseClient,
        householdId: UUID,
        isAdmin: Bool,
        currentUserId: UUID? = nil
    ) {
        self.client = client
        self.householdId = householdId
        self.isAdmin = isAdmin
        self.currentUserId = currentUserId
        if let savedSort = UserDefaults.standard.string(forKey: Self.sortKey),
           let sort = TransactionSort(rawValue: savedSort) {
            filters.sort = sort
        }
        if let savedMonth = UserDefaults.standard.string(forKey: Self.monthKey) {
            filters.month = savedMonth
        }
        if let savedCard = UserDefaults.standard.string(forKey: Self.cardKey) {
            filters.card = savedCard
        }
        customCardSuffixes = UserDefaults.standard.stringArray(
            forKey: Self.customCardsKey(for: householdId)
        ) ?? []
    }

    // MARK: - Derived list

    /// The filtered, sorted rows actually shown (excluded rows never
    /// appear here). Filters apply client-side to everything loaded
    /// so far — the page is the loaded set, not a slice of it.
    /// Build 58 (owner, Nov 22, 2026): the shown rows are also
    /// collapsed by dedupe_hash (TransactionDedupe.byHash), so two
    /// rows for one purchase — the same alert ingested twice, or a
    /// bank+email pair the merge has not processed yet — never show
    /// as two rows. The count line and the list total use these
    /// rows, so a duplicate cannot double-count on screen either.
    public var shownTransactions: [Transaction] {
        if let cached = shownCache { return cached }
        // Owner, Dec 15, 2026 ("214 transactions… I thought
        // it's capped"): render at most one page (25) until a
        // manual Load More tap, in EVERY mode — accumulated
        // pages, week/tzedaka sets and the whole-history search
        // corpus all render capped, however much is in hand.
        // The header names both numbers and its Total sums
        // only these rendered rows (see countLine).
        let result = Array(allMatches.prefix(matchLimit))
        shownCache = result
        return result
    }

    /// Trashed rows, from the same load as Transactions (live.js §11).
    /// Dec 3, 2026 — T-11: once the dedicated trash load has run,
    /// the whole trash history (see `loadTrash`); before that, the
    /// loaded-page subset, so the sheet shows something immediately
    /// instead of an empty list while the fetch runs.
    public var trashTransactions: [Transaction] {
        // Auto-merged email shells are backend only (owner,
        // Dec 14, 2026): never in Trash, so Restore is never
        // offered on one — restoring would double-count.
        (trashedRows ?? loadedPage.filter(\.isInTrash))
            .filter { !$0.isAutoMergedShell }
    }

    /// The whole trash history, once loaded (Dec 3, 2026 — T-11).
    /// Nil until `loadTrash` runs — the Trash sheet then shows the
    /// loaded-page subset instead of an empty list.
    public private(set) var trashedRows: [Transaction]?

    /// Load the whole trash history (Dec 3, 2026 — T-11): the
    /// loaded pages hold at most the first 100 rows, so a row
    /// trashed before the user ever tapped Load More never
    /// appeared in Trash. Best-effort — a failed fetch leaves
    /// `trashedRows` nil and the sheet keeps the loaded-page
    /// subset, never an error state.
    public func loadTrash() async {
        // Speed (Dec 15, 2026): a warm shared history already
        // holds every trashed row (same Nov 1 floor, same
        // date/created_at-desc order as the dedicated query, and
        // `isInTrash` is exactly its excluded-OR-state filter) —
        // no request at all. Cold, the dedicated trash-only query
        // stays: it is far smaller than the whole history, and
        // opening Trash alone should not pay for every row.
        if let fresh = historyCache.freshEntry(householdId: householdId) {
            trashedRows = fresh.rows.filter(\.isInTrash)
            return
        }
        do {
            trashedRows = try await client.postgrest.trashedTransactions(householdId: householdId)
        } catch {
            trashedRows = nil
        }
    }

    public var monthsPresent: [String] {
        TransactionFilters.months(in: loadedPage)
    }

    public var cardsPresent: [String] {
        TransactionFilters.cards(in: loadedPage)
    }

    /// Card suffixes in the full history (Dec 5, 2026 — audit
    /// P3): the Filters sheet's Card picker used to offer only the
    /// cards on the loaded page, so a card whose rows are all older
    /// than page 1 could never be filtered to. Same derivation as
    /// the export view's `cardsInHistory` (full history, not the
    /// loaded page). Best-effort, once per session — the loaded
    /// page's cards cover anything newer than the cache.
    public private(set) var cardsInHistory: [String] = []
    private var cardsInHistoryLoaded = false

    /// The Card options for the Filters sheet (Dec 5, 2026 —
    /// audit P3): the full-history cards plus any card on the
    /// loaded page — a new card's rows land in page 1 before the
    /// history cache refreshes, so the union never drops it.
    public var cardsForFilterSheet: [String] {
        Array(Set(cardsPresent).union(cardsInHistory)).sorted()
    }

    /// Load the full-history card list once (Dec 5, 2026 — audit
    /// P3). Best-effort: a failed fetch leaves the picker on the
    /// loaded page's cards, and the next load retries.
    public func loadCardsInHistory() async {
        guard !cardsInHistoryLoaded else { return }
        do {
            // Through the shared cache: on a cold start the Funds
            // or Review fetch usually beats this extras load, so
            // the card list costs no history fetch of its own.
            let entry = try await wholeHistory()
            // The same whole-history read doubles as the
            // search corpus, so the first search usually
            // needs no fetch of its own.
            if searchCorpus == nil { adoptSearchCorpus(entry.rows, stamp: entry.stamp) }
            cardsInHistory = TransactionFilters.cards(in: entry.rows)
            cardsInHistoryLoaded = true
        } catch {
            // Best-effort — the picker falls back to cardsPresent.
        }
    }

    /// The count line: "Showing `X` of `Y` transactions ·
    /// Total `$Z`" while the render cap hides rows, else
    /// "`Y` transactions · Total `$Z`" (owner, Dec 17, 2026 —
    /// the header read "108 transactions · Total +$6,315.18"
    /// over a page rendering only 25 rows, which read as
    /// inaccurate: the count must say how many rows are on
    /// the page, and the Total is the signed sum of exactly
    /// those rendered rows, growing with each Load More tap).
    /// On failure the line is empty — the error box below
    /// already says it (T-P2-11: one failure message, not two
    /// stacked). The min>max text outranks a zero total.
    public var countLine: String {
        if case .failed = loadState {
            return ""
        }
        if filters.amountRangeInvalid {
            return "Minimum amount is above the maximum amount — change one of them to see transactions."
        }
        // `all` is the full in-hand match set (whole history
        // under search/filter); `shown` is what actually
        // renders, capped at matchLimit until Load More.
        let all = allMatches
        let shown = shownTransactions
        if all.isEmpty, filters.isSearchOrFilterActive {
            // Dec 5, 2026 — audit P1: the count line and the empty
            // state say the same thing for the same state (the
            // count line used to say "No matching transactions —
            // try a different search…" while the empty state said
            // "No matching transactions. Try a different search…").
            // The refunds / charity branches match the empty
            // state's own branches below.
            if filters.status == .refunds {
                return "No refunds in this list yet."
            }
            if filters.status == .charity {
                return "No charity gifts in this list yet — record one from Add, or mark a posted donation as a gift."
            }
            return "No matching transactions. Try a different search, or clear the search and filters."
        }
        // Owner, Dec 14, 2026: the header Total is the signed
        // sum of the shown rows, excluded included ("6
        // transactions · Total $0.00" over +$5,100 of Avraham
        // transfers, three excluded, was the bug) — and Dec 17,
        // 2026: "shown" means the rows actually rendered, so
        // under the 25-row cap the Total sums those 25 and
        // grows as Load More reveals more. Week mode keeps its
        // money-math meaning — the whole week's netted
        // spending, over every row in the week — under its own
        // label, "Spent", so the two meanings never share the
        // word Total.
        let total: Int
        let totalLabel: String
        if isWeekMode {
            total = WeekTransactionsNetting.spendingTotal(
                shown: all,
                linkedRefundAmounts: hiddenLinkedRefundAmounts,
                splitParts: splitParts,
                nonSpendingRefundIds: nonSpendingRefundIds,
                spendingSplitRefundIds: spendingSplitRefundIds)
            totalLabel = "Spent"
        } else {
            total = TransactionFilters.shownTotal(for: shown)
            totalLabel = "Total"
        }
        // A negative net total is money in overall, so it reads
        // "+$X" (MoneyFormat.netTotalText); the line stays muted —
        // the total is a summary, not a row. While rows sit
        // behind Load More the count names both numbers —
        // "Showing 25 of 108 transactions" — so the header can
        // never claim more rows than the page renders (owner,
        // Dec 17, 2026).
        let noun = all.count == 1 ? "transaction" : "transactions"
        let countText = shown.count < all.count
            ? "Showing \(shown.count) of \(all.count) \(noun)"
            : "\(all.count) \(noun)"
        return "\(countText) · \(totalLabel) \(MoneyFormat.netTotalText(cents: total))"
    }

    /// The shown charges that have a linked refund (build 52 —
    /// week mode): the row shows a "Refunded" mark and the total
    /// nets the refund out. Computed from the loaded rows — the
    /// week's rows plus the refunds from the week start onward in
    /// week mode, so a refund from a later week still marks its
    /// charge. Only the shown charges are returned; a refund
    /// pointing at a row that is not shown marks nothing. Build
    /// 53 (audit C6): the netting lives in OnBudgetKit
    /// (WeekTransactionsNetting) so the week's total has unit
    /// tests.
    public var refundedChargeIds: Set<UUID> {
        WeekTransactionsNetting.refundedChargeIds(
            loaded: loadedPage, shown: shownTransactions,
            spendingSplitRefundIds: spendingSplitRefundIds
        )
    }

    /// Refund amounts linked to the shown charges, for refunds
    /// that are NOT themselves in the shown list (build 52 — week
    /// mode): the list is spending-only, so a linked refund is
    /// not a row, but the week's total must still net it out.
    /// Keyed by the charge's id. Only refunds not in `shown` are
    /// included — a refund that IS shown is already subtracted by
    /// the week total's refund arm, so nothing is subtracted twice.
    /// Only week mode uses this: the normal list Total is the
    /// plain signed sum of shown rows (owner, Dec 14, 2026).
    private var hiddenLinkedRefundAmounts: [UUID: Int] {
        guard isWeekMode else { return [:] }
        // Build 53 (audit C6): the netting lives in OnBudgetKit
        // (WeekTransactionsNetting) so the week's total has unit
        // tests. Split refunds that net nothing against spending
        // (pending review, or decided Tzedaka) are left out here
        // too — the shown-refund arm skips the same ids. Decided-
        // to-spending split refunds are left out as well (Dec 3,
        // 2026 — T-08): they net in their own dated week, never
        // against this purchase.
        return WeekTransactionsNetting.hiddenLinkedRefundAmounts(
            loaded: loadedPage, shown: shownTransactions,
            excludingRefundIds: nonSpendingRefundIds.union(spendingSplitRefundIds))
    }

    /// Whether the viewer has any action on a row (live.js:982):
    /// admin sees Actions on every row; a member only Extra Fund on
    /// charges.
    public func hasActions(for transaction: Transaction) -> Bool {
        if isAdmin { return true }
        return transaction.kind == .charge && !transaction.isInTrash
    }

    // MARK: - Loading

    /// First load / pull-to-refresh / retry / after a mutation.
    /// Fetches the first page (offset 0, `pageSize` rows) and
    /// REPLACES the loaded set — a refresh starts from the top.
    /// In WEEK mode (build 52) it fetches the week's rows
    /// server-side date-range filtered (build 53, audit C6 — the
    /// old whole-history fetch is gone; the export path keeps
    /// `allTransactions`, which genuinely needs it), plus the
    /// refunds dated from the week start onward, so a refund that
    /// posts in a later week still marks / nets its charge.
    /// A failed read is an error state, never a silent empty list
    /// or an endless spinner (the web app has a live "Loading…"
    /// hang; the clone must not copy it). Requests time out at 30s
    /// server-side in the client.
    /// Tab-switch return (owner, Dec 15, 2026): cached rows
    /// show instantly, capped at one page — no skeleton, no
    /// 214-row render. Load More re-reveals from cache.
    public func capVisibleRows() {
        guard matchLimit != pageSize else { return }
        matchLimit = pageSize
        invalidateShownCaches()
    }

    public func load(force: Bool = false) async {
        // Same-content reload (speed, Nov 30, 2026 — the week-load
        // stall): when the requested list is exactly what is
        // already loading, wait for that task instead of cancelling
        // it — a cancel restarts the fetch from scratch, and a slow
        // fetch plus restarts (pull-to-refresh, the auto-sync's
        // trailing load) chained into ~20s of skeletons. A load for
        // different content still cancels below: the old rows are
        // the wrong data there.
        //
        // Build 140 (owner, Dec 2, 2026 — the Xfinity rename):
        // a FORCED reload never joins an in-flight load. The
        // in-flight load's snapshot predates the mutation — the
        // auto-sync's trailing load was still fetching when the
        // rename saved at 8:40 AM, so the reload awaited it and
        // returned the old rows, and the list kept showing
        // COMCAST XFINITY after the save. A forced reload cancels
        // it and refetches. Every post-mutation reload uses
        // force (see reloadAfterMutation); ordinary reloads keep
        // the dedup above.
        let key = LoadKey(weekMode: isWeekMode, tzedakaMode: isTzedakaMode, filters: filters)
        if !force, let current = loadTask, loadTaskKey == key {
            await current.value
            return
        }
        loadTask?.cancel()
        // Double-load flicker (owner, Nov 26, 2026 — build 100):
        // every reload used to blank the already-loaded list back to
        // skeletons, so the auto-sync that runs on entering
        // Transactions (runSync's trailing load, after Plaid + Gmail)
        // made the page show real data, flip back to skeletons for a
        // second, then load again. A refresh of the SAME content
        // (same mode, same filters) now keeps the loaded rows visible
        // and swaps the new data in when it lands — the list never
        // blanks. Only a first load (no data yet) sets .loading and
        // shows the skeleton. A mode/filter CHANGE blanks explicitly
        // at its call site (applyWeekFilter / applyTzedakaFilter /
        // applyFundFilter / applyTransactionJump set .loading first), because there the
        // old rows are the WRONG data, not a refresh of the same
        // list. Same pattern as loadMore, which never blanks.
        let isRefresh: Bool = {
            if case .loaded = self.loadState { return true }
            return false
        }()
        // Initial render is exactly one page (owner, Dec 16,
        // 2026 — "starts with too many rows"): a load that is
        // NOT a refresh-in-place (cold entry, preload, a
        // week/tzedaka/fund handoff that blanked to .loading, a
        // retry after failure) resets the render cap, so a cap
        // grown by Load More in a previous list can never carry
        // into the new list's first render. A refresh-in-place
        // (pull-to-refresh, auto-sync trailing load, post-
        // mutation reload over a loaded list) keeps the cap —
        // collapsing a list the user is reading deep in would
        // lose their place; tab return re-caps via
        // capVisibleRows. A pending Home-row jump re-reveals its
        // target after the rows land (tryExpandPendingJump).
        if !isRefresh {
            matchLimit = pageSize
        }
        // The task fetches exactly this key's content: the mode and
        // filters are captured here, not read live inside the body —
        // a filter change mid-flight used to make the running task
        // fetch the NEW filters under the OLD mode (or vice versa),
        // and an attached reload must get the content it asked for.
        let taskWeekMode = key.weekMode
        let taskTzedakaMode = key.tzedakaMode
        let taskFilters = key.filters
        let taskForce = force
        loadGeneration += 1
        let generation = loadGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                // Clear the in-flight marker only when no newer load
                // has taken over — a superseded task must not clear
                // its successor's marker.
                if self.loadGeneration == generation {
                    self.loadTask = nil
                    self.loadTaskKey = nil
                }
            }
            if !isRefresh {
                self.loadState = .loading
            }
            do {
                // Row badge data loads detached after reveal
                // (loadRowDataDetached) — never gates first paint.
                if taskWeekMode {
                    let fromDate = taskFilters.fromDate
                    let toDate = taskFilters.toDate
                    let merged: [Transaction]
                    if fromDate.isEmpty || toDate.isEmpty {
                        // Build 64 (F-27): week mode WITHOUT
                        // bounds is an error, never a whole-history
                        // fetch — the old fallback re-read the
                        // entire history precisely when something
                        // else had already gone wrong (audit C6
                        // fixed the normal path; this was the
                        // remaining hole). The list shows the
                        // error state with a retry instead.
                        self.loadedPage = []
                        self.hasMore = false
                        self.loadState = .failed(.unknown("The week's dates are missing, so the week could not be loaded. Pull to refresh and try again."))
                        return
                    } else {
                        // The two week reads are independent — fetch
                        // them together (speed, Nov 30, 2026): the
                        // old sequential awaits cost a second round
                        // trip on every week view.
                        async let rowsFetch = self.client.postgrest.transactionsInDateRange(
                            householdId: self.householdId, fromDate: fromDate, toDate: toDate
                        )
                        async let refundsFetch = self.client.postgrest.refundsFromDate(
                            householdId: self.householdId, fromDate: fromDate
                        )
                        let rows = try await rowsFetch
                        let refunds = try await refundsFetch
                        // A refund dated inside the week is already
                        // in `rows` — only the out-of-week ones are
                        // added. Merged in date-desc order (the same
                        // order transactionsPage returns), so leaving
                        // week mode keeps the normal paged shape by
                        // taking the first page.
                        let refundIds = Set(rows.map(\.id))
                        let extraRefunds = refunds.filter { !refundIds.contains($0.id) }
                        merged = (rows + extraRefunds).sorted {
                            ($0.date, $0.createdAt) > ($1.date, $1.createdAt)
                        }
                    }
                    guard !Task.isCancelled else { return }
                    self.loadedPage = merged
                    self.hasMore = false
                    self.loadedServerFilters = self.serverFilters(for: taskFilters)
                    self.loadState = .loaded(merged)
                    // A Home-row jump may be waiting for these rows
                    // (first jump after launch): expand it now that
                    // the list has landed.
                    self.tryExpandPendingJump()
                } else if taskTzedakaMode {
                    // Build 65: Tzedaka mode loads the FULL history
                    // at once (all time, no Load More) — the
                    // Tzedaka rows span the whole history, and a
                    // first page could miss older income/gifts.
                    // Speed (Dec 15, 2026): the gifts are filtered
                    // out of the shared whole-history cache — the
                    // same set and order the old kind=charity
                    // server filter returned (same Nov 1 floor,
                    // same date/created_at-desc order), with no
                    // request when Funds/Review already fetched
                    // the history. A forced load (pull-to-refresh,
                    // post-mutation) forces the history fetch, so
                    // the list is never staler than the reload
                    // that asked for it; a passive entry inside
                    // the cache TTL matches the Funds/Review
                    // re-entry guards. Cold, this pays the whole
                    // history instead of gifts only — and warms
                    // the cache for every other screen.
                    let entry = try await self.wholeHistory(forceRefresh: taskForce)
                    let all = entry.rows.filter { $0.kind == .charity }
                    guard !Task.isCancelled else { return }
                    self.loadedPage = all
                    self.hasMore = false
                    self.loadedServerFilters = self.serverFilters(for: taskFilters)
                    self.loadState = .loaded(all)
                    // A Home-row jump may be waiting for these rows
                    // (first jump after launch): expand it now that
                    // the list has landed.
                    self.tryExpandPendingJump()
                } else {
                    let serverFilters = self.serverFilters(for: taskFilters)
                    let (rows, hasMore) = try await self.client.postgrest.transactionsPage(
                        householdId: self.householdId,
                        pageSize: self.pageSize,
                        offset: 0,
                        serverFilters: serverFilters
                    )
                    guard !Task.isCancelled else { return }
                    // Count-line flicker (owner, Nov 26, 2026): the
                    // old code assigned the partial first page to
                    // loadedPage here and then let
                    // autoFillFilteredPage() append to it — and
                    // countLine recomputes from loadedPage on every
                    // mutation, so the count dipped to the partial
                    // first page (35) and climbed back (61) as the
                    // fill appended. The fill now runs on a LOCAL
                    // copy (filledFilteredPage) and loadedPage is
                    // assigned ONCE, complete, so the count line and
                    // the rows update exactly once and the old list
                    // stays visible until the new one is ready.
                    // Build 74 (owner, Nov 25, 2026 — Load More
                    // auto-fill): under a filter, one raw page may
                    // hold only 1–2 matching rows — fill the
                    // visible list to a full page now, instead of
                    // making the user tap Load More repeatedly.
                    // With server-side filtering the pages already
                    // match, so the fill is usually a no-op — it
                    // stays as the safety net for the search-only
                    // case, where the server cannot filter.
                    let (filled, filledHasMore) = await self.filledFilteredPage(
                        rows: rows, hasMore: hasMore, serverFilters: serverFilters,
                        targetCount: max(self.pageSize, self.matchLimit))
                    guard !Task.isCancelled else { return }
                    self.loadedPage = filled
                    self.hasMore = filledHasMore
                    self.loadedServerFilters = serverFilters
                    self.loadState = .loaded(filled)
                    // A Home-row jump may be waiting for these rows
                    // (first jump after launch): expand it now that
                    // the list has landed.
                    self.tryExpandPendingJump()
                }
                // Best-effort extras (allowance flag for the sync
                // button, institution map for bank icons, merchant
                // aliases + rule icons for display names) run
                // DETACHED, not awaited here (owner, Nov 16, 2026 —
                // build 38): awaiting them inside this task kept the
                // pull-to-refresh spinner stuck above the already
                // loaded list whenever either was slow — the refresh
                // must return the moment the rows are set. They fill
                // in behind the list when they arrive. The ROW data
                // (splits, event funds, split-refund decisions) is
                // NOT here any more (Dec 3, 2026 — T-12): it starts
                // with the page fetch above and lands with the rows,
                // because the badges and the count-line total read it.
                // A persisted search/filter needs the whole
                // history for matching (owner, Dec 14, 2026).
                self.loadRowDataDetached()
                self.ensureSearchCorpus()
                self.loadExtras()
            } catch let error as OnBudgetError {
                guard !Task.isCancelled else { return }
                self.loadedPage = []
                self.hasMore = false
                self.loadState = .failed(error)
            } catch {
                // Same as the OnBudgetError catch above: a failed load
                // clears the list (PR #64 Fix 2 — a load failure must
                // never leave stale rows on screen).
                guard !Task.isCancelled else { return }
                self.loadedPage = []
                self.hasMore = false
                self.loadState = .failed(.unknown(error.localizedDescription))
            }
        }
        loadTask = task
        loadTaskKey = key
        await task.value
    }

    /// Load More: appends the next `pageSize` rows (offset =
    /// rows already loaded) and never refetches what is here —
    /// the old "raise the limit and reload everything" re-read
    /// the whole list on every tap. The existing rows stay visible
    /// while the next page loads (the list is not blanked); a
    /// failed append keeps the rows and the button, so the user
    /// can retry. A double-tap while appending is ignored.
    public func loadMore() async {
        // One append at a time, cache reveal included: a tap
        // landing while a network append is in flight must not
        // also reveal a cached page, or one tap grows the list
        // by two pages when the fetch lands.
        guard !isLoadingMore else { return }
        // Rows already in hand beyond the render cap reveal
        // from cache — no network (owner, Dec 15, 2026).
        if allMatches.count > shownTransactions.count {
            matchLimit += pageSize
            invalidateShownCaches()
            return
        }
        if isSearchOrFilterMatching, searchCorpus != nil { return }
        guard hasMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let (rows, hasMore) = try await client.postgrest.transactionsPage(
                householdId: householdId,
                pageSize: pageSize,
                offset: loadedPage.count,
                serverFilters: serverFilters(for: filters)
            )
            loadedPage.append(contentsOf: rows)
            self.hasMore = hasMore
            matchLimit += pageSize
            // Build 74: same auto-fill as the first load — a tap
            // must end with a full page of matching rows, not
            // another 1–2.
            await autoFillFilteredPage()
            loadState = .loaded(loadedPage)
        } catch let error as OnBudgetError {
            confirmError(error.displayMessage)
        } catch {
            confirmError(OnBudgetError.displayMessage(for: error))
        }
    }

    /// Fetch the next few list pages concurrently (speed, Nov 30,
    /// 2026): the fill loop used to fetch one page, check the
    /// visible count, fetch another — up to 8 sequential round
    /// trips when a search matched 1–2 rows per page. Offsets are
    /// independent and the order is total (date desc, created_at
    /// desc), so a batch returns exactly the rows the sequential
    /// loop would have fetched, in the same order — just in fewer
    /// round trips. A failed page ends the batch with the pages
    /// that landed, exactly like the sequential loop's catch (the
    /// caller keeps the rows fetched so far). Unstructured Tasks,
    /// like Home's refresh: each fetch suspends on the network, so
    /// the batch proceeds concurrently.
    private func fetchPageBatch(startOffset: Int, batchSize: Int, serverFilters: [PostgrestFilter]) async -> [(rows: [Transaction], hasMore: Bool)] {
        let tasks = (0..<batchSize).map { i in
            Task {
                try await self.client.postgrest.transactionsPage(
                    householdId: self.householdId,
                    pageSize: self.pageSize,
                    offset: startOffset + i * self.pageSize,
                    serverFilters: serverFilters
                )
            }
        }
        var pages: [(rows: [Transaction], hasMore: Bool)] = []
        for task in tasks {
            do {
                pages.append(try await task.value)
            } catch {
                break
            }
        }
        return pages
    }

    /// Build 74 (owner, Nov 25, 2026 — Load More auto-fill): when
    /// a filter is active, one raw page (25 rows of all kinds)
    /// may hold only 1–2 matching rows, so the visible list
    /// barely grows per tap. After a Load More, keep
    /// fetching pages until the VISIBLE list reaches the grown
    /// render cap (`matchLimit` — the tap must append a full 25
    /// rendered rows, not stop at the first page's 25) or there
    /// are no more rows. Bounded so a
    /// filter with almost no matches cannot hang the list by
    /// reading the whole history: at most 8 pages per user
    /// action, and it stops after 2 consecutive batches that add
    /// no visible rows. Only in normal paged mode — `hasMore`
    /// is false in week/tzedaka mode, so the loop is a no-op
    /// there. A failed fill keeps the rows already loaded and
    /// the Load More button, so the user can retry. Server-side
    /// filtering (Nov 30, 2026) now makes the pages arrive
    /// pre-filtered, so this loop is usually a no-op — it stays
    /// as the safety net for the search-only case, where the
    /// server cannot filter and a search may still match 1–2
    /// rows per page.
    private func autoFillFilteredPage() async {
        var pagesFetched = 0
        var emptyBatches = 0
        while shownTransactions.count < matchLimit, hasMore, pagesFetched < 8, emptyBatches < 2 {
            guard !Task.isCancelled else { return }
            let before = shownTransactions.count
            let batch = await fetchPageBatch(startOffset: loadedPage.count, batchSize: 4, serverFilters: serverFilters(for: filters))
            guard !Task.isCancelled else { return }
            if batch.isEmpty { return }
            pagesFetched += batch.count
            for page in batch {
                loadedPage.append(contentsOf: page.rows)
                hasMore = page.hasMore
                if !page.hasMore { break }
            }
            if shownTransactions.count == before {
                emptyBatches += 1
            } else {
                emptyBatches = 0
            }
        }
    }

    /// The same auto-fill as `autoFillFilteredPage` (build 74),
    /// but on a LOCAL copy: `load()` must assign `loadedPage`
    /// ONCE, complete — appending to the live `loadedPage`
    /// mid-fill made the count line dip to the partial first
    /// page and climb back as pages landed (owner, Nov 26,
    /// 2026 — the count flickered 35 → 61). `loadMore` still
    /// uses `autoFillFilteredPage`, which appends live (a tap
    /// is meant to grow the list). Returns the filled rows and
    /// whether more remain; a failed fill keeps the rows
    /// fetched so far, exactly like the live version. Pages
    /// arrive in batches (see `fetchPageBatch`), for the same
    /// reason as the live version.
    private func filledFilteredPage(rows: [Transaction], hasMore: Bool, serverFilters: [PostgrestFilter], targetCount: Int) async -> ([Transaction], Bool) {
        var rows = rows
        var hasMore = hasMore
        var pagesFetched = 0
        var emptyBatches = 0
        // Fill to the render cap the list will show: one page on
        // an initial load, the grown cap on a refresh-in-place
        // (so a deep filtered list does not collapse to 25
        // rendered rows just because the refresh re-fetched
        // page 1).
        while TransactionDedupe.byHash(filters.apply(to: rows, displayNames: displayNameMap(for: rows), fundNames: fundNameMap(for: rows))).count < targetCount, hasMore, pagesFetched < 8, emptyBatches < 2 {
            guard !Task.isCancelled else { return (rows, hasMore) }
            let before = TransactionDedupe.byHash(filters.apply(to: rows, displayNames: displayNameMap(for: rows), fundNames: fundNameMap(for: rows))).count
            let batch = await fetchPageBatch(startOffset: rows.count, batchSize: 4, serverFilters: serverFilters)
            guard !Task.isCancelled else { return (rows, hasMore) }
            if batch.isEmpty { return (rows, hasMore) }
            pagesFetched += batch.count
            for page in batch {
                rows.append(contentsOf: page.rows)
                hasMore = page.hasMore
                if !page.hasMore { break }
            }
            if TransactionDedupe.byHash(filters.apply(to: rows, displayNames: displayNameMap(for: rows), fundNames: fundNameMap(for: rows))).count == before {
                emptyBatches += 1
            } else {
                emptyBatches = 0
            }
        }
        return (rows, hasMore)
    }

    /// Search is debounced 250ms. Owner, Dec 14, 2026:
    /// matching runs over the WHOLE history (see
    /// `searchCorpus`), not just the loaded page — the first
    /// search fetches it once, later keystrokes reuse it.
    /// Each new query resets the visible matches to one page.
    public func applySearch(_ text: String) {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            self.filters.search = text
            self.matchLimit = self.pageSize
            self.invalidateShownCaches()
            if self.isSearchOrFilterMatching {
                self.ensureSearchCorpus()
            } else {
                // Search cleared and no filter active: drop
                // the corpus so the next search reads fresh
                // history, and stop any fetch still out.
                self.searchCorpus = nil
                self.searchCorpusStamp = nil
                self.searchCorpusTask?.cancel()
                self.searchCorpusTask = nil
                self.isSearchingAllHistory = false
            }
        }
    }

    /// "Clear Search and Filters": resets every filter to default and
    /// re-renders (live.js:1033-1042). Also bumps `searchResetNonce`
    /// so the visible search box clears with the filters (T-P1-1) —
    /// the Past Weeks and Home-row jumps call this first, so they
    /// clear the box too. Filtering is client-side over the rows
    /// already loaded, so clearing needs no refetch — EXCEPT when
    /// leaving WEEK mode (build 52): the week's rows (plus the
    /// later refunds pulled in for the netting) are in `loadedPage`,
    /// so the list goes back to the normal paged shape by keeping
    /// the first page (same date-desc order as `transactionsPage`)
    /// and restoring `hasMore` — no refetch.
    public func clearSearchAndFilters() {
        // Audit (Dec 1, 2026 — stale-search race): a debounced
        // search still in flight (applySearch's 250ms sleep)
        // would land AFTER this clear and silently re-apply the
        // old query — the box was cleared but the list filtered
        // by it again. Cancel it here, so a clear is final.
        searchTask?.cancel()
        searchCorpus = nil
        searchCorpusStamp = nil
        searchCorpusTask?.cancel()
        searchCorpusTask = nil
        isSearchingAllHistory = false
        matchLimit = pageSize
        let wasWeekMode = isWeekMode
        let wasTzedakaMode = isTzedakaMode
        isWeekMode = false
        isTzedakaMode = false
        filters = TransactionFilters()
        persistFilters()
        searchResetNonce += 1
        if wasWeekMode || wasTzedakaMode {
            // Dec 5, 2026 — audit S2: leaving week/tzedaka mode
            // refetches page 1 instead of slicing the loaded list
            // to it. The sliced rows were the week's / gifts'
            // newest rows, not the unfiltered page 1, so Load More
            // then fetched at a wrong offset — duplicate rows
            // appended, unloaded rows skipped. Correctness beats
            // the no-refetch optimisation; the old rows stay
            // visible until the refetch lands.
            refetchAfterModeExit()
        } else {
            // Normal path: the filters are now the defaults, so a
            // list that was server-filtered must refetch — the
            // loaded rows are the old filter's subset, and clearing
            // client-side would show them as if they were the
            // whole list (and Load More would append unfiltered
            // rows at the wrong offset).
            refetchIfServerFilterChanged()
        }
    }

    /// Past Weeks / Weekly-sheet jump (live.js:3457-3500): show only
    /// the Sun–Sat week starting `weekStart`, pre-filtered to
    /// SPENDING, with the FULL week loaded at once (build 52,
    /// owner Nov 20, 2026 — the Spending card's "Show
    /// Transactions" only loaded a page, so the header count/total
    /// changed on every Load More). The shell clears
    /// `pendingWeekFilter` once consumed. Async: it fetches the
    /// week's rows server-side date-range filtered (build 53,
    /// audit C6 — the old whole-history fetch is gone), plus the
    /// refunds from the week start onward for the netting, so the
    /// header count/total reflect the full week from the start.
    /// The filter reset is inlined here (not via
    /// `clearSearchAndFilters`) so leaving week mode does not
    /// fight entering it.
    public func applyWeekFilter(weekStart: String) async {
        // Audit (Dec 1, 2026 — stale-search race, see
        // clearSearchAndFilters): a debounced search still in
        // flight would land after this reset and re-apply the
        // old query on top of the week list.
        searchTask?.cancel()
        filters = TransactionFilters()
        persistFilters()
        searchResetNonce += 1
        filters.fromDate = weekStart
        filters.toDate = MoneyFormat.weekEndString(weekStart: weekStart) ?? weekStart
        filters.status = .spending
        exitWeekOrTzedakaModeIfNeeded()
        isWeekMode = true
        // A new list renders exactly one page first, however
        // deep the previous list had been paged (Dec 16, 2026).
        matchLimit = pageSize
        // Content change, not a refresh: the loaded rows are the
        // full list, not this week — blank to the skeleton while
        // the week's rows load (load() itself no longer blanks a
        // loaded list; see there).
        loadState = .loading
        await load()
    }

    /// Tzedaka-sheet jump (build 65, owner Nov 23, 2026): show
    /// the rows behind the Tzedaka sheet's numbers — the gifts
    /// given (kind .charity), all time, with the FULL history
    /// loaded at once (no Load More), like week mode. Build 70
    /// (owner, Nov 24, 2026): gifts ONLY — the build-65 income
    /// rows that accrued charity are gone from this list (the
    /// `activeCharityIncome` fetch is removed with them), so the
    /// filter is a clean list of all of his donations. The shell
    /// clears `pendingTzedakaFilter` once consumed.
    public func applyTzedakaFilter() async {
        // Audit (Dec 1, 2026 — stale-search race, see
        // clearSearchAndFilters): a debounced search still in
        // flight would land after this reset and re-apply the
        // old query on top of the gifts list.
        searchTask?.cancel()
        filters = TransactionFilters()
        persistFilters()
        searchResetNonce += 1
        filters.status = .tzedaka
        exitWeekOrTzedakaModeIfNeeded()
        isTzedakaMode = true
        matchLimit = pageSize
        // Content change, not a refresh: the loaded rows are the
        // full list, not the gifts — blank to the skeleton while
        // the gifts load (load() itself no longer blanks a loaded
        // list; see there).
        loadState = .loading
        await load()
    }

    /// A fund card's "Show Transactions" (Dec 5, 2026 — Item C,
    /// Half 2): open Transactions pre-filtered to that fund — the
    /// status filter for a main fund (Spending / Extra Spending),
    /// the fund filter for an event fund (Chanuka). Same shape as
    /// applyTzedakaFilter: reset, set the filter, exit week /
    /// tzedaka mode, load. Tzedaka delegates to
    /// applyTzedakaFilter (its full-history mode). The shell
    /// clears `pendingFundFilter` once consumed.
    public func applyFundFilter(_ target: AppViewModel.FundTransactionsTarget) async {
        if target == .tzedaka {
            await applyTzedakaFilter()
            return
        }
        // Audit (Dec 1, 2026 — stale-search race, see
        // clearSearchAndFilters): a debounced search still in
        // flight would land after this reset and re-apply the
        // old query on top of the fund list.
        searchTask?.cancel()
        filters = TransactionFilters()
        persistFilters()
        searchResetNonce += 1
        if target == .spending {
            filters.status = .spending
        } else if target == .extraFund {
            filters.status = .extraFund
        } else if case .eventFund(let id, let name) = target {
            filters.eventFundId = id
            filters.eventFundName = name
        }
        exitWeekOrTzedakaModeIfNeeded()
        matchLimit = pageSize
        // Content change, not a refresh: the loaded rows are the
        // full list, not the fund's — blank to the skeleton while
        // the fund's rows load (load() itself no longer blanks a
        // loaded list; see there).
        loadState = .loading
        await load()
    }

    /// Recent-row jump (live.js:1040-1110): clear search/filters
    /// first, then expand the row — when it is in the loaded page.
    /// Build 77 (owner, Nov 25, 2026): if it is NOT in the loaded
    /// page, do NOT give up with a toast. The common case is the
    /// user was viewing a past week, so the loaded page holds only
    /// Expand the still-pending jump if its row is in the loaded
    /// page. Called by applyTransactionJump AND by load()'s
    /// completion (all three paths), so a jump that arrived while
    /// the list was still loading is re-applied the moment the rows
    /// land. Returns true when the expansion landed (and clears
    /// the pending jump); false leaves it pending for the next load.
    @discardableResult
    private func tryExpandPendingJump() -> Bool {
        guard let id = pendingJumpId, loadedPage.contains(where: { $0.id == id }) else { return false }
        if let index = allMatches.firstIndex(where: { $0.id == id }), index >= matchLimit {
            matchLimit = index + 1
            invalidateShownCaches()
        }
        expandedTransactionId = id
        pendingJumpId = nil
        return true
    }

    /// Home recent-row jump (Build 77, owner Nov 25, 2026): if the
    /// tapped row is NOT in the loaded page, do NOT give up with a
    /// toast — the common case is the user was viewing a past week,
    /// so the loaded page holds only that week's rows. Reload the
    /// full unfiltered list — first page, then Load More as needed,
    /// bounded — and expand the row when it turns up. Only if it
    /// genuinely cannot be found after loading does the toast
    /// appear. The jump is sticky (pendingJumpId): the first jump
    /// after launch used to be single-shot — the flag was cleared
    /// before the async work, so if the initial load (or the
    /// auto-sync's trailing reload) cancelled the jump's own load,
    /// the expansion was lost with nothing to retry it. Now the
    /// pending jump survives until the expansion lands: load()'s
    /// completion re-applies it, and the Load More loop below
    /// re-checks after every page.
    public func applyTransactionJump(_ id: UUID) async {
        pendingJumpId = id
        clearSearchAndFilters()
        // Row already here: expand at once (the later-tap path —
        // no load to race with, so it sticks).
        if tryExpandPendingJump() { return }
        // Not in the loaded page: refetch the full unfiltered
        // list (filters are cleared and week/tzedaka mode is off,
        // so load() takes the normal path — the most recent page
        // first). load()'s completion re-applies the pending jump,
        // so if the row turns up there the expansion is already
        // set when this returns. Content change, not a refresh:
        // the loaded rows may be a week's (clearSearchAndFilters
        // refetches page 1 on leaving week mode) — blank to the
        // skeleton while the full list loads (load() itself no
        // longer blanks a loaded list; see there).
        loadState = .loading
        await load()
        if pendingJumpId == nil { return }
        // Still not found — it is older than the first page. Keep
        // loading more pages (bounded, like the auto-fill) until
        // it turns up or there is nothing left to load.
        var pagesFetched = 0
        while hasMore, pagesFetched < 8 {
            await loadMore()
            pagesFetched += 1
            if tryExpandPendingJump() { return }
        }
        // Genuinely not found: clear the pending jump and say so.
        pendingJumpId = nil
        confirm("Not in the loaded list — tap Load More.", kind: .info)
    }

    /// Apply a filter change (status / month / card / week / dates /
    /// bounds / sort). The list re-filters from the rows already
    /// loaded — and, since the server started filtering (Nov 30,
    /// 2026), refetches page 1 when the server-side part of the
    /// filters moved (the loaded rows are the OLD filter's subset).
    /// Search-only changes never refetch: search stays client-side
    /// over the loaded rows. Build 53 (audit C7): changing a filter
    /// LEAVES week mode — isWeekMode was sticky (only
    /// clearSearchAndFilters cleared it), so a filter change inside
    /// the week view kept the week list and the week total. Leaving
    /// week mode refetches page 1 (Dec 5, 2026 — audit S2), the
    /// same as clearSearchAndFilters.
    /// applyWeekFilter calls this BEFORE setting isWeekMode = true,
    /// so entering week mode is unaffected; the Filters sheet's
    /// Cancel does NOT call this (it restores the snapshot and
    /// persists only), so a Cancel leaves the list — including week
    /// mode — unchanged.
    public func filterChanged() {
        // Dec 5, 2026 — audit S2: leaving week/tzedaka mode
        // refetches page 1 instead of slicing the loaded rows
        // (see clearSearchAndFilters). The refetch is coalesced
        // with the server-filter refetch below through
        // serverRefetchTask — one Task, one load.
        if exitWeekOrTzedakaModeIfNeeded() {
            refetchAfterModeExit()
        }
        persistFilters()
        matchLimit = pageSize
        invalidateShownCaches()
        refetchIfServerFilterChanged()
        ensureSearchCorpus()
    }

    /// The week/tzedaka exit half of `filterChanged()`: clears the
    /// mode flags only — the refetch is the caller's job (see
    /// `refetchAfterModeExit`), because applyWeekFilter /
    /// applyTzedakaFilter / applyFundFilter load the week's / gift
    /// / fund rows themselves right after, and a refetch here would
    /// just be cancelled by their load(). Returns true when a mode
    /// was actually exited.
    @discardableResult
    private func exitWeekOrTzedakaModeIfNeeded() -> Bool {
        guard isWeekMode || isTzedakaMode else { return false }
        isWeekMode = false
        isTzedakaMode = false
        return true
    }

    public func persistFilters() {
        UserDefaults.standard.set(filters.sort.rawValue, forKey: Self.sortKey)
        UserDefaults.standard.set(filters.month, forKey: Self.monthKey)
        UserDefaults.standard.set(filters.card, forKey: Self.cardKey)
    }

    private func loadAllowanceState() async {
        do {
            let allowance = try await client.postgrest.householdAllowance(householdId: householdId)
            allowanceSet = allowance.allowanceExplicitlySet
        } catch {
            // Allowance state is presentation-only (sync-button
            // treatment); a failed read leaves it unknown (nil),
            // which the view renders like set — the common case —
            // instead of flashing the "not set" grey.
            allowanceSet = nil
        }
    }

    /// Suffix → institution map for bank icons (T-P1-2 — the same
    /// derivation Home uses: item → institution name, item → account
    /// mask). Best-effort, never blocks the list: a failed read
    /// leaves rows on their merchant icons.
    private func loadInstitutionMap() async {
        do {
            let pairs = try await client.postgrest.plaidItemInstitutions(householdId: householdId)
            let masks = try await client.postgrest.plaidAccountMasks(
                itemIds: pairs.map(\.itemId))
            var map: [String: String] = [:]
            for (itemId, mask) in masks {
                guard let mask,
                      let pair = pairs.first(where: { $0.itemId == itemId }),
                      let name = pair.institutionName else { continue }
                map[mask] = name
            }
            institutionBySuffix = map
        } catch {
            // Best-effort only: no error state.
        }
    }

    /// Confirmed merchant aliases for DISPLAY names (owner,
    /// Dec 2, 2026 — display follows aliases): the other half of
    /// the row-title resolution (see `merchantRules`, loaded by
    /// refreshRuleIcons). Best-effort and detached like the other
    /// extras — a failure leaves the previous list, and the rows
    /// read their direct-rule names, as before.
    private func loadMerchantAliases() async {
        if let aliases = try? await client.postgrest.merchantAliases(householdId: householdId) {
            self.merchantAliases = aliases
        }
    }

    /// Resolved display titles for a set of rows (owner, Dec 2,
    /// 2026 — display follows aliases): id → the alias-aware row
    /// title, for search matching in `filters.apply`. Built from
    /// the currently loaded rules + aliases; a row with neither
    /// resolves to its stored merchant, as before. Internal, not
    /// private: the export view applies the same map, so the file
    /// matches the list under a display-name search (Dec 5, 2026
    /// — audit S4).
    func displayNameMap(for rows: [Transaction]) -> [UUID: String] {
        Dictionary(uniqueKeysWithValues: rows.map {
            ($0.id, TransactionFormatting.rowTitle(for: $0, rules: merchantRules, aliases: merchantAliases))
        })
    }

    /// The fund a row belongs to, for search matching (Dec 5, 2026 —
    /// owner: search by fund name): id → the fund's display name —
    /// the event fund's name for a tagged row, else the main fund
    /// the row belongs to (Spending for an untagged charge, Tzedaka
    /// for a gift, Extra Spending for a fund charge). Other kinds
    /// belong to no fund and carry no entry, so they never match a
    /// fund word. Built from the loaded funds + custom names, like
    /// displayNameMap — and rebuilt on every `shownTransactions`
    /// recompute, so it can never go stale past the next keystroke.
    /// Internal, not private: the export view applies the same
    /// map, so the file matches the list under a fund-name search
    /// (Dec 5, 2026 — audit S4).
    func fundNameMap(for rows: [Transaction]) -> [UUID: String] {
        var map: [UUID: String] = [:]
        for row in rows {
            if let name = eventFundName(for: row) {
                map[row.id] = name
            } else {
                switch row.kind {
                case .charge:
                    map[row.id] = FundSectionID.spending.displayName(customNames: fundNames)
                case .charity:
                    map[row.id] = charityName
                case .fundCharge:
                    map[row.id] = fundName
                default:
                    break
                }
            }
        }
        return map
    }

    /// Refresh the icon resolver's server lists and look up icons
    /// for merchants on the loaded page that have none (owner,
    /// Dec 1, 2026 — merchant icons). Best-effort and detached
    /// (see the extras Task in load()): the list never waits on
    /// it, and a failure here never touches the list. The rules
    /// feed the rule-icon step (the icon is part of the rule, so
    /// it survives a rename); the server lists feed the curated
    /// and lookup steps. At most 10 lookups per load — the rest
    /// wait for the next load — and the server answers repeats
    /// from its cache, so a merchant is searched once, ever. A
    /// found domain bumps the shared icon-refresh observable, so
    /// the row re-renders with the icon when it lands; until
    /// then the row shows the monogram, never a delay.
    private func refreshRuleIcons() async {
        if let rules = try? await client.postgrest.merchantRules(householdId: householdId) {
            // The display names resolve through these too (owner,
            // Dec 2, 2026 — display follows aliases): reuse this
            // fetch for the row titles instead of a second rules
            // round trip.
            self.merchantRules = rules
            TransactionIconLookup.setRuleIconRules(rules)
        }
        await TransactionIconLookup.refreshServerIconLists(client: client)
        var seen: Set<String> = []
        var lookups = 0
        for row in loadedPage {
            guard lookups < 10 else { break }
            let key = MerchantDisplayName.squash(row.merchant)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            guard TransactionIconLookup.iconURL(for: row.merchant, marker: row.p2pMethod, logoURL: row.plaidLogoURL, cardSuffix: row.cardSuffix) == nil else { continue }
            // Owner-removed icon: no lookup, and it must not
            // spend one of the 10 slots (Dec 26, 2026).
            guard !TransactionIconLookup.isIconSuppressed(forMerchant: row.merchant) else { continue }
            lookups += 1
            _ = await TransactionIconLookup.lookupDomain(for: row.merchant, client: client)
        }
    }

    // MARK: - Export (build 45, Nov 18, 2026)

    /// The rows an export covers, fetched whole first: the list
    /// page only ever holds the rows loaded so far (25 at a time),
    /// so an export of the loaded page alone would silently miss
    /// the rows the user never tapped Load More for. The full
    /// history (~90 rows) is fetched in the background, then the
    /// active filters apply for the filtered scope, or nothing
    /// applies for Export all. Read-only — it never changes
    /// transactions. A failed fetch throws: a partial export must
    /// never present itself as the whole history.
    public func fetchExportRows(scope: TransactionExportScope) async throws -> [Transaction] {
        // Forced (speed, Dec 15, 2026): an export must cover the
        // history as it stands now, never a TTL copy — but the
        // fetch still joins one already in flight and its result
        // becomes the shared copy for the other screens.
        let all = try await wholeHistory(forceRefresh: true).rows
        switch scope {
        case .all:
            return all
        case .filtered:
            return filters.apply(to: all, displayNames: displayNameMap(for: all), fundNames: fundNameMap(for: all))
        }
    }

    /// The household name for the PDF header (`appState.
    /// householdName` is the first source — the view passes it
    /// when it has it; this is the fallback when it is nil).
    public func fetchHouseholdName() async -> String? {
        try? await client.postgrest.householdName(householdId: householdId)
    }

    // MARK: - Manual sync (everyone, bank + email)

    /// `runBankSync` (live.js:2842-2874): one sync at a time; a repeat
    /// tap while syncing is ignored. Then the list reloads.
    /// Build 64 (F-19, owner Nov 23, 2026): the sync button syncs
    /// EVERYTHING — Plaid bank AND Gmail email — and is open to
    /// members, not just admins (the old `isAdmin` guard meant
    /// members never saw a sync button, and the old path never
    /// pulled Gmail). ONE combined toast covers both halves, via
    /// the app-shell toast (`confirm` → `AppState.showToast`).
    /// The email half is best-effort: a failed email check never
    /// fails the bank sync, it just adds a line to the toast.
    /// The server auth relax (F-19, build 64: members may trigger
    /// a sync too, not just admins) is DEPLOYED (PR #102, Nov 24,
    /// 2026 — plaid-sync v27, gmail-poll v22). A member's sync
    /// works now; the 403 fallback below stays as a safety net
    /// and shows as one plain line ("Sync isn't available for
    /// members yet…"), never the server's 403 text.
    ///
    /// Build 69 (owner, Nov 24, 2026 — auto-sync on open):
    /// `quiet` runs the same sync without any toast — for the
    /// automatic sync on page open, so the list just updates and
    /// a failed auto-sync stays silent (the manual Sync control
    /// still shows its error). `lastSyncAt` is set at the start
    /// of every sync, manual or automatic.
    public func runSync(quiet: Bool = false) async {
        guard !isSyncing else { return }
        isSyncing = true
        lastSyncAt = Date()
        defer { isSyncing = false }
        // Email half starts NOW, in parallel with the bank half
        // (perf, Dec 14, 2026 — mirrors Home's syncBank): the
        // two edge calls are independent, and the old series
        // shape made the reload wait for Plaid, then Gmail, in
        // turn. If the bank half fails, the email check may
        // still have imported alerts; they show on the next
        // load, and the toast still names the bank failure.
        async let emailPoll = client.functions.gmailPoll(householdId: householdId)
        // Bank half: the existing Plaid sync. A 403 here is the
        // pre-deploy server (auth relax not live yet) — plain
        // words, no reload, no technical text.
        let outcome: EdgeFunctionsClient.PlaidSyncOutcome
        do {
            outcome = try await client.functions.plaidSyncAllowingPartialFailure(householdId: householdId, forceRefresh: !quiet)
        } catch let error as OnBudgetError {
            if !quiet {
                if case .adminOnly = error {
                    confirm("Sync isn't available for members yet.", kind: .error)
                } else if case .forbidden = error {
                    confirm("Sync isn't available for members yet.", kind: .error)
                } else {
                    confirmError(error.displayMessage)
                }
            }
            // The email half may still have imported alerts.
            historyCache.invalidate()
            return
        } catch {
            if !quiet { confirmError(OnBudgetError.displayMessage(for: error)) }
            historyCache.invalidate()
            return
        }
        // Email half: the parallel poll started above. A throw
        // here never fails the sync — the toast just says the
        // email check didn't run.
        let emailText: String?
        var emailFailed = false
        do {
            let poll = try await emailPoll
            let (text, isError) = EmailCheckMessage.text(
                topLevelError: nil,
                firstConnectionError: poll.firstError?.error,
                stored: poll.stored,
                duplicates: poll.duplicates,
                quarantined: poll.quarantined,
                unparseable: poll.unparseable,
                stale: poll.stale,
                minutesSincePreviousPoll: poll.minutesSincePreviousPoll
            )
            // Only mention email when it added something or
            // failed — a quiet "0 added" line adds nothing.
            emailFailed = isError
            emailText = (isError || poll.stored > 0) ? text : nil
        } catch {
            emailFailed = true
            emailText = "Email check didn't run — bank sync still finished."
        }
        // ONE combined toast for both halves.
        let bankText: String
        let bankKind: ToastStyle.Kind
        switch outcome {
        case .success(let result):
            if result.noBankConnected == true {
                bankText = "No bank connection yet — connect a bank account first."
                bankKind = .error
            } else {
                bankText = "Bank sync complete: \(result.added) new, \(result.updated) updated."
                bankKind = .success
            }
        case .partial(let partial):
            let names = partial.failedInstitutions.isEmpty
                ? partial.failedItems.joined(separator: ", ")
                : partial.failedInstitutions.joined(separator: ", ")
            bankText = "Sync finished, but \(names) failed — \(partial.result.added) new, \(partial.result.updated) updated."
            bankKind = .error
        }
        // ONE combined toast for both halves — unless quiet (the
        // automatic sync): then the list just updates, silently.
        if !quiet {
            // Failed email half => error toast, never green
            // success carrying a failure line (Dec 18, 2026).
            let combinedKind: ToastStyle.Kind = emailFailed ? .error : bankKind
            if let emailText {
                confirm("\(bankText) \(emailText)", kind: combinedKind)
            } else {
                confirm(bankText, kind: bankKind)
            }
        }
        // New bank/email rows may have landed: the shared
        // history drops before the reload, so no screen reads
        // pre-sync rows as fresh (speed, Dec 15, 2026).
        historyCache.invalidate()
        await load()
        // A sync can land rows in past (unlocked) weeks — late
        // postings, backfilled credits — so the stored closes
        // recompute, like any other week-math mutation.
        onWeekMathChanged?()
        if !quiet { scheduleSyncFollowUp() }
    }

    /// Plaid's forced refresh is async (extraction lands
    /// 10-30s after the tap; the webhook writes the rows) —
    /// recheck quietly so a posted charge appears without a
    /// second manual refresh (owner, Dec 18, 2026).
    private var syncFollowUpScheduled = false
    private func scheduleSyncFollowUp() {
        guard !syncFollowUpScheduled else { return }
        syncFollowUpScheduled = true
        Task { [weak self] in
            for delay in [12, 18] {
                try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
                guard let self, !self.isSyncing else { continue }
                await self.runSync(quiet: true)
            }
            self?.syncFollowUpScheduled = false
        }
    }

    /// The detached display extras behind a load (allowance
    /// flag, institution map, aliases, rule icons, filter
    /// cards): run in PARALLEL and coalesced (perf, Dec 14,
    /// 2026). The old shape awaited five fetches in series —
    /// the filter-card history read landed last, seconds after
    /// the list — and every load (tab switch, mutation, sync
    /// reload) spawned another chain on top of the last. One
    /// chain at a time now; a load landing mid-chain asks for
    /// one rerun, so a rename's fresh rules/icons are never
    /// skipped (owner, Dec 7, 2026 — icon/list sync).
    private var extrasTask: Task<Void, Never>?
    private var extrasRerunRequested = false

    /// Split/fund/refund-decision row data (owner, Dec 15,
    /// 2026 — speed): detached AFTER the rows reveal. It used
    /// to gate `.loaded` (five parallel fetches, slowest
    /// wins), so first paint waited on badge data. Badges
    /// and the week total fill in when it lands; a failure
    /// keeps the previous maps.
    private func loadRowDataDetached() {
        Task { [weak self] in
            guard let self else { return }
            async let splitsFetch = self.client.postgrest.splitAllocations(householdId: self.householdId)
            async let fundsFetch = self.client.postgrest.eventFunds(householdId: self.householdId)
            async let pendingFetch = self.client.postgrest.pendingSplitRefundReviewItems(householdId: self.householdId)
            async let decidedFetch = self.client.postgrest.decidedSplitRefundReviewItems(householdId: self.householdId)
            async let destinationsFetch = self.client.postgrest.refundDestinationDecisions(householdId: self.householdId)
            if let rows = try? await splitsFetch { self.splitParts = Self.splitPartsMap(from: rows) }
            if let funds = try? await fundsFetch {
                self.eventFunds = funds
                // Extra Spending balance for the Actions sheet
                // subline (Dec 20, 2026): fresh ledger-based
                // remaining, best-effort — a failed read keeps
                // the previous figure, never a false $0.
                if let remaining = try? await self.savingsRemainingCentsFresh() {
                    self.extraSpendingRemainingCents = remaining
                }
            }
            if let pending = try? await pendingFetch, let decided = try? await decidedFetch {
                let decisions = (try? await destinationsFetch) ?? []
                self.refundDestinations = Dictionary(uniqueKeysWithValues: decisions.map { ($0.refundId, $0) })
                self.nonSpendingRefundIds = Self.nonSpendingRefundIds(pending: pending, decided: decided, decisions: decisions)
                self.spendingSplitRefundIds = Self.spendingSplitRefundIds(decided: decided)
            }
            self.invalidateShownCaches()
        }
    }

    private func loadExtras() {
        if extrasTask != nil {
            extrasRerunRequested = true
            return
        }
        extrasTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.extrasRerunRequested = false
                async let allowance: Void = self.loadAllowanceState()
                async let institutions: Void = self.loadInstitutionMap()
                async let aliases: Void = self.loadMerchantAliases()
                async let icons: Void = self.refreshRuleIcons()
                await allowance
                await institutions
                await aliases
                await icons
            } while self.extrasRerunRequested
            self.extrasTask = nil
        }
    }

    /// Wait for the in-flight list load, if any, without
    /// starting one (perf, Dec 14, 2026): the tab's auto-sync
    /// defers behind the first load instead of competing with
    /// it (and with the Review load) in the first second on
    /// the tab — skeletons a beat longer over a frozen switch.
    public func awaitInFlightLoad() async {
        await loadTask?.value
    }

    /// Preload the first page during Home idle (owner, Dec 16,
    /// 2026 — first switch to Transactions lagged ~1s): the shell
    /// constructs this view model at launch, but nothing loaded
    /// it until TransactionsView's boot ran on the first tab
    /// switch — so that switch paid the skeleton, the page fetch
    /// and the first render of real rows all at once, with the
    /// Review / Trash / extras loads competing in the same
    /// second. The shell now calls this once Home has revealed
    /// and settled, so the first switch renders the loaded page
    /// immediately (the Dec 15 cached-rows-instant path).
    /// Strictly a warm-up, never a refresh: an already-loaded
    /// page is left alone (no refetch, no blanking), an
    /// in-flight load is joined rather than restarted, and a
    /// failed load is not retried in the background — the error
    /// state (or `resetFailedPreloadForRetry`, when nobody has
    /// seen it yet) is the entry path's to handle. The detached
    /// row data / extras / search corpus `load()` spawns ride
    /// along, so aliases, institutions and rule icons are warm
    /// by first entry too. No auto-sync here: syncing stays an
    /// on-open action (Home's open-sync already ran at launch).
    public func preloadFirstPageIfNeeded() async {
        // No cap reset here: the preload's load() is a
        // non-refresh load and resets the render cap itself,
        // and an already-loaded (possibly deep-paged) list is
        // left alone — tab return re-caps via capVisibleRows.
        switch loadState {
        case .idle:
            await load()
        case .loading:
            await awaitInFlightLoad()
        case .loaded, .failed:
            return
        }
    }

    /// A preload that failed while the user was still on Home
    /// must not poison the first entry (Dec 16, 2026): boot
    /// only loads from `.idle`, so a background failure left in
    /// `.failed` would greet the first switch with an error box
    /// for a transient blip the user never saw, instead of the
    /// retry a cold entry would have made. The shell calls this
    /// when the preload settles failed AND Transactions is not
    /// the visible tab; a failure the user is looking at keeps
    /// its error state and pull-to-refresh, exactly as before.
    public func resetFailedPreloadForRetry() {
        guard case .failed = loadState else { return }
        loadedPage = []
        hasMore = false
        loadState = .idle
    }

    /// Auto-sync on open (build 69, owner Nov 24, 2026): the
    /// Transactions page syncs itself when it appears (Plaid +
    /// Gmail, same `runSync` as the manual control — and members
    /// too, now the F-19 server relax is deployed), so family
    /// members see the latest transactions without tapping Sync.
    /// Throttled to once per 5 minutes — a manual sync counts
    /// too — and quiet: no toast on success or failure, the list
    /// just updates. The manual Sync control is unchanged.
    public func autoSyncIfNeeded() async {
        if isSyncing { return }
        if let last = lastSyncAt, Date().timeIntervalSince(last) < 300 { return }
        await runSync(quiet: true)
    }

    // MARK: - Row actions

    public func showAlert(title: String, message: String) {
        alertTitle = title
        alertMessage = message
        showAlert = true
    }

    private func appendAudit(action: String, detail: String) async {
        guard let actor = currentUserId else { return }
        let entry = AuditLogInsert(
            householdId: householdId,
            actor: actor,
            actorName: isAdmin ? "Admin" : "Member",
            action: action,
            detail: detail
        )
        // A blocked audit insert must not fail the action it logs.
        try? await client.postgrest.appendAudit(entry)
    }

    /// A post-mutation reload (build 140): forced — it must never
    /// join an in-flight load whose snapshot predates the mutation
    /// (the Xfinity rename, Dec 2, 2026). See load(force:).
    private func reloadAfterMutation() async {
        // The mutation changed transactions: drop the shared
        // history before reloading, so Funds/Review/search can
        // never read pre-mutation rows as fresh (speed, Dec 15,
        // 2026). The search corpus revalidates by stamp on the
        // load below.
        historyCache.invalidate()
        await load(force: true)
        // Dec 3, 2026 — T-11: a restore (or any mutation that
        // moves a row in or out of Trash) refreshes the dedicated
        // trash list too, when it was loaded — otherwise the
        // restored row would linger in the open Trash sheet.
        if trashedRows != nil {
            await loadTrash()
        }
    }

    /// Mark as Charity (live.js:3813-3832): admin only, charge only,
    /// pending or posted. A pending mark counts toward Given only
    /// once it posts. Refusals surface the server message verbatim.
    public func markAsCharity(_ transaction: Transaction) async -> Bool {
        guard isAdmin else {
            showAlert(title: "Admin Only", message: "Only the admin can mark transactions as charity.")
            return false
        }
        do {
            try await client.rpcs.markTransactionCharity(pTransactionId: transaction.id)
            confirm(
                "Marked as charity gift: \(TransactionFormatting.amountDisplay(for: transaction).text) to \(TransactionFormatting.displayMerchant(transaction.merchant)).",
                kind: .success
            )
            onWeekMathChanged?()
            // Reload in the background (owner, Nov 25, 2026):
            // the toast is already fired, so the caller does
            // not wait on the full reload — same pattern as
            // the Actions-sheet tag fix (build 78 item 9).
            Task { await reloadAfterMutation() }
            return true
        } catch let error as OnBudgetError {
            if error == .sessionExpired {
                loadState = .failed(error)
            }
            fail(title: "Could Not Mark as \(charityName)", message: error.displayMessage)
            return false
        } catch {
            fail(title: "Could Not Mark as \(charityName)", message: OnBudgetError.displayMessage(for: error))
            return false
        }
    }

    /// Reclassify ("Other", live.js:3922-3941). Charity is routed to
    /// the guarded mark-as-charity path, never sent to this RPC.
    /// Reason is required.
    ///
    /// Optimistic (owner, Nov 27, 2026 — the reclassify button
    /// lagged): the row's kind updates locally, so this returns
    /// immediately and the caller dismisses the Actions sheet at
    /// once. The old version awaited the RPC AND the full reload
    /// before returning, so the button sat disabled for the whole
    /// round-trip — and the toast fired while the sheet was
    /// still open, rendering twice (see TransactionsView).
    /// The RPC + reload run in the background (same shape as
    /// markAsCharity's background reload). Dec 9, 2026 — N-F4:
    /// the success toast used to fire here, BEFORE the RPC, so
    /// a close landing between the pre-check and the RPC showed
    /// success AND a failure alert together. The toast now fires
    /// only AFTER the RPC succeeds, like delete / exclude /
    /// restore / link / unlink — a banner only claims success
    /// when true (standing rule). On failure the local kind
    /// reverts and only the failure path fires (error toast on
    /// the main page + alert).
    public func reclassify(_ transaction: Transaction, to kind: TransactionKind, reason: String, confirmClosedWeek: Bool = false) async -> Bool {
        guard isAdmin else {
            showAlert(title: "Admin Only", message: "Only the admin can reclassify transactions.")
            return false
        }
        if kind == .charity {
            return await markAsCharity(transaction)
        }
        // Closed-week guard (owner, Dec 3, 2026 — v1): before any
        // optimistic update — a closed week shows the confirm
        // alert and the sheet stays open (false). The charity route
        // above is NOT guarded (its own RPC, not in v1).
        if !confirmClosedWeek, let closed = await closedWeekFor(transaction) {
            pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .reclassify(transaction: transaction, kind: kind, reason: reason))
            return false
        }
        let previousKind = transaction.kind
        applyLocalKind(kind, to: transaction.id)
        Task {
            do {
                try await client.rpcs.reclassifyTransaction(txnId: transaction.id, newKind: kind, reason: reason, pConfirmClosedWeek: confirmClosedWeek)
                // Dec 9, 2026 — N-F4: success is claimed only now,
                // after the RPC — never before it (see the doc
                // comment above).
                confirm("Transaction reclassified.", kind: .success)
                onWeekMathChanged?()
                await reloadAfterMutation()
            } catch let error as OnBudgetError {
                applyLocalKind(previousKind, to: transaction.id)
                if handleClosedWeek(error, transaction: transaction, mutation: .reclassify(transaction: transaction, kind: kind, reason: reason)) {
                    await reloadAfterMutation()
                } else {
                    fail(title: "Could Not Reclassify", message: error.displayMessage)
                    await reloadAfterMutation()
                }
            } catch {
                applyLocalKind(previousKind, to: transaction.id)
                fail(title: "Could Not Reclassify", message: OnBudgetError.displayMessage(for: error))
                await reloadAfterMutation()
            }
        }
        return true
    }

    /// Swap one loaded row's kind in place (optimistic reclassify
    /// above): the list re-renders with the new kind at once, and
    /// the background reload replaces it with the server row.
    /// No-op when the row is not in the loaded page — the reload
    /// still lands the server state.
    private func applyLocalKind(_ kind: TransactionKind, to id: UUID) {
        guard loadedPage.contains(where: { $0.id == id }) else { return }
        loadedPage = loadedPage.map { $0.id == id ? $0.withKind(kind) : $0 }
        if case .loaded = loadState {
            loadState = .loaded(loadedPage)
        }
    }

    // MARK: - Event spending funds (owner, Nov 28, 2026 — core)

    /// Group split-allocation rows by transaction, parts in
    /// sort order (Dec 3, 2026 — T-12: the mapping out of
    /// `loadSplits`, so the load path can apply pre-fetched rows
    /// without re-fetching).
    private static func splitPartsMap(from rows: [SplitAllocation]) -> [UUID: [SplitAllocation]] {
        var map: [UUID: [SplitAllocation]] = [:]
        for row in rows {
            map[row.transactionId, default: []].append(row)
        }
        for key in map.keys {
            map[key] = map[key]?.sorted { $0.sortOrder < $1.sortOrder }
        }
        return map
    }

    /// The split refunds that stay out of spending (Dec 3, 2026 —
    /// T-12: the set out of `loadSplits`): every pending review
    /// item plus every decided-to-Tzedaka one. Plus, Dec 9, 2026
    /// (refund choose-category): every refund decided to a fund
    /// other than Spending — its money already went there, so it
    /// must not net against week charges here either.
    private static func nonSpendingRefundIds(pending: [SplitRefundReviewItem], decided: [SplitRefundReviewItem], decisions: [RefundDestinationDecision] = []) -> Set<UUID> {
        var ids = Set(pending.map(\.refundTransactionId))
        ids.formUnion(decided.filter { $0.decidedDestination == .tzedaka }.map(\.refundTransactionId))
        ids.formUnion(decisions.filter { $0.isNonSpending }.map(\.refundId))
        return ids
    }

    /// The split refunds decided to spending (Dec 3, 2026 — T-08):
    /// they net as unlinked refunds in the refund's dated week,
    /// never against the purchase.
    private static func spendingSplitRefundIds(decided: [SplitRefundReviewItem]) -> Set<UUID> {
        Set(decided.filter { $0.decidedDestination == .spending }.map(\.refundTransactionId))
    }

    /// Split a purchase between Spending and Tzedaka (owner, Dec
    /// 1, 2026 — Purchases & Tzedaka only): admin only, charge
    /// rows only, live rows only. `parts` must sum exactly to the
    /// transaction total — the editor guarantees that by
    /// construction (one part entered, the other the remainder);
    /// an empty array clears the split. Optimistic, like
    /// setTransactionEventFund: the parts swap locally and the
    /// success toast fires at once, so the caller dismisses the
    /// Actions sheet at once; the RPC + reload run in the
    /// background. On failure the local parts revert and the
    /// failure path fires a red toast.
    public func setTransactionSplit(_ transaction: Transaction, parts: [(destination: SplitDestination, amountCents: Int)]) async -> Bool {
        guard isAdmin else {
            showAlert(title: "Admin Only", message: "Only the admin can split purchases.")
            return false
        }
        guard transaction.kind == .charge, transaction.amountCents > 1,
              transaction.state != .reversed, !transaction.isInTrash else {
            showAlert(title: "Can't Split This Row", message: "Only a purchase of more than 1¢ can be split.")
            return false
        }
        let previousParts = splitParts[transaction.id]
        if parts.isEmpty {
            splitParts.removeValue(forKey: transaction.id)
        } else {
            // Local rows for the optimistic render: the server
            // assigns the real ids on save; the reload replaces
            // these placeholders with them.
            splitParts[transaction.id] = parts.enumerated().map { index, part in
                SplitAllocation(
                    id: UUID(), transactionId: transaction.id, householdId: householdId,
                    destination: part.destination, amountCents: part.amountCents,
                    sortOrder: index, createdAt: ""
                )
            }
        }
        confirm(parts.isEmpty ? "Split removed — it counts as a purchase again." : "Split saved.", kind: .success)
        Task {
            do {
                try await client.rpcs.setTransactionSplit(pTransactionId: transaction.id, pParts: parts)
                onWeekMathChanged?()
                await reloadAfterMutation()
            } catch let error as OnBudgetError {
                if let previousParts {
                    splitParts[transaction.id] = previousParts
                } else {
                    splitParts.removeValue(forKey: transaction.id)
                }
                fail(title: "Could Not Save Split", message: error.displayMessage)
                await reloadAfterMutation()
            } catch {
                if let previousParts {
                    splitParts[transaction.id] = previousParts
                } else {
                    splitParts.removeValue(forKey: transaction.id)
                }
                fail(title: "Could Not Save Split", message: OnBudgetError.displayMessage(for: error))
                await reloadAfterMutation()
            }
        }
        return true
    }

    /// Move a purchase onto an event fund, back to regular
    /// spending (fund nil), or to a different fund — admin only,
    /// charge rows only (the server enforces both, plus the fund
    /// being active and in the same household). Optimistic, like
    /// reclassify: the row's tag swaps locally and the success
    /// toast fires at once, so the caller dismisses the Actions
    /// sheet at once; the RPC + reload run in the background. On
    /// failure the local tag reverts and the failure path fires.
    public func setTransactionEventFund(_ transaction: Transaction, to fund: EventFund?) async -> Bool {
        guard isAdmin else {
            showAlert(title: "Admin Only", message: "Only the admin can move purchases to spending funds.")
            return false
        }
        // Extra Spending tag guard (owner, Dec 1, 2026 — §3.4): a
        // purchase can only be tagged to the fund when the remaining
        // cap (ledger sum minus tagged charges net of linked refunds;
        // pending top-ups do not count) covers its full amount.
        // Otherwise refuse with a red toast and tag nothing — the
        // sheet stays open (the caller dismisses only on true).
        // The figures are read FRESH here, not the Funds page's
        // cached summary: a money decision must not rest on a stale
        // balance. If the fresh read fails, the tag proceeds and the
        // server enforces the same guard — the RPC is the backstop.
        // Chanuka and other event funds never check the cap.
        if let fund, fund.isSavings {
            do {
                let remaining = try await savingsRemainingCentsFresh()
                extraSpendingRemainingCents = remaining
                if transaction.amountCents > remaining {
                    confirmError("Not enough in \(fund.name) — \(MoneyFormat.formatCents(remaining)) left, \(MoneyFormat.formatCents(transaction.amountCents - remaining)) short")
                    return false
                }
            } catch {
                // Fresh read failed — let the server decide.
            }
        }
        // Excluded row (owner, Dec 20, 2026 — WHITE HOUSE
        // $113.88, excluded as "Long term spending" because no
        // Extra Spending label showed): tagging it IS the
        // decision, so restore first, then tag. The cap guard
        // above already ran, so an insufficient balance never
        // un-excludes the row. The server refuses to tag a
        // trashed row, hence restore-then-tag, in that order.
        if fund != nil, transaction.isInTrash, !transaction.isAutoMergedShell {
            do {
                try await client.rpcs.restoreTransaction(txnId: transaction.id)
            } catch let error as OnBudgetError {
                fail(title: "Could Not Move Purchase", message: error.displayMessage)
                return false
            } catch {
                fail(title: "Could Not Move Purchase", message: OnBudgetError.displayMessage(for: error))
                return false
            }
        }
        let previousFundId = transaction.eventFundId
        applyLocalEventFund(fund?.id, to: transaction.id)
        if let fund {
            confirm("Moved to \(fund.name).", kind: .success)
        } else {
            confirm("Moved back to regular spending.", kind: .success)
        }
        Task {
            do {
                try await client.rpcs.setTransactionEventFund(pTransactionId: transaction.id, pFundId: fund?.id)
                onWeekMathChanged?()
                await reloadAfterMutation()
            } catch let error as OnBudgetError {
                applyLocalEventFund(previousFundId, to: transaction.id)
                fail(title: "Could Not Move Purchase", message: error.displayMessage)
                await reloadAfterMutation()
            } catch {
                applyLocalEventFund(previousFundId, to: transaction.id)
                fail(title: "Could Not Move Purchase", message: OnBudgetError.displayMessage(for: error))
                await reloadAfterMutation()
            }
        }
        return true
    }

    /// Extra Spending tapped when the household has no savings
    /// fund row yet (owner, Dec 20, 2026 — his household was the
    /// one the Dec 2 backfill missed, so the option vanished
    /// entirely): the option still shows, and the tap says
    /// plainly why it cannot tag yet — balance and shortfall
    /// first when the cap is short. Never a silent no-op.
    public func extraSpendingUnavailableTap(_ transaction: Transaction, fundName: String) {
        if let remaining = extraSpendingRemainingCents, transaction.amountCents > remaining {
            confirmError("Not enough in \(fundName) — \(MoneyFormat.formatCents(remaining)) left, \(MoneyFormat.formatCents(transaction.amountCents - remaining)) short")
        } else {
            confirmError("\(fundName) is not set up yet — please try again shortly")
        }
    }

    /// The Extra Spending remaining cap, read fresh from the server:
    /// the fund ledger sum (the cap — pending top-ups are not in the
    /// ledger) minus tagged charges net of their linked refunds
    /// (`EventFund.spentCents`, the same helper Home and Funds use).
    /// Used by the tag guard above; the server re-checks in
    /// `set_transaction_event_fund`.
    private func savingsRemainingCentsFresh() async throws -> Int {
        let ledger = try await client.postgrest.fundLedger(householdId: householdId)
        let cap = ledger.reduce(0) { $0 + $1.amountCents }
        guard let savings = savingsFund else { return cap }
        let tagged = try await client.postgrest.eventFundTransactions(fundId: savings.id)
        let refunds = try await client.postgrest.refundRows(householdId: householdId)
        let spent = EventFund.spentCents(transactions: tagged + refunds, fundId: savings.id)
        return cap - spent
    }

    /// Swap one loaded row's event-fund tag in place (optimistic
    /// tag above): the list re-renders with the new counts at
    /// once, and the background reload replaces it with the
    /// server row.
    private func applyLocalEventFund(_ fundId: UUID?, to id: UUID) {
        guard loadedPage.contains(where: { $0.id == id }) else { return }
        loadedPage = loadedPage.map { $0.id == id ? $0.withEventFundId(fundId) : $0 }
        if case .loaded = loadState {
            loadState = .loaded(loadedPage)
        }
    }

    // MARK: - Recurring expenses (build 67, owner Nov 23, 2026)

    /// Tag a money-out transaction as a recurring Expense — the
    /// Actions sheet's Expense row, AFTER the editor: the editor
    /// opens first with a draft (name + amount prefilled, frequency
    /// unpicked), and Save lands here with the name, amount and
    /// frequency the user picked (owner, Dec 1, 2026 —
    /// expense-label rule: the frequency is REQUIRED at label
    /// time, no silent monthly default — the old tagExpense that
    /// hardcoded .monthly is gone). The RPC reclassifies to kind
    /// 'expense' (admin only, 35-day lock, same guards as
    /// reclassify) and creates the expense row at the chosen
    /// frequency; name / amount edits from the editor are then
    /// applied the same way updateExpense applies them (the
    /// merchant rename + the expense update). Returns true only
    /// when the tag committed — the editor stays open on false
    /// (a failed tag never dismisses the form). The list reloads,
    /// so the week figures drop the expense from spending at once
    /// (Home and Transactions read the same total — the F-1 rule).
    public func tagExpenseWithDetails(_ transaction: Transaction, name: String, amountCents: Int, frequency: ExpenseFrequency) async -> Bool {
        guard isAdmin else {
            showAlert(title: "Admin Only", message: "Only the admin can tag transactions as expenses.")
            return false
        }
        do {
            let expenseId = try await client.rpcs.tagTransactionExpense(
                pTransactionId: transaction.id, pFrequency: frequency, pReason: "")
            let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let expense = RecurringExpense(
                id: expenseId, householdId: householdId, transactionId: transaction.id,
                name: displayName, amountCents: amountCents, frequency: frequency)
            // The editor's name / amount, applied like
            // updateExpense: the name renames the merchant
            // (display name, everywhere), the amount is the
            // recurring amount — the linked transaction's own
            // amount is never touched. Skipped when the editor
            // kept the prefilled values, so the common path is
            // one RPC, not two.
            if MerchantDisplayName.key(displayName) != MerchantDisplayName.key(transaction.merchant)
                || amountCents != transaction.amountCents {
                if MerchantDisplayName.key(displayName) != MerchantDisplayName.key(transaction.merchant) {
                    try await MerchantRename.applyMerchantDisplayName(
                        client: client, householdId: householdId, bankName: transaction.merchant,
                        transactionId: transaction.id, displayName: displayName)
                }
                try await client.rpcs.updateRecurringExpense(
                    pExpenseId: expense.id, pName: displayName, pAmountCents: amountCents, pFrequency: frequency)
            }
            // Build 140 (owner, Dec 2, 2026 — the Xfinity expense
            // never landed): verify the row persisted before the
            // green toast — a returned id is not proof on its own.
            let savedExpenses = try await client.postgrest.recurringExpenses(householdId: householdId)
            guard savedExpenses.contains(where: { $0.id == expenseId }) else {
                throw OnBudgetError.unknown("The expense did not save — please try again.")
            }
            confirm("Expense tagged.", kind: .success)
            onWeekMathChanged?()
            await reloadAfterMutation()
            return true
        } catch let error as OnBudgetError {
            fail(title: "Could Not Tag as Expense", message: error.displayMessage)
            return false
        } catch {
            fail(title: "Could Not Tag as Expense", message: OnBudgetError.displayMessage(for: error))
            return false
        }
    }

    /// Save the expense editor's changes (name / amount /
    /// frequency) for one expense. Owner, Dec 1, 2026 — the
    /// editor's Name IS the merchant's name: saving renames the
    /// merchant (display name, everywhere — the bank name never
    /// changes) and the expense takes that name. The display name
    /// is stored UPPER, like every merchant name. The linked
    /// transaction's own amount is never touched. An expense with
    /// no linked transaction (created from scratch) has no
    /// merchant to rename — its name is just the expense's own.
    public func updateExpense(_ expense: RecurringExpense, name: String, amountCents: Int, frequency: ExpenseFrequency) async -> Bool {
        guard isAdmin else {
            showAlert(title: "Admin Only", message: "Only the admin can edit expenses.")
            return false
        }
        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        do {
            if let transactionId = expense.transactionId {
                let bankName = loadedPage.first(where: { $0.id == transactionId })?.merchant
                try await MerchantRename.applyMerchantDisplayName(
                    client: client, householdId: householdId, bankName: bankName,
                    transactionId: transactionId, displayName: displayName)
            }
            try await client.rpcs.updateRecurringExpense(
                pExpenseId: expense.id, pName: displayName, pAmountCents: amountCents, pFrequency: frequency)
            confirm("Expense saved.", kind: .success)
            await reloadAfterMutation()
            return true
        } catch let error as OnBudgetError {
            fail(title: "Could Not Save Expense", message: error.displayMessage)
            return false
        } catch {
            fail(title: "Could Not Save Expense", message: OnBudgetError.displayMessage(for: error))
            return false
        }
    }

    /// Remove one expense: deletes the expense row AND reclassifies
    /// the linked transaction back to 'charge', so it counts as
    /// weekly spending again.
    public func removeExpense(_ expense: RecurringExpense) async -> Bool {
        guard isAdmin else {
            showAlert(title: "Admin Only", message: "Only the admin can remove expenses.")
            return false
        }
        do {
            try await client.rpcs.removeRecurringExpense(pExpenseId: expense.id, pReason: "")
            confirm("Expense removed.", kind: .success)
            onWeekMathChanged?()
            await reloadAfterMutation()
            return true
        } catch let error as OnBudgetError {
            fail(title: "Could Not Remove Expense", message: error.displayMessage)
            return false
        } catch {
            fail(title: "Could Not Remove Expense", message: OnBudgetError.displayMessage(for: error))
            return false
        }
    }

    /// Delete (live.js:3942-3970): hand-written rows delete
    /// permanently; bank/email/file rows move to Trash (never a true
    /// erase — the bank would re-sync them).
    public func delete(_ transaction: Transaction, reason: String, confirmClosedWeek: Bool = false) async -> Bool {
        guard isAdmin else {
            showAlert(title: "Admin Only", message: "Only the admin can delete transactions.")
            return false
        }
        // Closed-week guard (owner, Dec 3, 2026 — v1): only the
        // exclude path (bank/email/file rows) is guarded — a
        // hand-written row's permanent delete is a different RPC,
        // not in v1.
        if transaction.source != .manual, !confirmClosedWeek, let closed = await closedWeekFor(transaction) {
            pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .delete(transaction: transaction, reason: reason))
            return false
        }
        do {
            if transaction.source == .manual {
                try await client.rpcs.deleteTransaction(pTransactionId: transaction.id)
                confirm("Transaction deleted.", kind: .success)
            } else {
                try await client.rpcs.excludeTransaction(txnId: transaction.id, reason: reason, pConfirmClosedWeek: confirmClosedWeek)
                confirm("Moved to trash bin.", kind: .success)
            }
            onWeekMathChanged?()
            await reloadAfterMutation()
            return true
        } catch let error as OnBudgetError {
            if handleClosedWeek(error, transaction: transaction, mutation: .delete(transaction: transaction, reason: reason)) { return false }
            fail(title: "Could Not Delete", message: error.displayMessage)
            return false
        } catch {
            fail(title: "Could Not Delete", message: OnBudgetError.displayMessage(for: error))
            return false
        }
    }

    /// Exclude a row from the spending math WITHOUT reclassifying
    /// it (build 50, owner Nov 20, 2026): the owner had to misuse
    /// "Transfer" to get a row out of the math because there was
    /// no Exclude. Same server call as Delete for a bank/email row
    /// (`exclude_transaction` → Trash, restorable, admin only,
    /// 35-day lock) — the kind stays what it is and the merchant
    /// stays visible. A hand-entered row is excluded the same way
    /// (to Trash, restorable), not permanently deleted.
    public func exclude(_ transaction: Transaction, reason: String, confirmClosedWeek: Bool = false) async -> Bool {
        guard isAdmin else {
            showAlert(title: "Admin Only", message: "Only the admin can exclude transactions.")
            return false
        }
        // Closed-week guard (owner, Dec 3, 2026 — v1).
        if !confirmClosedWeek, let closed = await closedWeekFor(transaction) {
            pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .exclude(transaction: transaction, reason: reason))
            return false
        }
        do {
            try await client.rpcs.excludeTransaction(txnId: transaction.id, reason: reason, pConfirmClosedWeek: confirmClosedWeek)
            confirm("Transaction excluded.", kind: .success)
            onWeekMathChanged?()
            await reloadAfterMutation()
            return true
        } catch let error as OnBudgetError {
            if handleClosedWeek(error, transaction: transaction, mutation: .exclude(transaction: transaction, reason: reason)) { return false }
            fail(title: "Could Not Exclude", message: error.displayMessage)
            return false
        } catch {
            fail(title: "Could Not Exclude", message: OnBudgetError.displayMessage(for: error))
            return false
        }
    }

    /// Restore a trashed row (live.js:1190). Restores the stored
    /// `pre_exclusion_state`; refuses with "cannot restore: no prior
    /// state recorded" when none was recorded — that text is carried
    /// through unchanged.
    ///
    /// Build 44, change 2 — PRE-CHECK, not error-driven: the Trash
    /// row already carries `preExclusionState` (decoded from the
    /// `*` list load, same load as `trashTransactions`), so a NULL
    /// snapshot is known BEFORE any RPC call. A nil snapshot sets
    /// `pendingForceRestoreTransaction` and TrashView shows the
    /// confirm popup directly — no wasted restore call, no failure
    /// alert flashed first. The error-driven fallback below covers
    /// only stale data (a snapshot present at load, gone by the
    /// time the server looks).
    public func restore(_ transaction: Transaction, confirmClosedWeek: Bool = false) async -> Bool {
        // Auto-merged shell (owner, Dec 14, 2026): never
        // restorable — the bank row already counts the purchase.
        guard !transaction.isAutoMergedShell else { return false }
        guard isAdmin else {
            showAlert(title: "Admin Only", message: "Only the admin can restore transactions.")
            return false
        }
        if transaction.preExclusionState == nil {
            pendingForceRestoreTransaction = transaction
            return false
        }
        // Closed-week guard (owner, Dec 3, 2026 — v1): after the
        // force-restore pre-check above (a row with no snapshot
        // takes that path, never this one).
        if !confirmClosedWeek, let closed = await closedWeekFor(transaction) {
            pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .restore(transaction: transaction))
            return false
        }
        do {
            try await client.rpcs.restoreTransaction(txnId: transaction.id, pConfirmClosedWeek: confirmClosedWeek)
            await appendAudit(
                action: "Transaction restored",
                detail: "\(TransactionFormatting.displayMerchant(transaction.merchant)) returned to the week."
            )
            confirm("Transaction restored.", kind: .success)
            onWeekMathChanged?()
            await reloadAfterMutation()
            return true
        } catch let error as OnBudgetError {
            if handleClosedWeek(error, transaction: transaction, mutation: .restore(transaction: transaction)) { return false }
            if case .cannotRestore = error {
                pendingForceRestoreTransaction = transaction
                return false
            }
            fail(title: "Could Not Restore", message: error.displayMessage)
            return false
        } catch {
            fail(title: "Could Not Restore", message: OnBudgetError.displayMessage(for: error))
            return false
        }
    }

    /// Force-restore a bank-dropped Trash row (build 44, change 2):
    /// called only from the Trash confirm popup, after the admin
    /// confirmed the bank really still holds the money. Calls
    /// `force_restore_transaction`, which restores the row as
    /// verified with source='restored'. The normal `restore(_:)`
    /// path is untouched — rows WITH a snapshot never reach here.
    public func forceRestore(_ transaction: Transaction) async -> Bool {
        guard !transaction.isAutoMergedShell else { return false }
        guard isAdmin else {
            showAlert(title: "Admin Only", message: "Only the admin can restore transactions.")
            return false
        }
        do {
            try await client.rpcs.forceRestoreTransaction(txnId: transaction.id)
            await appendAudit(
                action: "Transaction force-restored",
                detail: "\(TransactionFormatting.displayMerchant(transaction.merchant)) returned to the week as verified (bank-dropped row)."
            )
            confirm("Transaction restored.", kind: .success)
            onWeekMathChanged?()
            await reloadAfterMutation()
            return true
        } catch let error as OnBudgetError {
            fail(title: "Could Not Restore", message: error.displayMessage)
            return false
        } catch {
            fail(title: "Could Not Restore", message: OnBudgetError.displayMessage(for: error))
            return false
        }
    }

    // MARK: - Refund linking (live.js:3862-3921)

    /// One page of candidate purchases for linking a refund by
    /// hand (owner, Dec 15, 2026): whole history, newest first,
    /// Same merchant (merchant-stem `ilike`) or All merchants,
    /// paged with Load More. The fetch probes `pageSize + 1` rows
    /// so `hasMore` is exact — Load More shows only when another
    /// page really exists.
    public func linkCandidatePage(
        for refund: Transaction,
        scope: RefundLinkCandidates.Scope,
        offset: Int
    ) async -> (rows: [Transaction], hasMore: Bool) {
        let stem = scope == .sameMerchant
            ? RefundLinkCandidates.merchantStem(for: refund.merchant)
            : nil
        do {
            let fetched = try await client.postgrest.refundLinkCandidates(
                householdId: householdId,
                refundDate: refund.date,
                merchantStem: stem,
                limit: RefundLinkCandidates.pageSize + 1,
                offset: offset
            )
            return (
                rows: Array(fetched.prefix(RefundLinkCandidates.pageSize)),
                hasMore: fetched.count > RefundLinkCandidates.pageSize
            )
        } catch {
            return (rows: [], hasMore: false)
        }
    }

    /// Exact-amount candidates, fetched separately so they pin
    /// first even when they sit beyond the first page (owner,
    /// Dec 15, 2026 — labeled "Same amount" in the picker).
    public func linkExactAmountCandidates(
        for refund: Transaction,
        scope: RefundLinkCandidates.Scope
    ) async -> [Transaction] {
        let stem = scope == .sameMerchant
            ? RefundLinkCandidates.merchantStem(for: refund.merchant)
            : nil
        do {
            return try await client.postgrest.refundLinkCandidates(
                householdId: householdId,
                refundDate: refund.date,
                merchantStem: stem,
                amountCents: abs(refund.amountCents),
                limit: 50,
                offset: 0
            )
        } catch {
            return []
        }
    }

    /// Every candidate in the scope, for picker search (owner,
    /// Dec 15, 2026 — search covers the whole history, not just
    /// the pages already loaded, same as Transactions search).
    /// Pages until the probe says no more; the page cap is a
    /// runaway guard, far beyond a household's charge count.
    public func linkAllCandidates(
        for refund: Transaction,
        scope: RefundLinkCandidates.Scope
    ) async -> [Transaction] {
        var all: [Transaction] = []
        var offset = 0
        for _ in 0..<40 {
            let page = await linkCandidatePage(for: refund, scope: scope, offset: offset)
            all += page.rows
            guard page.hasMore else { break }
            offset += RefundLinkCandidates.pageSize
        }
        return all
    }

    /// The linked purchase's summary for the unlink sheet (live.js:3867).
    public func linkedPurchaseSummary(for refund: Transaction) async -> (merchant: String, amountCents: Int, date: String)? {
        guard let purchaseId = refund.originalPurchaseId else { return nil }
        do {
            return try await client.postgrest.linkedPurchaseSummary(purchaseId: purchaseId)
        } catch {
            return nil
        }
    }

    public func linkRefund(_ refund: Transaction, to purchase: Transaction, confirmClosedWeek: Bool = false) async -> Bool {
        guard isAdmin else {
            showAlert(title: "Admin Only", message: "Only the admin can link refunds.")
            return false
        }
        // Closed-week guard (owner, Dec 3, 2026 — v1): BOTH weeks
        // the server guards (Dec 3, 2026 — R-N2) — the refund's
        // week and the purchase's week, earliest closed one named.
        if !confirmClosedWeek, let closed = await closedWeek(forDates: [refund.date, purchase.date], householdId: householdId, postgrest: client.postgrest) {
            pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .linkRefund(refund: refund, purchase: purchase))
            return false
        }
        do {
            _ = try await client.rpcs.linkRefund(pRefundId: refund.id, pPurchaseId: purchase.id, pConfirmClosedWeek: confirmClosedWeek)
            confirm("Refund linked to its purchase.", kind: .success)
            onWeekMathChanged?()
            await reloadAfterMutation()
            return true
        } catch let error as OnBudgetError {
            if handleClosedWeek(error, transaction: refund, mutation: .linkRefund(refund: refund, purchase: purchase)) { return false }
            fail(title: "Could Not Link Refund", message: error.displayMessage)
            return false
        } catch {
            fail(title: "Could Not Link Refund", message: OnBudgetError.displayMessage(for: error))
            return false
        }
    }

    /// Unlink a refund (live.js:3862-3875). The server refuses when a
    /// restoration entry already exists ("already restored") — that
    /// refusal surfaces verbatim.
    public func unlinkRefund(_ refund: Transaction, confirmClosedWeek: Bool = false) async -> Bool {
        guard isAdmin else {
            showAlert(title: "Admin Only", message: "Only the admin can unlink refunds.")
            return false
        }
        // Closed-week guard (owner, Dec 3, 2026 — v1): BOTH weeks
        // the server guards (Dec 3, 2026 — R-N2). The purchase's
        // week comes from the linked-purchase lookup; when it
        // cannot be loaded the refund's week is checked and the
        // backstop names the server's week.
        if !confirmClosedWeek {
            var dates = [refund.date]
            if let purchase = await linkedPurchaseSummary(for: refund) {
                dates.append(purchase.date)
            }
            if let closed = await closedWeek(forDates: dates, householdId: householdId, postgrest: client.postgrest) {
                pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .unlinkRefund(refund: refund))
                return false
            }
        }
        do {
            try await client.rpcs.unlinkRefund(pRefundId: refund.id, pConfirmClosedWeek: confirmClosedWeek)
            confirm("Refund unlinked.", kind: .success)
            onWeekMathChanged?()
            await reloadAfterMutation()
            return true
        } catch let error as OnBudgetError {
            if handleClosedWeek(error, transaction: refund, mutation: .unlinkRefund(refund: refund)) { return false }
            fail(title: "Could Not Unlink Refund", message: error.displayMessage)
            return false
        } catch {
            fail(title: "Could Not Unlink Refund", message: OnBudgetError.displayMessage(for: error))
            return false
        }
    }

    /// Manage Refund (owner, Dec 18, 2026): change or clear where
    /// an unlinked refund's money goes. The server reverses the
    /// prior destination's money first. Nil destination clears it
    /// back to needing a decision (and linkable again).
    public func changeRefundDestination(_ refund: Transaction, to destination: RefundDestination?, fundId: UUID? = nil, confirmClosedWeek: Bool = false) async -> Bool {
        guard isAdmin else {
            showAlert(title: "Admin Only", message: "Only the admin can manage refunds.")
            return false
        }
        if !confirmClosedWeek, let closed = await closedWeekFor(refund) {
            pendingClosedWeek = ClosedWeekConfirm(week: closed, mutation: .changeRefundDestination(refund: refund, destination: destination, fundId: fundId))
            return false
        }
        do {
            _ = try await client.rpcs.changeRefundDestination(pRefundId: refund.id, pDestination: destination, pFundId: fundId, pConfirmClosedWeek: confirmClosedWeek)
            confirm(destination == nil ? "Refund needs a decision again." : "Refund destination changed.", kind: .success)
            onWeekMathChanged?()
            await reloadAfterMutation()
            return true
        } catch let error as OnBudgetError {
            if handleClosedWeek(error, transaction: refund, mutation: .changeRefundDestination(refund: refund, destination: destination, fundId: fundId)) { return false }
            fail(title: "Could Not Change Refund", message: error.displayMessage)
            return false
        } catch {
            fail(title: "Could Not Change Refund", message: OnBudgetError.displayMessage(for: error))
            return false
        }
    }

    /// Debt owed right now, for the Pay Overspent option (shown
    /// only when this is above zero, with the amount named).
    public func fetchDebtBalanceCents() async -> Int? {
        try? await client.rpcs.debtBalanceCents(householdId: householdId)
    }

    // MARK: - Manual add (Purchase / Donation)

    public enum ManualAddOutcome {
        /// Saved (or replayed under the same client key).
        case saved
        /// A row already exists with the same merchant + amount + date.
        case possibleDuplicate
        case failed(OnBudgetError)
    }

    /// The duplicate check before a manual add (live.js:2744-2746):
    /// same merchant + amount + date.
    public func hasPossibleDuplicate(merchant: String, amountCents: Int, date: String) async -> Bool {
        do {
            return try await client.postgrest.hasPossibleDuplicate(
                householdId: householdId,
                merchant: merchant.trimmingCharacters(in: .whitespaces).uppercased(),
                amountCents: amountCents,
                date: date
            )
        } catch {
            return false
        }
    }

    /// Save a hand-entered purchase (live.js:2744-2761): merchant
    /// upper-cased, `source: manual`, `state: provisional`, `kind:
    /// charge`. Purchases-only — no manual-refund flow (owner
    /// decision Nov 3). `force` skips the duplicate check (the user
    /// confirmed "Add Anyway"). Double-tap guard: the caller disables
    /// Save while `isSaving` is true.
    public func savePurchase(
        merchant: String,
        amountCents: Int,
        date: String,
        cardSuffix: String,
        force: Bool = false
    ) async -> ManualAddOutcome {
        guard !isSaving else { return .failed(.unknown("Already saving.")) }
        isSaving = true
        defer { isSaving = false }
        if !force, await hasPossibleDuplicate(merchant: merchant, amountCents: amountCents, date: date) {
            return .possibleDuplicate
        }
        let insert = ManualTransactionInsert(
            householdId: householdId,
            date: date,
            merchant: merchant,
            amountCents: amountCents,
            cardSuffix: cardSuffix
        )
        do {
            _ = try await client.postgrest.insertTransactions([insert])
            await appendAudit(
                action: "Transaction added by hand",
                detail: "\(TransactionFormatting.displayMerchant(merchant)) \(TransactionFormatting.formatCents(amountCents)) on \(TransactionFormatting.fmtLong(date))."
            )
            confirm("Transaction added.", kind: .success)
            onWeekMathChanged?()
            await reloadAfterMutation()
            return .saved
        } catch let error as OnBudgetError {
            return .failed(error)
        } catch {
            return .failed(.unknown(error.localizedDescription))
        }
    }

    /// Record a charity gift by hand (live.js:4290-4310):
    /// `record_charity_gift` 8-arg overload, idempotent via
    /// `p_client_key` (a retry reuses the key and replays the original
    /// row; a fresh submit gets a fresh key, so real identical gifts
    /// stay distinct — the Nov 3 TOIREMORG $2 pair ruling). The dedupe
    /// hash carries a per-submit nonce so identical gifts do not
    /// collide. The gift posts as verified (Given) at once.
    public func saveDonation(
        organization: String,
        amountCents: Int,
        date: String,
        cardSuffix: String,
        note: String,
        force: Bool = false
    ) async -> ManualAddOutcome {
        guard !isSaving else { return .failed(.unknown("Already saving.")) }
        isSaving = true
        defer { isSaving = false }
        if !force, await hasPossibleDuplicate(merchant: organization, amountCents: amountCents, date: date) {
            return .possibleDuplicate
        }
        let merchant = organization.trimmingCharacters(in: .whitespaces).uppercased()
        let suffix = cardSuffix.isEmpty ? "0000" : cardSuffix
        let (hash, _) = RPCClient.charityGiftDedupeHash(
            date: date, merchant: merchant, amountCents: amountCents, cardSuffix: suffix
        )
        let clientKey = UUID().uuidString
        do {
            _ = try await client.rpcs.recordCharityGift(
                pHouseholdId: householdId,
                pMerchant: merchant,
                pAmountCents: amountCents,
                pDate: date,
                pCardSuffix: suffix,
                pNote: note,
                pDedupeHash: hash,
                pClientKey: clientKey
            )
            confirm(
                "Donation recorded: \(TransactionFormatting.formatCents(amountCents)) to \(TransactionFormatting.displayMerchant(merchant)).",
                kind: .success
            )
            await reloadAfterMutation()
            return .saved
        } catch let error as OnBudgetError {
            return .failed(error)
        } catch {
            return .failed(.unknown(error.localizedDescription))
        }
    }
}
