// STAGE — HomeView.swift
//
// Home screen (CLONE_SPEC §6, live.html:103-141,
// live.js:594-730, 1040-1110, 3457-3650) + Weekly sheet (§14).
//
// Owner's priority order (Nov 3): (1) what's left for budget,
// (2) what's left for charity, (3) what's left in Extra Fund,
// (4) what was spent. DOM order is hero → Charity → Extra Fund →
// Recent; do not reorder. All figures come from `compute-week` /
// server state — the client NEVER recomputes week math locally.
// The only client-side derivations are the display splits the web
// itself does: effective allowance = base room + temp (both server
// fields), and the Fund/Charity display aggregations in
// OnBudgetKit's FundSummary / CharitySummary.
//
// Hero: white card, 3px #2f6bff outline, no shadow. Sync button
// is primary blue when allowance set, grey tertiary until set;
// "Set Your Weekly Allowance" (admin only) when none set. Purchases
// shows "N/A" — never a bare dash — when transactions fail to load.
// Fund + Charity cards: stacked, Charity above Extra Fund, both
// full-width, expand downward IN PLACE, one-open-at-a-time, with
// the expand detail (Cap / Spent / Remaining / Pending) and NO action
// buttons on Home (actions belong on the Funds page). Both cards
// are BIGGER and outlined (owner, Nov 12, 2026, corrected ~2:02 PM
// the same day — NOT a wash: Charity green #16a34a outline, Extra
// Fund amber #d97706 outline, both 2px, white inside like the
// hero, shared StatCardTheme with the Funds page); the Weekly
// Budget hero above them keeps its thicker 3px outline.
// Build 65 (owner, Nov 23, 2026 — items 2, 5): on iPad the
// Spending hero and Tzedaka card sit side by side in two equal
// columns inside the 900pt column (see simpleContent), and
// tapping the Tzedaka card opens the Tzedaka sheet — numbers plus
// its two actions (Add to Tzedaka + Record a Donation) — mirroring
// the Weekly sheet. The classic stacked stat cards above are the
// retired backup; the live Home is simpleContent.
// "Last synced" is shown once, quietly, under Automatic Sync in
// Settings (ConnectedAccountsView); Home carries NO sync line
// (owner, Nov 11, 2026 — removed from Home entirely).
//
// Clone basis: live web v66.

import SwiftUI
import WidgetKit
import os
import OnBudgetKit

// MARK: - Section load state

/// Loading, then data or a REAL error — never an endless spinner
/// (the web app has a live "Loading…" hang; the clone must not
/// copy it).
public enum HomeSectionState<Value> {
    case loading
    case loaded(Value)
    case failed(OnBudgetError)

    /// True only for the failed state (used for the red "could not
    /// load" status line on the stat cards).
    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    /// True only while loading (the card shows its shimmer skeleton).
    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    /// True only for the loaded state (a value is on screen).
    /// A refresh keeps a loaded section's value instead of
    /// blanking it back to `.loading` (owner, Nov 16, 2026 —
    /// build 38: show last-known values while fresh data loads).
    public var isLoaded: Bool {
        if case .loaded = self { return true }
        return false
    }
}

/// Speed (Dec 15, 2026): lets the refresh reveal skip
/// re-assigning a section whose figures did not change —
/// @Published fires (and Home re-renders whole) even for an
/// identical value.
extension HomeSectionState: Equatable where Value: Equatable {}

/// Home load resilience (owner, Dec 14, 2026 — one slow load
/// painted three red boxes on Home): the pure decisions behind
/// the single banner, the one automatic retry, and keeping
/// last-known figures. Kept separate from the view model so the
/// rules are unit-testable without a network.
public enum HomeLoadResilience {
    /// Transient failures worth one automatic retry: a timeout,
    /// a transport hiccup, or a server 5xx. Offline is NOT
    /// retried (airplane mode will not heal in a second) and a
    /// refusal (admin-only, validation, decode) will not change
    /// on a second try either.
    public static func isRetryable(_ error: OnBudgetError) -> Bool {
        switch error {
        case .timedOut, .networkError:
            return true
        case .serverError(let status, _):
            return status >= 500
        default:
            return false
        }
    }

    /// The ONE banner line for a Home load that still failed
    /// after the retry, or nil when everything loaded. Plain and
    /// short; a timeout never blames the user's connection.
    /// `showingLastKnown` — some figures on screen are from the
    /// previous load, and the banner says so instead of letting
    /// stale numbers pass as fresh.
    /// Skeleton ceiling for the automatic retry (Dec 31, 2026):
    /// the retry only helps a FAST transient failure. When the
    /// first attempt already took this long, the server is
    /// saturated — a second full load doubles the skeleton wait
    /// (and the load on the server), so the failure reveals
    /// instead: last-known figures or the one banner, with the
    /// user's own pull-to-refresh as the retry.
    public static let retryCeilingSeconds: TimeInterval = 12

    public static func shouldRetry(elapsedSeconds: TimeInterval) -> Bool {
        elapsedSeconds < retryCeilingSeconds
    }

    public static func bannerMessage(errors: [OnBudgetError], showingLastKnown: Bool) -> String? {
        guard !errors.isEmpty else { return nil }
        if errors.allSatisfy({ $0 == .networkOffline }) {
            return showingLastKnown
                ? "You're offline — showing your last numbers."
                : "You're offline."
        }
        return showingLastKnown
            ? "Couldn't refresh — showing your last numbers."
            : "Couldn't load Home right now."
    }
}

/// The last successfully loaded Home figures, persisted per
/// household (Dec 14, 2026): reopening the app shows them at
/// once while fresh data loads behind them
/// (stale-while-revalidate). Only a first-ever load with no
/// cache shows skeletons. A failed refresh keeps these on
/// screen under the one banner instead of blanking the cards.
private struct HomeCache: Codable, Equatable {
    var week: WeekResult?
    var charity: CharitySummary?
    var fund: FundSummary?
    var recent: [Transaction]?
    var allowanceSet: Bool?
    var allowanceCents: Int?
    var purchasesThisWeek: Int?
}

// MARK: - View model

/// Unlinked-refund Home notice (owner, Dec 15, 2026, 9:51 PM):
/// an unlinked refund silently netting against the week's charges
/// (the $148.28 Amazon refund covering $61.74 of spending, net $0)
/// must surface on Home, not only in Review. The banner names the
/// refund; the popup offers Link to Purchase, Choose Where It
/// Goes (the Dec 9 destination rules — a non-Spending choice stops
/// the silent netting), or Later. Later snoozes the banner for a
/// week, never permanently: the refund stays in Review and the
/// banner returns until it is linked or decided.
public enum UnlinkedRefundHome {
    public static let snoozeDays = 7

    /// Refunds that still need an answer: live, unlinked, not
    /// decided to a destination, newest first. Auto-merged shells
    /// never count (backend only).
    public static func eligible(refunds: [Transaction], decidedRefundIds: Set<UUID>) -> [Transaction] {
        refunds.filter {
            $0.kind == .refund && $0.amountCents < 0 && $0.originalPurchaseId == nil
                && !$0.excluded && $0.state != .excluded && $0.state != .reversed
                && !$0.isAutoMergedShell && !decidedRefundIds.contains($0.id)
        }.sorted {
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    /// The refund the banner shows: the newest eligible one whose
    /// snooze has run out. Snoozing one reveals the next.
    public static func bannerRefund(from eligible: [Transaction], snoozedUntil: [UUID: Date], now: Date) -> Transaction? {
        eligible.first { (snoozedUntil[$0.id] ?? .distantPast) <= now }
    }

    public static func bannerTitle(refund: Transaction, totalCount: Int) -> String {
        let amount = MoneyFormat.formatCents(abs(refund.amountCents))
        let merchant = TransactionFormatting.displayMerchant(refund.merchant)
        if totalCount > 1 {
            return "\(totalCount) refunds need a home — \(merchant) \(amount) first"
        }
        return "Refund needs a home — \(merchant) \(amount)"
    }

    public static let bannerDetail = "It is covering this week's spending until you link it or choose where it goes. Tap to decide."
}

@MainActor
public final class HomeViewModel: ObservableObject {

    private let client: SupabaseClient
    private let appState: AppViewModel
    private let householdId: UUID

    @Published public var week: HomeSectionState<WeekResult> = .loading
    @Published public var allowanceSet: Bool?
    /// The stored base allowance in cents (from the household row) —
    /// the Weekly sheet needs it to explain an override week (the
    /// temporary increase/decrease is override minus base, live.js
    /// v69). Nil when the household read failed, so the sheet shows
    /// no Base row and no override line, exactly as the web.
    @Published public var allowanceCents: Int?
    /// The household-read failure, when that read failed (audit
    /// H-P1-4): the hero shows this with a retry instead of silently
    /// blanking numbers compute-week already returned. Nil on a
    /// successful read.
    @Published public var allowanceError: OnBudgetError?
    @Published public var fund: HomeSectionState<FundSummary> = .loading
    /// Pending top-ups (build 43, owner Nov 17, 2026 — "Doesn't
    /// show the pending amounts"): saved but not yet confirmed in
    /// checking. The Funds detail already folds them into Pending
    /// (FundsViewModel.savingsPendingCents); Home's expanded
    /// Savings rows do the same now, so a $650 pending top-up reads
    /// Pending $650.00 here too. Best-effort — a failed fetch leaves
    /// 0 and never fails the fund card. Relies on the build-43
    /// fetch fix (PostgrestClient.fundTopups selects `status`).
    @Published public var pendingTopupsCents: Int = 0
    @Published public var charity: HomeSectionState<CharitySummary> = .loading
    @Published public var recent: HomeSectionState<[Transaction]> = .loading
    /// Purchases this week; nil when transactions failed to load,
    /// so the hero shows "N/A" (never a bare dash).
    @Published public var purchasesThisWeek: Int?
    /// Week-counted charges, for the empty-week hint.
    @Published public var hasWeekTransactions = false
    @Published public var isSyncing = false
    /// Card suffix → institution name (best-effort, for bank icons).
    @Published public var institutionBySuffix: [String: String] = [:]
    /// Merchant rename rules + confirmed aliases (owner, Dec 2,
    /// 2026 — display follows aliases): the recent rows resolve
    /// their titles through these, so a merged bank row reads
    /// under its rule's display name on Home too. Best-effort, in
    /// the tail section of performRefresh() with the splits and
    /// event funds — the cards never wait on them, and a failed
    /// fetch leaves the previous lists, so the rows show their
    /// direct-rule names as before.
    @Published public var merchantRules: [MerchantRule] = []
    @Published public var merchantAliases: [MerchantAlias] = []
    /// Gmail error banner (build 49, owner Nov 19, 2026): the plain
    /// line when a Gmail connection is in error state — email alerts
    /// have stopped and Home must say so, not stay silent. Nil when
    /// nothing is broken (or the fetch failed — a failed fetch leaves
    /// no banner rather than failing Home).
    @Published public var gmailErrorMessage: String?
    /// Undismissed late-charge notices (Dec 6, 2026 — the McKenzie
    /// charge arrived after the Nov 29 week closed and moved the
    /// past overspend and the allowance with no signal at all):
    /// a transaction landed in a closed week and the recompute
    /// changed that week's totals. Best-effort, like the Gmail
    /// banner — a failed fetch leaves the previous list, never
    /// fails Home. Newest first; the banner shows the first.
    @Published public var lateChargeNotices: [LateChargeNotice] = []
    /// Undismissed surplus notices (owner, Dec 9, 2026 —
    /// surplus destination): one banner per released week,
    /// newest first, until dismissed. Best-effort, like the
    /// late-charge notices — a failed fetch leaves the previous
    /// list, never fails Home. The banner shows the first;
    /// dismissing it reveals the next. Dismissing only hides the
    /// notification — the money already moved.
    @Published public var surplusNotices: [SurplusNotice] = []
    /// Undismissed automatic money-move notices (owner, Dec 15,
    /// 2026 — no silent moves): surplus, shortfall cover, debt
    /// payment, set-aside, fund return, late adjustment, grouped
    /// by week into ONE Home banner whose popup lists every move.
    /// Best-effort like the notices above — a failed sync/fetch
    /// leaves the previous list (and the older surplus/late
    /// banners remain the fallback), never fails Home.
    @Published public var moneyMoveNotices: [MoneyMoveNotice] = []

    /// The week's groups, newest week first. The banner shows
    /// the first; dismissing it reveals the next week.
    /// Memoized (speed, Dec 15, 2026): the banner stack read
    /// this three times per Home render, re-grouping and
    /// re-sorting the notices each time. The cache keys on
    /// the notices themselves, so a dismissal or a fresh
    /// fetch regroups exactly once.
    private var moneyMoveGroupsCache: (notices: [MoneyMoveNotice], groups: [MoneyMoveGroup])?

    public var moneyMoveGroups: [MoneyMoveGroup] {
        if let cache = moneyMoveGroupsCache, cache.notices == moneyMoveNotices {
            return cache.groups
        }
        let groups = MoneyMoveGroup.groups(from: moneyMoveNotices)
        moneyMoveGroupsCache = (moneyMoveNotices, groups)
        return groups
    }
    /// Unlinked, undecided refunds (owner, Dec 15, 2026): the
    /// Home banner + popup queue. Best-effort like the notices
    /// above — a failed fetch leaves the previous list, never
    /// fails Home. While one shows, the money-move / surplus /
    /// late banners queue behind it (one notice banner at a
    /// time, nothing duplicated or lost).
    @Published public var unlinkedRefunds: [Transaction] = []

    public var unlinkedRefundBanner: Transaction? {
        UnlinkedRefundHome.bannerRefund(from: unlinkedRefunds, snoozedUntil: refundSnoozedUntil, now: Date())
    }

    /// Later = snooze a week, per household, client-side like the
    /// over-cap dismissal. Never permanent: after the week the
    /// banner returns until the refund is linked or decided, and
    /// the Review card stays the whole time.
    private var refundSnoozeKey: String {
        "hb-home-unlinked-refund-snoozed-\(householdId.uuidString)"
    }

    /// In-memory copy, parsed from UserDefaults once and
    /// written through on snooze (speed, Dec 15, 2026): the
    /// banner stack read `unlinkedRefundBanner` four times
    /// per render, and each read re-read and re-parsed this
    /// UserDefaults string.
    private var refundSnoozedUntilCache: [UUID: Date]?

    public var refundSnoozedUntil: [UUID: Date] {
        get {
            if let cached = refundSnoozedUntilCache { return cached }
            let raw = UserDefaults.standard.string(forKey: refundSnoozeKey) ?? ""
            var map: [UUID: Date] = [:]
            for pair in raw.split(separator: ",") {
                let parts = pair.split(separator: ":")
                if parts.count == 2, let id = UUID(uuidString: String(parts[0])),
                   let epoch = TimeInterval(parts[1]) {
                    map[id] = Date(timeIntervalSince1970: epoch)
                }
            }
            refundSnoozedUntilCache = map
            return map
        }
        set {
            refundSnoozedUntilCache = newValue
            let raw = newValue.map { "\($0.key.uuidString):\(Int($0.value.timeIntervalSince1970))" }
                .sorted().joined(separator: ",")
            UserDefaults.standard.set(raw, forKey: refundSnoozeKey)
            objectWillChange.send()
        }
    }

    public func snoozeUnlinkedRefund(_ refund: Transaction, now: Date = Date()) {
        var map = refundSnoozedUntil
        map[refund.id] = now.addingTimeInterval(TimeInterval(UnlinkedRefundHome.snoozeDays * 24 * 3600))
        refundSnoozedUntil = map
    }

    /// Choose where an unlinked refund goes, from the Home popup
    /// (owner, Dec 15, 2026): the same `decide_refund_destination`
    /// RPC Review uses — Spending keeps it netting against the
    /// week, every other destination moves the money there and
    /// stops the silent netting. The banner leaves at once; a
    /// failure brings it back with a red toast.
    public func decideUnlinkedRefundDestination(refund: Transaction, destination: RefundDestination, fundId: UUID?) async {
        guard let index = unlinkedRefunds.firstIndex(where: { $0.id == refund.id }) else { return }
        unlinkedRefunds.remove(at: index)
        do {
            _ = try await client.rpcs.decideRefundDestination(
                pRefundId: refund.id, pDestination: destination, pFundId: fundId)
            let label: String = {
                if destination == .eventFund, let fundId,
                   let fund = activeEventFunds.first(where: { $0.id == fundId }) {
                    return fund.name
                }
                return destination.label(fundNames: appState.fundNames)
            }()
            appState.showToast("Refund goes to \(label).", kind: .success)
            await refresh()
        } catch {
            unlinkedRefunds.insert(refund, at: min(index, unlinkedRefunds.count))
            appState.showToast("Could not save that choice. Try again.", kind: .error)
        }
    }
    /// Active event spending funds (owner, Nov 29, 2026 — a fund
    /// must pop up on Home as soon as it exists, like on Funds).
    /// Best-effort, like the Plaid map: a failed fetch leaves the
    /// previous list, never fails Home. Spent per fund, from the
    /// fund's tagged charges minus their linked refunds
    /// (EventFund.spentCents) — the same figures as the Funds card.
    /// The Savings fund is NOT here: it is not an event fund and
    /// never renders in the event-fund list — it has its own card
    /// (see `savingsSpentCents`).
    @Published public var activeEventFunds: [EventFund] = []
    /// Funds that may carry the over-cap banner (owner, Dec 14,
    /// 2026): the active funds, plus funds whose time is up
    /// within the last week — their cards leave Home the day
    /// after the end date, but the popup may stay for a week
    /// (`EventFund.isOverCapBannerEligible`). Active first, in
    /// card order, then recently ended, most recent first.
    /// Spent figures for all of them live in
    /// `eventFundSpentCents`.
    @Published public var overCapBannerEventFunds: [EventFund] = []
    @Published public var eventFundSpentCents: [UUID: Int] = [:]
    /// What the Savings fund has spent (owner, Dec 1, 2026 —
    /// Savings is a spending fund): its tagged charges minus
    /// refunds linked to those charges. Loaded with the event
    /// funds above — the Savings row is fetched the same way, it
    /// just never joins `activeEventFunds`. The Savings card's
    /// Remaining is the ledger Cap minus this.
    @Published public var savingsSpentCents: Int = 0
    /// Every event fund's name by id (active or ended) — the
    /// recent rows' "· Fund" labels resolve through this (owner,
    /// Dec 1, 2026): a row tagged to an ended fund still names
    /// its fund. Best-effort like the active list: a failed fetch
    /// leaves the previous names.
    @Published public var eventFundNamesById: [UUID: String] = [:]
    /// True once the active-funds fetch has settled (success or
    /// failure) — the loading skeleton gives way to the real cards
    /// (or to nothing) only then, so a fund never pops in after
    /// the rest of the page has loaded.
    @Published public var eventFundsLoaded = false
    /// Split parts by transaction id (owner, Dec 1, 2026): the
    /// recent rows' "· Split" labels resolve through this map.
    /// Best-effort — a failed fetch leaves the previous map.
    @Published public var splitParts: [UUID: [SplitAllocation]] = [:]
    /// The ONE Home load banner (Dec 14, 2026): set when a load
    /// still failed after the automatic retry; nil when the last
    /// load succeeded or the user dismissed it. Replaces the
    /// per-card red boxes — a partial failure is one slim banner
    /// at the top, and the cards keep their last-known figures.
    @Published public var loadIssue: String?

    /// True once a refresh's best-effort tail (Gmail banner,
    /// notice banners, event funds — the three groups after the
    /// core reveal) has landed at least once this session
    /// (owner, Dec 16, 2026 — banners bumped the page down as
    /// each group arrived). Until then the banner slot reserves
    /// its last settled height as a skeleton (`BannerSlot`), so
    /// the hero below never moves when the banners swap in;
    /// after then the real banners show and later refreshes
    /// update them in place. Never unset: a refresh keeps the
    /// banners already on screen, like the cards keep their
    /// last-known figures.
    @Published public private(set) var bannerStateSettled = false

    /// The banner stack's height at its last settle, persisted
    /// per household (nil = never recorded, 0 = settled with no
    /// banner). Read once at init; written through by
    /// `recordBannerSlotHeight`. Deliberately not @Published:
    /// recording the settled height must not re-render Home —
    /// the reserve only matters before the next cold load.
    public private(set) var cachedBannerSlotHeight: CGFloat?

    private var bannerSlotHeightKey: String {
        "hb-home-banner-slot-height-\(householdId.uuidString)"
    }

    /// Record the banner stack's laid-out height (measured by
    /// the view) as the next load's reserve. Ignored until the
    /// banner state has settled — the reserved skeleton's own
    /// height must never overwrite the cached decision — and
    /// written only on a real change, so dismissals and
    /// rotation update it without UserDefaults churn per render.
    public func recordBannerSlotHeight(_ height: CGFloat) {
        guard bannerStateSettled,
              let sanitized = BannerSlot.sanitized(Double(height)) else { return }
        if let cached = cachedBannerSlotHeight, abs(cached - sanitized) <= 0.5 { return }
        cachedBannerSlotHeight = sanitized
        BannerSlotCache.save(key: bannerSlotHeightKey, height: sanitized)
    }

    /// The tail has landed (or the session is over): the banner
    /// slot may swap its reserve for the real banners.
    private func settleBannerState() {
        if !bannerStateSettled { bannerStateSettled = true }
    }

    /// The in-flight refresh, if any — so a second caller (Home
    /// appearing while the boot preload is still running) awaits
    /// the same load instead of starting a second one. Cleared
    /// when the load finishes.
    private var refreshTask: Task<Void, Never>?

    /// True once a load has completed this session (Dec 14,
    /// 2026): cached figures make `isLoaded` true on reopen, but
    /// they are stale until the first refresh lands behind them
    /// — `refreshIfNeeded` keys off this, not `isLoaded` alone.
    private var hasCompletedLoad = false

    /// The refresh generation (Dec 3, 2026 — H-N3): bumped at the
    /// start of every performRefresh. The detached week-close task
    /// captures the generation it launched under and only assigns
    /// its re-fetched week when no newer refresh has started since
    /// — a slow close must never overwrite a fresher week's numbers.
    private var refreshGeneration = 0

    /// True once the dashboard has loaded (or failed) — every
    /// section has left the initial `.loading` state. The boot
    /// preload uses it to know when Home is ready to show.
    public var isLoaded: Bool {
        !week.isLoading && !recent.isLoading && !fund.isLoading && !charity.isLoading
    }

    /// The rows Home Recent Transactions shows (owner, Dec 14,
    /// 2026): user-excluded rows DO show, marked Excluded in
    /// grey exactly as on Transactions — only auto-merged
    /// shells stay hidden (backend only; the bank row already
    /// counts the purchase). Permanently deleted hand-written
    /// rows are gone server-side, so nothing else is filtered.
    /// The old `!isInTrash` filter hid every excluded row,
    /// because Exclude and Delete both land in Trash
    /// (`excluded == true`).
    // nonisolated: a pure filter + dedupe, callable from tests
    // off the main actor (audit, Dec 14, 2026). A5: deduped by
    // hash like Transactions, so one purchase never shows twice
    // on Home either.
    nonisolated static func recentRows(from rows: [Transaction]) -> [Transaction] {
        TransactionDedupe.byHash(rows.filter { !$0.isAutoMergedShell })
    }

    public init(client: SupabaseClient, appState: AppViewModel, householdId: UUID) {
        self.client = client
        self.appState = appState
        self.householdId = householdId
        // Banner slot reserve (Dec 16, 2026): the last settled
        // banner-stack height, so the first reveal already holds
        // the banners' space instead of bumping when they land.
        self.cachedBannerSlotHeight = BannerSlotCache.load(
            key: "hb-home-banner-slot-height-\(householdId.uuidString)")
        // Stale-while-revalidate (Dec 14, 2026): last loaded
        // figures show immediately on reopen; the boot preload
        // refreshes behind them. No cache = first-ever load =
        // skeletons, as before.
        if let cache = Self.readCache(householdId: householdId) {
            persistedCache = cache
            if let week = cache.week { self.week = .loaded(week) }
            if let charity = cache.charity { self.charity = .loaded(charity) }
            if let fund = cache.fund { self.fund = .loaded(fund) }
            if let recent = cache.recent { self.recent = .loaded(recent) }
            self.allowanceSet = cache.allowanceSet
            self.allowanceCents = cache.allowanceCents
            self.purchasesThisWeek = cache.purchasesThisWeek
        }
    }

    private static func cacheKey(householdId: UUID) -> String {
        "hb-home-cache-\(householdId.uuidString)"
    }

    private static func readCache(householdId: UUID) -> HomeCache? {
        guard let data = UserDefaults.standard.data(forKey: cacheKey(householdId: householdId)) else { return nil }
        return try? JSONDecoder().decode(HomeCache.self, from: data)
    }

    /// The cache as last persisted, held in memory (speed,
    /// Dec 15, 2026): `writeCache` used to re-read and
    /// JSON-decode the whole cache from UserDefaults on every
    /// refresh (twice on the retry path), then re-encode and
    /// rewrite it even when nothing had changed — main-actor
    /// work in the middle of the reveal.
    private var persistedCache: HomeCache?

    /// Persist the figures now on screen, merging with the
    /// previous cache so a section that failed this load keeps
    /// its older cached value instead of being erased. Merges
    /// into the in-memory copy and writes only on a real
    /// change.
    private func writeCache() {
        var cache = persistedCache ?? HomeCache()
        if case .loaded(let value) = week { cache.week = value }
        if case .loaded(let value) = charity { cache.charity = value }
        if case .loaded(let value) = fund { cache.fund = value }
        if case .loaded(let rows) = recent { cache.recent = Array(rows.prefix(30)) }
        if allowanceSet != nil { cache.allowanceSet = allowanceSet }
        if allowanceCents != nil { cache.allowanceCents = allowanceCents }
        if purchasesThisWeek != nil { cache.purchasesThisWeek = purchasesThisWeek }
        guard cache != persistedCache else { return }
        persistedCache = cache
        if let data = try? JSONEncoder().encode(cache) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey(householdId: householdId))
        }
    }

    /// Dismiss the load banner. It returns only if a later load
    /// fails again.
    public func dismissLoadIssue() {
        loadIssue = nil
    }

    /// The last-known active Spending-fund count, per household —
    /// the Home loading skeleton shows one card skeleton per fund,
    /// so it mirrors the loaded page. Defaults to 1 (the common
    /// case: one fund) until the first successful load records the
    /// real count; a user with no funds sees one card skeleton
    /// once, then the count is 0 and the skeleton is gone.
    private var activeEventFundCountKey: String {
        "hb-home-spending-fund-count-\(householdId.uuidString)"
    }

    /// In-memory copy (speed, Dec 15, 2026): read per render
    /// by the loading skeleton; the refresh tail writes it
    /// through `recordActiveEventFundCount`.
    private var lastKnownActiveEventFundCountCache: Int?

    public var lastKnownActiveEventFundCount: Int {
        if let cached = lastKnownActiveEventFundCountCache { return cached }
        let value = UserDefaults.standard.object(forKey: activeEventFundCountKey) == nil
            ? 1
            : UserDefaults.standard.integer(forKey: activeEventFundCountKey)
        lastKnownActiveEventFundCountCache = value
        return value
    }

    private func recordActiveEventFundCount(_ count: Int) {
        lastKnownActiveEventFundCountCache = count
        UserDefaults.standard.set(count, forKey: activeEventFundCountKey)
    }

    /// The over-cap banner dismissal, per household — the
    /// overage (in cents) each fund's banner was dismissed at
    /// (owner, Dec 9, 2026). The banner is driven from the fund
    /// state: it shows while a fund is over, and dismissing hides
    /// it only until the fund goes further over. Stored as
    /// "fund-id:overage" pairs in one UserDefaults string, so a
    /// fund that drops back under its cap can have its dismissal
    /// cleared (a fresh over always alerts again — see
    /// `pruneOverCapBannerDismissals`). Client-side only, no
    /// server change — like the late-charge banner's 7-day
    /// expiry. The Savings fund never appears here: it is kept
    /// out of `activeEventFunds` (its cap is the ledger, not
    /// `amountCents`).
    private var overCapBannerDismissedKey: String {
        "hb-home-over-cap-banner-dismissed-\(householdId.uuidString)"
    }

    /// In-memory copy, parsed once and written through
    /// (speed, Dec 15, 2026): `overCapBannerFund` read this
    /// per render, re-parsing the UserDefaults string each
    /// time.
    private var overCapBannerDismissedCache: [UUID: Int]?

    private var overCapBannerDismissed: [UUID: Int] {
        get {
            if let cached = overCapBannerDismissedCache { return cached }
            let raw = UserDefaults.standard.string(forKey: overCapBannerDismissedKey) ?? ""
            var out: [UUID: Int] = [:]
            for pair in raw.split(separator: ";") {
                let parts = pair.split(separator: ":")
                guard parts.count == 2, let id = UUID(uuidString: String(parts[0])), let cents = Int(parts[1]) else { continue }
                out[id] = cents
            }
            overCapBannerDismissedCache = out
            return out
        }
        set {
            overCapBannerDismissedCache = newValue
            let raw = newValue.map { "\($0.key.uuidString):\($0.value)" }.sorted().joined(separator: ";")
            UserDefaults.standard.set(raw, forKey: overCapBannerDismissedKey)
        }
    }

    /// The first banner-eligible event fund that is over its cap
    /// and whose banner should show (active funds first in card
    /// order, then recently ended — owner, Dec 14, 2026: the
    /// popup may stay a week after the fund's time is up, even
    /// though its card is gone). At most one banner is on Home,
    /// like the late-charge banner. Nil when no fund is over,
    /// or every over fund is dismissed at its current overage.
    /// The same visibility filter as the Home cards, so a fund
    /// hidden from Home never banners there.
    public var overCapBannerFund: (fund: EventFund, spent: Int, overspend: Int)? {
        let candidates = overCapBannerEventFunds.isEmpty ? activeEventFunds : overCapBannerEventFunds
        let visible = candidates.filter { fund in
            !FundHomeVisibility.isEventFundHidden(fundId: fund.id, hiddenMap: appState.fundHidden)
        }
        let dismissed = overCapBannerDismissed
        for fund in visible {
            let spent = eventFundSpentCents[fund.id] ?? 0
            let over = fund.overspendCents(spent: spent)
            if EventFund.shouldShowOverCapBanner(overspendCents: over, dismissedOverspendCents: dismissed[fund.id]) {
                return (fund, spent, over)
            }
        }
        return nil
    }

    /// Dismiss the over-cap banner for this fund at its current
    /// overage. The banner stays hidden until the fund goes
    /// further over; it returns if the fund drops back under its
    /// cap and goes over again (the dismissal is cleared on
    /// refresh — see `pruneOverCapBannerDismissals`). The manual
    /// `objectWillChange` send re-renders Home at once: the
    /// dismissal lives in UserDefaults, not a @Published var.
    public func dismissOverCapBanner(fund: EventFund, overspend: Int) {
        var dismissed = overCapBannerDismissed
        dismissed[fund.id] = overspend
        overCapBannerDismissed = dismissed
        objectWillChange.send()
    }

    /// Drop dismissals for funds that are no longer over their
    /// cap (or no longer banner-eligible): a fund back under
    /// its cap clears its dismissal, so the next over always
    /// alerts again instead of staying silenced by an old
    /// dismissal. A fund that merely ended keeps its dismissal
    /// while its banner window runs (owner, Dec 14, 2026) —
    /// ending must never resurrect a dismissed popup. Runs on
    /// every event-funds refresh, next to the load.
    private func pruneOverCapBannerDismissals() {
        var dismissed = overCapBannerDismissed
        let candidates = overCapBannerEventFunds.isEmpty ? activeEventFunds : overCapBannerEventFunds
        let stale = dismissed.keys.filter { id in
            guard let fund = candidates.first(where: { $0.id == id }) else { return true }
            return fund.overspendCents(spent: eventFundSpentCents[id] ?? 0) == 0
        }
        guard !stale.isEmpty else { return }
        for id in stale { dismissed.removeValue(forKey: id) }
        overCapBannerDismissed = dismissed
    }

    public var isAdmin: Bool { appState.isAdmin }

    /// The name of the event fund a row is tagged to, when it is —
    /// the same lookup the Transactions list uses (its view model
    /// reads its own fund list; Home reads the names map above).
    /// The row's amount colour comes from the same tag, via the
    /// shared `amountDisplay` rule — gold for a fund-tagged
    /// charge (owner, Dec 1, 2026).
    public func eventFundName(for transaction: Transaction) -> String? {
        guard let id = transaction.eventFundId else { return nil }
        return eventFundNamesById[id]
    }

    /// The split parts for one recent row — empty when the row is
    /// not split (owner, Dec 1, 2026).
    public func splitParts(for transaction: Transaction) -> [SplitAllocation] {
        SplitMath.parts(for: transaction.id, in: splitParts)
    }

    /// Hide a fund from Home (build 48, owner Nov 19, 2026 — the
    /// extra funds must be removable from Home right on the card,
    /// not only from the buried edit-sheet toggle on the Funds
    /// page). Admin only, server-enforced (`set_fund_hidden`
    /// refuses Spending and Tzedaka, and refuses non-admins).
    /// Updates the shared `appState.fundHidden`, so Home drops the
    /// fund at once; the Funds page keeps the fund and shows
    /// "Hidden from Home" with a Show on Home button to put it
    /// back. Hiding never touches the fund's prominence, so
    /// showing it again puts it back where it was. Returns true
    /// on success; the caller shows the toast (Home's toasts go
    /// through `appState.showToast`).
    public func hideFundFromHome(section: FundSectionID) async -> Bool {
        guard section.canHideFromHome else { return false }
        do {
            let map = try await client.rpcs.setFundHidden(
                pHouseholdId: householdId, pFundKey: section.rawValue, pHidden: true
            )
            appState.fundHidden = map
            return true
        } catch {
            return false
        }
    }

    /// Force a refresh (pull-to-refresh, retry, sync,
    /// Settings-close, boot preload). Coalesces: if a refresh is
    /// already running, awaits it instead of starting a second one.
    public func refresh() async {
        if let task = refreshTask {
            await task.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            // One automatic retry on a transient failure
            // (Dec 14, 2026): the first attempt reveals nothing
            // on failure — last-known figures (or skeletons)
            // stay up — and only a second failure shows the
            // banner. A single slow request no longer paints
            // Home red.
            let retryableFailure = await self.performRefresh(revealFailures: false)
            if retryableFailure {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                _ = await self.performRefresh(revealFailures: true)
            }
            // Stamped inside the task so a caller that JOINED
            // this refresh also sees it as completed
            // (refreshIfStale below).
            self.lastRefreshCompletedAt = Date()
        }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    /// When the last refresh finished (perf/freshness,
    /// Dec 14, 2026): the foreground path refreshes Home when
    /// the figures are older than a minute, instead of showing
    /// whatever was loaded before the app was backgrounded
    /// until the user switches tabs or pulls to refresh.
    private var lastRefreshCompletedAt: Date?

    /// Refresh only when the last completed load is older than
    /// `maxAge` (or none has completed). Coalesces with an
    /// in-flight refresh through `refresh()` itself.
    public func refreshIfStale(maxAge: TimeInterval = 60) async {
        if let last = lastRefreshCompletedAt,
           Date().timeIntervalSince(last) < maxAge {
            return
        }
        await refresh()
    }

    /// Load only if the dashboard is not already loaded (and not
    /// already loading). The boot preload starts the load while the
    /// loading screen shows; Home appearing later reuses it instead
    /// of re-fetching and re-showing skeletons. A failed load stays
    /// failed until an explicit refresh.
    public func refreshIfNeeded() async {
        if refreshTask != nil {
            await refresh()
            return
        }
        guard !isLoaded || !hasCompletedLoad else { writeWidgetSnapshotIfLoaded(); return }
        await refresh()
    }

    /// Rewrite the widget snapshot from the numbers already on screen (Dec 6, 2026 — widget
    /// hardening): the snapshot used to be written ONLY at the end of performRefresh(), and
    /// refreshIfNeeded() returns early when Home is already loaded, so the snapshot was never
    /// (re)written on Home appear — if absent, it stayed absent until the next refresh. This
    /// extracts that write so Home appear can re-do it too. No design change, no refresh-path
    /// change: the same figures, the same both-loads-succeeded rule, the same gated reload.
    /// Hardening, NOT a proven root-cause fix for the missing snapshot.
    public func writeWidgetSnapshotIfLoaded() {
        // Demo mode (Dec 17, 2026): the widget keeps showing the
        // real household's numbers — demo figures never write
        // the shared snapshot or the household id.
        guard householdId != DemoSeed.householdId else { return }
        // Build 51 (widget refresh, owner Nov 20, 2026): the household id is written whenever
        // it is known — it used to sit inside the both-loads-succeeded block below, so a
        // failed charity (or week) load meant the id was never stored on that device and the
        // widget button / background task could never fetch. The id is stable (it only changes
        // on household switch / sign-out, both of which rewrite it), so writing it
        // unconditionally is safe.
        WidgetSnapshotStore.writeHouseholdId(householdId)
        if case .loaded(let result) = week,
           case .loaded(let summary) = charity {
            // Build 40 (widget sync): the household id rides along in the App Group (separate
            // key — the snapshot itself carries no household identifier), so the widget
            // extension knows which household to fetch on a sync tap.
            WidgetSnapshotStore.writeLoadedSnapshot(
                week: result, charity: summary, fundNames: appState.fundNames)
            // Build 51: a fresh snapshot means the widget numbers are current, so a lingering
            // failed-sync mark from an earlier tap no longer applies — clear it, or the button
            // would stay red after the app itself refreshed.
            WidgetSyncStateStore.clear()
            // Build 54: gated — reload only when the snapshot actually changed (a fresh
            // snapshot here is new, so this reloads; a duplicate refresh with no new data does
            // not burn the budget).
            appState.reloadWidgetTimelinesIfSnapshotChanged()
        }
    }

    /// Per-fetch timing (build 140 — Home slow load, owner Dec 1,
    /// 2026: Home sat on skeletons "a long long time" then loaded
    /// fine). The reveal waits for the LAST fetch to finish, so the
    /// log stamps each await with the wall-clock time since the
    /// load started — the section with the big jump between stamps
    /// is the slow call. Read it in Console (subsystem
    /// com.onbudget.ios, category HomeLoad) on the next slow load.
    private static let loadLog = Logger(subsystem: "com.onbudget.ios", category: "HomeLoad")

    private static func logReady(_ label: String, loadStart: Date) {
        let seconds = Date().timeIntervalSince(loadStart)
        loadLog.info("Home load: \(label) ready at \(String(format: "%.2f", seconds))s")
    }

    /// The actual load (live.js refresh() order, Home subset):
    /// compute-week (+ admin week-close once per session), allowance
    /// flag, transactions page, fund ledger + releases, charity
    /// income + settings, Plaid institutions + masks for the
    /// last-sync stamp. Called by `refresh()` (which coalesces
    /// concurrent callers onto one in-flight load).
    ///
    /// SPEED (owner, Nov 15, 2026): the sections used to await one
    /// after another — ~8–9 sequential round trips, so Home took
    /// seconds to load. The fetches are independent (only the
    /// client-side derivations need each other's results), so they
    /// now all start together and the load takes roughly the
    /// slowest single call. Each fetch is its own Task so one
    /// failure never cancels the others; every section still fails
    /// independently with its own error state. The redundant
    /// `plaidItems` fetch is gone — its result was never used (the
    /// icon map only needs institutions + masks).
    /// Returns true when a core section failed with a retryable
    /// (transient) error and failures were not revealed — the
    /// caller retries once, then reveals.
    @discardableResult
    private func performRefresh(revealFailures: Bool) async -> Bool {
        // Build 140 (Home slow load): the reveal stamps below are
        // timed against this start — see logReady.
        let loadStart = Date()
        // Dec 3, 2026 — H-N3: the detached week-close task below
        // captures this generation and only assigns its week when
        // no newer refresh has started since — a slow close must
        // never overwrite a fresher week's numbers.
        refreshGeneration += 1
        let generation = refreshGeneration
        // Keep last-known values on screen during a refresh (owner,
        // Nov 16, 2026 — build 38): only sections with no value yet
        // show skeletons. A refresh never blanks loaded cards.
        if !week.isLoaded { week = .loading }
        if !fund.isLoaded { fund = .loading }
        if !charity.isLoaded { charity = .loading }
        if !recent.isLoaded { recent = .loading }

        // Kick off every independent fetch at once. The tasks only
        // fetch and return; the section assignments below are the
        // only writes to this view model.
        let weekTask = Task<WeekResult, Error> {
            try await client.functions.computeWeek(householdId: householdId)
        }
        // Week-close OFF the critical path (build 140 — Home slow
        // load): the close used to run inside weekTask between two
        // compute-week calls, so every first load of a session
        // waited on 2–3 sequential Edge Function calls before any
        // card revealed. The close now runs detached in parallel
        // with the reveal; when it closes weeks, the week numbers
        // are re-fetched and assigned on their own. (runWeekCloseIfDue
        // is once-per-session, so the re-fetch cannot loop; and a
        // close changes only the week numbers mid-refresh — the
        // other sections already read pre-close state in the old
        // code too, and correct themselves on the next refresh.)
        Task { [weak self] in
            guard let self else { return }
            if await appState.runWeekCloseIfDue() {
                do {
                    let result = try await client.functions.computeWeek(householdId: householdId)
                    // Dec 3, 2026 — H-N3: only the current
                    // generation may assign the week. A newer
                    // refresh started while the close ran owns the
                    // week now; this result is stale.
                    guard generation == self.refreshGeneration else { return }
                    self.week = .loaded(result)
                } catch {
                    // Keep the revealed numbers; the next refresh
                    // corrects them.
                }
            }
        }
        let allowanceTask = Task<(baseAllowanceCents: Int?, allowanceExplicitlySet: Bool), Error> {
            try await client.postgrest.householdAllowance(householdId: householdId)
        }
        let txTask = Task<([Transaction], Bool), Error> {
            try await client.postgrest.transactionsPage(householdId: householdId)
        }
        let charityIncomeTask = Task<[CharityIncome], Error> {
            try await client.postgrest.activeCharityIncome(householdId: householdId)
        }
        let charitySettingsTask = Task<CharitySettings?, Error> {
            try await client.postgrest.charitySettings(householdId: householdId)
        }
        // Cash gifts (build 43, item 22, owner Nov 17, 2026): cash
        // given off-card lives in charity_cash_gifts, NOT in the
        // transactions table, so Home must fetch it separately —
        // otherwise "Record a Donation" never shows in the Tzedaka
        // figures. Awaited fault-tolerantly below (the Funds
        // pattern): if the table does not exist yet, the fetch
        // throws and the gifts read as $0 rather than failing the
        // whole charity section.
        let charityCashGiftsTask = Task<[CharityCashGift], Error> {
            try await client.postgrest.charityCashGifts(householdId: householdId)
        }
        // Whole-history charity gift amounts (build 50, Nov 20,
        // 2026 — Tzedaka $37 fix): Given and Pending MUST come
        // from whole-history server queries, never from the
        // 100-row transactionsPage. The page holds only the 100
        // newest rows, so once history passed 100 rows the two
        // Nov 3 verified gifts ($2.00 TOIREM.ORG CHARITY +
        // $35.00 =TENYADKALLAHGEMACH) fell out of the page and
        // Home's Given missed $37.00 — Available read $982.32
        // instead of the correct $945.32, and the ring read 6%
        // instead of ~10%. Funds already uses this pattern
        // (verifiedCharityGiftAmounts); Home now does the same,
        // plus the provisional mirror for Pending.
        let charityGivenTask = Task<[Int], Error> {
            try await client.postgrest.verifiedCharityGiftAmounts(householdId: householdId)
        }
        let charityPendingTask = Task<[Int], Error> {
            try await client.postgrest.provisionalCharityGiftAmounts(householdId: householdId)
        }
        // Linked charity refunds (owner, Dec 16, 2026): net
        // what Funds nets, shared derivation. Best-effort.
        let charityRefundTask = Task<(givenCents: Int, pendingCents: Int), Never> {
            (try? await client.postgrest.charityRefundReductions(householdId: householdId)) ?? (0, 0)
        }
        // Split purchases (owner, Dec 1, 2026): the Tzedaka part
        // of a split purchase counts as a gift exactly like a
        // charity-gift row — but the whole-history server queries
        // above only see kind='charity' rows, so the split parts
        // are added here from the parents' state (verified →
        // given, provisional → pending). Best-effort: a failed
        // read adds $0 rather than failing the charity section
        // (the table does not exist until the server half lands).
        // Build 140 (Home slow load): the allocations were fetched
        // TWICE — once here, once for the parts map below. One
        // shared fetch now; both tasks derive from it.
        let splitAllocationsTask = Task<[SplitAllocation], Never> {
            (try? await client.postgrest.splitAllocations(householdId: householdId)) ?? []
        }
        // Surplus notices (owner, Dec 9, 2026): best-effort like
        // the late-charge notices — a failed fetch leaves the
        // previous list, never fails Home.
        // Speed (owner, Dec 15, 2026): refund decisions and
        // surplus notices were each fetched TWICE per refresh
        // (banner + charity credit). One shared task each;
        // the banner list derives from the all-notices fetch
        // (undismissed, newest first, max 10 — same shape the
        // dedicated query returned).
        let refundDecisionsTask = Task<[RefundDestinationDecision]?, Never> {
            try? await client.postgrest.refundDestinationDecisions(householdId: householdId)
        }
        let allSurplusNoticesTask = Task<[SurplusNotice]?, Never> {
            try? await client.postgrest.surplusNotices(householdId: householdId)
        }
        let surplusNoticesTask = Task<[SurplusNotice]?, Never> {
            guard let all = await allSurplusNoticesTask.value else { return nil }
            return Array(all.filter { $0.dismissedAt == nil }.prefix(10))
        }
        let splitCharityTask = Task<(given: Int, pending: Int, refundCredit: Int, surplusCredit: Int), Never> {
            do {
                // Refund destination credit (owner, Dec 9, 2026):
                // a dismissed refund decided to Tzedaka puts the
                // money back — it increases Available. Computed
                // first, NOT gated on splits: a household can have
                // a Tzedaka-decided refund with no split purchases.
                // Best-effort: a failed fetch credits $0 rather
                // than failing the charity section.
                var refundCredit = 0
                do {
                    guard let decisions = await refundDecisionsTask.value else {
                        throw CancellationError()
                    }
                    let tzedakaRefundIds = decisions.filter { $0.destination == .tzedaka }.map { $0.refundId }
                    if !tzedakaRefundIds.isEmpty {
                        let refundRows: [Transaction] = try await client.postgrest.fetch(
                            PostgrestQuery(
                                table: "transactions",
                                columns: Transaction.selectColumns,
                                filters: [.in("id", tzedakaRefundIds.map { $0.uuidString })]
                            )
                        )
                        refundCredit = refundRows.filter { !$0.isInTrash && $0.state != .reversed }.reduce(0) { $0 + abs($1.amountCents) }
                    }
                } catch {
                    // Best-effort: no credit.
                }
                // Surplus credit (owner, Dec 9, 2026): a released
                // surplus sent to Tzedaka puts the money back — it
                // increases Available, like a refund decided to
                // Tzedaka. App-side only (Tzedaka has no server
                // money row). ALL notices count, dismissed or not
                // — dismissal only hides the banner; the credit
                // must survive it. Best-effort: a failed fetch
                // credits $0 rather than failing the charity
                // section.
                var surplusCredit = 0
                do {
                    guard let notices = await allSurplusNoticesTask.value else {
                        throw CancellationError()
                    }
                    surplusCredit = SurplusNotice.tzedakaCreditCents(notices)
                } catch {
                    // Best-effort: no credit.
                }
                let splits = await splitAllocationsTask.value
                guard !splits.isEmpty else { return (0, 0, refundCredit, surplusCredit) }
                let ids = Array(Set(splits.map(\.transactionId)))
                let parents: [Transaction] = try await client.postgrest.fetch(
                    PostgrestQuery(
                        table: "transactions",
                        columns: Transaction.selectColumns,
                        filters: [.in("id", ids.map { $0.uuidString })]
                    )
                )
                var map: [UUID: [SplitAllocation]] = [:]
                for row in splits {
                    map[row.transactionId, default: []].append(row)
                }
                let totals = SplitMath.charityTotals(transactions: parents, splits: map)
                // Decided Tzedaka refunds (Dec 3, 2026 — R-P2 Home
                // twin): a refund on a split purchase decided to
                // come off Tzedaka reduces what the split gave —
                // the same subtraction FundsViewModel.loadCharity
                // already makes. Without it Home overstated Given
                // by the decided refund (e.g. $100 split $60/$40
                // + $30 refund decided to Tzedaka read $30 high).
                // Best-effort: a failed fetch subtracts $0 rather
                // than failing the charity section.
                var given = totals.givenCents
                var pending = totals.pendingCents
                do {
                    let decided = try await client.postgrest.decidedSplitRefundReviewItems(householdId: householdId)
                    let byId = Dictionary(uniqueKeysWithValues: parents.map { ($0.id, $0) })
                    for item in decided where item.decidedDestination == .tzedaka {
                        guard let purchase = byId[item.splitTransactionId],
                              !purchase.isInTrash, purchase.state != .reversed,
                              purchase.date >= SplitMath.dataFloorDate else { continue }
                        let tzedakaPart = (map[item.splitTransactionId] ?? [])
                            .filter { $0.destination == .tzedaka }
                            .reduce(0) { $0 + $1.amountCents }
                        let reduction = min(item.amountCents, tzedakaPart)
                        if purchase.state == .verified {
                            given -= reduction
                        } else if purchase.state == .provisional {
                            pending -= reduction
                        }
                    }
                } catch {
                    // Best-effort: no subtraction.
                }
                return (given, pending, refundCredit, surplusCredit)
            } catch {
                return (0, 0, 0, 0)
            }
        }
        let fundLedgerTask = Task<[FundLedgerEntry], Error> {
            try await client.postgrest.fundLedger(householdId: householdId)
        }
        let fundReleasesTask = Task<[SurplusRelease], Error> {
            try await client.postgrest.surplusReleases(householdId: householdId)
        }
        let fundShortfallTask = Task<Int, Error> {
            try await client.postgrest.fundShortfallCents(householdId: householdId)
        }
        // Collect every result FIRST, then assign all sections
        // TOGETHER (owner, Nov 16, 2026 — build 38): the old code
        // assigned each section as its task finished, so the cards
        // flipped from skeleton to loaded one by one. Now the four
        // cards reveal in one step, after everything has resolved.
        // The derivations below are unchanged — only their results
        // are held in locals until the reveal.

        // Week numbers — everything else keys off the week.
        var weekResult: WeekResult?
        var weekError: OnBudgetError?
        do {
            weekResult = try await weekTask.value
        } catch let error as OnBudgetError {
            if error == .sessionExpired { appState.showSessionExpired(); settleBannerState(); return false }
            weekError = error
        } catch {
            weekError = .unknown("Could not load this week's numbers.")
        }
        Self.logReady("week", loadStart: loadStart)
        let weekStart = weekResult?.weekStart

        // Allowance-set flag ($375 is the schema default, not a
        // choice — allowanceSetAt == nil means never set). The stored
        // base travels with it for the Weekly sheet's reconciliation
        // rows; both clear together when the household read fails so
        // a stale base can never explain a fresh week.
        var allowanceValue: (baseAllowanceCents: Int?, allowanceExplicitlySet: Bool)?
        var allowanceErrorValue: OnBudgetError?
        do {
            allowanceValue = try await allowanceTask.value
        } catch let error as OnBudgetError {
            if error == .sessionExpired { appState.showSessionExpired(); settleBannerState(); return false }
            allowanceErrorValue = error
        } catch {
            allowanceErrorValue = .unknown("Could not load your allowance setting.")
        }
        Self.logReady("allowance", loadStart: loadStart)

        // Transactions page: the full 100-row page, purchases
        // count, charity gifts. A failure here is an error state,
        // never a silent empty list. The charity summary is derived
        // from the same rows + the concurrently fetched income and
        // settings. The view shows the device-appropriate prefix
        // of these rows (owner, Nov 26, 2026 — each screen gets
        // the right amount for its device: 6 on iPhone, enough to
        // fill the screen on iPad), so the view model keeps the
        // whole page here, not a fixed prefix — rotating the iPad
        // re-slices the already-loaded rows, no refetch.
        var txRows: [Transaction] = []
        var txError: OnBudgetError?
        do {
            let (rows, _) = try await txTask.value
            // Owner, Dec 14, 2026: excluded rows show on Home
            // too (marked Excluded); only merged shells hide.
            txRows = Self.recentRows(from: rows)
        } catch let error as OnBudgetError {
            if error == .sessionExpired { appState.showSessionExpired(); settleBannerState(); return false }
            txError = error
        } catch {
            txError = .unknown("Could not load recent transactions.")
        }
        Self.logReady("transactions", loadStart: loadStart)

        // Charity summary (only when the transactions load above
        // succeeded — a failed transactions load already failed the
        // charity section with it, as before). Given and Pending
        // come from the whole-history server queries (build 50,
        // Nov 20, 2026 — Tzedaka $37 fix), NOT from the 100-row
        // page: the page drops older gifts once history passes
        // 100 rows. The Funds pattern, verbatim: Given =
        // verified whole-history gifts + cash gifts; Pending =
        // provisional whole-history gifts; Total = active income
        // at each row's own rate.
        var charitySummary: CharitySummary?
        var charityError: OnBudgetError?
        // Dec 14, 2026: charity no longer waits on (or fails
        // with) the transactions page — its figures come from
        // their own whole-history queries. Gating it on txError
        // was the cascade in the owner's screenshot: one timed-
        // out transactions fetch failed Tzedaka too, even though
        // every charity fetch may have succeeded.
        do {
                let income = try await charityIncomeTask.value
                let settings = try await charitySettingsTask.value
                let givenAmounts = try await charityGivenTask.value
                let pendingAmounts = try await charityPendingTask.value
                let cashGiftCents = (try? await charityCashGiftsTask.value)?
                    .reduce(0) { $0 + $1.amountCents } ?? 0
                // Split Tzedaka parts (owner, Dec 1, 2026): the
                // server queries above only see kind='charity'
                // rows — the parts on split purchases are added
                // here (verified → given, provisional → pending),
                // less any refund decided to come off Tzedaka
                // (Dec 3, 2026 — R-P2: the splitCharityTask
                // already makes that subtraction).
                let splitCharity = await splitCharityTask.value
                let charityRefund = await charityRefundTask.value
                charitySummary = CharitySummary(
                    committedCents: income.filter { $0.status == "active" }.reduce(0) { $0 + $1.committedCents },
                    givenCents: givenAmounts.reduce(0, +) + cashGiftCents + splitCharity.given - charityRefund.givenCents,
                    pendingGiftCents: pendingAmounts.reduce(0, +) + splitCharity.pending - charityRefund.pendingCents,
                    defaultRateBp: settings?.defaultRateBp ?? 1000,
                    cashGiftCents: cashGiftCents,
                    refundCreditCents: splitCharity.refundCredit,
                    surplusCreditCents: splitCharity.surplusCredit)
            } catch let error as OnBudgetError {
                if error == .sessionExpired { appState.showSessionExpired(); settleBannerState(); return false }
                charityError = error
        } catch {
            charityError = .unknown("Could not load charity.")
        }
        Self.logReady("charity", loadStart: loadStart)

        // Extra Fund display aggregation (sums over server rows).
        var fundSummary: FundSummary?
        var fundError: OnBudgetError?
        do {
            fundSummary = FundSummary.compute(
                ledger: try await fundLedgerTask.value,
                releases: try await fundReleasesTask.value,
                shortfallCents: try await fundShortfallTask.value)
        } catch let error as OnBudgetError {
            if error == .sessionExpired { appState.showSessionExpired(); settleBannerState(); return false }
            fundError = error
        } catch {
            // Build 43 (owner, Nov 17, 2026 — item 16): the fund's
            // CURRENT display name, never the hardcoded default.
            fundError = .unknown("Could not load \(FundSectionID.fund.displayName(customNames: appState.fundNames)) balances.")
        }
        Self.logReady("fund", loadStart: loadStart)

        // Speed (owner, Dec 15, 2026): the Plaid institution map
        // and Gmail connections are best-effort tail data (bank
        // icons, error banner) — they used to be awaited HERE,
        // before the reveal, so the slowest of them gated all
        // four cards. They are awaited in the tail below now;
        // the cards reveal on week/tx/charity/fund alone.

        // ---- Reveal together: every section assignment happens
        // here, in one step, after all fetches have resolved. ----
        // Dec 14, 2026 (load resilience): a failed section NEVER
        // overwrites last-known figures — the old reveal replaced
        // a loaded card with .failed, so one slow refresh blanked
        // numbers that were already on screen. And when failures
        // are not being revealed yet (first attempt, retry
        // pending), failed sections keep whatever they had —
        // loaded figures or skeletons — with no error shown.
        let coreErrors = [weekError, allowanceErrorValue, txError, charityError, fundError].compactMap { $0 }
        if !revealFailures,
           HomeLoadResilience.shouldRetry(elapsedSeconds: Date().timeIntervalSince(loadStart)),
           coreErrors.contains(where: HomeLoadResilience.isRetryable) {
            // Still apply the sections that DID load, so the
            // retry only has to heal the rest.
            if let weekResult, week != .loaded(weekResult) { week = .loaded(weekResult) }
            if let allowanceValue {
                if allowanceSet != allowanceValue.allowanceExplicitlySet {
                    allowanceSet = allowanceValue.allowanceExplicitlySet
                }
                if allowanceCents != allowanceValue.baseAllowanceCents {
                    allowanceCents = allowanceValue.baseAllowanceCents
                }
                if allowanceError != nil { allowanceError = nil }
            }
            if txError == nil, recent != .loaded(txRows) { recent = .loaded(txRows) }
            if let charitySummary, charity != .loaded(charitySummary) { charity = .loaded(charitySummary) }
            if let fundSummary, fund != .loaded(fundSummary) { fund = .loaded(fundSummary) }
            writeCache()
            return true
        }
        // Equality-guarded (speed, Dec 15, 2026): a refresh
        // that changed nothing assigns nothing, so Home does
        // not re-render whole for identical figures. The
        // values on screen are the same either way.
        if let weekResult {
            if week != .loaded(weekResult) { week = .loaded(weekResult) }
        } else if let weekError, !week.isLoaded, week != .failed(weekError) {
            week = .failed(weekError)
        }
        if let allowanceValue {
            if allowanceSet != allowanceValue.allowanceExplicitlySet {
                allowanceSet = allowanceValue.allowanceExplicitlySet
            }
            if allowanceCents != allowanceValue.baseAllowanceCents {
                allowanceCents = allowanceValue.baseAllowanceCents
            }
            if allowanceError != nil { allowanceError = nil }
        } else if allowanceError != allowanceErrorValue {
            // Keep the last-known allowance; the banner carries
            // the failure now, not a red box inside the card.
            allowanceError = allowanceErrorValue
        }
        if txError == nil {
            // The whole fetched page — the view takes the
            // fitted prefix (see fittedRowCount).
            if recent != .loaded(txRows) { recent = .loaded(txRows) }
            if let weekStart {
                // Purchases/empty-week math still excludes Trash
                // rows — they only became VISIBLE above, they
                // still count nowhere.
                let weekRows = txRows.filter { !$0.isInTrash && AppDates.isInWeek($0.date, weekStart: weekStart) }
                // Transfers never count as purchases (owner, Nov 14,
                // 2026): countsAsPurchase is kind-based — only a
                // charge that is not reversed. The hero's spent
                // figure comes from compute-week, which excludes
                // kind='transfer' the same way (engine.mjs
                // isExcludedFromMath), so the two numbers agree.
                let purchases = weekRows.filter(\.countsAsPurchase).count
                if purchasesThisWeek != purchases { purchasesThisWeek = purchases }
                if hasWeekTransactions != !weekRows.isEmpty {
                    hasWeekTransactions = !weekRows.isEmpty
                }
            } else if purchasesThisWeek != nil {
                purchasesThisWeek = nil
            }
        } else if let txError, !recent.isLoaded {
            if recent != .failed(txError) { recent = .failed(txError) }
            if purchasesThisWeek != nil { purchasesThisWeek = nil }
        }
        if let charitySummary {
            if charity != .loaded(charitySummary) { charity = .loaded(charitySummary) }
        } else if let charityError, !charity.isLoaded, charity != .failed(charityError) {
            charity = .failed(charityError)
        }
        if let fundSummary {
            if fund != .loaded(fundSummary) { fund = .loaded(fundSummary) }
        } else if let fundError, !fund.isLoaded, fund != .failed(fundError) {
            fund = .failed(fundError)
        }
        // The ONE banner (Dec 14, 2026): any core failure after
        // the retry is a single slim line at the top — never a
        // red box per card. Cleared by a clean load.
        let showingLastKnown = week.isLoaded || charity.isLoaded || fund.isLoaded || recent.isLoaded
        let newLoadIssue = HomeLoadResilience.bannerMessage(errors: coreErrors, showingLastKnown: showingLastKnown)
        if loadIssue != newLoadIssue { loadIssue = newLoadIssue }
        hasCompletedLoad = true
        writeCache()
        // Tail fetches start HERE, after the core reveal
        // (Dec 31, 2026 — first-open slow load): these best-effort
        // reads (merchant names, notice banners, event funds,
        // Plaid/Gmail banner state, pending top-ups, split labels)
        // used to launch alongside the core fetches, so ~24
        // requests hit the server at once and every one queued
        // ~12s behind the others (measured in the Dec 31 logs:
        // 24 REST reads at 11:54:42 EST, each 11.5-13.1s origin
        // time, compute-week 28.2s). The cards never waited on
        // these values — only on the shared server capacity they
        // consumed. Starting them after the reveal keeps the
        // core burst to the ~13 reads the cards actually need;
        // the tail groups below assign exactly as before.
        let merchantRulesTask = Task<[MerchantRule]?, Never> {
            try? await client.postgrest.merchantRules(householdId: householdId)
        }
        let merchantAliasesTask = Task<[MerchantAlias]?, Never> {
            try? await client.postgrest.merchantAliases(householdId: householdId)
        }
        // Late-charge notices (Dec 6, 2026): best-effort like the
        // merchant names — a failed fetch leaves the previous
        // list, never fails Home.
        let lateChargeNoticesTask = Task<[LateChargeNotice]?, Never> {
            try? await client.postgrest.lateChargeNotices(householdId: householdId)
        }
        // Automatic money-move notices (owner, Dec 15, 2026):
        // sync derives any new notices from the source rows
        // (idempotent, $0 suppressed, dismissal never resurrects),
        // then read the undismissed ones. Best-effort — a failure
        // leaves the previous list and the older banners show.
        let moneyMoveNoticesTask = Task<[MoneyMoveNotice]?, Never> {
            _ = try? await client.rpcs.syncMoneyMoveNotices(pHouseholdId: householdId)
            return try? await client.postgrest.moneyMoveNotices(householdId: householdId)
        }
        // Unlinked refunds (owner, Dec 15, 2026): one filtered
        // read (kind=refund, no purchase link) plus the destination
        // decisions, so a decided refund never banners. Best-effort.
        let unlinkedRefundsTask = Task<[Transaction]?, Never> {
            do {
                async let refundsLoad: [Transaction] = client.postgrest.fetch(PostgrestQuery(
                    table: "transactions", columns: Transaction.selectColumns,
                    filters: [.householdId(householdId), .equal("kind", "refund"),
                              .isNull("original_purchase_id", true), .equal("excluded", "false")],
                    orders: [PostgrestOrder("date", ascending: false)],
                    limit: 50))
                let refunds = try await refundsLoad
                guard let decisions = await refundDecisionsTask.value else { return nil }
                let decided = Set(decisions.map(\.refundId))
                return UnlinkedRefundHome.eligible(refunds: refunds, decidedRefundIds: decided)
            } catch {
                return nil
            }
        }
        // The same split list as a lookup for the recent rows'
        // "· Split" labels (owner, Dec 1, 2026). Shares the fetch
        // above — the charity task keeps its own copy so its
        // parents join stays one task.
        let splitPartsTask = Task<[UUID: [SplitAllocation]], Never> {
            let splits = await splitAllocationsTask.value
            var map: [UUID: [SplitAllocation]] = [:]
            for row in splits {
                map[row.transactionId, default: []].append(row)
            }
            return map
        }
        // Pending top-ups (build 43, owner Nov 17, 2026): saved but
        // not yet confirmed in checking — folded into the expanded
        // Savings Pending row below (see fundRows), matching
        // FundsViewModel.savingsPendingCents. Separate task so its
        // failure never cancels the ledger fetches.
        let fundTopupsTask = Task<Int, Error> {
            let topups = try await client.postgrest.fundTopups(householdId: householdId)
            return topups.filter { $0.isPending }.reduce(0) { $0 + $1.amountCents }
        }
        let plaidTask = Task<[String: String], Error> {
            // Suffix → institution map for bank icons (best-effort).
            // Masks need the item ids, so institutions then masks
            // stay sequential inside this one task.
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
            return map
        }
        // Gmail connections (build 49, owner Nov 19, 2026): the Home
        // banner needs the connection state — a connection in error
        // state means email alerts have stopped. Best-effort, like
        // the Plaid map: a failed fetch leaves no banner rather than
        // failing Home.
        let emailTask = Task<[EmailConnectionPublic], Error> {
            try await client.postgrest.emailConnections(householdId: householdId)
        }
        // Active event spending funds (owner, Nov 29, 2026 — a fund
        // must pop up on Home as soon as it exists): the funds list
        // plus, per fund, its tagged charges (eventFundTransactions)
        // and the household's refunds — the refunds themselves are
        // not tagged, so spent needs both (EventFund.spentCents).
        // One small fetch when no fund is active; best-effort like
        // the Plaid map (a failed fetch leaves the previous list).
        // Owner, Dec 1, 2026 (Savings is a spending fund): the
        // Savings row is fetched the same way for its Spent figure,
        // but it never joins the active list — it has its own card.
        let eventFundsTask = Task<(pairs: [(fund: EventFund, spentCents: Int)], bannerPairs: [(fund: EventFund, spentCents: Int)], allFunds: [EventFund], savingsSpentCents: Int), Error> {
            let funds = try await client.postgrest.eventFunds(householdId: householdId)
            let today = TransactionFormatting.nyTodayString()
            let active = funds.filter { !$0.isSavings && $0.isActive(asOf: today) }
            // Owner, Dec 14, 2026: the card leaves Home once the
            // fund's time is up, but the over-cap popup may stay
            // for a week — so recently ended funds still load
            // their spent figure for the banner, active first.
            let recentlyEnded = funds
                .filter { !$0.isActive(asOf: today) && $0.isOverCapBannerEligible(asOf: today) }
                .sorted { ($0.endsOn ?? "") > ($1.endsOn ?? "") }
            let bannerFunds = active + recentlyEnded
            let savings = funds.first(where: \.isSavings)
            guard !bannerFunds.isEmpty || savings != nil else { return (pairs: [], bannerPairs: [], allFunds: funds, savingsSpentCents: 0) }
            let refunds = try await client.postgrest.refundRows(householdId: householdId)
            // Build 140 (Home slow load): each fund's tagged rows
            // were fetched SEQUENTIALLY — one round trip per fund,
            // plus one for Savings, all on the reveal's critical
            // path. They now fetch together in a task group; the
            // result is re-assembled in fund order.
            var spentById: [UUID: Int] = [:]
            try await withThrowingTaskGroup(of: (UUID, Int).self) { group in
                for fund in bannerFunds {
                    group.addTask {
                        let tagged = try await self.client.postgrest.eventFundTransactions(fundId: fund.id)
                        return (fund.id, EventFund.spentCents(transactions: tagged + refunds, fundId: fund.id))
                    }
                }
                if let savings {
                    group.addTask {
                        let tagged = try await self.client.postgrest.eventFundTransactions(fundId: savings.id)
                        return (savings.id, EventFund.spentCents(transactions: tagged + refunds, fundId: savings.id))
                    }
                }
                for try await (id, spent) in group {
                    spentById[id] = spent
                }
            }
            let pairs = active.map { (fund: $0, spentCents: spentById[$0.id] ?? 0) }
            let bannerPairs = bannerFunds.map { (fund: $0, spentCents: spentById[$0.id] ?? 0) }
            return (pairs: pairs, bannerPairs: bannerPairs, allFunds: funds, savingsSpentCents: savings.map { spentById[$0.id] ?? 0 } ?? 0)
        }

        // Tail (speed, Dec 15, 2026 — render storm): the
        // best-effort sections used to assign one by one,
        // each assignment separated by an await — every
        // @Published write re-rendered the whole Home page
        // (rows, icons, banners), so one refresh paid ~15
        // full renders after the reveal. The tail now
        // collects each group first and assigns in ONE
        // synchronous, equality-guarded block: three render
        // passes at most, and a refresh that changed nothing
        // assigns nothing at all. Group order and failure
        // semantics are unchanged — a failed fetch still
        // leaves the previous value, never fails Home.
        //
        // Group 1: pending top-ups, institution map, Gmail
        // banner.
        // Pending top-ups (build 43): best-effort — a failed
        // fetch leaves 0 and never fails the fund card (the
        // ledger-based figures above are unaffected).
        let newPendingTopups = (try? await fundTopupsTask.value) ?? 0
        Self.logReady("fundTopups", loadStart: loadStart)
        let institutionMap = try? await plaidTask.value
        Self.logReady("plaid", loadStart: loadStart)
        // Gmail error banner (build 49): nil when nothing is
        // broken (or the fetch failed) — the banner only ever
        // appears on a real error connection, never on a load
        // failure.
        let gmailConnections = try? await emailTask.value
        let newGmailError = GmailErrorBanner.message(for: gmailConnections ?? [])
        Self.logReady("email", loadStart: loadStart)
        if pendingTopupsCents != newPendingTopups { pendingTopupsCents = newPendingTopups }
        if let institutionMap, institutionBySuffix != institutionMap {
            institutionBySuffix = institutionMap
        }
        if gmailErrorMessage != newGmailError { gmailErrorMessage = newGmailError }

        // Group 2: the notice banners. Late-charge notices
        // (Dec 6, 2026): best-effort — a failed fetch leaves
        // the previous list, never fails Home. The banner only
        // ever appears on a real notice, never on a load
        // failure. Dec 7, 2026 (owner): a banner that is never
        // tapped or dismissed disappears on its own after 7
        // days — expired notices are hidden here so a stale
        // one does not sit on Home (client-side; no server
        // change). Surplus (Dec 9), money-move and unlinked
        // refunds (Dec 15) follow the same rule.
        let newLateChargeNotices = await lateChargeNoticesTask.value?.filter { !$0.isExpired }
        let newSurplusNotices = await surplusNoticesTask.value
        let newMoneyMoveNotices = await moneyMoveNoticesTask.value
        let newUnlinkedRefunds = await unlinkedRefundsTask.value
        if let newLateChargeNotices, lateChargeNotices != newLateChargeNotices {
            lateChargeNotices = newLateChargeNotices
        }
        if let newSurplusNotices, surplusNotices != newSurplusNotices {
            surplusNotices = newSurplusNotices
        }
        if let newMoneyMoveNotices, moneyMoveNotices != newMoneyMoveNotices {
            moneyMoveNotices = newMoneyMoveNotices
        }
        if let newUnlinkedRefunds, unlinkedRefunds != newUnlinkedRefunds {
            unlinkedRefunds = newUnlinkedRefunds
        }

        // Group 3: event funds, split parts, display names.
        // Active event funds (owner, Nov 29, 2026): best-effort
        // — a failed fetch leaves the previous list, never
        // fails Home. A fund that ended (or passed its end
        // date) drops out of the list here, so its Home row
        // disappears with it. The names map keeps ALL funds, so
        // a recent row tagged to an ended fund still names its
        // fund (owner, Dec 1, 2026). Split parts (Dec 1) and
        // display names (Dec 2) are best-effort the same way.
        let loadedEventFunds = try? await eventFundsTask.value
        let newSplitParts = await splitPartsTask.value
        let newMerchantRules = await merchantRulesTask.value
        let newMerchantAliases = await merchantAliasesTask.value
        if let loaded = loadedEventFunds {
            let newActive = loaded.pairs.map(\.fund)
            if activeEventFunds != newActive { activeEventFunds = newActive }
            let newBannerFunds = loaded.bannerPairs.map(\.fund)
            if overCapBannerEventFunds != newBannerFunds {
                overCapBannerEventFunds = newBannerFunds
            }
            let newSpent = Dictionary(uniqueKeysWithValues: loaded.bannerPairs.map { ($0.fund.id, $0.spentCents) })
            if eventFundSpentCents != newSpent { eventFundSpentCents = newSpent }
            let newNames = Dictionary(uniqueKeysWithValues: loaded.allFunds.map { ($0.id, $0.name) })
            if eventFundNamesById != newNames { eventFundNamesById = newNames }
            if savingsSpentCents != loaded.savingsSpentCents {
                savingsSpentCents = loaded.savingsSpentCents
            }
            // Remember how many VISIBLE active funds there are, so
            // the Home loading skeleton can show one card skeleton
            // per fund (owner, Nov 29, 2026 — the skeleton must
            // mirror the loaded page per user). Hidden funds count
            // as zero here (build 140): a hidden fund must not
            // leave a skeleton behind on the next load.
            let visibleCount = loaded.pairs.filter {
                !FundHomeVisibility.isEventFundHidden(fundId: $0.fund.id, hiddenMap: appState.fundHidden)
            }.count
            recordActiveEventFundCount(visibleCount)
        }
        // Dec 9, 2026 (over-cap banner): a fund back under its
        // cap clears its banner dismissal, so the next over
        // always alerts again.
        pruneOverCapBannerDismissals()
        // The funds fetch has settled (success or failure) — the
        // skeleton gives way to the real cards (or to nothing, when
        // there is no fund). Set on every refresh, not only the
        // first, so a later refresh never re-shows the skeleton
        // while the previous cards are still on screen.
        if !eventFundsLoaded { eventFundsLoaded = true }
        if splitParts != newSplitParts { splitParts = newSplitParts }
        if let newMerchantRules, merchantRules != newMerchantRules {
            merchantRules = newMerchantRules
        }
        if let newMerchantAliases, merchantAliases != newMerchantAliases {
            merchantAliases = newMerchantAliases
        }
        Self.logReady("eventFunds", loadStart: loadStart)
        Self.logReady("splits", loadStart: loadStart)
        Self.logReady("merchantNames", loadStart: loadStart)

        // Widget snapshot (build 17): the two numbers the Home-screen widget shows — the
        // same figures as the hero and Charity cards. Written from the loaded sections by
        // writeWidgetSnapshotIfLoaded() (Dec 6, 2026 — widget hardening: Home appear with
        // data already loaded rewrites it too, not just a full refresh). A failed load
        // writes nothing, so the previous snapshot goes stale instead of being overwritten
        // with a partial one. The widget reloads its timeline from this write; a bank sync
        // refreshes Home too, so a sync updates the widget as well.
        writeWidgetSnapshotIfLoaded()
        // Banner slot (Dec 16, 2026): every tail group has
        // landed, so the banner state is known — the slot swaps
        // its reserved skeleton for the real banners (or
        // collapses) in this one step, never group by group.
        // The retry path above deliberately does not settle:
        // the reserve holds through the retry.
        settleBannerState()
        Self.logReady("revealed", loadStart: loadStart)
        return false
    }

    // MARK: - Late-charge notices

    /// Dismiss a late-charge notice (Dec 6, 2026): the notice
    /// leaves at once; a failure brings it back with a RED toast
    /// (the Funds dismissSuggestion pattern). Dismissing only
    /// hides the notification — the money is untouched, and the
    /// transaction itself stays where it is.
    public func dismissLateChargeNotice(_ notice: LateChargeNotice) async {
        guard let index = lateChargeNotices.firstIndex(of: notice) else { return }
        lateChargeNotices.remove(at: index)
        do {
            try await client.rpcs.dismissLateChargeNotice(pNoticeId: notice.id)
        } catch {
            lateChargeNotices.insert(notice, at: index)
            appState.showToast("Could not dismiss the notice. Try again.", kind: .error)
        }
    }

    /// Dismiss a surplus notice (owner, Dec 9, 2026): the notice
    /// leaves at once; a failure brings it back with a RED toast
    /// (the Funds dismissSuggestion pattern). Dismissing only
    /// hides the notification — the money already moved, and a
    /// Tzedaka credit survives dismissal.
    public func dismissSurplusNotice(_ notice: SurplusNotice) async {
        guard let index = surplusNotices.firstIndex(of: notice) else { return }
        surplusNotices.remove(at: index)
        do {
            try await client.rpcs.dismissSurplusNotice(pNoticeId: notice.id)
        } catch {
            surplusNotices.insert(notice, at: index)
            appState.showToast("Could not dismiss the notice. Try again.", kind: .error)
        }
    }

    /// Dismiss one week's money-move group (owner, Dec 15, 2026):
    /// every notice in the group leaves at once; a failure brings
    /// them back with a RED toast. Dismissal is persisted
    /// server-side and a later sync never recreates the notices —
    /// the money already moved, only the notification hides. The
    /// mirrored surplus/late rows are dropped locally too, so the
    /// fallback banners cannot resurrect the same move.
    public func dismissMoneyMoveGroup(_ group: MoneyMoveGroup) async {
        let ids = Set(group.notices.map(\.id))
        let removed = moneyMoveNotices.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return }
        moneyMoveNotices.removeAll { ids.contains($0.id) }
        let sourceIds = Set(group.notices.compactMap(\.sourceId))
        let removedSurplus = surplusNotices.filter { sourceIds.contains($0.id) }
        let removedLate = lateChargeNotices.filter { sourceIds.contains($0.id) }
        surplusNotices.removeAll { sourceIds.contains($0.id) }
        lateChargeNotices.removeAll { sourceIds.contains($0.id) }
        do {
            try await client.rpcs.dismissMoneyMoveNotices(pNoticeIds: Array(ids))
        } catch {
            moneyMoveNotices.append(contentsOf: removed)
            surplusNotices.append(contentsOf: removedSurplus)
            lateChargeNotices.append(contentsOf: removedLate)
            appState.showToast("Could not dismiss the notice. Try again.", kind: .error)
        }
    }


    // MARK: - Bank sync

    /// Capped wait for the email half of a sync (Dec 31, 2026 —
    /// spinner spun long over loaded content): Gmail must never
    /// hold the bank result or the sync spinner hostage. The
    /// poll itself is NOT cancelled when the cap wins — it keeps
    /// running server-side, its rows land for the next refresh,
    /// and the 5-minute scheduled poll is the backstop. An
    /// expired Gmail grant answers fast (the banner carries
    /// that); this cap is for a poll stuck behind a saturated
    /// server (10.3s measured Dec 31, racing the cron polls).
    private enum EmailPollWait {
        case finished(Result<GmailPollResult, Error>)
        case timedOut
    }

    private func waitForEmailPoll(
        _ task: Task<GmailPollResult, Error>, capSeconds: Double = 8
    ) async -> EmailPollWait {
        final class Once: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            func claim() -> Bool {
                lock.lock(); defer { lock.unlock() }
                if done { return false }
                done = true
                return true
            }
        }
        let once = Once()
        return await withCheckedContinuation { continuation in
            Task {
                let result: Result<GmailPollResult, Error>
                do { result = .success(try await task.value) }
                catch { result = .failure(error) }
                if once.claim() { continuation.resume(returning: .finished(result)) }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(capSeconds * 1_000_000_000))
                if once.claim() { continuation.resume(returning: .timedOut) }
            }
        }
    }

    /// Plaid refresh on app open (build 50, owner Nov 20, 2026):
    /// STAGE used to refresh Plaid only on the hourly cron and on
    /// a manual sync tap — Copilot's background sync picked up new
    /// transactions while STAGE's hourly/manual sync did not fetch
    /// them (Plaid per-Item freshness). So opening the app now
    /// also triggers a Plaid sync. Throttled to once per 5
    /// minutes per household (UserDefaults; 15 until Dec 14,
    /// 2026 — the owner asked for new bank/email info as
    /// quickly as possible, and 5 matches the Transactions
    /// auto-sync) so it never hammers Plaid on every Home
    /// appear or foreground; best-effort
    /// and SILENT — no toast on success or failure, the data just
    /// refreshes when it arrives. The hourly cron stays as the
    /// backstop, and the manual sync button stays the visible
    /// path (it surfaces errors; this one never does). Reuses
    /// `isSyncing`, so a manual sync cannot overlap it (and the
    /// button honestly spins while it runs). Build 64 (F-19
    /// follow-up): the old `isAdmin` guard is gone — members get
    /// the open sync too, now that the server auth relax lets
    /// them call the sync functions; before that deploy lands, a
    /// member's 403 is swallowed here silently by design, exactly
    /// like any other background failure. Gmail runs here too
    /// (Dec 14, 2026 — reverses the old Plaid-only call above):
    /// the owner asked for new bank AND email info grabbed as
    /// quickly as possible, and an Amex alert sitting unpolled
    /// until the hourly cron was exactly that gap. It runs in
    /// PARALLEL with the Plaid sync under the same throttle,
    /// best-effort and silent like the bank half. When the
    /// throttle says no sync is due (or the sync fails), Home
    /// still refreshes if its figures are over a minute old —
    /// the cron/webhook may have landed rows since, and
    /// foregrounding used to show pre-background numbers until
    /// a tab switch or pull-to-refresh.
    public func syncBankOnOpenIfDue() async {
        guard !isSyncing else { return }
        let key = "plaid.openSyncAt.\(householdId.uuidString)"
        let last = UserDefaults.standard.double(forKey: key)
        if last > 0, Date().timeIntervalSince1970 - last < 300 {
            await refreshIfStale()
            return
        }
        isSyncing = true
        // No defer (Dec 31, 2026): the spinner clears explicitly
        // once the bank+email halves settle, BEFORE the refresh
        // below — it used to spin through the whole ~30-fetch
        // Home reload over already-loaded content.
        // Bank + email in parallel (Dec 14, 2026): the two edge
        // calls are independent, and running them in series
        // doubled the wait for whichever landed second.
        let emailTask = Task { try await client.functions.gmailPoll(householdId: householdId) }
        do {
            let outcome = try await client.functions.plaidSyncAllowingPartialFailure(householdId: householdId)
            // Dec 3, 2026 — H-H8: the throttle window starts
            // only once a sync actually ran. The old code stamped
            // the time BEFORE the sync, so a failed open-sync
            // consumed the whole window and the next open skipped
            // the retry.
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key)
            // Email capped (see waitForEmailPoll): a stuck Gmail
            // poll never holds the spinner or the bank result.
            var email: GmailPollResult?
            if case .finished(.success(let poll)) = await waitForEmailPoll(emailTask) {
                email = poll
            }
            // Speed (owner, Dec 15, 2026): the sync results were
            // discarded and Home re-ran its full ~30-fetch
            // refresh even when bank+email added nothing — a
            // second full load behind every due open-sync.
            // Refresh only when rows actually changed; figures
            // otherwise refresh on the normal stale gate.
            let bankResult: PlaidSyncResult
            switch outcome {
            case .success(let result): bankResult = result
            case .partial(let failure): bankResult = failure.result
            }
            let changed = bankResult.added + bankResult.updated + bankResult.reversed > 0
                || (email?.stored ?? 0) > 0
            isSyncing = false
            if changed {
                // Bank/email rows landed: drop the shared
                // whole-history cache so Funds/Review/
                // Transactions never read pre-sync rows as
                // fresh (speed, Dec 15, 2026).
                TransactionHistoryCache.shared.invalidate()
                await refresh()
            } else {
                await refreshIfStale()
            }
        } catch {
            // Bank half failed: do not wait on email at all —
            // it keeps running on its own (see waitForEmailPoll).
            isSyncing = false
            // Silent: the hourly cron is the backstop, and the
            // manual sync button surfaces errors. A failed
            // background refresh must never toast on open. The
            // figures still refresh if stale — the email half
            // (or the cron) may have landed rows.
            await refreshIfStale()
        }
    }

    /// Home sync button (live.js:2842-2876, runBankSync): one sync
    /// at a time, spins while syncing. Build 64 (F-19, owner Nov
    /// 23, 2026): the sync button syncs EVERYTHING — Plaid bank
    /// AND Gmail email — and is open to members, not just admins
    /// (the old `isAdmin` guard meant members never saw a sync
    /// button, and the old path never pulled Gmail). ONE combined
    /// toast covers both halves, via `AppState.showToast`. The
    /// email half is best-effort: a failed email check never fails
    /// the bank sync, it just adds a line to the toast. Mirrors
    /// TransactionsViewModel.runSync() — same halves, same plain
    /// pre-deploy 403 line, same combined toast; only the bank
    /// text keeps Home's richer `syncToastText` (duplicate-removed
    /// line — build 65 dropped the counts and the stale line). The server auth relax (members allowed to
    /// call the sync functions) is a separate change and is NOT
    /// deployed yet — until it lands, a member's tap can come back
    /// 403, and that shows as one plain line, never the server's
    /// 403 text. The toast text is bankSyncToast
    /// (filterState.mjs:449-463).
    public func syncBank() async {
        guard !isSyncing else { return }
        isSyncing = true
        // No defer (Dec 31, 2026): cleared explicitly when the
        // bank+email halves settle, before the refresh — the
        // spinner must not spin through the reload.
        // Email half starts NOW, in parallel with the bank half
        // (perf, Dec 14, 2026): the two edge calls are
        // independent, and the old series shape made the toast
        // (and the refresh behind it) wait for Plaid, then
        // Gmail, in turn. Best-effort as before — a throw just
        // becomes the toast's email line below. If the bank
        // half fails, the email check may still have imported
        // alerts; they show on the next refresh, and the toast
        // still names the bank failure.
        let emailTask = Task { try await client.functions.gmailPoll(householdId: householdId) }
        // Bank half: the existing Plaid sync. A 403 here is the
        // pre-deploy server (auth relax not live yet) — plain
        // words, no reload, no technical text.
        let outcome: EdgeFunctionsClient.PlaidSyncOutcome
        do {
            outcome = try await client.functions.plaidSyncAllowingPartialFailure(householdId: householdId, forceRefresh: true)
        } catch let error as OnBudgetError {
            if case .adminOnly = error {
                appState.showToast("Sync isn't available for members yet.", kind: .error)
            } else if case .forbidden = error {
                appState.showToast("Sync isn't available for members yet.", kind: .error)
            } else if error == .sessionExpired {
                appState.showSessionExpired()
            } else {
                // Specific, not connection-blaming (Dec 31, 2026):
                // a timeout names the bank/server, only a real
                // offline error mentions the connection.
                appState.showToast(BankSyncFailureMessage.text(for: error), kind: .error)
            }
            isSyncing = false
            return
        } catch {
            appState.showToast("Bank sync failed — the server did not answer. Try again in a minute.", kind: .error)
            isSyncing = false
            return
        }
        // Email half: the parallel poll started above. A throw
        // here never fails the sync — the toast just says the
        // email check didn't run.
        let emailText: String?
        var emailFailed = false
        // Email capped at 8s (see waitForEmailPoll): the bank
        // result and the spinner never wait on a stuck Gmail
        // poll; it keeps running and alerts catch up.
        switch await waitForEmailPoll(emailTask) {
        case .timedOut:
            emailFailed = true
            emailText = BankSyncFailureMessage.emailTimedOut
        case .finished(.failure):
            emailFailed = true
            emailText = "Email check didn't run — bank sync still finished."
        case .finished(.success(let poll)):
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
                bankText = Self.syncToastText(result)
                bankKind = .success
            }
        case .partial(let partial):
            // Lead with the failure (audit H-P2-7): the old text
            // opened "Sync done:" and never said what failed. The
            // counts still follow, so the partial progress is not
            // lost — but only the meaningful count (Dec 3, 2026 —
            // H-H11): the full "X added, Y updated, Z skipped
            // across N connected account(s)" list ran past the
            // toast's one line and truncated, so the counts it
            // carried were lost anyway. The success path already
            // dropped the count list (build 65); the partial path
            // matches it now.
            let names = partial.failedInstitutions.isEmpty
                ? partial.failedItems.joined(separator: ", ")
                : partial.failedInstitutions.joined(separator: ", ")
            if partial.result.added > 0 {
                let newText = partial.result.added == 1 ? "1 new transaction" : "\(partial.result.added) new transactions"
                bankText = "Couldn't sync \(names): \(newText)."
            } else {
                bankText = "Couldn't sync \(names)."
            }
            bankKind = .error
        }
        // A failed email half makes the combined toast an error
        // toast even when the bank half added transactions —
        // never a green success carrying a failure line
        // (owner, Dec 18, 2026).
        let combinedKind: ToastStyle.Kind = emailFailed ? .error : bankKind
        if let emailText {
            appState.showToast("\(bankText) \(emailText)", kind: combinedKind)
        } else {
            appState.showToast(bankText, kind: bankKind)
        }
        // Spinner off NOW (Dec 31, 2026): both halves have
        // settled and the toast is up; the refresh behind it is
        // ordinary loading over last-known figures, not syncing.
        isSyncing = false
        // The sync may have landed rows: drop the shared
        // whole-history cache before refreshing (speed,
        // Dec 15, 2026).
        TransactionHistoryCache.shared.invalidate()
        await refresh()
        scheduleSyncFollowUp()
    }

    /// Plaid's forced refresh is async: extraction often lands
    /// 10-30s after the tap, the webhook sync writes the rows,
    /// and nothing told the app — the owner had to refresh
    /// twice to see a posted Zelle (Dec 18, 2026). Recheck
    /// quietly twice after a manual sync so late rows appear
    /// on their own. Plain sync (no force) + cache drop +
    /// refresh; silent either way.
    private var syncFollowUpScheduled = false
    private func scheduleSyncFollowUp() {
        guard !syncFollowUpScheduled else { return }
        syncFollowUpScheduled = true
        Task { [weak self] in
            for delay in [12, 18] {
                try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
                guard let self, !self.isSyncing else { continue }
                _ = try? await self.client.functions.plaidSyncAllowingPartialFailure(
                    householdId: self.householdId, forceRefresh: false)
                TransactionHistoryCache.shared.invalidate()
                await self.refresh()
            }
            self?.syncFollowUpScheduled = false
        }
    }

    /// bankSyncToast (filterState.mjs:449-463). Build 65 (owner,
    /// Nov 23, 2026 — item 3): drastically shorter — the count
    /// list ("X added, Y updated, Z skipped across N connected
    /// account(s)") is gone. Nothing changed reads just "You're
    /// up to date" (no counts, no account line); a change names
    /// only the meaningful count, the new transactions. The
    /// duplicate-connection line stays: a removed connection is a
    /// real event, not a count. The stale line is dropped with the
    /// counts. The failure path (.partial in syncBank, above) is
    /// untouched — it still names what failed.
    static func syncToastText(_ out: PlaidSyncResult) -> String {
        var text: String
        if out.added > 0 {
            text = out.added == 1 ? "1 new transaction" : "\(out.added) new transactions"
        } else {
            text = "You're up to date"
        }
        if let removed = out.duplicateRemoved, !removed.isEmpty {
            text += " A duplicate bank connection was removed because those accounts are already connected on another connection. Past transactions stay."
        }
        return text
    }

    // MARK: - Derived hero figures (display splits only)

    /// Effective weekly allowance = base room + temp (both server
    /// fields from compute-week).
    public var effectiveAllowanceCents: Int? {
        guard case .loaded(let result) = week else { return nil }
        return result.baseAvailableCents + result.tempCents
    }
}

// MARK: - Home view

/// The taller of the two iPad Home columns' heights (build 67,
/// owner Nov 23, 2026 — the two cards still were not the same
/// size): each column reports its height, the reduce takes the
/// max, and both columns render at least that tall.
private struct TwoColumnHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The measured height of everything above the Recent list on
/// Home (owner, Nov 26, 2026 — Home is NOT scrollable; the row
/// count is fitted to the real layout, see fittedRowCount).
/// Same pattern as TwoColumnHeightKey: the above content reports
/// its height, the reduce takes the max.
private struct HomeAboveHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The measured height of the Home viewport — the ScrollView's
/// frame (owner, Nov 26, 2026 — see fittedRowCount). Same
/// pattern: the ScrollView's background reports its frame height.
private struct HomeViewportHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Compact fitted sheet on iPad, full-screen cover on iPhone
/// (build 68, item 9): the Weekly and Tzedaka sheets rendered as
/// full-screen covers on iPad — a full page with ~60% empty space
/// at the bottom (the content is top-anchored with a trailing
/// Spacer). On iPad they are now a centred sheet sized to their
/// content (`.presentationSizing(.fitted)`, white presentation
/// background, visible drag indicator), so they read as a compact
/// fitted popup. iPhone keeps the full-screen cover, unchanged.
/// Only the presentation changes — the sheet content itself is
/// untouched. The drag indicator + white background are the
/// build-68 sheet standard (see item 6).
/// Build 74 (owner, Nov 24, 2026 — popup sizing): on iPhone the
/// cover content scrolls — the sheets have no ScrollView of their
/// own, and on a short screen / large text the bottom "Show
/// Transactions" button could be pushed off with no way to reach
/// it. The iPad branch is untouched (a ScrollView would break the
/// fitted sizing); swipe-right still dismisses on iPhone.
///
/// The iPhone Weekly sheet's scrollable content, with its tour
/// scroll-to (Nov 27, 2026 — highlight fix, second attempt): the
/// Weekly sheet finally has its own scroll-to — the tab views and
/// the Calculator sheet have had one since build 74, but this sheet
/// never did, so a Weekly step's anchor could sit below the fold
/// (the Calculator row) with nothing to bring it into view. A
/// separate View — not inline in the modifier below — so it can hold
/// the tour as an @ObservedObject: the step-change onChange only
/// fires when something observes `tour.stepIndex`, and a
/// ViewModifier's plain `appState` does not. Same-sheet step
/// changes (all five Weekly steps live in the one sheet, so
/// `tourSheet` never changes) publish nothing anywhere else, so
/// without this the scroll-to would never fire — the same trap the
/// Calculator sheet's content already documents (see
/// WeeklyBudgetCalculatorContent).
private struct TourWeeklySheetScrollContent<SheetContent: View>: View {
    @ObservedObject var tour: TourState
    var sheetContent: () -> SheetContent

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                sheetContent()
            }
            .onChange(of: tour.stepIndex) { _, _ in
                scrollTourAnchorIntoViewAfterSettle(proxy, tour: tour, tab: .home)
            }
        }
    }
}

private struct PopupSheetSizing: ViewModifier {
    var useStandardDetents: Bool
    /// Tour steps open the sheet EXPANDED full size (owner,
    /// Dec 17, 2026) — large detent only, so content +
    /// spotlight + tooltip all fit.
    var tourLargeDetent: Bool = false
    @ViewBuilder func body(content: Content) -> some View {
        if tourLargeDetent {
            content.presentationDetents([.large])
        } else if useStandardDetents {
            content.presentationDetents([.medium, .large])
        } else {
            content.presentationSizing(.fitted)
        }
    }
}

private struct FittedSheetOnIPad<SheetContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    var isIPad: Bool
    /// ScrollView-root popups (money-move / unlinked-refund,
    /// owner Dec 16, 2026): `.presentationSizing(.fitted)`
    /// measures the ScrollView's ideal size, which collapses
    /// to a tiny strip on iPad — and a width pin keyed on the
    /// regular size class never fires because the presented
    /// sheet itself is compact. Those popups use standard
    /// medium/large detents instead; the system sizes the
    /// sheet and the ScrollView fills it. VStack-root sheets
    /// (Weekly / Tzedaka) keep fitted — they report a real
    /// intrinsic size and are device-proven.
    var useStandardDetents: Bool = false
    /// Runs when the sheet/cover is fully dismissed (owner, Nov 26,
    /// 2026 — the Tzedaka sheet lingered over the Transactions tab
    /// because "Show Transactions" switched tabs while the sheet
    /// was still animating away). The button sets a pending
    /// navigation on AppState and dismisses; this onDismiss
    /// consumes it (navigates) only once the sheet is gone. A
    /// plain dismiss (swipe / X) leaves the pending flag nil, so
    /// nothing navigates. Nil by default.
    var onDismiss: (() -> Void)? = nil
    /// The walkthrough state (Nov 26, 2026 — the tour walks
    /// THROUGH the Weekly sheet): the in-sheet overlay below
    /// needs it. Nil keeps the old behaviour for sheets the
    /// tour never enters.
    var appState: AppViewModel? = nil
    @ViewBuilder var sheetContent: () -> SheetContent

    /// The in-sheet tour overlay (Nov 26, 2026): rendered only
    /// while the tour is on a Weekly-sheet step. Attached here
    /// — in the modifier, not inside the sheet content — so the
    /// GeometryReader measures the SHEET VIEWPORT, not the
    /// iPhone scroll content: on iPhone the content sits in a
    /// ScrollView, and an overlay inside it would size to the
    /// scrollable content (taller than the screen) instead of
    /// the visible sheet. Takes the container's anchors (Nov 27,
    /// 2026 — highlight fix, second attempt): the overlay
    /// resolves the step's anchor in its own layout pass (see
    /// TourAnchorKey in WalkthroughTour.swift), so the cutout
    /// always draws the anchor's CURRENT rect.
    @ViewBuilder
    private func tourOverlay(anchors: [TourAnchor: Anchor<CGRect>]) -> some View {
        if let appState, appState.tour.isActive, appState.tour.currentStep.sheet == .weekly {
            TourOverlayView(tour: appState.tour, appState: appState, anchors: anchors)
        }
    }

    func body(content: Content) -> some View {
        if isIPad {
            content.sheet(isPresented: $isPresented, onDismiss: onDismiss) {
                sheetContent()
                    .overlayPreferenceValue(TourAnchorKey.self) { anchors in
                        tourOverlay(anchors: anchors)
                    }
                    .modifier(PopupSheetSizing(useStandardDetents: useStandardDetents, tourLargeDetent: appState?.tour.isActive == true && (appState?.tour.currentStep.sheet == .weekly || appState?.tour.currentStep.sheet == .calculator)))
                    .presentationBackground(DesignTokens.surface)
                    .presentationDragIndicator(.visible)
                    .interactiveDismissDisabled(appState?.tour.isActive == true)
            }
        } else {
            content.fullScreenCover(isPresented: $isPresented, onDismiss: onDismiss) {
                Group {
                    if let appState, appState.tour.isActive, appState.tour.currentStep.sheet == .calculator {
                        // Tour Calculator (owner, Dec 17, 2026):
                        // the Calculator swaps INTO this same
                        // presentation instead of presenting a
                        // second cover from inside it — the nested
                        // cover opened, dismissed itself, and left
                        // Weekly Allowance with no tour overlay.
                        // No outer ScrollView here: the Calculator
                        // owns its scrolling.
                        sheetContent()
                    } else if let appState {
                        TourWeeklySheetScrollContent(tour: appState.tour, sheetContent: sheetContent)
                    } else {
                        ScrollView {
                            sheetContent()
                        }
                    }
                }
                .overlayPreferenceValue(TourAnchorKey.self) { anchors in
                    tourOverlay(anchors: anchors)
                }
            }
        }
    }
}

/// Item-based variant (owner, Dec 16, 2026 — Home popups came
/// up BLANK on build 173): the bool form set the popup's data
/// (`moneyMovePopupGroup = group`) and the presentation flag
/// (`showMoneyMovePopup = true`) in the same tap, and SwiftUI
/// can capture the sheet content with the OLD nil data —
/// presenting a blank detent sheet. One optional item IS the
/// presentation state, so data and presentation can never
/// disagree. iPad: medium/large detent sheet. iPhone:
/// full-screen cover, content in a ScrollView.
private struct ItemSheetOnIPad<Item: Identifiable, SheetContent: View>: ViewModifier {
    @Binding var item: Item?
    var isIPad: Bool
    var onDismiss: (() -> Void)? = nil
    @ViewBuilder var sheetContent: (Item) -> SheetContent
    func body(content: Content) -> some View {
        if isIPad {
            content.sheet(item: $item, onDismiss: onDismiss) { item in
                sheetContent(item)
                    .presentationDetents([.medium, .large])
                    .presentationBackground(DesignTokens.surface)
                    .presentationDragIndicator(.visible)
            }
        } else {
            content.fullScreenCover(item: $item, onDismiss: onDismiss) { item in
                ScrollView { sheetContent(item) }
            }
        }
    }
}

public struct HomeView: View {
    @ObservedObject var appState: AppViewModel
    /// Owned by AppState (created at boot so the dashboard can be
    /// preloaded behind the loading screen); Home only observes
    /// it. Falls back to a fresh one if AppState has none yet.
    @ObservedObject var viewModel: HomeViewModel
    @State private var showWeeklySheet = false
    /// Build 65 (owner, Nov 23, 2026 — item 5): tapping the
    /// Tzedaka card opens the Tzedaka sheet (same fitted
    /// full-screen presentation as the Weekly sheet), not the
    /// Funds tab.
    @State private var showTzedakaSheet = false
    @State private var showPastWeeks = false
    /// Automatic money-move popup (owner, Dec 15, 2026): the
    /// group the banner opened, and the rule action waiting for
    /// the popup to finish dismissing before it navigates (the
    /// Weekly-sheet pattern — never switch tabs under a sheet).
    @State private var moneyMovePopupGroup: MoneyMoveGroup?
    @State private var pendingMoneyMoveAction: MoneyMoveAction?
    @State private var pendingMoneyMoveGroup: MoneyMoveGroup?
    /// Unlinked-refund popup (owner, Dec 15, 2026): the refund
    /// the banner opened, and the Link navigation waiting for the
    /// popup to finish dismissing (never switch tabs under a sheet).
    @State private var unlinkedRefundPopupRefund: Transaction?
    @State private var pendingRefundLinkJump: UUID?
    /// Build 67 (owner, Nov 23, 2026 — the two cards still were
    /// not the same size): the taller of the two iPad columns'
    /// heights, so both columns render at exactly that height,
    /// loaded and loading. Applied as a MINIMUM, not a fixed
    /// height: a column whose content grows past it can still
    /// grow (never clipped), and the measurement then picks up
    /// the new taller height so the other column follows.
    @State private var twoColumnHeight: CGFloat? = nil
    /// Past Weeks presented from Home (build 64, F-18): its own
    /// toast + date filter, like the shell's history pages — the
    /// shell owns the Transactions-tab copies and Home cannot
    /// reach them.
    @StateObject private var pastWeeksToast = ToastState()
    @StateObject private var pastWeeksFilter = HistoryFilterState()
    @State private var showNotLoadedAlert = false
    @State private var notLoadedAlertTitle = "Weekly Allowance"
    /// Build 68 (shared standard): the empty-week explainer lives
    /// behind a blue info icon, not inline in the hero — the full
    /// sentence cluttered the card. Tapping the icon reveals it.
    @State private var showEmptyWeekHint = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// iPad (regular size class): the Home figures scale up
    /// (owner, Nov 15, 2026 — the hero and stat-card amounts +
    /// icons were still too small on iPad). iPhone is untouched.
    private var isIPad: Bool { horizontalSizeClass == .regular }

    /// Recent Transactions shown on Home — fitted to the REAL
    /// layout (owner, Nov 26, 2026 — Home is NOT scrollable; it
    /// shows exactly the rows that fit the screen, no more, no
    /// less). The viewport height is the ScrollView's frame
    /// (`homeViewportHeight`, via `HomeViewportHeightKey` — the
    /// tab content area; the shell's top bar and page-select row
    /// already took their space); the height above the list is
    /// MEASURED from the real content (`homeAboveHeight`, via
    /// `HomeAboveHeightKey` — gmail banner + hero/card tiers +
    /// quiet rows + Past Weeks + the Recent header), never a
    /// hardcoded guess. ONE count drives BOTH the skeleton and
    /// the loaded rows, so they match exactly. A row is 44pt tall
    /// in a 10pt-spaced stack (54pt pitch); the list is 54*N - 10
    /// tall, and the content above/below it is 20 (top padding)
    /// + above + 16 (gap) + 20 (bottom padding) = above + 56 —
    /// so N = floor((viewport - above - 46) / 54), at least 3.
    /// Until the first measurement lands, the count is the floor
    /// (3) — never a guess above it (Dec 3, 2026 — H-H6: the old
    /// 6-row iPhone fallback / 520pt iPad estimate shrank to 3
    /// loaded rows after first paint, so the page visibly jumped).
    /// The count only grows from the floor once measured, and the
    /// skeleton and the loaded rows share the one count, so they
    /// never disagree. The count recomputes on rotation and
    /// whenever the above content changes height (e.g. the gmail
    /// banner appearing) — and rotating only re-slices the
    /// already-loaded rows, no refetch. (The old fixed 6 on
    /// iPhone left empty space on tall phones and overflowed on
    /// short ones; the old iPad `above: 520` was a guess at the
    /// above height.)
    private var fittedRowCount: Int {
        guard homeViewportHeight > 0, homeAboveHeight > 0 else {
            return 3
        }
        return max(3, Int((homeViewportHeight - homeAboveHeight - 46) / 54))
    }

    /// The measured height of the Home viewport (the ScrollView's
    /// frame) and of everything above the Recent list (see
    /// fittedRowCount). 0 until the first layout pass reports
    /// them.
    @State private var homeViewportHeight: CGFloat = 0
    @State private var homeAboveHeight: CGFloat = 0

    public init(appState: AppViewModel, householdId: UUID) {
        self.appState = appState
        self.viewModel = appState.homeViewModel ?? HomeViewModel(
            client: appState.activeClient, appState: appState, householdId: householdId)
    }

    public var body: some View {
        // Build 74 (tour): the ScrollViewReader lets the tour
        // scroll its current target into view on step change
        // (see scrollTourAnchorIntoView).
        ScrollViewReader { proxy in
            ScrollView {
            // Build 46 (owner, Nov 18, 2026 — the simpler-Home
            // mockup IS the new Home): the default layout is the
            // mockup — a Spending hero, Tzedaka as the clear second
            // card, Savings and Overspent (Past) as quiet rows.
            // Build 64 (F-40 follow-up): Simple IS the Home — the
            // stored `homeLayout` is ignored, so nobody is stuck
            // on Classic now that the Settings switch is gone.
            // `classicContent` below is retired (kept in the file
            // as the backup; restore from git if the owner ever
            // wants it back). Recent Transactions is shared by
            // both layouts.
            // Owner, Nov 25, 2026 — Home felt "a little too
            // tight": the section gap is 16pt (was 12) and the
            // outer vertical padding is 20pt (was 16), so the
            // page breathes a little more. Horizontal stays
            // 16pt. Not 24pt — the owner said 24pt read as
            // "extra white space" (Nov 16, 2026, build 40).
            VStack(alignment: .leading, spacing: 16) {
                // Home fit (owner, Nov 26, 2026 — Home is NOT
                // scrollable): the above content is one measured
                // block (see aboveContent) and the rows are the
                // fitted list (see fittedRowCount). The 16pt gap
                // between them is the header-to-first-row gap
                // (was 6pt header bottom padding + 10pt section
                // spacing = 16pt).
                aboveContent
                    .background(aboveHeightProbe)
                recentRows(count: fittedRowCount)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 20)
            .onPreferenceChange(HomeAboveHeightKey.self) { height in
                if height > 0 && height != homeAboveHeight {
                    homeAboveHeight = height
                }
            }
        }
        // Build 74 (tour): scroll the current step's target into
        // view on step change — the rate editor and the fund
        // cards can sit below the fold, where the cutout would
        // point at nothing visible. Settle-aware (Nov 27, 2026 —
        // highlight fix, second attempt): the scroll re-fires
        // once the layout above the anchor has settled, so async
        // rows landing after the step change don't push the
        // anchor back out of view.
        .onChange(of: appState.tour.stepIndex) { _, _ in
            scrollTourAnchorIntoViewAfterSettle(proxy, tour: appState.tour, tab: .home)
        }
        .background(DesignTokens.background)
        // Home fit (owner, Nov 26, 2026): measure the viewport
        // (the ScrollView's frame — the tab content area) so the
        // row count is fitted to the real layout (see
        // fittedRowCount).
        .background(viewportHeightProbe)
        .onPreferenceChange(HomeViewportHeightKey.self) { height in
            if height > 0 && height != homeViewportHeight {
                homeViewportHeight = height
            }
        }
        // Build 36 (owner, Nov 16, 2026 — iPad): the tab reads as a
        // centered 900pt column on the regular size class (see
        // mainContentWidth), never stretched edge-to-edge.
        .mainContentWidth(horizontalSizeClass: horizontalSizeClass)
        .task {
            await viewModel.refreshIfNeeded()
            // Plaid refresh on open (build 50, owner Nov 20, 2026):
            // opening the app also pulls fresh bank transactions,
            // throttled to once per 15 minutes (see
            // syncBankOnOpenIfDue) — the hourly cron is only the
            // backstop now.
            await viewModel.syncBankOnOpenIfDue()
        }
        .refreshable { await viewModel.refresh() }
        }
        // Settings dismiss (audit H-P1-5): the Settings cover sits
        // over this tab and never re-ran the load, so a just-set
        // allowance still showed the old state. Refresh when the
        // cover closes; opening it changes nothing.
        .onChange(of: appState.showSettings) { _, isShowing in
            // Speed (Dec 15, 2026): stale-gated like tab
            // return — a quick open/close that changed
            // nothing skips the ~30-fetch reload; a real
            // Settings edit takes longer than the gate.
            if !isShowing { Task { await viewModel.refreshIfStale(maxAge: 15) } }
        }
        // The walkthrough trigger (build 48, owner Nov 19, 2026):
        // first entry to Home after the household is set — the week
        // has loaded, the tour has never been seen for this user +
        // household, and it is not already running. A short delay
        // lets the user see Home first. Skipping or finishing marks
        // it seen, so it shows once; re-playable from Settings
        // ("Replay Tutorial"). The onAppear covers an already-loaded
        // week (returning to Home); the onChange covers the load
        // finishing while Home is showing.
        .onAppear { maybeStartTour() }
        .onChange(of: viewModel.week.isLoaded) { _, isLoaded in
            if isLoaded { maybeStartTour() }
        }
        // The tour's Weekly sheet (Nov 26, 2026 — the tour
        // walks THROUGH the sheet): `appState.tourSheet`
        // drives `showWeeklySheet`, but ONLY while the tour is
        // active — a manual card tap while the tour is off
        // never fights this. The step change is best-effort
        // (it fires when the view re-renders); the tourSheet
        // change is the one that always fires, because it is a
        // @Published on AppViewModel.
        .onChange(of: appState.tourSheet) { _, _ in syncWeeklySheetForTour() }
        .onChange(of: appState.tour.stepIndex) { _, _ in syncWeeklySheetForTour() }
        // Build 43 (owner, Nov 17, 2026 — item 17): full-screen
        // cover, not a detent sheet — popups are always full size.
        // Build 68 (item 9): on iPad this is a COMPACT FITTED
        // popup instead — a full-screen cover left ~60% empty
        // space at the bottom. iPhone keeps the full-screen
        // cover; see FittedSheetOnIPad above.
        .modifier(FittedSheetOnIPad(isPresented: $showWeeklySheet, isIPad: isIPad, onDismiss: {
            // Owner, Nov 26, 2026: the sheet is fully gone now —
            // only then switch tabs. A plain dismiss leaves the
            // pending flag nil, so nothing navigates.
            if case .week(let weekStart) = appState.pendingSheetShowTransactions {
                appState.pendingSheetShowTransactions = nil
                appState.showTransactionsForWeek(weekStart)
            }
        }, appState: appState) {
            if case .loaded(let result) = viewModel.week {
                WeeklySheet(week: result, baseAllowanceCents: viewModel.allowanceCents, purchasesThisWeek: viewModel.purchasesThisWeek, appState: appState, onChanged: { Task { await viewModel.refresh() } })
                    // iPad width (owner, Nov 12 2026): WeeklySheet
                    // fixes its width to 600pt in the regular size
                    // class, so the popup opens 600pt wide and
                    // centred; on iPhone (compact) the width stays
                    // full-screen.
            }
        })
        // Build 65 (owner, Nov 23, 2026 — item 5): the Tzedaka
        // sheet — the same presentation as the Weekly sheet above
        // (compact fitted popup on iPad, full-screen cover on
        // iPhone — build 68, item 9). It needs both a loaded
        // charity summary (its numbers) and a loaded week (the
        // week start its transactions button routes to); otherwise
        // the card tap shows the not-loaded alert instead (see
        // simpleFundCard).
        .modifier(FittedSheetOnIPad(isPresented: $showTzedakaSheet, isIPad: isIPad, onDismiss: {
            // Owner, Nov 26, 2026: the sheet is fully gone now —
            // only then switch tabs (see the Weekly sheet above).
            if case .tzedaka = appState.pendingSheetShowTransactions {
                appState.pendingSheetShowTransactions = nil
                appState.showTzedakaTransactions()
            }
        }, appState: appState) {
            if case .loaded(let summary) = viewModel.charity,
               case .loaded(let result) = viewModel.week {
                TzedakaSheet(summary: summary, appState: appState, onChanged: { Task { await viewModel.refresh() } })
            }
        })
        // Build 64 (F-18): Past Weeks presented from Home, same
        // full-screen cover as the Weekly sheet. Its own toast
        // overlay rides on the cover, so the week-tap toast
        // ("Showing transactions for the week of …") is visible.
        .fullScreenCover(isPresented: $showPastWeeks) {
            if let context = pastWeeksContext {
                PastWeeksView(context: context, toast: pastWeeksToast, filter: pastWeeksFilter, onBack: { showPastWeeks = false })
                    .toastOverlay(pastWeeksToast)
            }
        }
        // Video tutorial removed for now (owner, Dec 18, 2026 — needs updating): no cover, no auto-show.
        // Automatic money-move popup (owner, Dec 15, 2026): what
        // moved, the amount, from/to, the week, the rule settings
        // that control future occurrences, and Dismiss. Same
        // presentation as the Weekly sheet. A rule action
        // navigates only after the popup is fully gone.
        .modifier(ItemSheetOnIPad(item: $moneyMovePopupGroup, isIPad: isIPad, onDismiss: {
            if let action = pendingMoneyMoveAction, let group = pendingMoneyMoveGroup {
                pendingMoneyMoveAction = nil
                pendingMoneyMoveGroup = nil
                openMoneyMoveAction(action, group: group)
            }
        }) { group in
            MoneyMovePopup(
                group: group,
                fundNames: appState.fundNames,
                onAction: { action in
                    pendingMoneyMoveAction = action
                    pendingMoneyMoveGroup = group
                    moneyMovePopupGroup = nil
                },
                onDismissGroup: {
                    moneyMovePopupGroup = nil
                    Task { await viewModel.dismissMoneyMoveGroup(group) }
                },
                onClose: { moneyMovePopupGroup = nil })
        })
        // Unlinked-refund popup (owner, Dec 15, 2026): Link to
        // Purchase, Choose Where It Goes, or Later. Link jumps to
        // the refund on Transactions (Actions → Link Refund, the
        // searchable picker) only after the popup is fully gone.
        .modifier(ItemSheetOnIPad(item: $unlinkedRefundPopupRefund, isIPad: isIPad, onDismiss: {
            if let refundId = pendingRefundLinkJump {
                pendingRefundLinkJump = nil
                appState.jumpToTransaction(refundId)
            }
        }) { refund in
            UnlinkedRefundPopup(
                fundNames: appState.fundNames,
                refund: refund,
                totalCount: viewModel.unlinkedRefunds.count,
                activeEventFunds: viewModel.activeEventFunds,
                hasDebt: {
                    if case .loaded(let result) = viewModel.week { return result.carriedDebtCents > 0 }
                    return false
                }(),
                onLink: {
                    pendingRefundLinkJump = refund.id
                    unlinkedRefundPopupRefund = nil
                },
                onDecideDestination: { destination, fundId in
                    unlinkedRefundPopupRefund = nil
                    Task { await viewModel.decideUnlinkedRefundDestination(
                        refund: refund, destination: destination, fundId: fundId) }
                },
                onLater: {
                    viewModel.snoozeUnlinkedRefund(refund)
                    unlinkedRefundPopupRefund = nil
                },
                onClose: { unlinkedRefundPopupRefund = nil })
        })
        .alert(notLoadedAlertTitle, isPresented: $showNotLoadedAlert) {
            Button("Close", role: .cancel) {}
        } message: {
            Text("\(notLoadedAlertTitle == "Weekly Allowance" ? "Weekly numbers" : "\(notLoadedAlertTitle) balances") are not loaded yet. Try again in a moment.")
        }
    }

    // MARK: Home layouts (build 46)

    /// The previous Home layout (builds 40–45), preserved verbatim
    /// as the backup (owner, Nov 18, 2026 — "keep the current Home
    /// as a backup"): the Spending hero on top, Charity + Extra
    /// Fund half-width in one row below it. RETIRED in build 64
    /// (F-40 follow-up) — Simple is the Home and the stored layout
    /// value is ignored, so this is unreachable now; kept in the
    /// file as the backup (restore from git if the owner ever
    /// wants it back). The fund cards sit as ONE COMPACT UNIT (owner, Nov 16, 2026 — build 40: the white gap
    /// between the Spending hero and the Charity/Extra Fund row was
    /// "extra" and had to be removed). Build 41 (owner, Nov 16,
    /// 2026 — "much bigger and look like cards.. a small shadow
    /// below each card"): the cards are bigger and each carries its
    /// own shadow, so the gap grows to 12pt — just enough air for
    /// the shadow to read without the cards touching.
    private var classicContent: some View {
        Group {
            // Walkthrough anchors (build 54, owner Nov 21, 2026):
            // the Classic layout had NO anchors for steps 1–2 —
            // the tour pointed at nothing (tooltip at the bottom,
            // no cutout, no arrow). Mirrors the Simple layout
            // (simpleContent), where the hero carries
            // .spendingHero and the Tzedaka card carries
            // .charityCard. Only one layout is in the hierarchy
            // at a time, so the two anchor sites never conflict.
            heroCard()
                .tourAnchor(.spendingHero, tour: appState.tour)
            // Charity + Extra Fund share one row, half-width each
            // (owner, Nov 14, 2026 — supersedes the Nov 12 bigger
            // full-width stacked cards). Each card is ONE unified
            // card (owner, Nov 16, 2026 — build 40): the expanded
            // detail lives INSIDE its own card's white body, under
            // that card only — never a separate block below the row
            // (build 39 put the values under the NEIGHBOURING
            // card). One card open at a time (accordion rule
            // unchanged).
            HStack(alignment: .top, spacing: 14) {
                charityCard
                    .tourAnchor(.charityCard, tour: appState.tour)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Build 47: Savings leaves the classic Home too
                // when hidden — the Tzedaka card then takes the
                // full row width.
                if !isHiddenFromHome(.fund) {
                    fundCard
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// The mockup's fund order on Home (build 46 — owner, Nov 18,
    /// 2026): Spending, Tzedaka, Savings, Overspent (Past). The
    /// layout order is FIXED in this order — the Funds page's
    /// reorderable `fundOrder` does not move Home — and prominence
    /// controls only the TREATMENT (hero / card / quiet row), never
    /// the order: heroes first, then cards, then the quiet card,
    /// each tier in this order.
    private var mockupOrder: [FundSectionID] { [.spending, .charity, .fund, .debt] }

    /// How a fund shows on the simpler Home: its stored
    /// prominence, or the mockup default (Spending hero, Tzedaka
    /// card, Savings and Overspent quiet).
    private func prominence(of section: FundSectionID) -> FundProminence {
        section.prominence(customProminence: appState.fundProminence)
    }

    /// Whether a fund is hidden from Home (build 47 — owner, Nov
    /// 19, 2026). Only Savings and Overspent (Past) can be hidden;
    /// Spending and Tzedaka are built in and always read false.
    private func isHiddenFromHome(_ section: FundSectionID) -> Bool {
        section.isHidden(customHidden: appState.fundHidden)
    }

    /// Start the first-run walkthrough if it is due (build 48):
    /// the week has loaded, the tour has never been seen for this
    /// household on this device (build 50: the STABLE
    /// per-household flag — the old key folded in the session
    /// user UUID and was read back under a different key, so the
    /// tour showed on every open), it is not already running, and
    /// the user is on the Home tab with a household set. A short
    /// delay lets the user see Home first; the guards re-run after
    /// the delay, so navigating away in that window cancels the
    /// start. Build 54: the "Show on first open" toggle (default
    /// ON — reversed Nov 26, 2026; build 73 had turned it OFF
    /// Nov 24, 2026) gates the auto-start — when OFF the tour
    /// never auto-shows, but replay still works.
    private func maybeStartTour() {
        let tour = appState.tour
        guard appState.tourAutoShow else { return }
        guard viewModel.week.isLoaded else { return }
        guard !tour.isActive, !appState.tourSeen, !appState.isDemoMode else { return }
        guard appState.selectedTab == .home, appState.householdId != nil else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard appState.tourAutoShow else { return }
            guard viewModel.week.isLoaded else { return }
            guard !tour.isActive, !appState.tourSeen else { return }
            guard appState.selectedTab == .home else { return }
            // Dec 17, 2026 (owner): the first-run walkthrough
            // also runs in the seeded demo household, so no step
            // is missing its element on a brand-new account.
            appState.startWalkthroughInDemo()
        }
    }

    /// Open/close the Weekly sheet for the tour (Nov 26, 2026):
    /// open exactly on the Weekly-sheet steps, closed on every
    /// other step — but only while the tour is active. A manual
    /// card tap or swipe while the tour is off never reaches
    /// here, so the user's own sheet use is untouched. If the
    /// user swiped the sheet away mid-tour, the next step
    /// change re-opens it when the step still belongs to the
    /// sheet (the cleared-frame fallback covers the step the
    /// swipe landed on).
    private func syncWeeklySheetForTour() {
        guard appState.tour.isActive || appState.tourSheet == nil else { return }
        // Owner final order (Dec 17, 2026): the Calculator
        // steps live in the Home section, opened from the
        // Weekly sheet's Calculator row. The Calculator swaps
        // into this same presentation (never a nested cover),
        // so Back swaps back to Weekly Allowance and Next
        // past the Calculator closes the presentation.
        showWeeklySheet = (appState.tourSheet == .weekly || appState.tourSheet == .calculator)
    }

    /// The simpler Home (build 46 — owner, Nov 18, 2026: the
    /// simpler-home-mockup layout IS the new Home): the hero fund
    /// (Spending by default) on top, then the card funds (Tzedaka
    /// by default), then ONE quiet card holding every quiet fund
    /// (Savings and Overspent (Past) by default). 14pt between the
    /// cards, like the mockup. Each fund's treatment is its stored
    /// prominence — the owner sets it from the fund's edit sheet on
    /// the Funds page — so any fund can be the hero, a card, or a
    /// quiet row. Build 47: a hidden fund leaves Home entirely
    /// (hero, card and quiet tiers all filter it out); hiding
    /// both quiet funds removes the quiet card itself.
    /// Build 65 (owner, Nov 23, 2026 — item 2): on iPad the hero
    /// and card tiers sit SIDE BY SIDE in two equal columns
    /// instead of each stretching the full 900pt column with
    /// iPhone-sized content and huge empty areas — Spending left,
    /// Tzedaka right, by default. iPhone keeps the stacked
    /// full-width layout. The two-column form applies only when
    /// both tiers are non-empty; otherwise the stacked layout
    /// stays (a lone tier keeps the full width).
    /// Build 67 (owner, Nov 23, 2026 — the cards still were not
    /// the same size): the two columns are FORCED to the same
    /// height — each column reports its height, the taller wins,
    /// and both columns render at least that tall, with each card
    /// stretching to fill its column — in BOTH the loaded state
    /// and the skeleton loading state, so the two cards are
    /// pixel-identical however much content each holds. Build 66
    /// only scaled the hero down; scaling cannot equalise two
    /// columns whose content differs (Spending has the extra
    /// "spent so far" line and the refresh row), so the height
    /// itself is equalised here instead. Build 68 (item 4): the
    /// frame stretch alone did NOT stretch the white card — the
    /// card's background stopped at its content, so the ERROR
    /// state (ErrorBox + Try Again, far shorter than a loaded
    /// body) still read as a shorter card. The hero and fund
    /// cards now carry a zero-height stretch Spacer, so the
    /// white card itself fills the equal height in loaded,
    /// loading AND error states.
    private var simpleContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if useIPadTwoColumn {
                HStack(alignment: .top, spacing: 14) {
                    heroTier
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(twoColumnHeightProbe)
                        .frame(minHeight: twoColumnHeight, alignment: .top)
                    cardTier
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(twoColumnHeightProbe)
                        .frame(minHeight: twoColumnHeight, alignment: .top)
                }
                .onPreferenceChange(TwoColumnHeightKey.self) { height in
                    if height > 0 && height != twoColumnHeight {
                        twoColumnHeight = height
                    }
                }
            } else {
                heroTier
                cardTier
            }
            quietCard
        }
    }

    /// The height probe for the two-column row (build 67): each
    /// column reports its own height; the key's reduce takes the
    /// max, so `twoColumnHeight` is the taller column.
    private var twoColumnHeightProbe: some View {
        GeometryReader { proxy in
            Color.clear.preference(key: TwoColumnHeightKey.self, value: proxy.size.height)
        }
    }

    /// The hero-tier funds, in mockup order (Spending by default).
    private var heroSections: [FundSectionID] {
        mockupOrder.filter { prominence(of: $0) == .hero && !isHiddenFromHome($0) }
    }

    /// The card-tier funds, in mockup order (Tzedaka by default).
    private var cardSections: [FundSectionID] {
        mockupOrder.filter { prominence(of: $0) == .card && !isHiddenFromHome($0) }
    }

    /// True only on iPad when both the hero and card tiers have a
    /// fund to show — the two-column condition (build 65, item 2).
    private var useIPadTwoColumn: Bool {
        isIPad && !heroSections.isEmpty && !cardSections.isEmpty
    }

    private var heroTier: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(heroSections, id: \.self) { section in
                if section == .spending {
                    heroCard(simple: true)
                        // Build 67: in the two-column row the card
                        // stretches to fill the column height, so
                        // both cards end up the same size.
                        .frame(maxHeight: useIPadTwoColumn ? .infinity : nil, alignment: .top)
                        // Build 74 (tour): the anchor sits AFTER
                        // the stretch frame, so it reports the
                        // stretched card's real height — attached
                        // inside the frame it reported the
                        // unstretched content height and the
                        // cutout came up short on iPad.
                        .tourAnchor(.spendingHero, tour: appState.tour)
                        .id(TourAnchor.spendingHero)
                } else {
                    simpleFundCard(section: section, hero: true)
                        .frame(maxHeight: useIPadTwoColumn ? .infinity : nil, alignment: .top)
                        // Build 74 (tour): same post-stretch anchor
                        // as the Spending hero above.
                        .tourAnchor(
                            section == .charity ? .charityCard
                                : (section == .spending ? .spendingHero : nil),
                            tour: appState.tour
                        )
                        .id(section == .charity ? TourAnchor.charityCard : (section == .spending ? TourAnchor.spendingHero : nil))
                }
            }
        }
    }

    private var cardTier: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(cardSections, id: \.self) { section in
                simpleFundCard(section: section, hero: false)
                    // Build 67: in the two-column row the card
                    // stretches to fill the column height, so both
                    // cards end up the same size.
                    .frame(maxHeight: useIPadTwoColumn ? .infinity : nil, alignment: .top)
                    // Build 74 (tour): the anchor sits AFTER the
                    // stretch frame (it used to live inside
                    // simpleFundCard, where it reported the
                    // unstretched content height and the cutout
                    // came up short on iPad).
                    .tourAnchor(
                        section == .charity ? .charityCard
                            : (section == .spending ? .spendingHero : nil),
                        tour: appState.tour
                    )
                    .id(section == .charity ? TourAnchor.charityCard : (section == .spending ? TourAnchor.spendingHero : nil))
            }
        }
    }

/// Build 71 (owner, Nov 24, 2026 — the two Home cards must look
/// the SAME): the ONE shared loaded body for the Spending hero and
/// the Tzedaka card — label above the amount, amount + donut row,
/// a fixed TWO-line bottom block, then the Spending-only extra
/// states below the chevron. Both cards render this one view, so
/// their elements sit at the same positions by construction and
/// cannot drift apart again. The amount size and the donut size
/// are the SAME for both cards (the hero's sizes) — the different
/// sizes were part of why the sublines landed on different
/// baselines. The fund's own colour and amount weight stay (deep
/// blue + bold for Spending, primary blue + semibold for
/// Tzedaka), so the cards keep their identity; only the layout
/// is shared.
///
/// Dec 1, 2026 (owner: the two cards looked different — Spending
/// had two bottom lines, Tzedaka one, so the chevron sat at a
/// different height on each): the bottom block is a fixed-height
/// TWO-line slot, identical on both cards — line 1 gold ("$X
/// spent so far" / "$X given so far"), line 2 muted grey (the
/// debt-math line / "Set aside for you — 10% of income"). Both
/// lines ALWAYS render — an absent second line (no debt payment
/// this week) is a blank line, never a missing row — so the slot
/// is exactly two lines tall on both cards. The chevron sits at
/// the block's right, vertically centred on the slot, so it is
/// in the same exact place on both cards regardless of content.
/// `extra` is the Spending hero's non-math states (allowance
/// error, Set Your Weekly Allowance, empty-week hint), slotted
/// BELOW the chevron so they can never move it; Tzedaka passes
/// an empty view.
private struct HomeCardLoadedBody<Donut: View, BottomLine1: View, BottomLine2: View, Extra: View>: View {
    let label: String
    let amountText: String
    let amountColor: Color
    let amountWeight: Font.Weight
    let amountSize: CGFloat
    let amountAccessibilityIdentifier: String
    let amountAccessibilityLabel: String
    let donut: Donut
    let bottomLine1: BottomLine1
    let bottomLine2: BottomLine2
    let extra: Extra

    init(
        label: String,
        amountText: String,
        amountColor: Color,
        amountWeight: Font.Weight,
        amountSize: CGFloat,
        amountAccessibilityIdentifier: String,
        amountAccessibilityLabel: String,
        @ViewBuilder donut: () -> Donut,
        @ViewBuilder bottomLine1: () -> BottomLine1,
        @ViewBuilder bottomLine2: () -> BottomLine2,
        @ViewBuilder extra: () -> Extra
    ) {
        self.label = label
        self.amountText = amountText
        self.amountColor = amountColor
        self.amountWeight = amountWeight
        self.amountSize = amountSize
        self.amountAccessibilityIdentifier = amountAccessibilityIdentifier
        self.amountAccessibilityLabel = amountAccessibilityLabel
        self.donut = donut()
        self.bottomLine1 = bottomLine1()
        self.bottomLine2 = bottomLine2()
        self.extra = extra()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 14))
                .foregroundStyle(DesignTokens.muted)
            HStack(spacing: 16) {
                Text(amountText)
                    .font(.system(size: amountSize, weight: amountWeight))
                    .foregroundStyle(amountColor)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .accessibilityIdentifier(amountAccessibilityIdentifier)
                    .accessibilityLabel(amountAccessibilityLabel)
                Spacer()
                donut
            }
            // The bottom block: fixed two-line slot + chevron,
            // vertically centred on the slot — the same exact
            // position on both cards, whatever the lines say.
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    bottomLine1
                    bottomLine2
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(hex: "#9aa3af"))
            }
            extra
        }
    }
}

/// Build 71: the ONE shared loading skeleton for the Spending hero
/// and the Tzedaka card — built from the same structure as
/// `HomeCardLoadedBody` (label block, amount + donut row, the
/// fixed two-line bottom block with the chevron at its right,
/// vertically centred), so the two skeletons look identical and
/// each one mirrors its loaded card. Both cards pass the same
/// sizes, so the skeletons cannot drift apart either.
private struct HomeCardSkeletonBody: View {
    let amountSkeletonWidth: CGFloat
    let amountSkeletonHeight: CGFloat
    let donutSize: CGFloat
    /// False in the failed state (Dec 14, 2026): the same slots
    /// as loading/loaded, but still — a calm placeholder, not a
    /// shimmer that promises data is coming.
    var animated: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SkeletonTextBar(fraction: 0.46, height: 16, cornerRadius: 6, animated: animated)
            HStack(spacing: 16) {
                SkeletonBlock(width: amountSkeletonWidth, height: amountSkeletonHeight, cornerRadius: 6, animated: animated)
                Spacer()
                SkeletonBlock(width: donutSize, height: donutSize, cornerRadius: donutSize / 2, animated: animated)
            }
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    SkeletonTextBar(fraction: 0.78, height: 16, cornerRadius: 6, animated: animated)
                    SkeletonTextBar(fraction: 0.88, height: 16, cornerRadius: 6, animated: animated)
                }
                Spacer()
                SkeletonBlock(width: 13, height: 13, cornerRadius: 3, animated: animated)
            }
        }
    }
}

    // MARK: Hero — Weekly Budget

    // Hero — Weekly Budget. Bigger and more prominent than the
    // other cards (owner, Nov 11, 2026: it is the most important
    // number on the page). Build 64 (C-2 B2): the header is plain
    // white — the name in deep blue, a small deep-blue glyph, no
    // solid banner, no thin rule — and the WHITE body below (the
    // MAJORITY of the card) holds the big amount + the progress
    // circle side by side, with the spent line below. The sync
    // button stays at the trailing end of the header. The loading
    // state renders at the same full hero size (shimmer skeleton
    // blocks on WHITE, no tint, no spinner), so the layout never
    // jumps when the number arrives.
    private func heroCard(simple: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header strip (colored, short): ONE ROW — icon + name
            // + sync button. While loading or failed the strip is
            // white / muted grey, not blue.
            heroHeaderStrip(simple: simple)
            // White body (majority): big amount + progress circle
            // side by side, spent line below, then the debt math
            // line / allowance states.
            heroWhiteBody(simple: simple)
            // Build 68 (item 4 — equal height in ALL states): the
            // stretch spacer. The two-column row stretches this
            // card's FRAME to the taller column (minHeight +
            // maxHeight: .infinity in heroTier), but a VStack with
            // no flexible child sizes to its content — so the
            // white background stopped at the content and the
            // card READ short whenever its content was short
            // (the error state: ErrorBox + Try Again is far
            // shorter than the loaded body). The zero-height
            // spacer absorbs any extra height the frame offers,
            // so the white card itself stretches to the equal
            // height in loaded, loading AND error states. It
            // takes no space when no extra height is offered
            // (iPhone stacked layout), so nothing else moves.
            Spacer(minLength: 0)
        }
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        // Build 41 (owner, Nov 16, 2026): a small shadow below
        // the card — the shared fundCardShadow, so the hero lifts
        // exactly like the stat cards and the Funds page cards.
        .fundCardShadow()
        .contentShape(Rectangle())
        // Whole-card tap target (owner, Nov 15, 2026 app-wide
        // pass): the card opens the Weekly sheet, not just the
        // header. The sync button still wins: a Button inside
        // beats the parent tap gesture, and the "Set Your Weekly
        // Allowance" / "Try Again" buttons in the body win too.
        // Loading or failed weeks open nothing — the sheet needs a
        // loaded week.
        .onTapGesture {
            if case .loaded = viewModel.week {
                showWeeklySheet = true
            }
        }
        .accessibilityIdentifier("home.weeklyBudget")
    }

    /// White body of the hero (the majority of the card): the big
    /// amount + the progress circle side by side, the spent line
    /// below, then the debt math line / allowance states when
    /// present. While loading the amount + circle + spent-line
    /// skeletons sit here (same sizes as the loaded content, so
    /// the body holds its size); while failed the error box + Try
    /// Again sit here. Build 41 (owner, Nov 16, 2026 — "much
    /// bigger"): the body breathes more — 20pt sides, 16pt top,
    /// 18pt bottom, 16pt between rows. Build 42 (owner, Nov 17,
    /// 2026 — "the white body should be double the header"): the
    /// body dominates — roughly 1/3 header, 2/3 white body — so
    /// the top/bottom padding steps up to 36pt and the rows sit
    /// 18pt apart. The header is untouched; the card gets taller.
    /// Build 46 (owner, Nov 18, 2026): the amount lives here now
    /// (it was inline in the header strip in builds 40–45), at
    /// the biggest size the card allows, with the progress circle
    /// alongside it — the horizontal progress bar is gone.
    private func heroWhiteBody(simple: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            switch viewModel.week {
            case .loading:
                // Build 46 (owner, Nov 18, 2026): the skeletons
                // match the loaded body — a big amount-sized block
                // + a circle + the spent line — so the body holds
                // its size while loading. Build 70: the "Available"
                // label block sits above the amount skeleton (the
                // loaded body has the label now), so the loading
                // card holds the same height as the loaded one.
                // Build 71: the simple hero renders the ONE shared
                // skeleton (HomeCardSkeletonBody) — the same view
                // the Tzedaka card renders — so the two skeletons
                // look identical. The retired classic hero keeps
                // its own blocks below.
                if simple {
                    HomeCardSkeletonBody(amountSkeletonWidth: heroAmountSkeletonWidth, amountSkeletonHeight: heroAmountSkeletonHeight, donutSize: heroDonutSize)
                } else {
                    HStack(spacing: 16) {
                        SkeletonBlock(width: heroAmountSkeletonWidth, height: heroAmountSkeletonHeight, cornerRadius: 6)
                        Spacer()
                        SkeletonBlock(width: heroDonutSize, height: heroDonutSize, cornerRadius: heroDonutSize / 2)
                    }
                    SkeletonTextBar(fraction: 0.78, height: 16, cornerRadius: 6)
                }
            case .failed:
                // Dec 14, 2026 (owner — the failed Tzedaka card's
                // contents collapsed to the top, asymmetrical to
                // Spending): the failed body occupies the SAME
                // slots as loaded/loading — label, figure + ring,
                // two bottom lines, chevron — as a still
                // placeholder. The failure itself is the one
                // banner at the top of Home, not a red box here.
                HomeCardSkeletonBody(amountSkeletonWidth: heroAmountSkeletonWidth, amountSkeletonHeight: heroAmountSkeletonHeight, donutSize: heroDonutSize, animated: false)
            case .loaded(let result):
                if simple {
                    // Build 71: the simple hero's extra lines
                    // (debt math, allowance states) ride INSIDE
                    // the shared card body now — heroBodyAmountDonut
                    // passes them as the `extra` slot — so the
                    // chevron stays the last row, as on Tzedaka.
                    heroBodyAmountDonut(result, simple: true)
                } else {
                    heroBodyAmountDonut(result, simple: false)
                    heroLoadedContent(result)
                }
            }
        }
        .padding(.horizontal, 20)
        // Build 66 (owner, Nov 23, 2026 — iPad two-column): the
        // full-width 36pt top/bottom padding makes the half-width
        // Spending card tall and empty next to the Tzedaka card —
        // 20pt in two columns keeps the two cards balanced.
        // Build 69 (owner, Nov 24, 2026 — the Spending card on
        // iPhone is too tall, lots of empty space): the 36pt
        // padding is too much on iPhone too — 20pt, matching the
        // two-column value and the Tzedaka card's compact body
        // (18/20pt), so the card fits its content. Full-width
        // iPad keeps 36pt.
        .padding(.top, useIPadTwoColumn ? 20 : (isIPad ? 36 : 20))
        .padding(.bottom, useIPadTwoColumn ? 20 : (isIPad ? 36 : 20))
    }

    // Build 64 (C-2 B2): the solid deep-blue banner is gone, so
    // the heroBannerColor / heroBannerTextColor helpers are deleted
    // with it — the header is plain white, the name in deep blue.
    // (The helpers used to live here; see git history.)

    /// The hero amount + donut sizes (build 64, C-1 — QUIETER:
    /// the owner picked the maturity option over "numbers as big
    /// as they can be"): the amount is 36pt bold on iPhone
    /// (56-64pt on iPad — 60pt here), down from 52pt heavy /
    /// 96pt, and the loading skeleton height matches the amount's
    /// line height, so the body holds its size while loading.
    /// Build 66 (owner, Nov 23, 2026 — iPad two-column): in the
    /// half-width two-column layout the full-width iPad sizes
    /// make the Spending card tall and empty next to the Tzedaka
    /// card, and the 320pt amount skeleton overflows the column
    /// (it forced the whole Home wider than the screen while
    /// loading — labels clipped on both edges). In two columns
    /// the hero scales down — 48pt amount, 96pt donut, 56pt
    /// skeleton height — so the two cards balance, and the
    /// loading skeleton (160pt amount + 96pt donut) fits the
    /// narrowest iPad column with room to spare. iPhone and the
    /// full-width iPad hero are untouched.
    private var heroAmountSize: CGFloat { useIPadTwoColumn ? 48 : (isIPad ? 60 : 36) }
    private var heroAmountSkeletonHeight: CGFloat { useIPadTwoColumn ? 56 : (isIPad ? 72 : 44) }
    private var heroDonutSize: CGFloat { useIPadTwoColumn ? 96 : (isIPad ? 120 : 88) }
    /// The loading amount-skeleton width (build 66): 160pt in the
    /// two-column layout — 160 + 16 + 96 (donut) = 272pt, inside
    /// the narrowest iPad column's ~309pt body width — so the
    /// skeleton can never force the page wider than the screen.
    private var heroAmountSkeletonWidth: CGFloat { useIPadTwoColumn ? 160 : (isIPad ? 320 : 200) }

    // Hero header — icon + title in ONE row (build 71: NO trailing
    // control any more — the sync button moved to the shell top
    // bar, so this header is the same height as the Tzedaka
    // card's header and the two cards' elements line up).
    // Build 64 (C-2 B2 — "Coloured name, no line"): the solid
    // deep-blue banner is GONE — the header is plain white, the
    // name "Spending" is written in its own deep blue #1d4ed8 at
    // 17pt semibold, and the icon is a small 20pt deep-blue glyph
    // directly on white (P-6 — the white-circle disc is gone).
    // "Available" is the amount's label in the body (build 70),
    // not the header. While failed the name keeps its
    // colour (the name is local); the failed signal is the error
    // box in the body below.
    private func heroHeaderStrip(simple: Bool = false) -> some View {
        HStack(spacing: 8) {
            // The icon + name are LOCAL — they render in every
            // state (loading, loaded, failed), never as skeletons.
            // Only the number in the body below waits on the data.
            // Owner, Nov 29, 2026: the Spending card wears the
            // STAGE S mark (the AppLogo asset, as-is — the
            // transparent logo.png) at card-icon size, not the
            // dollarsign glyph, which read as ugly and immature.
            // A stored custom icon wins and keeps its glyph.
            if FundSectionID.spending.usesDefaultIcon(customIcons: appState.fundIcons) {
                Image("AppLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
            } else {
                Image(systemName: FundSectionID.spending.resolvedIconName(customIcons: appState.fundIcons))
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(StatCardTheme.spending.number)
                    .frame(width: 22, height: 22)
            }
            Text(FundSectionID.spending.displayName(customNames: appState.fundNames))
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(StatCardTheme.spending.number)
                .lineLimit(1)
            Spacer()
            // Build 71: NO trailing control here any more. The
            // sync button lived in this header (build 48) and its
            // 44pt frame made the Spending header taller than the
            // Tzedaka header — the main reason the two cards
            // looked different. The button now lives in the shell
            // top bar (AppShellView, Home tab only); the header
            // here is icon + name only, like the Tzedaka card's.
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }


    /// The hero content in the WHITE body below the amount + donut
    /// (debt math, allowance states): the amount lives in the white
    /// body now (build 46, owner Nov 18, 2026 — it was inline in
    /// the header strip in builds 40–45), and the progress bar is
    /// gone — the circle beside the amount carries the progress —
    /// so this starts at the debt math line. The date is gone from
    /// the card entirely, and the Weekly Allowance + Purchases
    /// stats moved into the Weekly sheet (owner, Nov 14, 2026).
    @ViewBuilder
    private func heroLoadedContent(_ result: WeekResult, includeDebtMath: Bool = true) -> some View {
        // Carried Debt fund (build 29): the week explains itself —
        // "Base $400.00 − Debt $100.00 = $300.00" — so the user
        // always sees WHY the week starts where it does (closes the
        // R6 P1-1 Home-side gap: Home used to show $0 with no
        // reason). Nil on the old server or when nothing was paid
        // this week, so the line appears exactly when it changes
        // the number. Dec 1, 2026: the simple hero renders this
        // line as the bottom block's line 2 instead (same string,
        // same logic), so it passes includeDebtMath: false — the
        // retired classic hero keeps it inline here.
        if includeDebtMath, let mathLine = result.debtMathLine(baseAllowanceCents: viewModel.allowanceCents) {
            Text(mathLine)
                .font(.system(size: 14))
                .foregroundStyle(DesignTokens.muted)
        }

        // Allowance-read failure (audit H-P1-4): the hero numbers
        // above already come from compute-week, so this is an error
        // line + retry, not a blank. The "Set Your Weekly Allowance"
        // button below stays gated on an explicit never-set, so a
        // mere read failure never hides it.
        // Dec 14, 2026: an allowance-read failure no longer puts
        // a red box inside this card — the numbers above are
        // compute-week's (or last-known), and the one Home banner
        // carries the failure with its Try Again.

        // Set Your Weekly Allowance: admin only, never-set state.
        // Lands on the Funds page's Spending fund (build 30 — the
        // Budget card moved out of Settings; owner decision #27,
        // re-pointed).
        if viewModel.isAdmin, viewModel.allowanceSet == false {
            Button("Set Your Weekly Allowance") {
                appState.openSpendingFund()
            }
            .buttonStyle(PrimaryButtonStyle())
        }

        // Empty hint: only once a load has actually returned empty,
        // never while loading or on failure. Build 68 (shared
        // standard): the short line stays, the guidance ("Add one
        // by hand, or connect a bank account…") lives behind a
        // brand-blue info icon — the full sentence cluttered the
        // hero card. Tapping the icon reveals it; tapping again
        // hides it. The icon button wins over the card's tap
        // gesture, so it never opens the Weekly sheet by accident.
        if viewModel.allowanceSet == true,
           (viewModel.purchasesThisWeek ?? 1) == 0, result.chargesCents == 0 {
            // Owner, Dec 6, 2026 — the ⓘ was off-center and in the
            // wrong place: with alignment .top, the button's 44pt
            // hit-area frame top-aligned with the 14pt text, so the
            // 16pt icon (centred in the 44pt frame) sat ~14pt below
            // the text line, floating in the empty space under it.
            // Centered, the icon sits on the text line. Owner,
            // Dec 14, 2026: the ⓘ goes before the words, like
            // every label + ⓘ pairing (InfoFirstLabel) — the 44pt
            // tap target stays in its overlay.
            InfoFirstLabel(spacing: 4,
                           action: { showEmptyWeekHint.toggle() },
                           accessibilityLabel: showEmptyWeekHint ? "Hide explanation" : "Why is the full allowance still available?") {
                Text("No transactions this week yet.")
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
            }
            if showEmptyWeekHint {
                Text("The full allowance is still available. Add one by hand, or connect a bank account in Settings.")
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
            }
        }
    }

    /// Big amount + progress circle, in the hero's WHITE body
    /// (build 46, owner Nov 18, 2026). Build 71: the simple hero
    /// renders the shared HomeCardLoadedBody — the chevron is a
    /// row below the spent line now, as on the Tzedaka card (the
    /// retired classic hero keeps its inline chevron). The amount
    /// moved DOWN out
    /// of the header strip into the body (build 64, C-1: 36pt bold
    /// on iPhone / 60pt iPad — see heroAmountSize), with the
    /// widget's progress CIRCLE alongside it — the horizontal
    /// progress bar is gone. The spent line sits below
    /// the pair, with the chevron at its right end (the hint that
    /// the card opens the Weekly sheet). Same math as the old bar:
    /// charges / capacity, capped at 100%; over budget the ring is
    /// full and red, and the amount reads in the over-budget red
    /// (it sits on WHITE now, so the red reads — unlike on the old
    /// blue header, where it did not). While no allowance is set
    /// the spent line reads "Not set" — a genuinely unset value,
    /// never a bare dash (owner loading/empty language, Nov 12,
    /// 2026). A failed allowance read (nil) still shows
    /// compute-week's numbers — only an explicit never-set hides
    /// them (audit H-P1-4).
    @ViewBuilder
    private func heroBodyAmountDonut(_ result: WeekResult, simple: Bool = false) -> some View {
        let overBudget = result.availableCents < 0
        // Owner, Dec 15, 2026: percent left is of the ORIGINAL
        // allowance (effective base; a temp override is that
        // week's allowance), not the pool after set-aside.
        let allowanceBaseCents = result.effectiveBaseCents(baseAllowanceCents: viewModel.allowanceCents)
        let fraction = SpendingProgress.remainingFraction(availableCents: result.availableCents, allowanceBaseCents: allowanceBaseCents)
        if simple {
            // Build 71: the simple hero renders the ONE shared
            // Home card body (HomeCardLoadedBody) — the same view
            // the Tzedaka card renders — so the two cards'
            // elements sit at the same positions. The "Available"
            // label (build 70) stays above the amount, mirroring
            // the Tzedaka card's label. On iPhone the
            // label + amount must not crowd or wrap — the label is
            // short and the amount already scales
            // (minimumScaleFactor 0.5).
            HomeCardLoadedBody(
                label: "Available",
                amountText: MoneyFormat.amountText(cents: result.availableCents, isMoneyIn: false),
                // Build 64 (C-1 + C-2 B2): 36pt bold (was 52pt
                // heavy), in the Spending name colour — deep blue
                // #1d4ed8. Over budget the amount is red — the
                // over-budget signal is never lost.
                amountColor: overBudget ? DesignTokens.heroOverBudget : StatCardTheme.spending.number,
                amountWeight: .bold,
                amountSize: heroAmountSize,
                amountAccessibilityIdentifier: "home.heroAmount",
                amountAccessibilityLabel: result.availableCents < 0
                    ? "\(FundSectionID.spending.displayName(customNames: appState.fundNames)), over allowance by \(MoneyFormat.string(cents: -result.availableCents)), show breakdown"
                    : "\(FundSectionID.spending.displayName(customNames: appState.fundNames)), \(MoneyFormat.string(cents: result.availableCents)) left this week, show breakdown",
                donut: {
                    spendingDonut(fraction: fraction, overBudget: overBudget, size: heroDonutSize, showLeftLabel: true, allowanceCents: allowanceBaseCents)
                },
                bottomLine1: {
                    // Dec 1, 2026: line 1 of the fixed two-line
                    // bottom block, in gold — the spent figure in
                    // semibold gold, "spent so far" in regular
                    // gold. While no allowance is set the line
                    // reads "Not set" (muted, as before) — a
                    // genuinely unset value, never a bare dash
                    // (owner loading/empty language, Nov 12, 2026).
                    if viewModel.allowanceSet != false {
                        // Owner, Dec 15, 2026: a refund covering
                        // the week's charges must not read as a
                        // bare "$0.00 spent so far" over real
                        // purchases — gross, refund, net on the
                        // one line, shrinking to fit (one-line
                        // rule, never wrapping or clipping).
                        if let breakdownLine = result.spentBreakdownLine {
                            Text(breakdownLine)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(DesignTokens.fundDeep)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        } else {
                            HStack(spacing: 0) {
                                Text(MoneyFormat.string(cents: result.chargesCents))
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(DesignTokens.fundDeep)
                                Text(" spent so far")
                                    .font(.system(size: 14))
                                    .foregroundStyle(DesignTokens.fundDeep)
                            }
                            .lineLimit(1)
                        }
                    } else {
                        Text("Not set")
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                    }
                },
                bottomLine2: {
                    // Line 2 of the bottom block, muted grey: the
                    // debt-math line ("Base $400.00 − Debt $50.00
                    // = $350.00") — the same string and logic as
                    // heroLoadedContent. Owner, Dec 6, 2026: when
                    // a weekly set-aside is set and there is no
                    // debt math, the line instead shows the
                    // set-aside math ("Base $400.00 − Set Aside
                    // $75.00 = $325.00") or just the starting
                    // allowance ("Base $400.00") — the card
                    // showed Available $325.00 with no $400
                    // anywhere, which read as confusing at first
                    // sight. No set-aside and no debt math means
                    // no math to explain, so the line is blank —
                    // the slot stays two lines tall either way.
                    // The set-aside line shrinks to fit rather
                    // than clipping (ONE-LINE HARD RULE); the debt
                    // line keeps its existing behaviour.
                    if result.unlinkedExcessCents > 0 {
                        // Owner, Dec 15, 2026: name the held
                        // remainder on the card — the part of an
                        // unlinked refund above this week's
                        // spending is not counted yet, and a
                        // silent $86.54 reads as lost money. The
                        // Weekly sheet carries the full rows.
                        Text("Refund held \(MoneyFormat.string(cents: result.unlinkedExcessCents)) — not counted yet")
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    } else if let mathLine = result.debtMathLine(baseAllowanceCents: viewModel.allowanceCents) {
                        Text(mathLine)
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                            .lineLimit(1)
                    } else if let setAsideLine = result.setAsideLine(baseAllowanceCents: viewModel.allowanceCents) {
                        Text(setAsideLine)
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    } else {
                        Text(" ")
                            .font(.system(size: 14))
                    }
                },
                extra: {
                    // The debt math already rides in the bottom
                    // block above, so it is excluded here — the
                    // remaining states (allowance error, Set Your
                    // Weekly Allowance, empty-week hint) render
                    // below the chevron and never move it.
                    heroLoadedContent(result, includeDebtMath: false)
                }
            )
        } else {
            // The retired classic hero (unchanged): the amount +
            // donut, then the spent line + % used + chevron. Same
            // math as the old bar: charges / capacity, capped at
            // 100%; over budget the ring is full and red, and the
            // amount reads in the over-budget red (it sits on
            // WHITE now, so the red reads — unlike on the old blue
            // header, where it did not).
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    Text(MoneyFormat.amountText(cents: result.availableCents, isMoneyIn: false))
                        .font(.system(size: heroAmountSize, weight: .bold))
                        .foregroundStyle(overBudget ? DesignTokens.heroOverBudget : StatCardTheme.spending.number)
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                        .accessibilityIdentifier("home.heroAmount")
                        .accessibilityLabel(
                            result.availableCents < 0
                                ? "\(FundSectionID.spending.displayName(customNames: appState.fundNames)), over allowance by \(MoneyFormat.string(cents: -result.availableCents)), show breakdown"
                                : "\(FundSectionID.spending.displayName(customNames: appState.fundNames)), \(MoneyFormat.string(cents: result.availableCents)) left this week, show breakdown"
                        )
                    Spacer()
                    spendingDonut(fraction: fraction, overBudget: overBudget, size: heroDonutSize, showLeftLabel: false)
                }
                // Spent line + % used + chevron. While no allowance is
                // set the line reads "Not set".
                HStack(spacing: 8) {
                    if viewModel.allowanceSet != false {
                        Text(result.spentBreakdownLine ?? "\(MoneyFormat.string(cents: result.chargesCents)) spent")
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text("·")
                        Text(leftPercentText(result: result))
                    } else {
                        Text("Not set")
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                }
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.ink)
            }
        }
    }

    /// Progress circle, like the widget's donut (build 46, owner
    /// Nov 18, 2026): the remaining slice in Spending deep blue
    /// #1d4ed8, over budget the ring is empty (negative % left) and the
    /// amount reads red, the spent slice pale light blue #dbeafe,
    /// the remaining percentage in the centre. Same colours as
    /// OnBudgetWidget.donut, so the card and the widget can never
    /// drift apart — audit (home, Dec 1, 2026): they HAD drifted,
    /// the card's spent slice was primary #2f6bff (the Tzedaka
    /// blue) while the widget's is deep #1d4ed8 (the Spending
    /// colour, matching the card's own amount and name). Deep here,
    /// like the widget. Build 64 (P-6): the ring is THIN now — 5pt
    /// on iPhone and iPad (was 12/14pt) — a hairline track, not a
    /// thick coloured band. In the simpler Home the centre also
    /// carries "left" under the percentage, like the mockup's ring
    /// (59% over "left").
    private func spendingDonut(fraction: Double, overBudget: Bool, size: CGFloat, showLeftLabel: Bool = false, allowanceCents: Int? = nil) -> some View {
        let lineWidth: CGFloat = 5
        let percent = Int((fraction * 100).rounded())
        return ZStack {
            Circle()
                .stroke(DesignTokens.paleBlue, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(1, max(0, fraction)))
                .stroke(
                    overBudget ? DesignTokens.heroOverBudget : DesignTokens.deep,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: fraction >= 1 ? .butt : .round)
                )
                .rotationEffect(.degrees(-90))
            if showLeftLabel {
                VStack(spacing: 0) {
                    Text("\(percent)%")
                        .font(.system(size: size * 0.22, weight: .bold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(overBudget ? DesignTokens.heroOverBudget : DesignTokens.ink)
                    Text("left")
                        .font(.system(size: size * 0.125))
                        .foregroundStyle(DesignTokens.muted)
                }
            } else {
                Text("\(percent)%")
                    .font(.system(size: size * 0.22, weight: .bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(overBudget ? DesignTokens.heroOverBudget : DesignTokens.ink)
            }
        }
        .frame(width: size, height: size)
        .accessibilityIdentifier("home.heroDonut")
        .accessibilityLabel(allowanceCents.map { "\(percent) percent of the \(MoneyFormat.string(cents: $0)) weekly allowance left" } ?? "\(percent) percent of the weekly allowance left")
    }

    private func leftPercentText(result: WeekResult) -> String {
        // Same original-allowance denominator as the ring (owner,
        // Dec 15, 2026); negative available reads a negative
        // percent, uncapped like the Tzedaka percent.
        let fraction = SpendingProgress.remainingFraction(
            availableCents: result.availableCents,
            allowanceBaseCents: result.effectiveBaseCents(baseAllowanceCents: viewModel.allowanceCents))
        return "\(Int((fraction * 100).rounded()))% left"
    }

    // MARK: Simpler Home — fund card + quiet rows

    // Build 64 (C-2 B2): simpleCharityBanner is DELETED — there
    // is no solid Tzedaka banner any more. The name is written in
    // primary blue #2f6bff on white (theme.number), like every
    // other fund's name in its own colour. (The helper used to
    // live here; see git history.)

    /// The loaded body data for a fund's simple card: the small
    /// label above the amount, the amount itself, and the sub-line
    /// below it (nil when the fund has no sub-line). Nil while the
    /// fund's numbers are still loading (the caller shows
    /// skeletons); a failed load is `simpleCardFailed`, not nil.
    /// `givenCents` is the Tzedaka given-to-date figure (cumulative
    /// since Nov 1, 2026, from the charity summary) — the Home
    /// card's line 1 ("$X given so far"); nil for every other fund.
    private func simpleCardData(for section: FundSectionID) -> (label: String, amountText: String, subText: String?, givenCents: Int?, isNegative: Bool)? {
        switch section {
        case .spending:
            guard case .loaded(let result) = viewModel.week else { return nil }
            return (
                // Build 70 (owner, Nov 24, 2026): the label is
                // "Available", matching the hero's label above the
                // amount (the old "Left to spend" is gone) — the
                // same word the Savings card already uses.
                label: "Available",
                amountText: MoneyFormat.amountText(cents: result.availableCents, isMoneyIn: false),
                subText: result.spentBreakdownLine.map { "\($0) · \(leftPercentText(result: result))" }
                    ?? "\(MoneyFormat.string(cents: result.chargesCents)) spent · \(leftPercentText(result: result))",
                givenCents: nil,
                isNegative: result.availableCents < 0
            )
        case .charity:
            guard case .loaded(let summary) = viewModel.charity else { return nil }
            let rate = summary.defaultRateBp / 100
            return (
                // Dec 1, 2026 (owner: the two Home cards must
                // share one layout): the label is "Available",
                // like the Spending card's — "Ready to give" is
                // gone, so the label line sits in the same place
                // on both cards.
                label: "Available",
                amountText: MoneyFormat.signedString(cents: summary.remainingCents),
                subText: rate > 0 ? "Set aside for you — \(rate)% of income" : "Set aside for you",
                givenCents: summary.givenCents,
                isNegative: summary.remainingCents < 0
            )
        case .fund:
            guard case .loaded(let summary) = viewModel.fund else { return nil }
            let pending = summary.pendingIncludingHeldCents + viewModel.pendingTopupsCents
            return (
                label: "Available",
                amountText: MoneyFormat.signedString(cents: summary.availableCents),
                subText: pending > 0 ? "\(MoneyFormat.string(cents: pending)) pending" : nil,
                givenCents: nil,
                isNegative: summary.availableCents < 0
            )
        case .debt:
            guard case .loaded(let result) = viewModel.week else { return nil }
            return (
                label: "Still Owed",
                amountText: MoneyFormat.signedString(cents: result.carriedDebtCents),
                subText: nil,
                givenCents: nil,
                isNegative: result.carriedDebtCents < 0
            )
        }
    }

    /// Whether a fund's simple card is in the FAILED state (the
    /// caller shows the ErrorBox + Try Again).
    private func simpleCardFailed(for section: FundSectionID) -> Bool {
        switch section {
        case .spending, .debt:
            if case .failed = viewModel.week { return true }
            return false
        case .charity:
            if case .failed = viewModel.charity { return true }
            return false
        case .fund:
            if case .failed = viewModel.fund { return true }
            return false
        }
    }

    /// A full-width fund card in the simpler Home (build 46 — the
    /// mockup): build 64 (C-2 B2) — NO solid header banner any
    /// more. The header is plain white: a small 20pt glyph in the
    /// fund's own colour + the fund NAME in that colour at 17pt
    /// semibold (Spending deep blue, Tzedaka primary blue, Savings
    /// muted grey, Overspent ink), and the WHITE body below holds
    /// the label, the big amount in the same colour, the sub-line,
    /// and a faint chevron at the bottom-right. `hero: true` is
    /// the same card with the hero-sized amount (a non-Spending
    /// fund set to hero — the ring stays Spending-only, so a hero
    /// card has no ring and no chevron). Tapping a card opens its
    /// fund on the Funds tab — EXCEPT Tzedaka (build 65, owner
    /// Nov 23, 2026 — item 5): tapping the Tzedaka card opens
    /// the Tzedaka sheet instead, like the Spending hero opens
    /// the Weekly sheet. A Tzedaka tap while charity is still
    /// loading (or failed) shows the not-loaded alert, like the
    /// retired stat cards did — the sheet needs loaded numbers.
    /// The header renders immediately —
    /// the name and icon are local — only the body waits on the
    /// numbers.
    private func simpleFundCard(section: FundSectionID, hero: Bool) -> some View {
        let theme = section.theme
        let name = section.displayName(customNames: appState.fundNames)
        // Build 71: the two Home cards (Spending + Tzedaka) share
        // the hero amount size — different sizes were part of why
        // their sublines landed on different baselines. Savings /
        // Overspent keep the compact card size.
        // Build 64 (C-1): fund amounts are 30pt semibold on
        // iPhone (32pt iPad), down from 42pt heavy / 64pt; a hero
        // card takes the hero size (36/60pt).
        let amountSize: CGFloat = (section == .spending || section == .charity || hero) ? heroAmountSize : (isIPad ? 32 : 30)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: section.resolvedIconName(customIcons: appState.fundIcons))
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(theme.number)
                    .frame(width: 22, height: 22)
                Text(name)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(theme.number)
                    // Build 50 (owner, Nov 20, 2026 — iPhone
                    // readability): the name wraps to a second line
                    // rather than shrinking — one uniform 17pt on
                    // every card, nothing cut off. The old 0.85
                    // minimumScaleFactor made long names render
                    // smaller than short ones.
                    .lineLimit(2)
                Spacer()
                // Build 48 (owner, Nov 19, 2026): the remove
                // control lives ON the card — an eye-off button in
                // the header, admin-only, only for the funds that
                // can leave Home (Savings, Overspent). Spending and
                // Tzedaka always stay, so they get no button. A
                // child Button wins over the card's tap gesture, so
                // tapping the eye hides while tapping the card still
                // opens the fund. The fund is put back from its
                // Funds card ("Show on Home").
                if section.canHideFromHome, viewModel.isAdmin {
                    Button {
                        Task {
                            if await viewModel.hideFundFromHome(section: section) {
                                appState.showToast("Hidden from Home. Find it on the Funds tab to put it back.", kind: .success)
                            } else {
                                appState.showToast("Could not hide \(name).", kind: .error)
                            }
                        }
                    } label: {
                        Image(systemName: "eye.slash")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.muted)
                            .hitArea44()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Hide \(name) from Home")
                    .accessibilityIdentifier("home.hideFund.\(section.rawValue)")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            VStack(alignment: .leading, spacing: 6) {
                if let data = simpleCardData(for: section) {
                    if section == .charity {
                        // Build 71: the Tzedaka card renders the
                        // ONE shared Home card body
                        // (HomeCardLoadedBody) — the same view the
                        // Spending hero renders — so the two cards'
                        // elements sit at the same positions. The
                        // ring (build 47, owner Nov 19, 2026) is
                        // the amount + the Given ring side by side,
                        // like the Spending hero's amount + ring.
                        // The big number stays the Available
                        // ("left to give"). Dec 1, 2026: the bottom
                        // block is the same fixed two-line slot as
                        // Spending's — line 1 gold ("$X given so
                        // far", from the charity summary's
                        // givenCents, never hardcoded), line 2
                        // muted ("Set aside for you — 10% of
                        // income") — with the chevron centred on
                        // the slot, in the same place as Spending's.
                        HomeCardLoadedBody(
                            label: data.label,
                            amountText: data.amountText,
                            // Owner, Dec 14, 2026: negative Available
                            // turns red, like Spending over budget.
                            amountColor: data.isNegative ? DesignTokens.heroOverBudget : theme.number,
                            amountWeight: .semibold,
                            amountSize: amountSize,
                            amountAccessibilityIdentifier: "home.tzedakaAmount",
                            amountAccessibilityLabel: data.amountText,
                            donut: {
                                charityDonut(fraction: charityGivenFraction(), overGiven: charityOverGiven(), size: heroDonutSize)
                            },
                            bottomLine1: {
                                if let givenCents = data.givenCents {
                                    HStack(spacing: 0) {
                                        Text(MoneyFormat.string(cents: givenCents))
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(DesignTokens.fundDeep)
                                        Text(" given so far")
                                            .font(.system(size: 14))
                                            .foregroundStyle(DesignTokens.fundDeep)
                                    }
                                    .lineLimit(1)
                                } else {
                                    // Never expected (the charity
                                    // data always carries
                                    // givenCents) — a blank line, so
                                    // the slot stays two lines tall.
                                    Text(" ")
                                        .font(.system(size: 14))
                                }
                            },
                            bottomLine2: {
                                if let subText = data.subText {
                                    Text(subText)
                                        .font(.system(size: 14))
                                        .foregroundStyle(DesignTokens.muted)
                                        .lineLimit(1)
                                } else {
                                    // Never expected (the charity
                                    // data always carries a sub-line)
                                    // — a blank line, so the slot
                                    // stays two lines tall.
                                    Text(" ")
                                        .font(.system(size: 14))
                                }
                            },
                            extra: {
                                EmptyView()
                            }
                        )
                    } else {
                        Text(data.label)
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                        simpleAmountText(data.amountText, amountSize: amountSize, section: section, theme: theme, isNegative: data.isNegative)
                        if let subText = data.subText {
                            Text(subText)
                                .font(.system(size: 14))
                                .foregroundStyle(DesignTokens.muted)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        if !hero {
                            HStack {
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Color(hex: "#9aa3af"))
                            }
                        }
                    }
                } else if simpleCardFailed(for: section) {
                    // Dec 14, 2026 (owner — failed contents sat at
                    // the top with a void below, asymmetrical to
                    // the Spending card): same slots as
                    // loaded/loading, still placeholder, no red
                    // box. The one Home banner carries the
                    // failure. Tzedaka mirrors Spending exactly;
                    // other cards mirror their own loaded shape.
                    if section == .charity {
                        HomeCardSkeletonBody(amountSkeletonWidth: heroAmountSkeletonWidth, amountSkeletonHeight: heroAmountSkeletonHeight, donutSize: heroDonutSize, animated: false)
                    } else {
                        SkeletonBlock(width: 110, height: 14, cornerRadius: 6, animated: false)
                        SkeletonBlock(width: 180, height: amountSize + 8, cornerRadius: 6, animated: false)
                        SkeletonBlock(width: 180, height: 14, cornerRadius: 6, animated: false)
                        if !hero {
                            HStack {
                                Spacer()
                                SkeletonBlock(width: 13, height: 13, cornerRadius: 3, animated: false)
                            }
                        }
                    }
                } else {
                    // Build 71: the Tzedaka card shares the ONE
                    // skeleton (HomeCardSkeletonBody) — the same
                    // view the Spending hero renders — so the two
                    // skeletons look identical. The other cards
                    // keep their own (no ring). Build 69 (owner,
                    // Nov 24, 2026 — the skeletons must mirror
                    // their loaded cards exactly): the label block,
                    // the amount + ring row, the subline bar AND
                    // the chevron row — the loaded card has a
                    // chevron, so the skeleton holds its height
                    // while loading instead of growing ~24pt when
                    // the chevron arrives.
                    if section == .charity {
                        HomeCardSkeletonBody(amountSkeletonWidth: heroAmountSkeletonWidth, amountSkeletonHeight: heroAmountSkeletonHeight, donutSize: heroDonutSize)
                    } else {
                        SkeletonTextBar(fraction: 0.46, height: 16, cornerRadius: 6)
                        SkeletonBlock(width: 180, height: amountSize + 8, cornerRadius: 6)
                        SkeletonTextBar(fraction: 0.78, height: 16, cornerRadius: 6)
                        // The chevron row (loaded only when !hero) —
                        // without it the skeleton card reads ~24pt
                        // shorter than the loaded card.
                        if !hero {
                            HStack {
                                Spacer()
                                SkeletonBlock(width: 13, height: 13, cornerRadius: 3)
                            }
                        }
                    }
                }
            }
            // Build 71: the two Home cards (Spending + Tzedaka)
            // share the Spending hero's body padding (20/20/20),
            // so their elements sit at the same positions.
            // Savings / Overspent keep the compact card padding.
            .padding(.horizontal, (section == .spending || section == .charity) ? 20 : (hero ? 16 : 18))
            .padding(.top, (section == .spending || section == .charity) ? 20 : (hero ? 24 : 18))
            .padding(.bottom, (section == .spending || section == .charity) ? 20 : (hero ? 22 : 20))
            // Build 68 (item 4 — equal height in ALL states): the
            // stretch spacer, same as the hero card's — the
            // two-column row stretches this card's FRAME to the
            // taller column, but without a flexible child the
            // white background stops at the content, so the
            // short error body (ErrorBox + Try Again) read as a
            // shorter card than the loaded Tzedaka card. The
            // zero-height spacer absorbs the extra height, so
            // the white card stretches to the equal height in
            // loaded, loading AND error states, and takes no
            // space when no extra height is offered.
            Spacer(minLength: 0)
        }
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .fundCardShadow()
        .contentShape(Rectangle())
        .onTapGesture {
            if section == .charity {
                switch viewModel.charity {
                case .loaded:
                    // The sheet also routes its transactions button
                    // by week start, so a failed week keeps the
                    // alert instead of opening a sheet whose button
                    // would go nowhere.
                    if case .loaded = viewModel.week {
                        showTzedakaSheet = true
                    } else {
                        notLoadedAlertTitle = "Weekly Allowance"
                        showNotLoadedAlert = true
                    }
                case .loading, .failed:
                    notLoadedAlertTitle = FundSectionID.charity.displayName(customNames: appState.fundNames)
                    showNotLoadedAlert = true
                }
            } else {
                appState.openFund(section)
            }
        }
        // Walkthrough anchors (build 48): the Tzedaka card for the
        // charity step, and the Spending card for the one-number
        // step when Spending is a card rather than the hero (the
        // hero itself carries the anchor in simpleContent).
        // Build 74: the anchor itself moved OUT of here to the
        // heroTier / cardTier call sites, AFTER the stretch frame
        // — attached here it reported the unstretched content
        // height and the cutout came up short on iPad. This
        // comment stays so the next reader knows where it went.
        .accessibilityIdentifier(section == .charity ? "home.tzedakaCard" : "home.simpleCard.\(section.rawValue)")
        .accessibilityLabel(
            simpleCardData(for: section).map { "\(name), \($0.amountText), show fund" } ?? "\(name), loading"
        )
        // (Build 74: the tour anchor moved out — see the comment
        // above the accessibilityIdentifier, and the heroTier /
        // cardTier call sites.)
    }

    /// The Tzedaka ring fraction (build 47, owner Nov 19, 2026):
    /// Given / (Given + Available), ALL TIME (cumulative since Nov 1,
    /// 2026 — the card's figures are cumulative, so the ring is
    /// too). 0 while loading or when Committed is $0 (no income
    /// yet) — the ring shows empty, never a crash (the fraction
    /// clamps 0...1 and returns 0 for a zero denominator).
    private func charityGivenFraction() -> Double {
        guard case .loaded(let summary) = viewModel.charity else { return 0 }
        return SpendingProgress.charityGivenFraction(givenCents: summary.givenCents, availableCents: summary.remainingCents)
    }

    private func charityOverGiven() -> Bool {
        guard case .loaded(let summary) = viewModel.charity else { return false }
        return summary.remainingCents < 0
    }

    /// Progress circle for the Tzedaka card (build 47, owner Nov
    /// 19, 2026 — the Tzedaka card gets a ring like Spending's,
    /// showing how much of the charity Committed has been Given):
    /// the given slice in Tzedaka blue #2f6bff, the remaining
    /// slice pale light blue #dbeafe (the same track as
    /// Spending's ring), the given percentage in the centre with
    /// "given" under it, like Spending's "used". Build 64 (P-6):
    /// the ring is THIN now — 5pt (was 12/14pt).
    private func charityDonut(fraction: Double, overGiven: Bool, size: CGFloat) -> some View {
        let lineWidth: CGFloat = 5
        let percent = Int((fraction * 100).rounded())
        return ZStack {
            Circle()
                .stroke(DesignTokens.paleBlue, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(1, fraction))
                .stroke(
                    overGiven ? DesignTokens.heroOverBudget : DesignTokens.primary,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: fraction >= 1 ? .butt : .round)
                )
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text("\(percent)%")
                    .font(.system(size: size * 0.22, weight: .bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(overGiven ? DesignTokens.heroOverBudget : DesignTokens.ink)
                Text("given")
                    .font(.system(size: size * 0.125))
                    .foregroundStyle(DesignTokens.muted)
            }
        }
        .frame(width: size, height: size)
        .accessibilityIdentifier("home.tzedakaDonut")
        .accessibilityLabel("\(percent) percent of charity given")
    }

    /// The big amount text for a simple card (build 47 — the
    /// Tzedaka amount is shared by the plain and the ring
    /// layouts, so it lives once here). Build 64 (C-1): semibold,
    /// not heavy; the colour is the fund's own (theme.number) —
    /// the B2 rule that the amount matches the name.
    private func simpleAmountText(_ text: String, amountSize: CGFloat, section: FundSectionID, theme: StatCardTheme, isNegative: Bool = false) -> some View {
        Text(text)
            .font(.system(size: amountSize, weight: .semibold))
            // A3 (audit, Dec 14, 2026): card-tier Spending (and
            // any fund) negative reads red, like the hero —
            // not the fund's own blue.
            .foregroundStyle(isNegative ? DesignTokens.heroOverBudget : theme.number)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .accessibilityIdentifier(section == .charity ? "home.tzedakaAmount" : "home.simpleAmount.\(section.rawValue)")
    }

    /// The amount for a quiet row: the fund's headline figure
    /// (Savings = Available, Overspent = the carried debt, Tzedaka
    /// = Available, Spending = Available). Nil while its
    /// source is still loading (the caller shows a skeleton row).
    private func quietAmountText(for section: FundSectionID) -> String? {
        switch section {
        case .spending:
            guard case .loaded(let result) = viewModel.week else { return nil }
            return MoneyFormat.signedString(cents: result.availableCents)
        case .charity:
            guard case .loaded(let summary) = viewModel.charity else { return nil }
            return MoneyFormat.signedString(cents: summary.remainingCents)
        case .fund:
            guard case .loaded(let summary) = viewModel.fund else { return nil }
            return MoneyFormat.signedString(cents: summary.availableCents)
        case .debt:
            guard case .loaded(let result) = viewModel.week else { return nil }
            return MoneyFormat.signedString(cents: result.carriedDebtCents)
        }
    }

    /// The quiet row's headline cents (A3, audit Dec 14, 2026):
    /// the sign behind `quietAmountText`, so a negative amount
    /// reads red in the row instead of muted grey. Nil while
    /// loading, like the text.
    private func quietAmountCents(for section: FundSectionID) -> Int? {
        switch section {
        case .spending:
            guard case .loaded(let result) = viewModel.week else { return nil }
            return result.availableCents
        case .charity:
            guard case .loaded(let summary) = viewModel.charity else { return nil }
            return summary.remainingCents
        case .fund:
            guard case .loaded(let summary) = viewModel.fund else { return nil }
            return summary.availableCents
        case .debt:
            guard case .loaded(let result) = viewModel.week else { return nil }
            return result.carriedDebtCents
        }
    }

    /// ONE white card holding every quiet fund (build 46 — the
    /// mockup's Savings + Overspent (Past) rows): a hairline
    /// divider between rows, each row a small icon circle, the
    /// name, the amount in muted grey, and a faint chevron.
    /// Renders only when at least one fund is quiet. Each row
    /// loads independently — a slow fund shows a skeleton row
    /// while the others already read.
    @ViewBuilder
    private var quietCard: some View {
        let quiet = mockupOrder.filter { prominence(of: $0) == .quiet && !isHiddenFromHome($0) }
        if !quiet.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(quiet.enumerated()), id: \.element) { index, section in
                    quietRow(section)
                    if index < quiet.count - 1 {
                        Rectangle()
                            .fill(DesignTokens.track)
                            .frame(height: 0.5)
                            .padding(.horizontal, 16)
                    }
                }
            }
            .background(DesignTokens.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .fundCardShadow()
            .accessibilityIdentifier("home.quietCard")
        }
    }

    /// Active event funds on Home (owner, Nov 29, 2026): one
    /// compact white card, one row per active fund — the same
    /// quiet-row shape as the Savings / Overspent rows above
    /// (icon + name + amount + chevron), with the fund's
    /// Allowance / Spent / Left all visible: "Spent $X of $Y"
    /// under the name, what is LEFT on the right, like the
    /// Spending card's Available. Tapping a row opens the Funds
    /// tab, where the fund's full card lives. Nothing renders
    /// when there is no active fund.
    @ViewBuilder
    /// Active Spending funds on Home (owner, Nov 29, 2026): each
    /// fund is its own compact CARD now, not a thin single-line
    /// row — the thin row was bare minimal and hid the fund's
    /// info. The card shows what the Funds page card shows, in
    /// Home-appropriate compact form: name, what is left of the
    /// cap, what is spent, the duration/dates, and a progress bar
    /// for the spent fraction. Tapping it opens Funds. It lives
    /// inside `aboveContent` so its height is measured and the
    /// fitted Recent count shrinks to make room — Home stays
    /// non-scrollable. While loading, one skeleton card per
    /// last-known active fund (same shape, same height) so
    /// nothing pops in or shifts when the cards land.
    ///
    /// Owner, Dec 1, 2026 (Savings respects Show on Home): the
    /// Savings row is skipped here while `fundHidden["fund"]` is
    /// true, exactly like the fixed fund card is skipped by
    /// `isHiddenFromHome`. The view model already keeps Savings
    /// out of `activeEventFunds` (it has its own card); this is
    /// the guard at the render site, so a Savings row can never
    /// leak onto Home while hidden.
    ///
    /// Build 140 (owner, Dec 2, 2026 — per-fund hide/show):
    /// every event fund gets the same treatment — a fund hidden
    /// on the Funds page (key "event:<fund-uuid>") is skipped
    /// here too. Default VISIBLE: a missing key means shown.
    private var eventFundRows: some View {
        let visible = viewModel.activeEventFunds.filter { fund in
            if fund.isSavings { return !isHiddenFromHome(.fund) }
            return !FundHomeVisibility.isEventFundHidden(fundId: fund.id, hiddenMap: appState.fundHidden)
        }
        // HomeEventFundSlot: nothing to draw = no view at all.
        // An empty skeleton stack here claimed 16pt of column
        // spacing while loading, then collapsed on settle —
        // the Dec 16, 2026 launch jump.
        switch HomeEventFundSlot.content(
            visibleCount: visible.count,
            loaded: viewModel.eventFundsLoaded,
            lastKnownCount: viewModel.lastKnownActiveEventFundCount) {
        case .cards:
            VStack(spacing: 16) {
                ForEach(visible) { fund in
                    eventFundCard(fund)
                }
            }
            .accessibilityIdentifier("home.eventFunds")
        case .skeleton(let count):
            VStack(spacing: 16) {
                ForEach(0..<count, id: \.self) { _ in
                    eventFundCardSkeleton()
                }
            }
            .accessibilityIdentifier("home.eventFunds")
        case .none:
            EmptyView()
        }
    }

    /// One Spending fund card on Home: the fund's name, what is
    /// left of the cap, what is spent, the duration/dates, and a
    /// progress bar for the spent fraction — the same information
    /// as the Funds page card (Allowance / Spent / Left /
    /// Duration), in compact form. The tag icon is the fund's
    /// identity (owner, Nov 29, 2026 — NOT a calendar, which is
    /// Past Weeks' icon, and NOT the Spending card's S mark).
    /// Dec 5, 2026 (Item C, Half 2): tapping the card opens the
    /// fund's transactions directly (the direct-tap form of "Show
    /// Transactions" — the same prefiltered list the Funds page
    /// button opens), instead of the Funds tab. The fund itself
    /// is still reachable from the Funds tab.
    /// Dec 9, 2026 (owner — the Chanuka card hid a $104.08
    /// overspend): when the fund is over its cap the headline
    /// is the plain negative number in the standard error red
    /// (never "$0.00 left"; owner, Dec 14, 2026 — minus sign,
    /// no "over by"), and the progress bar turns red too — the
    /// bar is full either way (the fraction is clamped at 1),
    /// so the colour is what says the fund is over.
    private func eventFundCard(_ fund: EventFund) -> some View {
        let spent = viewModel.eventFundSpentCents[fund.id] ?? 0
        let headline = fund.cardHeadline(spent: spent)
        let fraction = fund.amountCents > 0
            ? min(1, max(0, Double(spent) / Double(fund.amountCents)))
            : 0
        return Button { appState.showFundTransactions(.eventFund(id: fund.id, name: fund.name)) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "tag.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(StatCardTheme.spending.number)
                        .frame(width: 22, height: 22)
                    Text(fund.name)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(StatCardTheme.spending.number)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(hex: "#c3cad2"))
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(headline.amountText)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(headline.isOver ? DesignTokens.errorText : StatCardTheme.spending.number)
                    Text(headline.suffix)
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.muted)
                }
                Text("Spent \(MoneyFormat.formatCents(spent)) · \(fund.durationLabel)")
                    .font(.system(size: 13))
                    .foregroundStyle(DesignTokens.muted)
                    .lineLimit(1)
                // Progress: the spent fraction of the cap, a thin
                // bar in the Spending deep blue on the light track
                // (both adapt to Dark Mode). Dec 9, 2026: over
                // the cap the bar turns the standard error red —
                // it is full either way, so the colour is what
                // says the fund is over.
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(DesignTokens.track)
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(headline.isOver ? DesignTokens.errorText : StatCardTheme.spending.number)
                                .frame(width: geo.size.width * fraction)
                        }
                }
                .frame(height: 6)
                .accessibilityHidden(true)
            }
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .fundCardShadow()
        .accessibilityIdentifier("home.event-fund-\(fund.id.uuidString)")
        .accessibilityLabel("\(fund.name), \(headline.amountText) \(headline.suffix), spent \(MoneyFormat.formatCents(spent)), \(fund.durationLabel), show transactions")
    }

    /// The loading skeleton for one Home Spending fund card —
    /// the same shape and height as `eventFundCard` above (icon +
    /// name + amount + spent/duration line + progress bar), so
    /// the loaded card replaces it with no shift.
    private func eventFundCardSkeleton() -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SkeletonBlock(width: 22, height: 22, cornerRadius: 6)
                SkeletonTextBar(fraction: 0.52, height: 20, cornerRadius: 6)
                Spacer()
                SkeletonBlock(width: 12, height: 12, cornerRadius: 3)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                SkeletonBlock(width: 110, height: 28, cornerRadius: 6)
                SkeletonBlock(width: 90, height: 16, cornerRadius: 6)
            }
            SkeletonTextBar(fraction: 0.72, height: 16, cornerRadius: 6)
            SkeletonBlock(width: nil, height: 6, cornerRadius: 3)
        }
        .padding(16)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .fundCardShadow()
        .accessibilityLabel("Loading spending fund")
    }

    /// One quiet row (build 46 — the mockup): build 64 (P-6) — a
    /// small 20pt glyph in the fund's own colour directly on
    /// white, NO coloured circle disc; the fund name, the amount
    /// in muted grey, and a faint chevron. Tapping the row opens
    /// its fund on the Funds tab. A failed row reads "Couldn't
    /// load" in error red (its fund's ErrorBox + Try Again live
    /// on the Funds page).
    private func quietRow(_ section: FundSectionID) -> some View {
        let name = section.displayName(customNames: appState.fundNames)
        let failed = simpleCardFailed(for: section)
        let amount = quietAmountText(for: section)
        return Button { appState.openFund(section) } label: {
            HStack(spacing: 12) {
                // The icon + name render in EVERY state — loaded,
                // loading, and failed (build 47, owner Nov 19,
                // 2026: "The other 2 funds should also have
                // theirs colors, although they're collapsed" — the
                // icon and name are local, so the row shows its
                // colour from the first paint; only the amount
                // waits on the numbers). Build 64 (P-6): the glyph
                // sits directly on white in the fund's own colour
                // (theme.number) — the old coloured disc is gone.
                Image(systemName: section.resolvedIconName(customIcons: appState.fundIcons))
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(section.theme.number)
                    .frame(width: 22, height: 22)
                Text(name)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(DesignTokens.slate)
                    .lineLimit(1)
                Spacer()
                if failed {
                    Text("—")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                } else if let amount {
                    Text(amount)
                        .font(.system(size: 15, weight: .semibold))
                        // A3 (audit, Dec 14, 2026): negative
                        // reads red, not muted grey.
                        .foregroundStyle((quietAmountCents(for: section) ?? 0) < 0 ? DesignTokens.heroOverBudget : DesignTokens.muted)
                } else {
                    // Loading: only the amount is a skeleton — the
                    // icon + name above already show the fund.
                    SkeletonBlock(width: 72, height: 16, cornerRadius: 6)
                }
                // Build 48 (owner, Nov 19, 2026): the remove control
                // lives ON the row — an eye-off button, admin-only,
                // only for the funds that can leave Home (Savings,
                // Overspent). A child Button wins over the row's
                // tap, so tapping the eye hides while tapping the
                // row still opens the fund. The fund is put back
                // from its Funds card ("Show on Home").
                if section.canHideFromHome, viewModel.isAdmin {
                    Button {
                        Task {
                            if await viewModel.hideFundFromHome(section: section) {
                                appState.showToast("Hidden from Home. Find it on the Funds tab to put it back.", kind: .success)
                            } else {
                                appState.showToast("Could not hide \(name).", kind: .error)
                            }
                        }
                    } label: {
                        Image(systemName: "eye.slash")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(DesignTokens.muted)
                            .hitArea44()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Hide \(name) from Home")
                    .accessibilityIdentifier("home.hideFund.\(section.rawValue)")
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(hex: "#c3cad2"))
            }
            .frame(minHeight: 48)
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(section == .fund ? "home.quietSavings" : (section == .debt ? "home.quietDebt" : "home.quietRow.\(section.rawValue)"))
        .accessibilityLabel(amount.map { "\(name), \($0), show fund" } ?? "\(name), loading")
    }

    // MARK: Stat cards — Charity + Extra Fund, half-size side by side

    /// Build 43 (owner, Nov 17, 2026): the two Home stat cards
    /// expand and collapse as ONE unit — tapping either card opens
    /// both, tapping again closes both — so the row never shows an
    /// uneven pair with a gap under a collapsed card. The shared
    /// `expandedCard` still holds only one value (one-open-at-a-
    /// time across Home + Funds), so "expanded" here means it holds
    /// either .charity or .fund; the stored value is whichever card
    /// was tapped to open the pair, so the Funds page still opens
    /// that one card. The Spending hero is separate and untouched.
    /// Both cards read this one boolean, so their chevrons always
    /// agree. Instant — no animation (owner rule, build 34).
    private var isStatCardsExpanded: Bool {
        appState.expandedCard == .charity || appState.expandedCard == .fund
    }

    /// Toggle the linked Home stat-card pair: open (storing the
    /// tapped card) or close both together.
    private func toggleStatCards(_ card: ExpandedCard) {
        if isStatCardsExpanded {
            appState.expandedCard = nil
        } else {
            appState.expandedCard = card
        }
    }

    private var charityCard: some View {
        statCard(
            title: FundSectionID.charity.displayName(customNames: appState.fundNames),
            face: charityFaceText,
            theme: .charity,
            section: .charity,
            isLoading: viewModel.charity.isLoading,
            statusText: charityStatusText,
            statusIsError: viewModel.charity.isFailed,
            isExpanded: isStatCardsExpanded,
            ariaLabel: charityAriaLabel,
            compact: true,
            onTap: {
                switch viewModel.charity {
                case .loading:
                    notLoadedAlertTitle = FundSectionID.charity.displayName(customNames: appState.fundNames)
                    showNotLoadedAlert = true
                case .failed, .loaded:
                    // Failed cards expand too, so the error + Retry
                    // are reachable; loading still shows the alert.
                    // Build 43: the pair opens/closes together.
                    toggleStatCards(.charity)
                }
            }
        ) { charityRows }
    }

    /// Charity detail rows, rendered INSIDE the Charity card's
    /// white body when it is expanded (owner, Nov 16, 2026 —
    /// build 40: they were a separate block below the banner in
    /// build 39, floating on white with a gap — now they are part
    /// of the same unified card).
    private var charityRows: some View {
        Group {
            if case .failed = viewModel.charity {
                Text("Couldn't load.")
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
            } else if case .loaded(let summary) = viewModel.charity {
                statRow(label: "Available", value: MoneyFormat.signedString(cents: summary.remainingCents))
                statRow(label: "Given", value: MoneyFormat.string(cents: summary.givenCents))
                statRow(label: "Total", value: MoneyFormat.string(cents: summary.committedCents))
            }
        }
    }

    private var fundCard: some View {
        statCard(
            title: FundSectionID.fund.displayName(customNames: appState.fundNames),
            face: fundFaceText,
            theme: .fund,
            section: .fund,
            isLoading: viewModel.fund.isLoading,
            statusText: fundStatusText,
            statusIsError: viewModel.fund.isFailed,
            isExpanded: isStatCardsExpanded,
            ariaLabel: fundAriaLabel,
            compact: true,
            onTap: {
                switch viewModel.fund {
                case .loading:
                    notLoadedAlertTitle = FundSectionID.fund.displayName(customNames: appState.fundNames)
                    showNotLoadedAlert = true
                case .failed, .loaded:
                    // Build 43: the pair opens/closes together.
                    toggleStatCards(.fund)
                }
            }
        ) { fundRows }
    }

    /// Extra Fund detail rows, rendered INSIDE the Extra Fund
    /// card's white body when it is expanded (owner, Nov 16, 2026
    /// — build 40: they were a separate block below the banner in
    /// build 39, floating on white with a gap — now they are part
    /// of the same unified card).
    private var fundRows: some View {
        Group {
            if case .failed = viewModel.fund {
                Text("Couldn't load.")
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
            } else if case .loaded(let summary) = viewModel.fund {
                // Home expansions show rows only, no action buttons.
                // Row labels are Title Case (owner rule, Nov 4, 2026).
                // Owner, Dec 1, 2026 (Savings is a spending fund):
                // the rows read Cap / Spent / Remaining / Pending —
                // the same figures as the Funds card. Remaining is
                // Cap minus Spent and can go negative (tagging beyond
                // the cap is allowed). Pending folds in pending
                // top-ups, matching FundsViewModel.savingsPendingCents
                // — a $650 pending top-up reads Pending $650.00 here.
                statRow(
                    label: "Cap",
                    value: MoneyFormat.signedString(cents: summary.availableCents))
                statRow(label: "Spent", value: MoneyFormat.string(cents: viewModel.savingsSpentCents))
                statRow(label: "Remaining", value: MoneyFormat.signedString(cents: summary.availableCents - viewModel.savingsSpentCents))
                statRow(label: "Pending", value: MoneyFormat.string(cents: summary.pendingIncludingHeldCents + viewModel.pendingTopupsCents))
            }
        }
    }

    /// A fund card — ONE UNIFIED CARD (owner, Nov 16, 2026 —
    /// build 40): a SHORT colored header strip on top (an icon in
    /// a white circle + the fund name + the amount in ONE row, all
    /// white on the fund's theme colour — Charity mid blue #3b82f6,
    /// Extra Fund muted grey #6b7280) and a WHITE body below (the
    /// MAJORITY of the card) holding the summary line when collapsed
    /// or the detail rows when expanded, plus the chevron. The color
    /// is a header accent, not half the card — "the majority should
    /// be white, not half half." The detail rows live INSIDE the
    /// card's own white body now (they were a separate block below
    /// the banner in build 39, floating on white with a gap). The
    /// green/amber outlines are gone.
    /// Build 43 (owner, Nov 17, 2026): the collapsed card shows
    /// the fund NAME in the header bar (icon + name) and the AMOUNT
    /// CENTRED in the white body below — the "Given · Total" /
    /// "Pending · Total" summary line is gone (it truncated and
    /// looked ugly). This reverses build 42 item 22, which hid the
    /// name in the header and put the amount there: with the amount
    /// out of the header, icon + name fit on a compact iPhone. The
    /// expanded view still shows the full detail rows.
    /// The chevron is SF Symbol chevron.down, down when collapsed,
    /// up when expanded — it flips instantly, no rotation animation:
    /// expand/collapse is instant since build 34 (owner decision
    /// Nov 15, 2026). Loading shows the same card shape in WHITE
    /// with grey shimmer (build 40 loading revert — no tint, no
    /// colour, no spinner, no "Loading…" text). A failed card shows
    /// the same shape with a STATIC grey block for the amount —
    /// never a bare "—" — plus the red status line in the white
    /// body; the expanded rows carry the ErrorBox + Retry. The
    /// whole card is a tap gesture, NOT a Button: the expanded rows
    /// contain real "Try Again" Buttons, and a Button nested inside
    /// a Button never fires (audit H-P1-3). A child Button wins over
    /// an ancestor tap gesture, so the retry taps while the rest of
    /// the card still toggles.
    ///
    /// Compact (owner, Nov 14, 2026): on Home the Charity and
    /// Extra Fund cards are half-width in one row, so the face is
    /// smaller (16pt padding, 18pt title, 24pt amount). iPad
    /// (owner, Nov 15, 2026): the compact face scales back up —
    /// 20pt padding, 20pt title, 28pt amount — because the
    /// half-width cards are ~340pt wide there and the iPhone sizes
    /// read too small. Skeletons grow to match. (Build 41, owner
    /// Nov 16, 2026 — "much bigger": all of these stepped up from
    /// the build-40 12/16/20pt compact sizes.)
    private func statCard<Rows: View>(
        title: String,
        face: String,
        theme: StatCardTheme,
        section: FundSectionID,
        isLoading: Bool,
        statusText: String? = nil,
        statusIsError: Bool = false,
        isExpanded: Bool,
        ariaLabel: String,
        compact: Bool = false,
        onTap: @escaping () -> Void,
        @ViewBuilder rows: () -> Rows
    ) -> some View {
        // One sizing table: compact (Home, iPhone) / compact on
        // iPad / full (unused on Home today, kept for the shared
        // theme). The skeleton blocks below use the same numbers,
        // so loading and loaded share one shape. (Owner, Nov 16,
        // 2026 — build 38, "a bit too heavy": the compact amounts
        // and padding are a touch smaller than build 37.)
        // Build 41 (owner, Nov 16, 2026 — "much bigger"): every
        // number steps up — the half-width cards read as real
        // cards now, not slim strips. The header row stays ONE
        // line: the amount keeps its 0.7 shrink and the title
        // gains a 0.85 shrink, so a long fund name still fits
        // beside a big amount in a half-width card.
        // Build 43 (owner, Nov 17, 2026): the name is ALWAYS in
        // the header now — build 42 item 22 hid it on a compact
        // iPhone because title + amount did not fit in a half-
        // width card, but the amount has moved OUT of the header
        // into the white body (centred), so icon + name fit:
        // icon 34 + title (~90 skeleton) + padding 32 ≈ 156pt
        // against the ~173pt card width. The build-42 overflow
        // fix (item 23) still holds — nothing in the header is
        // wider than before.
        // Build 46 (owner, Nov 18, 2026 — "numbers as big as they
        // can be"): the amounts step up again — 34pt on a compact
        // iPhone (the half-width card interior is ~141pt; "$945.32"
        // at 34pt is ~138pt, so it just fits, and the 0.7 shrink
        // covers longer amounts), 64pt on iPad (interior ~387pt;
        // the same figure is ~260pt, so it fills the card without
        // crowding the edges), 44pt / 64pt non-compact. The
        // skeleton heights match the amounts' line heights, and
        // the skeleton WIDTHS match the amounts' widths, so the
        // body holds its size while loading. The iPad title
        // skeleton widens to 150pt (FIX 2, same owner report — the
        // 90pt bar was lost in the 387pt card interior).
        // Build 64 (C-1 — QUIETER): the amounts step back down —
        // 28pt on a compact iPhone (32pt iPad), 30pt non-compact —
        // semibold, not heavy, in the fund's own colour; titles
        // are 17pt semibold everywhere. The header icon is a
        // small 20pt glyph directly on white (P-6 — the white
        // circle disc is gone).
        let iconSize: CGFloat = 20
        let titleSize: CGFloat = 17
        let amountSize: CGFloat = compact ? (isIPad ? 32 : 28) : (isIPad ? 32 : 30)
        let amountSkeletonHeight: CGFloat = compact ? (isIPad ? 40 : 34) : (isIPad ? 40 : 36)
        let amountSkeletonWidth: CGFloat = compact ? (isIPad ? 240 : 130) : (isIPad ? 240 : 170)
        let statusSize: CGFloat = compact ? (isIPad ? 14 : 13) : 14
        let chevronSize: CGFloat = compact ? (isIPad ? 15 : 14) : 15
        let pad: CGFloat = compact ? (isIPad ? 20 : 16) : 24
        // Build 64 (C-2 B2): NO banner any more — the header is
        // plain white and the name is written in the fund's own
        // colour (theme.number). The old bannerColor / onBanner
        // helpers are deleted with the banner; the failed signal
        // is the static grey block in the body plus the red status
        // line, never a grey header.
        return VStack(alignment: .leading, spacing: 0) {
            // Header (build 64, B2): ONE ROW — a small glyph in
            // the fund's own colour + the title in that colour,
            // on plain white. Build 43 (owner, Nov 17, 2026):
            // the amount is NOT here any more — it is centred in
            // the white body below (build 42 item 22 had it here
            // with the title hidden; that is reversed).
            HStack(spacing: 8) {
                // The icon + name render in EVERY state — loaded,
                // loading, and failed (build 47, owner Nov 19,
                // 2026: the header shows its colour and name from
                // the first paint, like the simpler Home's cards;
                // the name and icon are local, only the amount
                // waits). The old loading skeletons are gone from
                // the header — a grey block on the light banners
                // (Savings tertiary #e5e7eb) was nearly invisible,
                // and the body amount skeleton is the loading sign.
                // Icon directly on white (build 64, P-6): the
                // theme's number colour, no white disc.
                Image(systemName: section.resolvedIconName(customIcons: appState.fundIcons))
                    .font(.system(size: iconSize, weight: .semibold))
                    .foregroundStyle(theme.number)
                    .frame(width: 22, height: 22)
                // Build 43 (owner, Nov 17, 2026): the name is
                // always in the header; the amount lives in the
                // white body below, so the header is icon + name
                // only — nothing here can truncate against an
                // amount any more. Build 50 (owner, Nov 20, 2026
                // — iPhone readability): the name wraps to a
                // second line rather than shrinking — one uniform
                // size on every card, nothing cut off. The old
                // 0.85 minimumScaleFactor made long names render
                // smaller than short ones.
                Text(title)
                    .font(.system(size: titleSize, weight: .semibold))
                    .foregroundStyle(theme.number)
                    .lineLimit(2)
                Spacer()
            }
            .padding(.horizontal, pad)
            .padding(.vertical, 14)
            // White body (majority): the amount CENTRED when
            // collapsed (build 43), the detail rows when expanded.
            // While loading a centred amount-sized skeleton; while
            // failed the red status line when collapsed, or the
            // rows (ErrorBox + Retry) when expanded. Build 42
            // (owner, Nov 17, 2026 — "the white body should be
            // double the header"): roughly 1/3 header, 2/3 white
            // body. Build 64 (P-4): the body padding steps DOWN
            // to 22pt top and bottom (was 52pt) — the card stops
            // towering over its content; the white body still
            // dominates, just without the dead air. The header is
            // untouched.
            VStack(alignment: .leading, spacing: 8) {
                if isLoading {
                    // Amount-sized skeleton, CENTRED like the
                    // loaded amount below (build 43) — same height
                    // and near the same width as the amount, so the
                    // body holds its size while loading. Build 46
                    // (owner, Nov 18, 2026): 240pt on iPad, so the
                    // bar fills the wider card instead of sitting
                    // lost in the space.
                    SkeletonBlock(width: amountSkeletonWidth, height: amountSkeletonHeight, cornerRadius: 6)
                        .frame(maxWidth: .infinity, alignment: .center)
                } else if isExpanded {
                    rows()
                    HStack {
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: chevronSize, weight: .bold))
                            .foregroundStyle(DesignTokens.muted)
                            .rotationEffect(.degrees(180))
                    }
                } else if statusIsError, let statusText {
                    HStack(spacing: 8) {
                        Text(statusText)
                            .font(.system(size: statusSize, weight: .semibold))
                            .foregroundStyle(DesignTokens.errorText)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: chevronSize, weight: .bold))
                            .foregroundStyle(DesignTokens.muted)
                    }
                } else {
                    // Build 43 (owner, Nov 17, 2026): the collapsed
                    // body is the AMOUNT, CENTRED — the "Given ·
                    // Total" / "Pending · Total" summary line is
                    // gone (it truncated and looked ugly). The
                    // chevron sits at the bottom-right below it, so
                    // the amount stays truly centred. The expanded
                    // view still shows the full detail rows above.
                    // Build 64 (C-1 + C-2 B2): semibold, not heavy,
                    // in the fund's own colour (theme.number) — the
                    // amount matches the name.
                    Text(face)
                        .font(.system(size: amountSize, weight: .semibold))
                        .foregroundStyle(theme.number)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, alignment: .center)
                    HStack {
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: chevronSize, weight: .bold))
                            .foregroundStyle(DesignTokens.muted)
                    }
                }
            }
            .padding(.horizontal, pad)
            .padding(.top, 22)
            .padding(.bottom, 22)
        }
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        // Build 41 (owner, Nov 16, 2026): a small shadow below
        // the card — the shared fundCardShadow, so the stat cards
        // lift exactly like the hero and the Funds page cards.
        .fundCardShadow()
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .accessibilityLabel(ariaLabel)
        .accessibilityAddTraits(.isButton)
    }

    /// Row labels are Title Case, like headings and button labels
    /// (owner rule, Nov 4, 2026 — audit H-P2-1). The rows live in
    /// a half-width column now (build 39), so label and value
    /// shrink a little instead of truncating or wrapping — the
    /// first row is just "Available" since build 43 (the old
    /// "Spendable Available" label was too long and truncated).
    private func statRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 16))
                .foregroundStyle(DesignTokens.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer()
            Text(value)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    /// Face text is only rendered when loaded: loading shows the
    /// shimmer amount block, failure the static grey block — never
    /// a bare "—" (owner loading/empty language, Nov 12, 2026).
    private var charityFaceText: String {
        switch viewModel.charity {
        case .loaded(let summary): return MoneyFormat.signedString(cents: summary.remainingCents)
        case .failed, .loading: return ""
        }
    }

    /// Status line under the Charity face: failure gets a plain red
    /// "Could not load" (the expanded rows carry the ErrorBox +
    /// Retry). Loading gets NO line — the skeleton is the loading
    /// sign. Loaded: none.
    private var charityStatusText: String? {
        switch viewModel.charity {
        case .loading: return nil
        case .failed: return "Could not load"
        case .loaded: return nil
        }
    }

    /// Same status line for Extra Fund.
    private var fundStatusText: String? {
        switch viewModel.fund {
        case .loading: return nil
        case .failed: return "Could not load"
        case .loaded: return nil
        }
    }

    /// Owner, Dec 1, 2026 (Savings is a spending fund): the face
    /// is what is left to spend — Remaining (Cap minus Spent),
    /// not Available.
    private var fundFaceText: String {
        switch viewModel.fund {
        case .loaded(let summary): return MoneyFormat.signedString(cents: summary.availableCents - viewModel.savingsSpentCents)
        case .failed, .loading: return ""
        }
    }

    private var charityAriaLabel: String {
        let name = FundSectionID.charity.displayName(customNames: appState.fundNames)
        switch viewModel.charity {
        case .loaded(let summary):
            if summary.committedCents == 0 && summary.givenCents == 0 {
                return "\(name), no charity tracked yet, show breakdown"
            }
            if summary.remainingCents < 0 {
                return "\(name), ahead by \(MoneyFormat.string(cents: -summary.remainingCents)), show breakdown"
            }
            return "\(name), \(MoneyFormat.string(cents: summary.remainingCents)) remaining, \(MoneyFormat.string(cents: summary.givenCents)) given, \(MoneyFormat.string(cents: summary.committedCents)) committed, show breakdown"
        case .failed:
            return "\(name), could not load, show breakdown"
        case .loading:
            return "\(name), loading, show breakdown"
        }
    }

    private var fundAriaLabel: String {
        let name = FundSectionID.fund.displayName(customNames: appState.fundNames)
        switch viewModel.fund {
        case .loaded(let summary):
            let pending = summary.pendingIncludingHeldCents + viewModel.pendingTopupsCents
            if pending > 0 {
                return "\(name), \(MoneyFormat.string(cents: summary.availableCents - viewModel.savingsSpentCents)) left, \(MoneyFormat.string(cents: pending)) pending, show breakdown"
            }
            return "\(name), \(MoneyFormat.string(cents: summary.availableCents - viewModel.savingsSpentCents)) left, show breakdown"
        case .failed:
            return "\(name), could not load balances, show breakdown"
        case .loading:
            return "\(name), loading, show breakdown"
        }
    }

    // MARK: Past Weeks (build 64, F-18)

    /// The visible Past Weeks destination on Home: a quiet white
    /// row — calendar glyph in deep blue, "Past Weeks" in ink,
    /// faint chevron — so closed weeks are one tap away instead
    /// of hiding behind the Spending card's chevron or the
    /// Transactions "More" menu.
    private var pastWeeksButton: some View {
        Button { showPastWeeks = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "calendar")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(DesignTokens.deep)
                    .frame(width: 22, height: 22)
                Text("Past Weeks")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(hex: "#c3cad2"))
            }
            .frame(minHeight: 48)
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .fundCardShadow()
        .accessibilityIdentifier("home.pastWeeks")
        .accessibilityLabel("Past Weeks, show closed weeks")
    }

    /// The Settings context for the Home-presented Past Weeks —
    /// the same context the shell builds for its history pages
    /// (AppShellView.settingsContext), except a Past Week tap
    /// closes this cover first and THEN applies the week filter —
    /// otherwise the filtered list would sit hidden under the
    /// cover. Nil when the household is unknown (the shell's
    /// homeTab already gates on it, so this is a safe fallback,
    /// never a blank cover).
    private var pastWeeksContext: SettingsContext? {
        guard let householdId = appState.householdId else { return nil }
        return SettingsContext(
            client: appState.activeClient,
            householdId: householdId,
            isAdmin: viewModel.isAdmin,
            isOwner: appState.isOwner,
            currentUserId: appState.activeClient.currentSession?.user.id,
            displayName: appState.displayName,
            email: appState.activeClient.currentSession?.user.email,
            householdName: appState.householdName,
            onSignOut: { Task { await appState.signOut() } },
            onAccountDeleted: { message in
                Task { await appState.signOut() }
                appState.showToast(message, kind: .info)
            },
            onShowWeekTransactions: { week in
                showPastWeeks = false
                appState.showTransactionsForWeek(week)
            },
            unregisterPushToken: { await appState.unregisterPushToken() },
            onWeekMathChanged: { [weak appState] in appState?.requestWeekRecompute() }
        )
    }

    // MARK: Recent transactions

    // MARK: Recent transactions — fitted, not scrollable
    //
    // Home fit (owner, Nov 26, 2026 — Home is NOT scrollable):
    // the page is split into `aboveContent` (everything above
    // the rows — measured, see HomeAboveHeightKey) and
    // `recentRows` (the fitted list, see fittedRowCount). The
    // 16pt gap between them is the header-to-first-row gap.

    /// Route a money-move popup action to the existing rule
    /// setting that controls future occurrences (owner, Dec 15,
    /// 2026): the Debt card carries the Debt Repayment Rule and
    /// the "Leftover at week close" destination row; the Extra
    /// Spending card carries the weekly set-aside amount and its
    /// on/off switch (off stops future set-asides); a late charge
    /// opens its transaction. Changing a rule never undoes the
    /// move that already happened — the popup says so.
    private func openMoneyMoveAction(_ action: MoneyMoveAction, group: MoneyMoveGroup) {
        switch action {
        case .debtRule, .surplusDestination:
            appState.openFund(.debt)
        case .setAside, .extraSpending:
            appState.openFund(.fund)
        case .lateCharge:
            if let chargeId = group.notices.first(where: { $0.kind == .lateAdjustment })?.firstLateChargeId {
                appState.jumpToTransaction(chargeId)
            } else {
                appState.openFund(.debt)
            }
        }
    }

    /// Everything above the Recent list, as one measured block:
    /// the gmail error banner (when present), the hero/card tiers
    /// + quiet rows, Past Weeks, and the Recent header. Its
    /// height is reported via `HomeAboveHeightKey` (see
    /// aboveHeightProbe) and drives the fitted row count.
    private var aboveContent: some View {
        // Banner derivations ONCE per render (speed, Dec 15,
        // 2026): the stack below read unlinkedRefundBanner
        // four times and moneyMoveGroups three times, each a
        // recomputation (the view model memoizes them now
        // too — this also guarantees one consistent answer
        // across the queue conditions in a single render).
        let refundBanner = viewModel.unlinkedRefundBanner
        let moneyMoveGroups = viewModel.moneyMoveGroups
        let overCapBanner = viewModel.overCapBannerFund
        let gmailError = viewModel.gmailErrorMessage
        // Banner slot (owner, Dec 16, 2026 — banners arriving
        // after the page loaded bumped the hero down): the tail
        // banners below (refund / money-move / late / over-cap /
        // surplus / Gmail) render as ONE slot. Until the tail
        // settles the slot reserves its last settled height as a
        // skeleton; then the real stack swaps into that height
        // in one step. The load banner above stays outside the
        // slot: it lands with the core reveal itself, so it
        // never arrives after the page. Any queued notice means
        // the stack is non-empty — the queue shows exactly one
        // of refund / money-move / late / surplus, plus the
        // independent over-cap and Gmail banners.
        let hasTailBanner = refundBanner != nil
            || !moneyMoveGroups.isEmpty
            || !viewModel.lateChargeNotices.isEmpty
            || overCapBanner != nil
            || !viewModel.surplusNotices.isEmpty
            || gmailError != nil
        let bannerSlotContent = BannerSlot.content(
            isSettled: viewModel.bannerStateSettled,
            hasBanner: hasTailBanner,
            cachedHeight: viewModel.cachedBannerSlotHeight,
            standardHeight: BannerSlot.homeStandardHeight)
        return VStack(alignment: .leading, spacing: 16) {
            // Build 65: the page select lives in the shell
            // (AppShellView) now — one control for all tabs,
            // so Home no longer renders its own.
            // Build 49 (owner, Nov 19, 2026): when a Gmail
            // connection is in error state, email alerts have
            // stopped — Home says so out loud at the top, with a
            // tap that opens Settings where the Email Alerts card
            // carries the Reconnect button. The banner only ever
            // appears on a real error connection, never on a load
            // failure, and it sits above both Home layouts.
            // Dec 14, 2026 (owner — three red boxes looked
            // awful): the ONE load banner. Slim, at the top,
            // plain words, one Try Again, dismissable. The
            // cards below keep last-known figures or calm
            // placeholders in their usual slots.
            if let loadIssue = viewModel.loadIssue {
                HStack(alignment: .center, spacing: 8) {
                    Text(loadIssue)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.errorText)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Try Again") { Task { await viewModel.refresh() } }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                        .frame(minWidth: 28, minHeight: 28)
                    Button {
                        viewModel.dismissLoadIssue()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DesignTokens.muted)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss this notice.")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(DesignTokens.errorBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(DesignTokens.errorBorder, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("home.loadIssueBanner")
            }
            switch bannerSlotContent {
            case .none:
                EmptyView()
            case .reserved(let reservedHeight):
                BannerSlotSkeleton(height: reservedHeight)
            case .banner:
                VStack(alignment: .leading, spacing: 16) {
                    // Owner, Dec 15, 2026 — no silent automatic money
                    // moves: ONE banner per week for every automatic move
                    // (surplus, shortfall cover, debt payment, set-aside,
                    // fund return, late adjustment). Tap opens the popup
                    // listing each move with its amount, from/to, week,
                    // and the rule settings; X dismisses the whole week
                    // (persisted, never resurrects) and reveals the next
                    // week. Same shape as the banners below: tappable
                    // text + chevron, X, matched 28×28 frames, info blue.
                    // While a group shows, the older surplus/late banners
                    // stay hidden — the group already contains those
                    // moves; they remain only as the fallback when the
                    // unified fetch has nothing (e.g. server not landed).
                    // Owner, Dec 15, 2026 (9:51 PM) — an unlinked refund
                    // covering the week's spending gets a Home banner and
                    // popup, not silence: amount + merchant, tap to link
                    // it or choose where it goes, X snoozes a week (Later,
                    // never permanent — Review keeps the card). It queues
                    // AHEAD of the money-move banner: one notice banner at
                    // a time, the rest wait their turn, nothing duplicated.
                    if let refund = refundBanner {
                        HStack(alignment: .center, spacing: 8) {
                            Button {
                                unlinkedRefundPopupRefund = refund
                            } label: {
                                HStack(alignment: .center, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(UnlinkedRefundHome.bannerTitle(refund: refund, totalCount: viewModel.unlinkedRefunds.count))
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(DesignTokens.primary)
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Text(UnlinkedRefundHome.bannerDetail)
                                            .font(.system(size: 13))
                                            .foregroundStyle(DesignTokens.ink)
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(DesignTokens.muted)
                                        .frame(width: 28, height: 28)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(UnlinkedRefundHome.bannerTitle(refund: refund, totalCount: viewModel.unlinkedRefunds.count)). \(UnlinkedRefundHome.bannerDetail)")
                            .accessibilityIdentifier("home.unlinkedRefundBanner")
                            Button {
                                viewModel.snoozeUnlinkedRefund(refund)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(DesignTokens.muted)
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Later. Hide this notice for a week.")
                        }
                        .padding(12)
                        .background(DesignTokens.infoBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(DesignTokens.primary.opacity(0.35), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    if refundBanner == nil, let group = moneyMoveGroups.first {
                        HStack(alignment: .center, spacing: 8) {
                            Button {
                                moneyMovePopupGroup = group
                            } label: {
                                HStack(alignment: .center, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(group.bannerTitle)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(DesignTokens.primary)
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Text(group.bannerDetail)
                                            .font(.system(size: 13))
                                            .foregroundStyle(DesignTokens.ink)
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(DesignTokens.muted)
                                        .frame(width: 28, height: 28)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(group.bannerTitle). \(group.bannerDetail). Tap to see what moved.")
                            .accessibilityIdentifier("home.moneyMoveBanner")
                            Button {
                                Task { await viewModel.dismissMoneyMoveGroup(group) }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(DesignTokens.muted)
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss this notice.")
                        }
                        .padding(12)
                        .background(DesignTokens.infoBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(DesignTokens.primary.opacity(0.35), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    // Dec 6, 2026 (the McKenzie charge): when a charge
                    // arrived after its week closed and moved the past
                    // overspend and this week's allowance, Home says so
                    // out loud too — what arrived, where it landed, and
                    // how the numbers moved. Brand-blue info style, not
                    // error red: nothing failed, a charge just arrived
                    // late. Tap jumps to the charge (so it can be
                    // excluded if it is a mistake); X dismisses the
                    // notice. Only the newest undismissed notice shows;
                    // one notice per late-charge event, never one per
                    // transaction. Dec 7, 2026 (owner): the tap was not
                    // obvious, so a chevron now says the banner opens
                    // the charge; a banner never tapped or dismissed
                    // disappears on its own after 7 days.
                    if refundBanner == nil, moneyMoveGroups.isEmpty, let notice = viewModel.lateChargeNotices.first {
                        let currentAvailable: Int? = {
                            if case .loaded(let result) = viewModel.week { return result.availableCents }
                            return nil
                        }()
                        // Dec 9, 2026 (owner): the X sat higher than the
                        // chevron — the outer stack was top-aligned, so
                        // the X pinned to the top edge while the chevron
                        // centered on the two-line text. Center-aligned,
                        // both 28x28 controls share one vertical center.
                        HStack(alignment: .center, spacing: 8) {
                            Button {
                                if let charge = notice.firstCharge {
                                    appState.jumpToTransaction(charge.id)
                                }
                            } label: {
                                // Dec 7, 2026 (owner): the banner reads
                                // as plain text, so it did not look
                                // tappable — the chevron says it opens
                                // the late charge.
                                HStack(alignment: .center, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(notice.bannerTitle)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(DesignTokens.primary)
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Text(notice.bannerDetail(currentAvailableCents: currentAvailable))
                                            .font(.system(size: 13))
                                            .foregroundStyle(DesignTokens.ink)
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    // Dec 8, 2026 (owner): the chevron and
                                    // the X are a matched pair — same glyph
                                    // size, same 28x28 frame — so the two
                                    // controls at the banner's right end
                                    // occupy the same visual footprint.
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(DesignTokens.muted)
                                        .frame(width: 28, height: 28)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(notice.bannerTitle). \(notice.bannerDetail(currentAvailableCents: currentAvailable)). Tap to view the transaction.")
                            Button {
                                Task { await viewModel.dismissLateChargeNotice(notice) }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(DesignTokens.muted)
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss this notice.")
                        }
                        .padding(12)
                        .background(DesignTokens.infoBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(DesignTokens.primary.opacity(0.35), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    // Dec 9, 2026 (owner — the Chanuka card hid a $104.08
                    // overspend, and "there's no indication on it that
                    // I'm in the negatives"): when an event fund is over
                    // its cap, Home says so out loud at the top — the
                    // fund name and the plain negative amount in red
                    // (owner, Dec 14, 2026: no "over by" wording). The
                    // popup may stay for a week after the fund's time is
                    // up, even though its card is gone. Error-red style (unlike
                    // the late-charge banner's info blue): the fund IS in
                    // the negatives. Tap opens the fund's transactions
                    // (the same action as tapping its card); X dismisses
                    // the banner at the current overage — it returns only
                    // if the fund goes further over, or goes under and
                    // over again. Driven from the fund state, so it shows
                    // while a fund is over and can never be missed the
                    // way a one-time tagging alert could. At most one
                    // banner (the first over fund in card order);
                    // dismissing it reveals the next over fund, if any.
                    // The outer stack is centre-aligned, so the X and the
                    // chevron sit on the same line (the late-charge
                    // banner's top-aligned X is a separate Dec 9 fix).
                    if let over = overCapBanner {
                        HStack(alignment: .center, spacing: 8) {
                            Button {
                                // An ended fund's card is gone from Home;
                                // its banner lands on Funds with Previous
                                // Funds expanded and the fund open. An
                                // active fund keeps the transactions tap.
                                if over.fund.isPrevious(asOf: TransactionFormatting.nyTodayString()) {
                                    appState.openPreviousFund(id: over.fund.id)
                                } else {
                                    appState.showFundTransactions(.eventFund(id: over.fund.id, name: over.fund.name))
                                }
                            } label: {
                                HStack(alignment: .center, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(over.fund.overCapBannerTitle(spent: over.spent))
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(DesignTokens.errorText)
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Text(over.fund.overCapBannerDetail(spent: over.spent))
                                            .font(.system(size: 13))
                                            .foregroundStyle(DesignTokens.ink)
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(DesignTokens.muted)
                                        .frame(width: 28, height: 28)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(over.fund.overCapBannerTitle(spent: over.spent)). \(over.fund.overCapBannerDetail(spent: over.spent)). Tap to view the fund.")
                            Button {
                                viewModel.dismissOverCapBanner(fund: over.fund, overspend: over.overspend)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(DesignTokens.muted)
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss this notice.")
                        }
                        .padding(12)
                        .background(DesignTokens.errorBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(DesignTokens.errorBorder, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    // Dec 9, 2026 (owner — surplus destination): when a
                    // week-close surplus releases, Home says where it went
                    // — the amount and the destination, never silently.
                    // Only the newest undismissed notice shows; dismissing
                    // it reveals the next. Same shape as the late-charge
                    // banner above: tappable text + chevron, X, matched
                    // 28×28 frames, brand-blue info style. Tap opens the
                    // destination fund — the Funds tab on that fund, or the
                    // event fund's transactions, like tapping that fund's
                    // card. There is no over-cap banner in this base (it
                    // lands with build 160); when it does, it sits between
                    // the late-charge banner and this one.
                    if refundBanner == nil, moneyMoveGroups.isEmpty, let notice = viewModel.surplusNotices.first {
                        HStack(alignment: .top, spacing: 8) {
                            Button {
                                switch notice.destination {
                                case .debt:
                                    appState.openFund(.debt)
                                case .extraSpending:
                                    appState.openFund(.fund)
                                case .tzedaka:
                                    appState.openFund(.charity)
                                case .eventFund:
                                    if let fundId = notice.destinationFundId {
                                        appState.showFundTransactions(.eventFund(id: fundId, name: notice.destinationName))
                                    } else {
                                        appState.openFund(.fund)
                                    }
                                }
                            } label: {
                                HStack(alignment: .center, spacing: 8) {
                                    Text(notice.bannerText)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(DesignTokens.primary)
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(DesignTokens.muted)
                                        .frame(width: 28, height: 28)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(notice.bannerText) Tap to view the fund.")
                            Button {
                                Task { await viewModel.dismissSurplusNotice(notice) }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(DesignTokens.muted)
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss this notice.")
                        }
                        .padding(12)
                        .background(DesignTokens.infoBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(DesignTokens.primary.opacity(0.35), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    if let gmailError {
                        Button {
                            // One tap to the Reconnect button
                            // (Dec 31, 2026): Connections inside
                            // Settings, not the hub.
                            appState.openSettings(section: .connections)
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Text(gmailError)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(DesignTokens.errorText)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text("Reconnect")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(DesignTokens.primary)
                            }
                            .padding(12)
                            .background(DesignTokens.errorBackground)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(DesignTokens.errorBorder, lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(gmailError) Tap to reconnect your email.")
                    }
                }
                .background(bannerSlotHeightProbe)
                // Walkthrough anchor (Dec 17, 2026): the banner
                // stack itself — in demo mode the unlinked-refund
                // banner is always here, so the step spotlights a
                // real banner instead of pointing at empty space.
                .tourAnchor(.homeBanner, tour: appState.tour)
                .id(TourAnchor.homeBanner)
            }
            // Build 64 (F-40 follow-up): Simple is the Home —
            // the stored `homeLayout` is ignored, so nobody is
            // stuck on Classic now that the Settings switch is
            // gone (see the note above).
            simpleContent
            // Owner, Nov 29, 2026 — an active event fund pops up
            // on Home as soon as it exists, like on Funds. It
            // lives inside `aboveContent` so its height is
            // measured and the fitted Recent count shrinks to
            // make room — Home stays non-scrollable, exactly the
            // rows that fit. Only while active; nothing when
            // there is no fund.
            eventFundRows
            // Build 64 (F-18): Past Weeks as a VISIBLE
            // destination from Home — it used to hide behind
            // the Spending card's chevron (the Weekly sheet)
            // and behind the Transactions "More" menu. A
            // quiet white row, like the quiet fund rows, so
            // closed weeks are one tap away from Home.
            pastWeeksButton
            recentHeader
        }
        // Banner slot (Dec 16, 2026): the settle swap animates
        // only when the slot decision changes — a same-height
        // skeleton→banner swap does not move at all, and a
        // collapse (banner resolved since last load) or a
        // genuinely new banner glides instead of bumping. The
        // measured stack height is recorded once settled, as
        // the next cold load's reserve.
        .animation(.easeInOut(duration: 0.25), value: bannerSlotContent)
        .onPreferenceChange(BannerSlotHeightKey.self) { height in
            viewModel.recordBannerSlotHeight(height)
        }
    }

    /// The "Recent Transactions" header (title + See All). Lives
    /// in `aboveContent` so its height is part of the measured
    /// above height. No bottom padding — the outer 16pt gap to
    /// the rows IS the header-to-first-row gap (was 6pt bottom
    /// padding + 10pt section spacing = 16pt; Build 36, Nov 16,
    /// 2026 — the header sat almost on top of the first row).
    private var recentHeader: some View {
        HStack {
            Text("Recent Transactions")
                .font(.system(size: 22, weight: .bold))
            Spacer()
            Button("See All") { appState.showAllTransactions() }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DesignTokens.primary)
        }
    }

    /// The Recent row list: skeletons while loading, the error
    /// box on failure, the loaded rows (exactly `count`), or the
    /// empty line. `count` is the fitted count (see
    /// fittedRowCount) — ONE count for skeleton and loaded, so
    /// they match exactly and the page never shrinks or grows
    /// when the rows land. Both lists use a 10pt-spaced stack of
    /// 44pt rows (54pt pitch), so skeleton and loaded occupy
    /// exactly the same height. (The old fixed 10 came from
    /// Nov 15, 2026, when three rows left empty white space
    /// below while loading.)
    @ViewBuilder
    private func recentRows(count: Int) -> some View {
        switch viewModel.recent {
        case .loading:
            // Shimmer skeletons shaped like the loaded rows —
            // no spinner, no "Loading…" line (owner loading
            // language, Nov 12, 2026).
            VStack(alignment: .leading, spacing: 10) {
                ForEach(0..<count, id: \.self) { _ in TransactionRowSkeleton() }
            }
            .accessibilityLabel("Loading recent transactions")
        case .failed(let error):
            if error == .sessionExpired {
                ErrorBox("Your sign-in expired — sign in again to see transactions.")
                Button("Sign In Again") { appState.showSessionExpired() }
                    .buttonStyle(PrimaryButtonStyle())
            } else {
                // Dec 14, 2026: one quiet line — the Home banner
                // carries the failure and the Try Again. Cached
                // rows never reach here (a failed refresh keeps
                // them on screen).
                Text("Couldn't load recent transactions.")
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.muted)
            }
        case .loaded(let rows):
            if rows.isEmpty {
                Text("No transactions yet.")
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.muted)
            } else {
                // The fitted prefix (owner, Nov 26, 2026): the
                // view model keeps the whole fetched page, so
                // rotating the iPad re-slices the already-loaded
                // rows — no refetch.
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(rows.prefix(count))) { row in
                        recentRow(row)
                    }
                }
            }
        }
    }

    /// The height probe for the above content (see
    /// HomeAboveHeightKey): the above block reports its own
    /// height; the key's reduce takes the max. Same pattern as
    /// twoColumnHeightProbe.
    private var aboveHeightProbe: some View {
        GeometryReader { proxy in
            Color.clear.preference(key: HomeAboveHeightKey.self, value: proxy.size.height)
        }
    }

    /// The banner stack's height probe (Dec 16, 2026 — see
    /// `BannerSlot`): the settled stack reports its laid-out
    /// height, recorded as the next cold load's reserve so the
    /// banners swap in without moving the hero. Same pattern as
    /// aboveHeightProbe.
    private var bannerSlotHeightProbe: some View {
        GeometryReader { proxy in
            Color.clear.preference(key: BannerSlotHeightKey.self, value: proxy.size.height)
        }
    }

    /// The height probe for the viewport (see
    /// HomeViewportHeightKey): the ScrollView's background
    /// reports the ScrollView's frame height — the tab content
    /// area. Same pattern as aboveHeightProbe.
    private var viewportHeightProbe: some View {
        GeometryReader { proxy in
            Color.clear.preference(key: HomeViewportHeightKey.self, value: proxy.size.height)
        }
    }

    private func recentRow(_ row: Transaction) -> some View {
        // The amount uses the one shared kind rule
        // (TransactionFormatting.amountDisplay): money in deep blue
        // with "+", charity blue, transfers / payments / trashed
        // rows grey, spending ink, event-fund charges gold — never
        // red. The "· Fund" label names the fund a row is tagged
        // to, the same label the Transactions list shows (owner,
        // Dec 1, 2026).
        let display = TransactionFormatting.amountDisplay(for: row)
        return Button {
            // Tapping a row jumps to Transactions and expands that
            // row's detail (filters/search cleared first, by the
            // Transactions screen when it consumes the jump). Build
            // 77: if the row is not in the loaded page (e.g. the
            // user was viewing a past week), the jump reloads the
            // full list and expands it — it no longer gives up
            // with a "not in the loaded list" toast.
            appState.jumpToTransaction(row.id)
        } label: {
            HStack(spacing: 12) {
                TransactionIconView(
                    merchant: row.merchant,
                    institutionName: row.cardSuffix == "0000"
                        ? nil : viewModel.institutionBySuffix[row.cardSuffix],
                    // Build 53 (owner, Nov 21, 2026): only a bank
                    // row (transfer / card payment) keeps the bank
                    // logo — an unmapped merchant gets the monogram,
                    // never the bank logo.
                    isBankRow: row.kind == .transfer || row.kind == .payment,
                    p2pMethod: row.p2pMethod, plaidLogoURL: row.plaidLogoURL)
                VStack(alignment: .leading, spacing: 2) {
                    Text(TransactionFormatting.rowTitle(for: row, rules: viewModel.merchantRules, aliases: viewModel.merchantAliases))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                    HStack(spacing: 6) {
                        StatePill(row)
                        // Event funds (owner, Dec 1, 2026): the
                        // small label for which fund the row is on
                        // — the same "· Fund" wording, size, and
                        // grey as the Transactions list. Plain grey
                        // text like the other badges — no pill
                        // (owner, Nov 17, 2026 — Version A).
                        if let eventFundName = viewModel.eventFundName(for: row) {
                            Text("· \(eventFundName)")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(DesignTokens.muted)
                                .lineLimit(1)
                        }
                        // Split purchase (owner, Dec 1, 2026): the
                        // small "· Split" label, same grey as the
                        // fund label — the row keeps its total in
                        // Spending ink; the parts show in
                        // Transactions when the row is opened.
                        if !viewModel.splitParts(for: row).isEmpty {
                            Text("· Split")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(DesignTokens.muted)
                        }
                        Text("\(AppDates.relativeDay(row.date)) · \(cardLabel(row))")
                            .font(.system(size: 13))
                            .foregroundStyle(DesignTokens.muted)
                    }
                }
                Spacer()
                Text(display.text)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(display.color)
            }
            // Owner, Nov 25, 2026: rows were 22pt apart (10pt stack
            // gap + 6pt padding top and bottom) — too airy. 2pt
            // padding puts them ~14pt apart.
            .padding(.vertical, 2)
            // The whole row is the tap target (owner, Nov 25, 2026):
            // without this only the icon, name and amount register
            // taps — the empty space the Spacer opens up does not.
            // Same pattern as the Transactions list rows.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func cardLabel(_ row: Transaction) -> String {
        row.cardSuffix == "0000" ? "Cash / no card" : "••\(row.cardSuffix)"
    }

    // No Home footer: the "OnBudget · Last bank sync …" line was
    // removed (owner, Nov 11, 2026). The sync stamp lives once,
    // quietly, under Automatic Sync in Settings
    // (ConnectedAccountsView).
}

// MARK: - Home sheets' fund forms (build 65)
//
// The Weekly and Tzedaka sheets reuse the Funds page's own forms
// (Adjust This Week's Budget, Add to Tzedaka, Record a Gift) —
// the forms live in FundsRulesView / FundsView /
// CharityIncomeForm and take a FundsViewModel, which Home does not
// own. The sheets build one lazily from the same
// FundsContext the shell builds for the Funds tab
// (AppShellView), refresh it once so the forms' previews and
// balances load (base allowance, charity Available), and forward
// its toast to the one root toast, exactly like FundsView does —
// so a form's success message is never lost inside a sheet.
// The view model is created once per sheet presentation and kept
// in the sheet's @State; its refresh only fills its own figures,
// so the sheet's onChanged hook refreshes Home after a form
// closes, or Home would keep showing pre-action numbers.

// @MainActor (build 65 fix): AppViewModel's householdId / role /
// fundNames and FundsViewModel.init are main-actor-isolated, and
// a free function is nonisolated by default — the archive failed
// to compile until this was marked @MainActor. All call sites are
// SwiftUI view code (already main actor), so the call stays
// synchronous.
@MainActor
private func makeFundsViewModel(appState: AppViewModel) -> FundsViewModel? {
    guard let householdId = appState.householdId,
          let role = appState.role,
          let userId = appState.activeClient.currentSession?.user.id else { return nil }
    let viewModel = FundsViewModel(context: FundsContext(
        client: appState.activeClient, householdId: householdId, role: role, userId: userId))
    viewModel.loadsReviewOnRefresh = false
    viewModel.onWeekMathChanged = { [weak appState] in appState?.requestWeekRecompute() }
    viewModel.fundNames = appState.fundNames
    return viewModel
}

/// One tappable action row inside a Home sheet (build 65, owner
/// Nov 23, 2026 — items 4–5): a real row, not a big button and
/// not bare text — icon in the action's colour, title + subline,
/// faint chevron, 56pt minimum height, the whole row tappable.
/// Rows (not more big buttons) so the extra actions never clash
/// with the sheet's solid-blue primary / grey Close pair and
/// never break the button rule.
private struct SheetActionRow: View {
    let icon: String?
    /// A custom drawn glyph, used instead of `icon` when set
    /// (build 68, item 11: the calculator glyph, which no SF
    /// Symbol renders reliably on device).
    let glyph: AnyView?
    let iconColor: Color
    let title: String
    let subtitle: String
    let action: () -> Void

    /// The usual row, with an SF Symbol icon.
    init(icon: String, iconColor: Color, title: String, subtitle: String, action: @escaping () -> Void) {
        self.icon = icon
        self.glyph = nil
        self.iconColor = iconColor
        self.title = title
        self.subtitle = subtitle
        self.action = action
    }

    /// A row with a custom drawn glyph instead of an SF Symbol.
    /// The glyph is drawn in `iconColor` by its caller, so the
    /// row still reads as one consistent list (item 10).
    init(glyph: AnyView, iconColor: Color, title: String, subtitle: String, action: @escaping () -> Void) {
        self.icon = nil
        self.glyph = glyph
        self.iconColor = iconColor
        self.title = title
        self.subtitle = subtitle
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let glyph {
                    glyph
                        .frame(width: 22, height: 22)
                } else if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(iconColor)
                        .frame(width: 22, height: 22)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.muted)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(hex: "#c3cad2"))
            }
            .frame(minHeight: 56)
            .padding(.vertical, 8)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(subtitle)")
    }
}

/// The hairline divider between two sheet action rows, matching
/// the quiet card's divider on Home. Shared (build 67): the
/// Expenses list uses the same divider between its rows.
struct SheetActionDivider: View {
    var body: some View {
        Rectangle()
            .fill(DesignTokens.track)
            .frame(height: 0.5)
            .padding(.horizontal, 16)
    }
}

// MARK: - Weekly sheet

/// Weekly sheet (CLONE_SPEC §14, live.js:3457-3500). Opened by
/// tapping the hero number. Seven rows reconciling top-to-bottom
/// (owner, Dec 14, 2026): Weekly Allowance (the set allowance),
/// Added Allowance (signed, only when non-zero), Set Aside (ONE
/// combined line for debt payment + Extra Spending, only when
/// > 0 — the ⓘ opens the breakdown popup), Available to Spend
/// (bold subtotal), Spent, Balance, then the Purchases
/// count. No explainer line under the header (owner,
/// Nov 12 2026): the "Pending transactions are included and
/// marked." line crowded the header, and pending state is already
/// marked on the rows. Show Transactions stands alone, full
/// width (build 70, items 2+5: the Close beside it is gone).
/// iPad: 600pt wide, centred
/// (detents + fixed width in the regular size
/// class); iPhone: full-width.
public struct WeeklySheet: View {
    let week: WeekResult
    let baseAllowanceCents: Int?
    let purchasesThisWeek: Int?
    @ObservedObject var appState: AppViewModel
    /// Build 65: run after a form sheet opened from here closes,
    /// so Home reloads the changed week numbers (the Funds view
    /// model refreshes only its own figures). Home passes its own
    /// refresh; nil keeps the old behaviour.
    var onChanged: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    /// Build 65 (owner, Nov 23, 2026 — item 4): the action rows
    /// below the numbers — Adjust This Week's Budget, Weekly
    /// Budget Calculator. (The Recurring Expenses row is gone —
    /// owner, Nov 26, 2026: its content already lives inside the
    /// Calculator, whose rows now open the editor directly.)
    /// Build 68 (item 29): Top Up Budget + Set This Week's
    /// Budget merged into the one Adjust This Week's Budget sheet.
    @State private var showAdjustWeeklyBudget = false
    @State private var showCalculator = false
    /// Owner, Nov 26, 2026: "Set New Allowance" — the direct way
    /// to set the ongoing/base weekly allowance from this popup
    /// (Adjust is temporary only; the Calculator is a detour).
    /// Opens SetBaseAllowanceSheet below.
    @State private var showSetBaseAllowance = false
    /// The Funds view model the Adjust This Week's Budget form
    /// needs (see the note above the Weekly sheet section). Built
    /// lazily, once per presentation.
    @State private var fundsViewModel: FundsViewModel?

    public init(week: WeekResult, baseAllowanceCents: Int?, purchasesThisWeek: Int?, appState: AppViewModel, onChanged: (() -> Void)? = nil) {
        self.week = week
        self.baseAllowanceCents = baseAllowanceCents
        self.purchasesThisWeek = purchasesThisWeek
        self.appState = appState
        self.onChanged = onChanged
    }

    /// Build 66 (owner, Nov 23, 2026 — item 5): the numbers as
    /// one list for the numbers card below — the seven rows from
    /// `WeekResult.sheetRows` (owner, Dec 14, 2026) plus the
    /// Purchases count — so the card can lay them out with
    /// hairline dividers like the actions card.
    /// Signed rows print their sign (+$215.81 Added, −$203.95 Set
    /// Aside) so $400.00 + $215.81 − $203.95 = $411.86 Available to
    /// Spend adds up on sight. Purchases
    /// is a count, not money — same row shape, no dollar sign
    /// (owner, Nov 14, 2026).
    private var weeklyNumbersRows: [(label: String, value: String, detail: String?, isSubtotal: Bool, isNegative: Bool)] {
        var rows = week.sheetRows(
            baseAllowanceCents: baseAllowanceCents,
            fundName: FundSectionID.fund.displayName(customNames: appState.fundNames)
        ).map { row in
            (label: row.label, value: row.displayValue, detail: row.detail,
             isSubtotal: row.isSubtotal, isNegative: row.isNegative)
        }
        if let purchases = purchasesThisWeek {
            rows.append((label: "Purchases", value: String(purchases), detail: nil,
                         isSubtotal: false, isNegative: false))
        }
        return rows
    }

    /// Every row carries the same ⓘ (owner, Dec 9, 2026): the
    /// row is tappable, and the ⓘ signals it — tapping the row
    /// or the icon opens that row's info popup. The popup
    /// content is built by the shared `RowInfo` factory, so the
    /// sheet and the Funds breakdown can never disagree.
    @State private var showingRowInfo: RowInfoContent?

    /// The Funds view model, built on first need (see
    /// makeFundsViewModel). Nil only before the household is
    /// known — in practice never while Home is showing.
    private func ensureFundsViewModel() -> FundsViewModel? {
        if let fundsViewModel { return fundsViewModel }
        guard let viewModel = makeFundsViewModel(appState: appState) else { return nil }
        fundsViewModel = viewModel
        return viewModel
    }

    private func syncCalculatorForTour() {
        guard appState.tour.isActive || appState.tourSheet == nil else { return }
        // Never present the manual nested cover during the
        // tour: WeeklySheet.body swaps the Calculator into
        // this presentation for Calculator steps. The nested
        // cover was the Dec 17, 2026 bug — it opened, went
        // back to Weekly Allowance, and the overlay was lost
        // because no container owned the Calculator step.
        showCalculator = false
    }

    private var tourCalculatorActive: Bool {
        appState.tour.isActive && appState.tour.currentStep.sheet == .calculator
    }

    public var body: some View {
        Group {
            if tourCalculatorActive {
                tourCalculatorContent
            } else {
                weeklyContent
            }
        }
        .onChange(of: appState.tourSheet) { _, _ in syncCalculatorForTour() }
        .onChange(of: appState.tour.stepIndex) { _, _ in syncCalculatorForTour() }
    }

    @ViewBuilder
    private var tourCalculatorContent: some View {
        Group {
            if let householdId = appState.householdId, let fundsViewModel {
                WeeklyBudgetCalculatorSheet(
                    householdId: householdId,
                    charityName: FundSectionID.charity.displayName(customNames: appState.fundNames),
                    fundName: FundSectionID.fund.displayName(customNames: appState.fundNames),
                    viewModel: fundsViewModel,
                    appState: appState,
                    // The explainer card owns Back / Skip /
                    // Next; the Calculator X is under the
                    // interaction blocker during the tour.
                    onClose: {}
                )
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(DesignTokens.background)
            }
        }
        .task { _ = ensureFundsViewModel() }
    }

    private var weeklyContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Build 70, items 2+5 (owner, Nov 24, 2026): the
            // dismiss is the top-left X in the SheetHeader +
            // swipe-right (the header carries the gesture) — the
            // bottom "Close" next to "Show Transactions" is gone
            // (it duplicated the dismiss). The Nov 12 single-
            // dismiss-control decision is superseded by the
            // back-button-on-every-popup rule.
            SheetHeader(title: "Weekly Allowance", onClose: { dismiss() })
            // No explainer line here (owner, Nov 12 2026): the
            // "Pending transactions are included and marked." line
            // crowded the header. Pending state is already marked
            // on the rows themselves, so nothing replaces it.
            // Seven rows (owner, Dec 14, 2026 — one calculation
            // from the set allowance): Weekly Allowance, Added
            // Allowance, Set Aside, Available to Spend, Spent,
            // Balance, Purchases. Every row carries the ⓘ.
            // Build 66 (owner, Nov 23, 2026 — item 5): the numbers
            // live on a white card matching the actions card below
            // — plain rows on the sheet background read as
            // background noise, not part of the centerpiece. Same
            // card treatment (white, 12pt radius, hairline
            // #e5e7eb border, fund shadow) and hairline dividers
            // between the rows, so the two halves read as one sheet.
            // Build 67 (owner, Nov 23, 2026 — "way too crammed and
            // claustrophobic"): the rows get real air — 10pt
            // vertical padding per row and 16pt inside the card —
            // so the card breathes instead of packing the figures.
            VStack(spacing: 0) {
                ForEach(weeklyNumbersRows.indices, id: \.self) { index in
                    let row = weeklyNumbersRows[index]
                    // Owner, Dec 9, 2026: every row carries the
                    // same ⓘ, and the whole row is tappable — the
                    // icon signals it. Owner, Dec 14, 2026: the
                    // ⓘ sits BEFORE the label ("ⓘ Set Aside …
                    // −$203.95") so the six icons form one
                    // uniform column and every label starts at
                    // the same x — after the label, each icon
                    // landed wherever that label's length put
                    // it. Still never after the amount on the
                    // right — "$203.95 ⓘ" reads as the icon
                    // belonging to the amount and looks wrong
                    // (Dec 4, 2026). InfoFirstLabel carries the
                    // 44×44 tap area in an overlay, so every row
                    // stays one line of text tall and all six
                    // rows are exactly the same height. The Set
                    // Aside split lives in the popup, never as a
                    // second line under the row.
                    HStack {
                        InfoFirstLabel(spacing: 4,
                                       action: { showingRowInfo = RowInfo.content(label: row.label, value: row.value, week: week, fundNames: appState.fundNames) },
                                       accessibilityLabel: "About \(row.label)") {
                            Text(row.label)
                                .font(.system(size: 15, weight: row.isSubtotal ? .bold : .regular))
                        }
                        Spacer()
                        Text(row.value)
                            .font(.system(size: 15, weight: row.isSubtotal ? .bold : .semibold))
                            .foregroundStyle(row.isNegative ? DesignTokens.errorText : DesignTokens.ink)
                    }
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                    .onTapGesture { showingRowInfo = RowInfo.content(label: row.label, value: row.value, week: week, fundNames: appState.fundNames) }
                    if index < weeklyNumbersRows.count - 1 {
                        SheetActionDivider()
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .background(DesignTokens.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(DesignTokens.border, lineWidth: 1)
            )
            .fundCardShadow()
            .sheet(item: $showingRowInfo) { content in
                RowInfoSheet(content: content) { showingRowInfo = nil }
            }
            // Walkthrough anchors (Nov 26, 2026): the numbers
            // card — the weeklyNumbers step and the weekClose
            // step both point here. The sheet fits without
            // scrolling, so no scroll-to is needed.
            .tourAnchor(.weeklyNumbers, tour: appState.tour)
            .id(TourAnchor.weeklyNumbers)
            // Build 65 (owner, Nov 23, 2026 — item 4): the sheet
            // used to end at the numbers with dead space below —
            // the week actions live here now, as tappable ROWS in
            // one white card (not more big buttons, so they never
            // clash with the solid-blue Show Transactions button
            // below and never break the button rule).
            // Adjust This Week's Budget is admin-only (the Funds
            // page gates it the same way); the Calculator is
            // local-only and stays visible to every role. Each row
            // opens the Funds page's own form — no logic is
            // duplicated here. The card renders only when it holds
            // at least one row (admin rows, or the
            // calculator for every role) — never an empty white card.
            if appState.isAdmin || appState.householdId != nil {
                weeklyActionsCard
            }
            Button("Show Transactions") {
                // Owner, Nov 26, 2026: do NOT navigate here — the
                // tab switch must wait until this sheet is fully
                // dismissed, or the sheet lingers over the new tab
                // (see AppState.pendingSheetShowTransactions).
                // Record the intent, dismiss, and the sheet's
                // onDismiss navigates once it is gone.
                appState.pendingSheetShowTransactions = .week(week.weekStart)
                dismiss()
            }
            .buttonStyle(PrimaryButtonStyle())
            .padding(.top, 8)
            // Footnote only (owner, Nov 12 2026): the header explainer
            // line was removed, but its second sentence explains why
            // the Spent figure excludes unlinked refunds above this
            // week's spending, so it survives here at the bottom,
            // small and muted, only when it applies.
            if week.unlinkedExcessCents != 0 {
                Text("Refund held \(MoneyFormat.string(cents: week.unlinkedExcessCents)): unlinked refund money above this week's spending, not counted yet. Link it to a purchase or choose where it goes in Review.")
                    .font(.system(size: 12))
                    .foregroundStyle(DesignTokens.muted)
            }
            // Build 43 (owner, Nov 17, 2026 — item 18): the trailing
            // Spacer top-anchors the content in the full-screen
            // cover — it already did this in the detent sheet, and
            // it is what keeps the rows at the top now.
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 24)
        // iPad width (owner, Nov 12 2026): a fixed 600pt width here
        // widens the popup on iPad (regular size class) instead of
        // the system ~540pt form sheet. On iPhone (compact) no width
        // is fixed and the popup stays full-width.
        .popupSheetWidth()
        // Build 65: load the Funds figures the forms need (base
        // allowance for the Temporary Allowance preview); forward
        // the forms' toasts to the one root toast, like FundsView.
        // Targeted (Dec 15, 2026): allowance + this week's
        // figures only — the Calculator loads its own data on
        // open (ensureCalculatorDataLoaded), so the sheet no
        // longer pays the full Funds reload to appear.
        .task {
            if let viewModel = ensureFundsViewModel() {
                await viewModel.refreshTargeted([.allowance, .debtWeek])
            }
        }
        .onChange(of: fundsViewModel?.toast) { _, newValue in
            if let toast = newValue {
                appState.showToast(toast.message, kind: toast.kind)
                fundsViewModel?.toast = nil
            }
        }
        // Adjust This Week's Budget (FundsRulesView.
        // AdjustWeeklyBudgetSheet, build 68 item 29): Top Up
        // Budget + Set This Week's Budget merged into one sheet —
        // an Add / Set Total slider, wired to the existing Top Up
        // and Temporary Allowance operations. Refreshes Home on
        // dismiss, so the new total shows at once. A fitted sheet
        // (the detents live in the form itself).
        .sheet(isPresented: $showAdjustWeeklyBudget, onDismiss: { onChanged?() }) {
            if let fundsViewModel {
                AdjustWeeklyBudgetSheet(viewModel: fundsViewModel, onClose: { showAdjustWeeklyBudget = false })
                    // Build 68 (item 6): a light airy sheet — white
                    // presentation background, so the sheet sits
                    // bright against a lighter backdrop.
                    .presentationBackground(DesignTokens.surface)
            }
        }
        // Owner, Nov 26, 2026: "Set New Allowance" — the direct
        // way to set the base weekly allowance going forward.
        // Refreshes Home on dismiss (like the Adjust sheet), so
        // the new Allowance figure shows at once. The toast
        // ("Allowance saved.") rides the funds view model's toast
        // forwarding above.
        .sheet(isPresented: $showSetBaseAllowance, onDismiss: { onChanged?() }) {
            if let fundsViewModel {
                SetBaseAllowanceSheet(viewModel: fundsViewModel, currentBaseCents: baseAllowanceCents, onClose: { showSetBaseAllowance = false })
                    .presentationBackground(DesignTokens.surface)
            }
        }
        // Weekly Budget Calculator (FundsView.
        // WeeklyBudgetCalculatorSheet): the existing calculator,
        // reused as-is — local-only, suggestion-only, no server
        // write, so no Home refresh on dismiss. Build 67: the
        // Calculator reads its recurring costs from the tagged
        // expenses (the sheet's Funds view model loads them) —
        // the LIVE ones only, so an expense in the Trash stops
        // counting at once.
        // Manual use only: the tour swaps the Calculator
        // into this presentation (see body above) and never
        // drives this nested cover.
        .fullScreenCover(isPresented: $showCalculator) {
            // Build 69: the Calculator needs a view model (its
            // `@ObservedObject` cannot wrap an Optional), so the
            // cover unwraps `ensureFundsViewModel()` alongside the
            // household id — nil only before the household is
            // known, in practice never while Home is showing.
            if let householdId = appState.householdId, let fundsViewModel = ensureFundsViewModel() {
                WeeklyBudgetCalculatorSheet(
                    householdId: householdId,
                    charityName: FundSectionID.charity.displayName(customNames: appState.fundNames),
                    fundName: FundSectionID.fund.displayName(customNames: appState.fundNames),
                    viewModel: fundsViewModel,
                    appState: appState,
                    onClose: { showCalculator = false }
                )
            }
        }
    }

    /// The week-action rows (build 65, item 4): Adjust This
    /// Week's Budget for admins (build 68, item 29 — Top Up
    /// Budget + Set This Week's Budget merged into one sheet)
    /// and the Weekly Budget Calculator for every role. (The
    /// Recurring Expenses row is gone — owner, Nov 26, 2026:
    /// its content already lives inside the Calculator, whose
    /// rows now open the editor directly.) When the Funds view
    /// model cannot be built (household not yet known — in
    /// practice never while Home is showing), the admin row falls
    /// back to the Spending fund on the Funds page, where the
    /// same action lives; the sheet itself never strands the
    /// user. The divider sits between the two rows, so a member
    /// (no Adjust row) sees no stray divider at the top of the
    /// card.
    /// Build 68 (item 10): all the row icons share one colour —
    /// brand blue — so the card reads as one consistent list.
    private var weeklyActionsCard: some View {
        VStack(spacing: 0) {
            if appState.isAdmin {
                SheetActionRow(
                    icon: "slider.horizontal.3",
                    iconColor: DesignTokens.primary,
                    title: "Adjust This Week's Allowance",
                    subtitle: "Add a one-time amount or set a new total"
                ) {
                    if ensureFundsViewModel() != nil {
                        showAdjustWeeklyBudget = true
                    } else {
                        dismiss()
                        appState.openSpendingFund()
                    }
                }
                // Walkthrough anchor (Nov 26, 2026): the Adjust
                // row — admin-only, so the step is skipped for
                // members (see isSkippable).
                .tourAnchor(.weeklyAdjust, tour: appState.tour)
                .id(TourAnchor.weeklyAdjust)
                // Owner, Nov 26, 2026: "Set New Allowance" — the
                // direct way to set the ongoing/base weekly
                // allowance going forward (permanent, not a
                // temporary override). Adjust above is temporary
                // only; the Calculator below is a detour for just
                // changing the amount. Admin-only, like Adjust.
                SheetActionDivider()
                SheetActionRow(
                    icon: "dollarsign.circle",
                    iconColor: DesignTokens.primary,
                    title: "Set New Allowance",
                    subtitle: "Change the weekly amount going forward"
                ) {
                    if ensureFundsViewModel() != nil {
                        showSetBaseAllowance = true
                    } else {
                        dismiss()
                        appState.openSpendingFund()
                    }
                }
                // Walkthrough anchor (Nov 26, 2026): the Set New
                // Allowance row — admin-only, like Adjust above.
                .tourAnchor(.weeklySetNew, tour: appState.tour)
                .id(TourAnchor.weeklySetNew)
            }
            if appState.isAdmin && appState.householdId != nil {
                SheetActionDivider()
            }
            if appState.householdId != nil {
                SheetActionRow(
                    // Build 68 (item 11): the "calculator" SF
                    // Symbol renders NOTHING on device (verified
                    // build 66), and the ± glyph (plus.
                    // forwardslash.minus) did not read as a
                    // calculator — this row now uses the same
                    // shape-drawn CalculatorGlyph as the Funds
                    // Calculate button, which cannot fail to
                    // resolve.
                    glyph: AnyView(CalculatorGlyph(size: 20, color: DesignTokens.primary)),
                    iconColor: DesignTokens.primary,
                    title: "Weekly Allowance Calculator",
                    subtitle: "Work out the right weekly amount"
                ) {
                    showCalculator = true
                }
                // Walkthrough anchor (Nov 26, 2026): the
                // Calculator row — the step that leads into the
                // Funds Calculator section.
                .tourAnchor(.weeklyCalcRow, tour: appState.tour)
                .id(TourAnchor.weeklyCalcRow)
            }
        }
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
        .fundCardShadow()
    }

}

/// Set the BASE weekly allowance, from the Weekly sheet (owner,
/// Nov 26, 2026 — "Set New Allowance"): the direct way to set the
/// ongoing weekly allowance going forward. "Adjust This Week's
/// Allowance" is temporary only (a one-time add or a 1–4 week
/// total) and the Calculator is a detour for just changing the
/// amount. A $ field prefilled with the current base, a confirm
/// (the same "Change Allowance" wording as the Funds page's
/// editor), and the existing `setBaseAllowance` operation — the
/// same RPC the Funds page uses. Admin-only (the row only renders
/// for admins). The "Allowance saved." toast rides the funds view
/// model's toast forwarding, and the sheet's onDismiss refreshes
/// Home so the new Allowance figure shows at once.
private struct SetBaseAllowanceSheet: View {
    let viewModel: FundsViewModel
    let currentBaseCents: Int?
    let onClose: () -> Void
    @State private var amountText: String
    @State private var showConfirm = false
    @State private var error: String? = nil

    init(viewModel: FundsViewModel, currentBaseCents: Int?, onClose: @escaping () -> Void) {
        self.viewModel = viewModel
        self.currentBaseCents = currentBaseCents
        self.onClose = onClose
        self._amountText = State(initialValue: currentBaseCents.map { String(format: "%.2f", Double($0) / 100) } ?? "")
    }

    /// The typed amount in cents, nil unless a valid amount above $0.
    private var newCents: Int? {
        guard let cents = MoneyFormat.parseDollarsStrict(amountText), cents > 0 else { return nil }
        return cents
    }

    /// The confirm message, mirroring the Funds page's "Change
    /// Allowance" dialog: old → new when there is a current base,
    /// otherwise just the new amount. Same wording, same "does not
    /// rewrite closed weeks" line.
    private var confirmMessage: String {
        if let old = currentBaseCents, let cents = newCents {
            return "Change the weekly allowance from \(MoneyFormat.formatCents(old)) to \(MoneyFormat.formatCents(cents))?\nThis applies from the current week onward. It does not rewrite closed weeks."
        } else if let cents = newCents {
            return "Set the weekly allowance to \(MoneyFormat.formatCents(cents))?\nThis applies from the current week onward. It does not rewrite closed weeks."
        }
        return ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: "Set New Allowance", onClose: onClose)
            FundsMuted("This sets the weekly allowance going forward. It applies from the current week onward and does not rewrite closed weeks.")
            DollarTextField(text: $amountText, placeholder: "0.00", maxWidth: .infinity, minHeight: 52)
            if let error {
                FundsErrorBox(error)
            }
            FundsPrimaryButton("Set Allowance", isBusy: viewModel.busyAction == "base-allowance") {
                guard let cents = newCents else {
                    error = "Enter a valid amount (empty is not 0)."
                    return
                }
                if cents == currentBaseCents {
                    error = "That is already the weekly allowance."
                    return
                }
                error = nil
                showConfirm = true
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 24)
        // iPad width, like the Weekly sheet: a fixed 600pt width
        // in the regular size class, full-width on iPhone.
        .popupSheetWidth()
        .appConfirmDialog(isPresented: $showConfirm, title: "Change Allowance", message: confirmMessage, primaryTitle: "Change Allowance", secondaryTitle: "Keep Current") {
            Task {
                if let cents = newCents {
                    await viewModel.setBaseAllowance(cents: cents)
                    onClose()
                }
            }
        }
    }
}

// MARK: - Tzedaka sheet (build 65, owner Nov 23, 2026 — item 5)
//
// Opened by tapping the Tzedaka card on Home. Mirrors the Weekly
// Budget sheet's structure and fitted full-screen presentation:
// the Tzedaka numbers (Available / Given / Pending / Total), the
// two Tzedaka actions as tappable rows (Add to Tzedaka + Record a
// Gift — Record Income is NOT here; it lives in the "+ Add" flow),
// then the Show Transactions button, full width (build 70,
// items 2+5: the Close beside it is gone — the SheetHeader X +
// swipe dismiss).
// The actions are rows, not more big buttons, for the same reason
// as the Weekly sheet's rows: the sheet already has its
// solid-blue / grey button pair, and two more full-width buttons
// would put two solid blues in one sheet.

public struct TzedakaSheet: View {
    let summary: CharitySummary
    @ObservedObject var appState: AppViewModel
    /// Build 65: run after a form sheet opened from here closes,
    /// so Home reloads the changed charity numbers. Home passes
    /// its own refresh; nil keeps the sheet self-contained.
    var onChanged: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var showAddToCharity = false
    /// The Funds view model the Add to Tzedaka / Record a Donation
    /// forms need (see the note above the Weekly sheet section).
    /// Built lazily, once per presentation.
    @State private var fundsViewModel: FundsViewModel?

    public init(summary: CharitySummary, appState: AppViewModel, onChanged: (() -> Void)? = nil) {
        self.summary = summary
        self.appState = appState
        self.onChanged = onChanged
    }

    private var charityName: String {
        FundSectionID.charity.displayName(customNames: appState.fundNames)
    }

    /// The Funds view model, built on first need (see
    /// makeFundsViewModel). Nil only before the household is
    /// known — in practice never while Home is showing.
    private func ensureFundsViewModel() -> FundsViewModel? {
        if let fundsViewModel { return fundsViewModel }
        guard let viewModel = makeFundsViewModel(appState: appState) else { return nil }
        fundsViewModel = viewModel
        return viewModel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Build 70, items 2+5 (owner, Nov 24, 2026): the
            // dismiss is the top-left X in the SheetHeader +
            // swipe-right — the bottom "Close" is gone (see the
            // Weekly sheet note).
            SheetHeader(title: charityName, onClose: { dismiss() })
            // The Tzedaka numbers, in the same row shape as the
            // Weekly sheet's rows. All four always show — Available
            // is committed less Given less Pending, so the four
            // add up on sight.
            // Build 66 (owner, Nov 23, 2026 — item 7, "Same on
            // this page"): the numbers live on a white card
            // matching the actions card below, exactly like the
            // Weekly sheet's numbers card — plain rows on the
            // sheet background read as background noise, not part
            // of the centerpiece.
            // Build 67 (owner, Nov 23, 2026 — "way too crammed and
            // claustrophobic"): same air as the Weekly sheet's
            // numbers card — 10pt per row, 16pt inside the card.
            VStack(spacing: 0) {
                sheetRow(label: "Available", value: MoneyFormat.signedString(cents: summary.remainingCents))
                SheetActionDivider()
                sheetRow(label: "Given", value: MoneyFormat.string(cents: summary.givenCents))
                SheetActionDivider()
                sheetRow(label: "Pending", value: MoneyFormat.string(cents: summary.pendingGiftCents))
                SheetActionDivider()
                sheetRow(label: "Total", value: MoneyFormat.string(cents: summary.committedCents))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .background(DesignTokens.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(DesignTokens.border, lineWidth: 1)
            )
            .fundCardShadow()
            // Nov 26, 2026 (owner — Given did not match the
            // Transactions Tzedaka filter total): Given includes
            // off-card cash gifts, which have no transaction row,
            // and the filter total counts pending gifts too, so
            // it is HIGHER than Given (filter = Given − cash +
            // Pending). Say so here, only when there is an
            // off-card gift — the numbers themselves are unchanged.
            if summary.cashGiftCents > 0 {
                Text("Given includes \(MoneyFormat.formatCents(summary.cashGiftCents)) given off-card, with no transaction row — and the Transactions list total counts pending gifts too, so it is higher than Given.")
                    .font(.system(size: 13))
                    .foregroundStyle(DesignTokens.muted)
            }
            // The Tzedaka actions, as tappable rows (admin-only,
            // like the Funds page's Tzedaka card). Only these two:
            // Add to Tzedaka + Record a Donation. Record Income is
            // deliberately absent — it lives in the "+ Add" flow.
            if appState.isAdmin {
                tzedakaActionsCard
            }
            // Build 69 (owner, Nov 24, 2026): "Show Tzedaka
            // Transactions" wrapped to two lines — the label
            // was too long for the button. "Show Transactions"
            // is unambiguous here (this IS the Tzedaka sheet).
            // Build 70, items 2+5: the Close beside it is gone
            // (the SheetHeader X + swipe dismiss), so Show
            // Transactions stands alone, full width.
            Button("Show Transactions") {
                // Owner, Nov 26, 2026: do NOT navigate here — the
                // tab switch must wait until this sheet is fully
                // dismissed, or the sheet lingers over the new tab
                // (see AppState.pendingSheetShowTransactions).
                // Record the intent, dismiss, and the sheet's
                // onDismiss navigates once it is gone.
                // Build 65: the Tzedaka pre-filter — the list
                // lands on the rows behind these numbers (gifts
                // given + income rows that accrued charity, all
                // time), via the pending-charity handoff.
                appState.pendingSheetShowTransactions = .tzedaka
                dismiss()
            }
            .buttonStyle(PrimaryButtonStyle())
            .padding(.top, 8)
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 24)
        // iPad width, like the Weekly sheet: a fixed 600pt width
        // in the regular size class, full-width on iPhone.
        .popupSheetWidth()
        // Build 65: load the Funds figures the forms need (the
        // charity Available for the Record a Donation over-available
        // check); forward the forms' toasts to the one root toast,
        // like FundsView. Targeted (Dec 15, 2026): the history
        // the charity derivation reads + the charity inputs —
        // not every fund card.
        .task {
            if let viewModel = ensureFundsViewModel() {
                await viewModel.refreshTargeted([.transactions, .charity])
            }
        }
        .onChange(of: fundsViewModel?.toast) { _, newValue in
            if let toast = newValue {
                appState.showToast(toast.message, kind: toast.kind)
                fundsViewModel?.toast = nil
            }
        }
        // Build 68 (item 30): Add to Tzedaka + Record a Donation
        // merged into the one compact TzedakaActionSheet — the
        // Add / Record a Donation choice sits at the top of the
        // sheet itself, so the row opens the sheet in Add mode
        // and the user switches modes inside it. Refreshes Home
        // on dismiss, so the new Available shows at once. A
        // fitted sheet, not a full-screen cover (the detents live
        // in the form itself).
        // Build 77 (owner, Nov 25, 2026): the second row is
        // gone — both rows opened this same sheet, so one row
        // ("Add or Record a Donation") covers both actions.
        .sheet(isPresented: $showAddToCharity, onDismiss: { onChanged?() }) {
            if let fundsViewModel {
                TzedakaActionSheet(viewModel: fundsViewModel, fundName: charityName, initialMode: .add, onClose: { showAddToCharity = false })
                    // Build 68 (item 6): white presentation background.
                    .presentationBackground(DesignTokens.surface)
            }
        }
    }

    /// The Tzedaka action row (build 65, item 5; build 77,
    /// owner Nov 25, 2026 — one row, not two: both rows opened
    /// the same action sheet, which already switches modes
    /// inside it). When the Funds view model cannot be built
    /// (household not yet known — in practice never while Home
    /// is showing), the row falls back to the Tzedaka fund on
    /// the Funds page, where the same actions live; the sheet
    /// itself never strands the user.
    private var tzedakaActionsCard: some View {
        VStack(spacing: 0) {
            SheetActionRow(
                icon: "plus.circle",
                iconColor: DesignTokens.primary,
                title: "Add or Record a Donation",
                subtitle: "Add money to give, or record a donation given"
            ) {
                if ensureFundsViewModel() != nil {
                    showAddToCharity = true
                } else {
                    dismiss()
                    appState.openFund(.charity)
                }
            }
        }
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
        .fundCardShadow()
    }

    private func sheetRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 15))
            Spacer()
            Text(value)
                .font(.system(size: 15, weight: .semibold))
        }
        // Build 67 (owner, Nov 23, 2026 — "way too crammed and
        // claustrophobic"): 10pt of air per row, so the numbers
        // card breathes.
        .padding(.vertical, 10)
    }
}

// MARK: - Automatic money-move popup (owner, Dec 15, 2026)

/// The popup behind the Home money-move banner: every automatic
/// move of one week — what happened, the amount, from → to — plus
/// one button per rule setting that controls future occurrences
/// (change destination / edit / stop future, via the existing
/// controls on the fund cards) and Dismiss. Buttons are all the
/// same size, one line, and adjacent buttons never share a colour
/// (standing button rule; a two-option popup's buttons differ).
/// Closing with the X keeps the banner; Dismiss hides the week
/// for good. Changing a rule applies going forward — it never
/// undoes a move that already happened, and the popup says so.
/// Pressed feedback for Money Moved buttons (owner, Dec 18,
/// 2026 — View Charge looked clicked/dead): a clear press dip
/// that always resets on release, never a stuck clicked look.
private struct MoneyMovePopupButtonStyle: ButtonStyle {
    func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

public struct MoneyMovePopup: View {
    public let group: MoneyMoveGroup
    public var fundNames: [String: String] = [:]
    public let onAction: (MoneyMoveAction) -> Void
    public let onDismissGroup: () -> Void
    public let onClose: () -> Void

    public init(
        group: MoneyMoveGroup,
        fundNames: [String: String] = [:],
        onAction: @escaping (MoneyMoveAction) -> Void,
        onDismissGroup: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.group = group
        self.fundNames = fundNames
        self.onAction = onAction
        self.onDismissGroup = onDismissGroup
        self.onClose = onClose
    }

    /// Button treatments in order — solid blue, ink outline, blue
    /// outline, slate outline, deep outline — so no two adjacent
    /// buttons (Dismiss included) ever share a colour.
    private func buttonColors(index: Int) -> (foreground: Color, background: Color, border: Color) {
        switch index % 5 {
        case 0: return (.white, DesignTokens.primaryFill, DesignTokens.primaryFill)
        case 1: return (DesignTokens.ink, DesignTokens.surface, DesignTokens.ink)
        case 2: return (DesignTokens.primary, DesignTokens.surface, DesignTokens.primary)
        case 3: return (DesignTokens.slate, DesignTokens.surface, DesignTokens.slate)
        default: return (DesignTokens.deep, DesignTokens.surface, DesignTokens.deep)
        }
    }

    private func popupButton(title: String, index: Int, action: @escaping () -> Void) -> some View {
        let colors = buttonColors(index: index)
        return Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(colors.foreground)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(colors.background)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(colors.border, lineWidth: 1)
                )
        }
        .buttonStyle(MoneyMovePopupButtonStyle())
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SheetHeader(title: "Money Moved", onClose: onClose)
                Text(group.popupTitle)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
                VStack(spacing: 0) {
                    ForEach(Array(group.notices.enumerated()), id: \.element.id) { index, notice in
                        HStack(alignment: .top, spacing: 8) {
                            // Info icon BEFORE the label (standing
                            // rule, Dec 14, 2026).
                            Image(systemName: "info.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(DesignTokens.primary)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(notice.kind.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(DesignTokens.ink)
                                Text(notice.sentence)
                                    .font(.system(size: 15))
                                    .foregroundStyle(DesignTokens.ink)
                                Text("\(notice.fromName) → \(notice.toName)")
                                    .font(.system(size: 13))
                                    .foregroundStyle(DesignTokens.muted)
                            }
                            Spacer()
                            Text(MoneyFormat.formatCents(notice.amountCents))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(DesignTokens.ink)
                        }
                        .padding(.vertical, 10)
                        if index < group.notices.count - 1 {
                            Divider()
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(DesignTokens.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(DesignTokens.border, lineWidth: 1)
                )
                Text("These moves already happened. Changing a setting below applies from now on — it does not undo them.")
                    .font(.system(size: 13))
                    .foregroundStyle(DesignTokens.muted)
                VStack(spacing: 12) {
                    ForEach(Array(group.actions.enumerated()), id: \.element) { index, action in
                        popupButton(title: action.buttonTitle(fundNames: fundNames), index: index) {
                            onAction(action)
                        }
                        .accessibilityIdentifier("home.moneyMoveAction.\(action.rawValue)")
                    }
                    popupButton(title: "Dismiss", index: group.actions.count) {
                        onDismissGroup()
                    }
                    .accessibilityIdentifier("home.moneyMoveDismiss")
                }
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Standard medium/large detents size the iPad sheet
        // (see FittedSheetOnIPad.useStandardDetents); the
        // ScrollView fills whatever width the system gives.
        .frame(maxWidth: .infinity)
    }
}

/// The unlinked-refund popup (owner, Dec 15, 2026): what the
/// refund is, what it is doing to the week's numbers, and the
/// three ways out — Link to Purchase, Choose Where It Goes
/// (Spending / Tzedaka / Extra Spending / event fund / Debt, the
/// Dec 9 destination picker), or Later (snooze a week; the Review
/// card stays). Buttons same size, one line, adjacent colours
/// always differ (standing button rule).
public struct UnlinkedRefundPopup: View {
    public var fundNames: [String: String] = [:]
    public let refund: Transaction
    public let totalCount: Int
    public let activeEventFunds: [EventFund]
    public let hasDebt: Bool
    public let onLink: () -> Void
    public let onDecideDestination: (RefundDestination, UUID?) -> Void
    public let onLater: () -> Void
    public let onClose: () -> Void
    @State private var showDestinationPicker = false

    public init(
        fundNames: [String: String] = [:],
        refund: Transaction, totalCount: Int, activeEventFunds: [EventFund], hasDebt: Bool,
        onLink: @escaping () -> Void,
        onDecideDestination: @escaping (RefundDestination, UUID?) -> Void,
        onLater: @escaping () -> Void, onClose: @escaping () -> Void
    ) {
        self.fundNames = fundNames
        self.refund = refund
        self.totalCount = totalCount
        self.activeEventFunds = activeEventFunds
        self.hasDebt = hasDebt
        self.onLink = onLink
        self.onDecideDestination = onDecideDestination
        self.onLater = onLater
        self.onClose = onClose
    }

    private func popupButton(title: String, index: Int, action: @escaping () -> Void) -> some View {
        let colors: (foreground: Color, background: Color, border: Color)
        switch index % 3 {
        case 0: colors = (.white, DesignTokens.primaryFill, DesignTokens.primaryFill)
        case 1: colors = (DesignTokens.ink, DesignTokens.surface, DesignTokens.ink)
        default: colors = (DesignTokens.primary, DesignTokens.surface, DesignTokens.primary)
        }
        return Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(colors.foreground)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(colors.background)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(colors.border, lineWidth: 1))
        }
        .buttonStyle(MoneyMovePopupButtonStyle())
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SheetHeader(title: "Refund Needs a Home", onClose: onClose)
                HStack(alignment: .center, spacing: 10) {
                    TransactionIconView(merchant: refund.merchant, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(TransactionFormatting.displayMerchant(refund.merchant))
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(DesignTokens.ink)
                            .lineLimit(1)
                        Text("\(MoneyFormat.fmtLong(refund.date))\(refund.cardSuffix.isEmpty ? "" : " · ••\(refund.cardSuffix)")")
                            .font(.system(size: 13))
                            .foregroundStyle(DesignTokens.muted)
                    }
                    Spacer()
                    Text("+\(MoneyFormat.formatCents(abs(refund.amountCents)))")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(DesignTokens.primary)
                }
                Text("This refund is not linked to a purchase, so it is covering this week's spending. Link it to the purchase it came from, or choose where the money goes — either way it stops quietly covering charges.")
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.ink)
                if totalCount > 1 {
                    Text("\(totalCount - 1) more unlinked refund\(totalCount - 1 == 1 ? "" : "s") after this one — each gets its own turn here and in Review.")
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.muted)
                }
                VStack(spacing: 12) {
                    popupButton(title: "Link to Purchase", index: 0) { onLink() }
                        .accessibilityIdentifier("home.unlinkedRefundLink")
                    popupButton(title: "Choose Where It Goes", index: 1) { showDestinationPicker = true }
                        .accessibilityIdentifier("home.unlinkedRefundChoose")
                    popupButton(title: "Later", index: 2) { onLater() }
                        .accessibilityIdentifier("home.unlinkedRefundLater")
                }
                Text("Later hides this for a week. The refund stays in Review until you link it or choose where it goes.")
                    .font(.system(size: 13))
                    .foregroundStyle(DesignTokens.muted)
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .sheet(isPresented: $showDestinationPicker) {
            RefundDestinationPickerSheet(
                fundNames: fundNames,
                refund: refund,
                activeEventFunds: activeEventFunds,
                hasDebt: hasDebt,
                onPick: { destination, fundId in
                    showDestinationPicker = false
                    onDecideDestination(destination, fundId)
                })
        }
    }
}
