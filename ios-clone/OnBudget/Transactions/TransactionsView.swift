import SwiftUI
import OnBudgetKit

/// Transactions screen (CLONE_SPEC §7).
///
/// - Heading "Transactions". Header actions (right, in order):
///   "+ Add" (primary, solid blue) → the Add popup · "Filters"
///   (grey fill) → the filter sheet · "⋯" (grey outline) → a
///   menu holding the secondary actions: Sync Now, Review,
///   Weeks, Export (plus Activity / Trash / Merchants, which
///   used to live behind the old "More" menu). Three distinct
///   treatments, so no two share a colour or look very similar
///   (owner button rule, strengthened Nov 23, 2026). Build 65,
///   item 12: the old page-links row (Review / Weeks / Export /
///   More pills + the circular sync icon) is gone — its actions
///   live only in the ⋯ menu now.
/// - Count line: "Showing `X` of `Y` transactions · Total
///   `$Z`" while rows sit behind Load More (Total sums the
///   rendered rows), else "`Y` transactions · Total `$Z`" —
///   one quiet
///   muted line, CENTERED (owner, Nov 16, 2026 — build 40: the
///   older-rows tail is gone and the line is centered). Dec 7,
///   2026 (owner): it sits right under the title, above the
///   search box — it tells you what you are looking at before
///   you search.
/// - Search box (owner, Nov 12, 2026): standard iOS search look —
///   system-grey filled field, magnifier inside on the left, short
///   "Search transactions" placeholder, no explainer underneath.
///   LIVE: typing filters as you go (250ms debounce) — there is
///   no Search button any more (build 65, item 12). Search and
///   filters match over the WHOLE history (owner, Dec 14, 2026),
///   but render capped at 25 first like every other mode.
/// - Active-filter chips: one removable chip per applied filter.
/// - List: pages of 25 (owner, Nov 15, 2026 — the list loaded
///   everything at once and felt slow). The first render is
///   exactly 25 rows in every mode (plain, week, Tzedaka, fund,
///   search/filter over the whole history); only a manual Load
///   More tap appends the next 25 (owner, Dec 16, 2026 — the
///   Dec 15 infinite-scroll auto-load at the bottom looked laggy
///   and the list could start with too many rows, so there is
///   NO auto-load trigger anywhere in the list). Fetch asks for
///   `pageSize + 1`; the probe row decides whether Load More
///   shows — a page of exactly 25 with no probe row does NOT
///   show the button. Load More never refetches what is already
///   loaded; the existing rows stay visible while it appends,
///   and the button keeps its slot/height while it reads
///   "Loading…", so nothing overlaps or jumps. Dec 5, 2026
///   (owner — Load More visibility): the button shows only when
///   there is a list to extend — an empty result (no rows, or
///   no matches) never shows it, even when older rows are still
///   unloaded, and it hides once every match is rendered.
/// - Pull-to-refresh + the ⋯ menu's Sync Now: the same manual
///   sync (`viewModel.runSync`, Plaid bank + Gmail email halves),
///   throttled to one sync at a time (`isSyncing`). Build 69
///   (owner, Nov 24, 2026 — auto-sync on open): the page also
///   syncs itself on appear (`autoSyncIfNeeded`, once per 5
///   minutes, quiet) so family members see the latest
///   transactions without tapping Sync.
/// - Empty / loading / error states per §2.4 — a real error state,
///   never an endless spinner. Auth failure: "Your sign-in expired —
///   sign in again to see transactions." + "Sign In Again" (calls
///   `onSignInAgain`, which the shell wires straight to the sign-in
///   screen — owner, Dec 9, 2026 — and back to this tab after
///   sign-in). Server failure: "Could not load transactions — the
///   server did not answer. Nothing here is a complete list." +
///   "Try Again".
/// Count-line loading skeleton metrics (owner, Dec 15, 2026 —
/// "What's this?": the skeleton was one very long bar under the
/// title and looked broken). The loaded line is short centered
/// 13pt text ("216 transactions · Total +$2,481.56" ≈ 200pt
/// wide, 16pt line height), so the skeleton is a fixed-width
/// shimmer bar of that size, centered in the same slot — never
/// a fraction of the screen width (0.62 of the page was ~230pt
/// on iPhone and far wider on iPad, and `SkeletonTextBar`
/// left-aligns inside its container, so it also sat against
/// the left edge instead of centered like the loaded line).
public enum TransactionsCountLineSkeleton {
    public static let barWidth: CGFloat = 200
    public static let barHeight: CGFloat = 13
    /// The loaded 13pt line's height — the slot height, so the
    /// swap to real text does not move the search box.
    public static let slotHeight: CGFloat = 16
}

public struct TransactionsView: View {
    @Bindable var viewModel: TransactionsViewModel
    /// The app shell, for the handoffs it owns: `pendingWeekFilter`
    /// (Past Weeks / Weekly sheet), `pendingTzedakaFilter` (Home
    /// Tzedaka sheet) and `pendingFundFilter` (a fund card's "Show
    /// Transactions", Dec 5, 2026 — Item C), plus
    /// `pendingTransactionJump` (Home recent-row tap). Consumed on
    /// appear and on change.
    @ObservedObject var appState: AppViewModel
    /// The shell-owned Review view model (build 30): the Review
    /// button's count badge reads `reviewCount` live from it, and
    /// the Review page shares the same instance.
    @ObservedObject var reviewViewModel: FundsViewModel

    /// Wired by the app shell: both handlers push the matching
    /// subpage onto the Transactions NavigationStack. The links are
    /// hidden until a handler is supplied, so they never lead nowhere.
    var onShowPastWeeks: (() -> Void)?
    var onShowActivity: (() -> Void)?
    var onShowReview: (() -> Void)?
    var onShowMerchantNames: (() -> Void)?

    @State private var searchText: String = ""
    /// The search field's keyboard focus (build 41, owner Nov 17,
    /// 2026): the keyboard's Return key dismisses it. Search is
    /// live-as-you-type — there is no Search button any more
    /// (build 65, item 12).
    @FocusState private var searchFocused: Bool
    @State private var showingFilters: Bool = false
    @State private var showingAdd: Bool = false
    @State private var showingTrash: Bool = false
    /// Build 99 (loading audit, owner Nov 26, 2026): the Review
    /// count is not known until `refreshReview` returns. Dec 15,
    /// 2026 the list stopped waiting on it (Review never gates
    /// the reveal), which brought the pop-in back: the banner
    /// inserted itself above the revealed list. Dec 16, 2026
    /// (owner): the banner is a reserved slot instead
    /// (`BannerSlot`) — this flag now only marks that THIS
    /// entry's refresh attempt has finished, one of the two
    /// ways the slot settles (the other is
    /// `reviewViewModel.reviewHasLoadedOnce`, which survives
    /// the per-entry view rebuild this flag does not).
    @State private var reviewReady = false
    /// The Needs Review banner's height at its last settle,
    /// persisted per household (Dec 16, 2026 — see `BannerSlot`):
    /// nil = never recorded, 0 = settled with no banner. Read
    /// once per view creation; the reserve holds the list still
    /// while the first Review load of the session runs.
    @State private var cachedReviewBannerSlotHeight: CGFloat?
    /// Build 99 (loading audit): snapshot of the ⋯ menu's
    /// data-dependent rows, taken when the menu opens — see
    /// `captureMenuSnapshot`. While the menu is open its rows
    /// read this snapshot, never the live values, so a load
    /// landing mid-menu cannot insert or remove a row under the
    /// user's finger. Initial values match the pre-load state
    /// (empty list, no review count, no sync running).
    @State private var menuOpen = false
    @State private var menuTrashEmpty = true
    @State private var menuReviewCount = 0
    @State private var menuSyncing = false
    /// Build 45: the export popup (full-screen cover, like the
    /// other popups on this page).
    @State private var showingExport: Bool = false
    @State private var actionsTransaction: Transaction?
    /// Tour sheet transitions (owner, Dec 17, 2026): Actions
    /// and Export are adjacent tour steps. Dismissing one and
    /// presenting the other in the same state change can lose
    /// the second presentation (the nested-sheet bug class),
    /// so the incoming sheet waits for onDismiss.
    @State private var pendingTourExport = false
    @State private var pendingTourActions = false
    /// iPad content width (build 36): the tab reads as a centered
    /// 900pt column on the regular size class.
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    public init(
        viewModel: TransactionsViewModel,
        appState: AppViewModel,
        reviewViewModel: FundsViewModel,
        onShowPastWeeks: (() -> Void)? = nil,
        onShowActivity: (() -> Void)? = nil,
        onShowReview: (() -> Void)? = nil,
        onShowMerchantNames: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.appState = appState
        self.reviewViewModel = reviewViewModel
        self._cachedReviewBannerSlotHeight = State(initialValue: BannerSlotCache.load(
            key: "hb-transactions-review-banner-slot-height-\(viewModel.householdId.uuidString)"))
        self.onShowPastWeeks = onShowPastWeeks
        self.onShowActivity = onShowActivity
        self.onShowReview = onShowReview
        self.onShowMerchantNames = onShowMerchantNames
        // Build 64 (C-5): the view model's confirmations go
        // through the app-shell toast (`AppViewModel.showToast`),
        // so they render ABOVE a presented sheet instead of
        // underneath it. The weak capture is safe: the app state
        // outlives the view model.
        viewModel.appToast = { [weak appState] message, kind in
            appState?.showToast(message, kind: kind)
        }
    }

    public var body: some View {
        scrollContent
            .task { await boot() }
            // Build 69 (owner, Nov 24, 2026 — auto-sync on open):
            // the page syncs itself when it appears (Plaid +
            // Gmail, all roles), so family members see the latest
            // transactions without tapping Sync. Throttled to once
            // per 5 minutes inside `autoSyncIfNeeded` (a manual
            // sync counts too) and quiet — the list just updates.
            // `.onAppear` (not `boot`'s `.task`) so it also fires
            // on a tab switch back, not only the first open.
            .onAppear {
                viewModel.capVisibleRows()
                // Perf (Dec 14, 2026 — tab-switch freeze): the
                // auto-sync waits for the in-flight first load
                // to settle instead of firing Plaid + Gmail +
                // a reload on top of it (and the Review load)
                // in the first second on the tab. The list
                // reveals from its own load; the sync then
                // updates it in place, as before.
                Task {
                    await viewModel.awaitInFlightLoad()
                    await viewModel.autoSyncIfNeeded()
                }
            }
            .onChange(of: appState.pendingWeekFilter) { _, _ in consumeHandoffs() }
            .onChange(of: appState.pendingTzedakaFilter) { _, _ in consumeHandoffs() }
            .onChange(of: appState.pendingFundFilter) { _, _ in consumeHandoffs() }
            .onChange(of: appState.fundNames) { _, names in viewModel.fundNames = names }
            .onChange(of: appState.pendingTransactionJump) { _, _ in consumeHandoffs() }
            .onChange(of: appState.pendingClearTransactionFilters) { _, _ in consumeHandoffs() }
            // NOTE (T-P2-1): the failure alert lives on the Actions
            // and Trash sheets themselves, because an alert attached
            // to this parent never surfaces above a presented sheet.
            // Dec 3, 2026 — T-10: the SAME alert is attached here
            // too, as the second surface. A `fail()` can land AFTER
            // its sheet already dismissed (the optimistic reclassify
            // fires the RPC in the background; the user can also
            // dismiss mid-flight) — with no sheet up, the sheet's
            // attachment has nothing to present from and the alert
            // is lost, leaving only the toast. While a sheet is up,
            // the sheet's own attachment wins; with no sheet up,
            // this one shows it. Same two-surface pattern as the
            // closed-week guard alert below it.
            .alert(
                viewModel.alertTitle ?? "Something Went Wrong",
                isPresented: $viewModel.showAlert,
                presenting: viewModel.alertMessage
            ) { _ in
                Button("Close", role: .cancel) {}
            } message: { message in
                Text(message)
            }
            // Closed-week guard (owner, Dec 3, 2026 — v1): the
            // EXCEPTION to that rule — the guard alert IS attached
            // here too, for the backstop only. A `closed_week`
            // refusal can land after its sheet already dismissed
            // (the optimistic reclassify fires the RPC in the
            // background); with no sheet up, this is the surface
            // that shows it.
            // Dec 7, 2026 (reclassify glitch, build 149 video):
            // "while a sheet is up, the sheet's own attachment
            // wins" was WRONG — when the guard fired from inside
            // the Actions sheet, THIS attachment presented over
            // the list, the sheet dismissed, and Continue on this
            // alert did nothing (the row stayed Payment, no
            // toast). So this attachment is disabled while the
            // Actions sheet or the Trash cover is up, leaving the
            // sheet's own attachment as the only live one; it
            // only presents when no sheet is up (the backstop).
            .closedWeekGuardAlert(confirming: viewModel, isEnabled: actionsTransaction == nil && !showingTrash)
            .onChange(of: searchText) { _, new in
                viewModel.applySearch(new)
            }
            // T-P1-1: the box is local state, so a filter clear from the
            // view model (empty-state button, Past Weeks / Home-row jump)
            // must clear it too — otherwise the box shows a search the
            // list no longer applies.
            .onChange(of: viewModel.searchResetNonce) { _, _ in
                searchText = ""
            }
            // Build 99 (loading audit): keep the ⋯ menu snapshot
            // fresh while the menu is closed, so it is correct
            // even if the menu's onAppear ever fails to fire —
            // while the menu is open the snapshot is frozen (see
            // `captureMenuSnapshot`).
            .onChange(of: viewModel.trashTransactions.isEmpty) { _, _ in refreshMenuSnapshotIfClosed() }
            .onChange(of: reviewViewModel.reviewCount) { _, _ in refreshMenuSnapshotIfClosed() }
            .onChange(of: viewModel.isSyncing) { _, _ in refreshMenuSnapshotIfClosed() }
            // The tour's Add cover (Nov 26, 2026 — the tour
            // walks THROUGH the Add options): `appState.tourSheet`
            // drives `showingAdd`, but ONLY while the tour is
            // active — a manual + Add tap while the tour is off
            // never fights this. Same best-effort note as Home's
            // Weekly-sheet sync (see syncWeeklySheetForTour).
            .onChange(of: appState.tourSheet) { _, _ in syncAddCoverForTour(); syncExportAndActionsForTour() }
            .onChange(of: appState.tour.stepIndex) { _, _ in syncAddCoverForTour(); syncExportAndActionsForTour() }
            .modifier(TransactionCovers(
                viewModel: viewModel,
                appState: appState,
                showingFilters: $showingFilters,
                showingAdd: $showingAdd,
                showingTrash: $showingTrash,
                showingExport: $showingExport,
                actionsTransaction: $actionsTransaction,
                pendingTourExport: $pendingTourExport,
                pendingTourActions: $pendingTourActions,
                taggedExpense: $viewModel.taggedExpense,
                draftExpense: $viewModel.expenseDraft
            ))
    }

    /// The scrollable list (build 64): extracted from `body` so the
    /// compiler can type-check `body` in reasonable time — the single
    /// chained expression (ScrollView + task + onChanges + five
    /// covers) hit the Swift 6 type-check timeout.
    private var scrollContent: some View {
        // Build 64 (F-8): the toast is the shared TOP popup
        // (.toastOverlay, SharedViews) — the centered ZStack
        // popup (build 38) was "horrendous" (owner, Nov 20,
        // 2026 — build 50) and covered the list mid-screen.
        // Build 74 (tour): the ScrollViewReader lets the tour
        // scroll its current target into view on step change
        // (see scrollTourAnchorIntoView).
        ScrollViewReader { proxy in
            ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                // Dec 7, 2026 (owner): the count line sits
                // right under the title, above the search
                // box — it tells you what you are looking
                // at before you search.
                countLine
                // Search + Filters step (owner, Dec 17, 2026):
                // TWO separate white spotlight boxes — this
                // search bar, and the Filters button in the
                // header — never one box over the whole group.
                searchBox
                    .tourAnchor(.searchBar, tour: appState.tour)
                    .tourFrame(.searchBar, tour: appState.tour)
                    .id(TourAnchor.searchBar)
                activeChips
                needsReviewBanner
                listContent
                loadMoreButton
            }
            // Banner slot (Dec 16, 2026): the settle swap
            // animates only when the slot decision changes — a
            // same-height skeleton→banner swap does not move
            // the list at all, and a collapse or a genuinely
            // new banner glides instead of bumping. The
            // measured banner height is recorded once settled,
            // as the next cold entry's reserve.
            .animation(.easeInOut(duration: 0.25), value: reviewBannerSlotContent)
            .onPreferenceChange(BannerSlotHeightKey.self) { height in
                recordReviewBannerSlotHeight(height)
            }
            .padding()
            // Owner, Nov 27, 2026 (item 1 — the bottom transaction
            // was sliced by the page-select bar): bottom content
            // inset equal to the bar's height, so the last row can
            // sit fully above the bar and no row is cut off at the
            // bar by default. The bar is ~70pt on iPhone / ~75pt
            // on iPad (56-61pt pill + 12pt top + 2pt bottom,
            // AppShellView pageSelectRow); with the 16pt padding
            // above this is 76pt of clearance below the last row.
            .padding(.bottom, 60)
        }
        // Build 74 (tour): scroll the current step's target into
        // view on step change. Settle-aware (Nov 27, 2026 —
        // highlight fix, second attempt): the scroll re-fires once
        // the layout above the anchor has settled.
        .onChange(of: appState.tour.stepIndex) { _, _ in
            scrollTourAnchorIntoViewAfterSettle(proxy, tour: appState.tour, tab: .transactions)
        }
        // View Charge / jump (owner, Dec 18, 2026): land ON the
        // exact row — expanded, highlighted, scrolled into view.
        // Without the scroll the jump looked dead: Transactions
        // opened at the top with the charge expanded far below.
        .onChange(of: viewModel.expandedTransactionId) { _, expandedId in
            guard let expandedId else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                withAnimation(.easeInOut(duration: 0.3)) {
                    proxy.scrollTo(expandedId, anchor: .center)
                }
            }
        }
        .refreshable {
            await viewModel.load()
        }
        .toastOverlay(Binding(
            get: { viewModel.toastManager.toast },
            set: { viewModel.toastManager.toast = $0 }
        ))
        // Build 36 (owner, Nov 16, 2026 — iPad): the tab reads as a
        // centered 900pt column on the regular size class (see
        // mainContentWidth), never stretched edge-to-edge.
        .mainContentWidth(horizontalSizeClass: horizontalSizeClass)
        }
    }

    /// Open/close the Add cover for the tour (Nov 26, 2026):
    /// open exactly on the Add-cover steps, closed on every
    /// other step — but only while the tour is active. A manual
    /// + Add tap while the tour is off never reaches here.
    private func syncAddCoverForTour() {
        // Closing sync must run after finish() ends the tour
        // in the same update (Dec 17, 2026): tourSheet == nil
        // always closes, active or not.
        guard appState.tour.isActive || appState.tourSheet == nil else { return }
        showingAdd = (appState.tourSheet == .add)
    }

    /// Open/close the Export cover and the Actions sheet for
    /// the tour (owner, Dec 17, 2026): the Export step opens
    /// the real export sheet (the old step pointed at the ⋯
    /// menu and its anchor never delivered a spotlight), and
    /// the Actions steps open the real Actions sheet on the
    /// first shown charge. Only while the tour is active —
    /// manual Export / Actions use is untouched.
    private func syncExportAndActionsForTour() {
        guard appState.tour.isActive || appState.tourSheet == nil else { return }
        switch appState.tourSheet {
        case .export:
            pendingTourActions = false
            if actionsTransaction != nil {
                // Wait for Actions to finish dismissing;
                // TransactionCovers presents Export in its
                // onDismiss. Same-change dismiss+present can
                // drop the incoming sheet and its overlay.
                pendingTourExport = true
                showingExport = false
                actionsTransaction = nil
            } else if !pendingTourExport {
                // Idempotent (Dec 17, 2026): this sync can run
                // twice in one update (tourSheet + stepIndex
                // both change). While Actions dismissal is in
                // flight, pendingTourExport stays set and
                // onDismiss presents Export — never present
                // here or clear the rescue flag.
                showingExport = true
            }
        case .actions:
            pendingTourExport = false
            if showingExport {
                pendingTourActions = true
                actionsTransaction = nil
                showingExport = false
            } else if !pendingTourActions {
                if actionsTransaction == nil {
                    actionsTransaction = viewModel.shownTransactions.first(where: { $0.kind == .charge })
                        ?? viewModel.shownTransactions.first
                }
            }
        default:
            pendingTourExport = false
            pendingTourActions = false
            showingExport = false
            actionsTransaction = nil
        }
    }

    /// The on-appear work (build 64): extracted from `body`'s `.task`
    /// for the same type-check reason as `scrollContent`.
    private func boot() async {
        // Build 43 (owner, Nov 17, 2026 — item 16): the view
        // model composes alerts/toasts with the funds' CURRENT
        // display names, so it reads the same `appState.fundNames`
        // source as the views — synced here and on every rename
        // below.
        viewModel.fundNames = appState.fundNames
        // Build 52: when a week filter is pending (Spending
        // card / Weekly sheet), skip the page-1 load — the
        // week handoff below fetches the whole history
        // instead. Loading page 1 first would flash the
        // paged list, then replace it with the week list.
        // Dec 5, 2026 (Item C): a pending fund filter skips it
        // the same way — the fund handoff fetches the fund's
        // rows instead.
        //
        // First-switch lag (owner, Dec 16, 2026): the list load
        // runs FIRST, alone. Review and Trash used to fire
        // alongside it, so a cold first entry paid the page
        // fetch, the whole-history Review load and the Trash
        // query in the same second — the skeleton sat while
        // they competed. Now the nonessential loads defer
        // behind the list: a cold entry reveals rows as fast
        // as the one essential fetch allows, and the banner /
        // menu fill in right after (the Dec 15 rule — Review
        // never gates the reveal). The banner fills in inside
        // its reserved slot (Dec 16, 2026 — `BannerSlot`), so
        // filling in no longer bumps the list; `reviewReady`
        // marks this entry's attempt finished, settling the
        // slot even when the refresh failed. The usual entry
        // is warm — the shell preloaded
        // the page (and, given a Home dwell, Review + Trash)
        // during Home idle — so nothing here waits at all: the
        // Review refresh hits its 60s guard and the banner is
        // ready on the first frame. An in-flight preload load
        // is joined the same way, so tapping Transactions
        // mid-preload still defers Review/Trash behind the page.
        if appState.pendingWeekFilter == nil, appState.pendingFundFilter == nil {
            if case .idle = viewModel.loadState {
                await viewModel.load()
            } else if case .loading = viewModel.loadState {
                await viewModel.awaitInFlightLoad()
            }
        }
        // Handoffs before the nonessential loads (Dec 16, 2026):
        // a jump / week / fund / Tzedaka handoff is the reason
        // the user is here — it must not wait behind the Review
        // load, as it did when consumeHandoffs ran after
        // `await reviewTask.value`.
        consumeHandoffs()
        // Dec 5, 2026 — audit S3: Trash was unreachable when every
        // trashed row sat beyond the loaded pages — the ⋯ menu
        // gates its Trash row on the loaded-page subset until
        // loadTrash runs, and loadTrash only ran from the Trash
        // sheet itself (or after a mutation). Load the whole trash
        // history with the tab's first load, so the menu gate reads
        // the real trash state. Detached and best-effort — it never
        // blocks the reveal, and the menu snapshot refreshes when
        // it lands (see the trashTransactions onChange above).
        Task(priority: .utility) { await viewModel.loadTrash() }
        let reviewTask = Task(priority: .utility) {
            await reviewViewModel.refreshReview()
            reviewReady = true
        }
        // Perf (Dec 14, 2026): the auto-sync fires here, once
        // the list load has settled — the onAppear trigger can
        // win the race against this boot task and sync on top
        // of the first load. Both triggers stay (onAppear
        // covers popping back from a subpage, where boot does
        // not re-run); the sync's own throttle + in-flight
        // guard dedupe them.
        Task { await viewModel.autoSyncIfNeeded() }
        await reviewTask.value
    }

    /// Build 99 (loading audit): the ⋯ menu's data-dependent rows
    /// as they stand right now — Trash's presence (it appears only
    /// when trashed rows exist), the Review count in its label,
    /// and the Sync Now / Syncing… label.
    private func captureMenuSnapshot() {
        menuTrashEmpty = viewModel.trashTransactions.isEmpty
        menuReviewCount = reviewViewModel.reviewCount
        menuSyncing = viewModel.isSyncing
    }

    /// Refresh the menu snapshot while the menu is closed, so the
    /// next open shows current values even if the menu content's
    /// onAppear ever fails to fire. While the menu is open this
    /// is a no-op — the open menu keeps its snapshot frozen.
    private func refreshMenuSnapshotIfClosed() {
        if !menuOpen { captureMenuSnapshot() }
    }

    /// Build 99 (loading audit): true once the list AND the Review
    /// count are both settled — the only state in which the page
    /// may reveal. Before that the page shows skeletons, never a
    /// partial list with a wrong count line or a banner that pops
    /// in later.
    private var isListReady: Bool {
        // Owner, Dec 15, 2026: cached rows show instantly on
        // tab switch — the Review load never gates the reveal
        // (it pulls the whole history + queues; gating on it
        // re-skeletoned a cached list every switch). Skeleton
        // only on a genuinely cold first load.
        if case .loaded = viewModel.loadState { return true }
        return false
    }

    private var isLoadFailed: Bool {
        if case .failed = viewModel.loadState { return true }
        return false
    }

    /// The five presented covers/sheets (build 64): extracted from
    /// `body` into a ViewModifier so the compiler can type-check
    /// `body` in reasonable time.
    private struct TransactionCovers: ViewModifier {
        var viewModel: TransactionsViewModel
        @ObservedObject var appState: AppViewModel
        @Binding var showingFilters: Bool
        @Binding var showingAdd: Bool
        @Binding var showingTrash: Bool
        @Binding var showingExport: Bool
        @Binding var actionsTransaction: Transaction?
        @Binding var pendingTourExport: Bool
        @Binding var pendingTourActions: Bool
        /// Build 67: the expense just tagged from the Actions sheet
        /// — passed as a binding (like `actionsTransaction`) because
        /// this modifier holds the view model as a plain property,
        /// so `$viewModel.taggedExpense` does not exist here.
        @Binding var taggedExpense: RecurringExpense?
        /// Owner, Dec 1, 2026 (expense-label rule): the expense
        /// DRAFT from the Actions sheet's Expense row — the editor
        /// opens first, frequency unpicked, and Save tags the row
        /// with the picked frequency. Same binding pattern as
        /// `taggedExpense`.
        @Binding var draftExpense: RecurringExpense?

        func body(content: Content) -> some View {
            content
                // Owner, Nov 27, 2026 (item 4): a fitted sheet, not
                // a full-screen cover — the full-screen Filters left
                // a huge empty middle (fields at the top, Apply /
                // Reset pinned at the bottom). The sheet sizes to
                // its content via the measured detents inside
                // TransactionsFilterSheet (owner, Dec 1, 2026 —
                // `.presentationSizing(.fitted)` collapsed to one
                // field on device: a ScrollView reports no intrinsic
                // content height in the fitting pass). The toolbar
                // Back button + swipe dismiss still work in sheet
                // form.
                .sheet(isPresented: $showingFilters) {
                    TransactionsFilterSheet(viewModel: viewModel, fundNames: appState.fundNames, onDismiss: { showingFilters = false })
                        .presentationDragIndicator(.visible)
                        // (Owner, Dec 2, 2026 — the toast window: the
                        // shell-root `.toastOverlay` drives the toast
                        // in its own window above every sheet, so
                        // this sheet needs no toast attachment.)
                }
                // Owner, Dec 31, 2026: the Add chooser was a huge
                // full-screen cover, mostly empty on iPad. It is a
                // detent sheet now — AddTransactionView picks a
                // small fitted height for the chooser/CSV steps and
                // large for the forms, content top-anchored.
                .sheet(isPresented: $showingAdd) {
                    AddTransactionView(viewModel: viewModel, appState: appState, onDismiss: { showingAdd = false })
                        .presentationBackground(DesignTokens.surface)
                        .presentationDragIndicator(.visible)
                        .interactiveDismissDisabled(appState.tour.isActive)
                        // (Owner, Dec 2, 2026 — the toast window: the
                        // Add save confirmation fires through the view
                        // model into the app-shell toast, which the
                        // toast window shows above this cover.)
                }
                // Build 43 (owner, Nov 17, 2026 — item 17): full-screen
                // cover, not a detent sheet. The Trash content is a
                // ScrollView in a NavigationStack, so it fills the full
                // screen and starts at the top; Back dismisses it.
                .fullScreenCover(isPresented: $showingTrash) {
                    TrashView(viewModel: viewModel, onBack: { showingTrash = false })
                        // (Owner, Dec 2, 2026 — the toast window: the
                        // restore confirmations fire into the app-shell
                        // toast, which the toast window shows above
                        // this cover.)
                }
                // Build 45 (Nov 18, 2026): full-screen cover, not a detent
                // sheet — popups are always full size. The export popup
                // fetches the whole history on open and opens the system
                // share sheet on top of itself after generating.
                .fullScreenCover(isPresented: $showingExport, onDismiss: {
                    if pendingTourActions, appState.tour.isActive, appState.tourSheet == .actions {
                        pendingTourActions = false
                        actionsTransaction = viewModel.shownTransactions.first(where: { $0.kind == .charge })
                            ?? viewModel.shownTransactions.first
                    }
                }) {
                    TransactionExportView(
                        viewModel: viewModel,
                        appState: appState,
                        householdName: appState.householdName,
                        onDismiss: { showingExport = false }
                    )
                    // (Owner, Dec 2, 2026 — the toast window: the
                    // export's "List now shows…" and no-match toasts
                    // fire via `AppViewModel.showToast`, which the
                    // toast window shows above this cover.)
                }
                // Build 64 (C-4, owner Nov 23, 2026): fitted detents,
                // NOT a full-screen cover — this reverses the Nov 17
                // full-screen rule (build 43, item 17). The sheet sizes
                // itself: .medium for the Actions list, small for the
                // confirm flows (the detents live in the sheet itself,
                // which knows its flow). iPad width stays 600pt
                // (regular) via the frame inside the sheet content, so
                // the sheet is a centred card on iPad, never full-width.
                .sheet(item: $actionsTransaction, onDismiss: {
                    if pendingTourExport, appState.tour.isActive, appState.tourSheet == .export {
                        pendingTourExport = false
                        showingExport = true
                    }
                    // Owner, Nov 25, 2026 — same fix as build 78
                    // item 9: the editor opens once the Actions
                    // sheet has fully dismissed — a tagged expense
                    // waits in pendingTaggedExpense, and a plain
                    // close leaves it nil and opens nothing.
                    if let pending = viewModel.pendingTaggedExpense {
                        viewModel.pendingTaggedExpense = nil
                        taggedExpense = pending
                    }
                    // Owner, Dec 1, 2026 (expense-label rule): a
                    // draft waits in pendingExpenseDraft the same
                    // way — the editor opens first, and nothing is
                    // tagged until its Save picks a frequency.
                    if let draft = viewModel.pendingExpenseDraft {
                        viewModel.pendingExpenseDraft = nil
                        draftExpense = draft
                    }
                }) { transaction in
                    TransactionActionsSheet(
                        transaction: transaction,
                        isAdmin: viewModel.isAdmin,
                        viewModel: viewModel,
                        fundNames: appState.fundNames,
                        appState: appState,
                        onDismiss: { actionsTransaction = nil }
                    )
                    .interactiveDismissDisabled(appState.tour.isActive)
                    // Nov 27, 2026 (owner — TWO "Transaction
                    // reclassified." toasts at once): NO toast
                    // overlay here. This is a fitted / .medium
                    // detent sheet, not a full-screen cover, so
                    // the shell-root toast (AppShellView) stays
                    // visible above it — and the copy that was
                    // attached here rendered the SAME
                    // `$appState.toast` a second time, over the
                    // sheet. One presenter (the shell root) shows
                    // it once. The fullScreenCover copies above
                    // (Filters / Add / Trash / Export) stay: the
                    // shell root sits underneath a cover, so those
                    // still need their own.
                }
                // Build 67 (owner, Nov 23, 2026): the expense editor,
                // opened right after tagging from the Actions sheet —
                // the tag waits in `viewModel.pendingTaggedExpense`
                // and this sheet opens for it once the Actions sheet
                // has dismissed (see the onDismiss above; owner,
                // Nov 25, 2026 — same fix as build 78 item 9). Save
                // / Remove go through the Transactions view model;
                // the list reloads behind the editor, so the week
                // figures drop the expense at once.
                .sheet(item: $taggedExpense) { expense in
                    ExpenseEditorSheet(
                        expense: expense,
                        onSave: { name, amountCents, frequency in
                            await viewModel.updateExpense(expense, name: name, amountCents: amountCents, frequency: frequency)
                        },
                        onRemove: {
                            await viewModel.removeExpense(expense)
                        },
                        onClose: { taggedExpense = nil }
                    )
                    // Nov 27, 2026 (owner — duplicate toast):
                    // NO toast overlay here, same as the Actions
                    // sheet above. The editor is a fitted sheet,
                    // not a full-screen cover, so the shell-root
                    // toast stays visible above it — a copy here
                    // rendered the same `$appState.toast` twice.
                }
                // Owner, Dec 1, 2026 (expense-label rule): the
                // DRAFT editor — the Expense row opens the editor
                // FIRST, with the draft (name + amount prefilled,
                // frequency unpicked), and Save tags the row with
                // the picked frequency. No Remove (nothing exists
                // to remove yet); the draft sheet opens from
                // `pendingExpenseDraft` once the Actions sheet has
                // dismissed (see the onDismiss above).
                .sheet(item: $draftExpense) { draft in
                    ExpenseEditorSheet(
                        expense: draft,
                        onSave: { name, amountCents, frequency in
                            guard let transactionId = draft.transactionId,
                                  let transaction = viewModel.loadedPage.first(where: { $0.id == transactionId }) else {
                                viewModel.showAlert(title: "Could Not Tag as Expense", message: "Couldn't find that transaction. Try again.")
                                return false
                            }
                            return await viewModel.tagExpenseWithDetails(transaction, name: name, amountCents: amountCents, frequency: frequency)
                        },
                        onRemove: { false },
                        onClose: { draftExpense = nil },
                        isNew: true,
                        requireFrequencyChoice: true
                    )
                }
        }
    }

    // MARK: - Handoffs from the app shell

    /// Past Weeks / Weekly sheet (`pendingWeekFilter`) and Home
    /// recent-row tap (`pendingTransactionJump`): apply to the list,
    /// then clear the flag so a later tab switch does not re-apply.
    /// Home "See All" (`pendingClearTransactionFilters`) clears
    /// search/filters first, same as the jump (audit H-P2-8).
    /// Home Tzedaka sheet (`pendingTzedakaFilter`, build 65):
    /// pre-filter to the Tzedaka rows (gifts + income that accrued).
    /// A fund card's "Show Transactions" (`pendingFundFilter`,
    /// Dec 5, 2026 — Item C): pre-filter to that fund's rows.
    private func consumeHandoffs() {
        if let week = appState.pendingWeekFilter {
            appState.pendingWeekFilter = nil
            // Build 52: the week filter fetches the whole history,
            // so it is async — the list fills in when it lands.
            Task { await viewModel.applyWeekFilter(weekStart: week) }
        }
        if appState.pendingTzedakaFilter {
            appState.pendingTzedakaFilter = false
            Task { await viewModel.applyTzedakaFilter() }
        }
        if let fund = appState.pendingFundFilter {
            appState.pendingFundFilter = nil
            Task { await viewModel.applyFundFilter(fund) }
        }
        if let jump = appState.pendingTransactionJump {
            appState.pendingTransactionJump = nil
            // Build 77: the jump is async — it reloads the full
            // list when the row is not in the loaded page (e.g.
            // after viewing a past week), then expands it.
            Task { await viewModel.applyTransactionJump(jump) }
        }
        if appState.pendingClearTransactionFilters {
            appState.pendingClearTransactionFilters = false
            viewModel.clearSearchAndFilters()
            // The search box is local state: clear it too, or it
            // would keep showing text the list no longer filters by.
            searchText = ""
        }
    }

    // MARK: - Header

    private var header: some View {
        // Build 65 (item 12): three buttons only, three distinct
        // treatments — "+ Add" solid blue (the one coloured
        // button, the primary action), "Filters" grey fill, "⋯"
        // grey outline — so no two share a colour or look very
        // similar (owner button rule, strengthened Nov 23, 2026).
        // The old page-links row (Review / Weeks / Export / More
        // pills + circular sync icon) is gone; its actions live
        // only in the ⋯ menu. Narrow-phone fit (375pt, default
        // type size): the row's content is 375 − 2×16 page
        // padding = 343pt wide. Title "Transactions" at 28pt
        // bold ≈ 168pt, "+ Add" ≈ 62pt, "Filters" ≈ 64pt,
        // "⋯" ≈ 44pt — intrinsic ≈ 338pt, inside 343pt. Dec 3,
        // 2026 — T-16: 5pt of slack is none at larger Dynamic
        // Type, and the title's `lineLimit(1)` clipped instead
        // of wrapping — so the title shrinks to fit
        // (`minimumScaleFactor`) rather than clipping. The
        // buttons keep their size; the title gives.
        HStack(spacing: 8) {
            Text("Transactions")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(DesignTokens.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Button("+ Add") { showingAdd = true }
                .buttonStyle(SmallPrimaryButtonStyle())
                // Walkthrough anchor (build 48): the + Add button.
                .tourAnchor(.addButton, tour: appState.tour)
                .id(TourAnchor.addButton)
            Button("Filters") {
                showingFilters = true
                Task { await viewModel.loadCardsInHistory() }
            }
                .buttonStyle(SmallTertiaryButtonStyle())
                // Walkthrough: the Filters button's own
                // spotlight box (Search + Filters step).
                .tourAnchor(.filtersButton, tour: appState.tour)
                .tourFrame(.filtersButton, tour: appState.tour)
                .id(TourAnchor.filtersButton)
            Menu {
                // Build 99 (loading audit, owner Nov 26, 2026 —
                // the ⋯ menu's rows visibly dropped as it settled):
                // the rows below used to read LIVE values — Trash
                // appears only when trashed rows exist, the Review
                // count arrives with its own fetch, Sync Now flips
                // to Syncing… — so any of those landing while the
                // menu was open inserted, removed, or relabelled a
                // row and the rows below it dropped. The rows now
                // read the SNAPSHOT taken when the menu opens
                // (`captureMenuSnapshot`); a load landing mid-menu
                // cannot move them. The snapshot refreshes on every
                // open and on every data change while the menu is
                // closed, so it is never stale at open time. The
                // actions themselves still call the live view model
                // — only the rows' presence and labels are frozen.
                Group {
                    // Sync Now: the SAME manual sync the circular
                    // icon ran — `viewModel.runSync()` (Plaid bank +
                    // Gmail email halves, toast confirms the result).
                    // Shown for members too (build 64, F-19 — the
                    // old admin-only gate is gone); disabled while
                    // a sync is already running.
                    Button {
                        Task { await viewModel.runSync() }
                    } label: {
                        Label(menuSyncing ? "Syncing…" : "Sync Now", systemImage: "arrow.clockwise")
                    }
                    .disabled(menuSyncing)
                    // Review: admin-only, same gate and same handler
                    // as the old pill — pushes the Review page via
                    // the shell. The waiting count rides in the
                    // label (the pill's badge has nowhere to sit in
                    // a menu row).
                    if viewModel.isAdmin, let onShowReview {
                        Button(action: onShowReview) {
                            Label(
                                menuReviewCount > 0
                                    ? "Review (\(menuReviewCount))"
                                    : "Review",
                                systemImage: "checkmark.circle"
                            )
                        }
                    }
                    // Weeks: same handler as the old pill — pushes
                    // Past Weeks via the shell. Hidden until a
                    // handler is supplied, so it never leads nowhere.
                    if let onShowPastWeeks {
                        Button(action: onShowPastWeeks) {
                            Label("Weeks", systemImage: "calendar")
                        }
                        .accessibilityLabel("Past Weeks")
                    }
                    // Export: same as the old pill — opens the
                    // full-screen export popup (PDF / CSV, filtered
                    // scope or all).
                    Button {
                        showingExport = true
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("export.open")
                    Divider()
                    // The rest of the old "More" menu, unchanged —
                    // kept here so no destination is lost when the
                    // pills row goes away.
                    if let onShowActivity {
                        Button(action: onShowActivity) {
                            Label("Activity", systemImage: "list.bullet")
                        }
                    }
                    if viewModel.isAdmin, !menuTrashEmpty {
                        Button { showingTrash = true } label: {
                            Label("Trash", systemImage: "trash")
                        }
                    }
                    if viewModel.isAdmin, let onShowMerchantNames {
                        Button(action: onShowMerchantNames) {
                            Label("Merchants", systemImage: "tag")
                        }
                    }
                }
                .onAppear {
                    // The menu just opened: freeze its rows as
                    // they stand right now (see the note above
                    // the Group).
                    menuOpen = true
                    captureMenuSnapshot()
                }
                .onDisappear {
                    menuOpen = false
                }
            } label: {
                Text("⋯")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                    // The Merchant Names spotlight anchor sits
                    // on the Menu itself (overlay below) — an
                    // anchor inside the Menu label never
                    // delivered, so the step had no spotlight
                    // (owner, Dec 17, 2026).
            }
            .buttonStyle(SmallGreyOutlineButtonStyle())
            .accessibilityLabel("More")
            .accessibilityIdentifier("header.more")
            // Walkthrough anchor (Dec 17, 2026): the Merchant
            // Names step spotlights this ⋯ menu (Merchants
            // lives inside it). A clear overlay reports the
            // anchor both ways — anchorPreference AND the
            // value-based fallback frame — because Menu does
            // not reliably deliver anchorPreference (the step
            // showed no spotlight at all). The Export step no
            // longer points here; it opens the export sheet.
            .overlay {
                Color.clear
                    .allowsHitTesting(false)
                    .tourAnchor(.merchantsChip, tour: appState.tour)
                    .tourFrame(.merchantsChip, tour: appState.tour)
            }
            .id(TourAnchor.merchantsChip)
        }
    }

    // MARK: - Search + chips + count

    private var searchBox: some View {
        // Owner, Nov 12, 2026: standard modern iOS search look —
        // light grey filled field (system grey, no hard border),
        // magnifier inside on the left, short placeholder. The old
        // `.roundedBorder` field with its "(merchant, amount, date)"
        // placeholder read as ugly and wordy, and the "Searches
        // loaded transactions." explainer underneath it is deleted
        // outright (owner: unnecessary; standing declutter rule).
        // The × clear button is the standard search affordance:
        // clearing the box flows through the existing `onChange`
        // → `applySearch("")` path, and T-P1-1 (searchResetNonce)
        // still clears the box when filters clear.
        // Build 65 (item 12): the blue "Search" button is gone —
        // search is LIVE, no button tap needed. Typing already
        // filters through the `onChange(of: searchText)` →
        // `applySearch` path (250ms debounce, client-side over
        // the loaded rows), so the button only ever re-applied
        // what typing had already applied, plus dismissed the
        // keyboard. The keyboard's Return key now just dismisses
        // the keyboard.
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(DesignTokens.muted)
            TextField("Search transactions", text: $searchText)
                .font(.system(size: 17))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($searchFocused)
                .submitLabel(.done)
                .onSubmit { searchFocused = false }
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Color(hex: "#9ca3af"))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Build 68 (item 7/13): the search field is 48pt+ like every
        // other text field — 14pt horizontal, 14pt vertical padding.
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        // Search fill is systemGray6 (#f2f2f7, owner Nov 12 2026):
        // lighter than systemGray5 so the field sits quietly on
        // the white page, still reading as a field — no border.
        .background(Color(.systemGray6))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        // Build 77 (owner, Nov 25, 2026 — tap targets): the whole
        // box focuses the field — tapping the magnifier or the
        // edge padding used to do nothing.
        .contentShape(Rectangle())
        .onTapGesture { searchFocused = true }
        // The Search + Filters spotlight boxes this field on
        // its own (Dec 17, 2026) — see scrollContent.
    }

    @ViewBuilder
    private var activeChips: some View {
        let chips = viewModel.filters.activeChips(customNames: appState.fundNames)
        if !chips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(chips, id: \.key) { chip in
                        Button {
                            // Clearing the search chip clears the
                            // visible box too (T-P1-1) — same rule as
                            // "Clear Search and Filters".
                            if chip.key == "search" { searchText = "" }
                            viewModel.filters.clearChip(chip.key)
                            viewModel.filterChanged()
                        } label: {
                            HStack(spacing: 4) {
                                Text(chip.label)
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                            .padding(.vertical, 6)
                            .padding(.horizontal, 10)
                            // Neutral grey, not pale (audit SH-P2-2,
                            // Nov 12 2026): pale #bfdbfe is ONLY the
                            // middle tier of a three-button row, and
                            // this is a tappable filter chip. Same
                            // fill as the grey tertiary buttons.
                            .background(DesignTokens.tertiary)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear filter \(chip.label)")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var countLine: some View {
        // Build 99 (loading audit, owner Nov 26, 2026): while the
        // list (or the Review count it reveals with) is still
        // loading, this line is a skeleton in its own slot — the
        // old code computed it from the still-empty loaded page,
        // so it read "0 transactions · Total $0.00" on first paint
        // and then jumped to the real count. On failure the line
        // stays empty, as before — the error box below already
        // says it (one failure message, not two stacked).
        if !isListReady, !isLoadFailed {
            SkeletonBlock(
                width: TransactionsCountLineSkeleton.barWidth,
                height: TransactionsCountLineSkeleton.barHeight)
                .frame(maxWidth: .infinity,
                       minHeight: TransactionsCountLineSkeleton.slotHeight,
                       alignment: .center)
                .accessibilityLabel("Loading transactions")
        } else {
            // Owner, Nov 12, 2026: one quiet muted line, tighter wording
            // ("Total", not "Total shown"), smaller than before; the
            // VStack's 14pt spacing gives it air from the title
            // above and the search box below. Owner, Nov 16, 2026 (build 40): the
            // older-rows tail is gone from the text, and the line is
            // CENTERED (it was left-aligned) — same quiet muted style
            // and size, just centered on the page.
            Text(viewModel.countLine)
                .font(.system(size: 13))
                .foregroundStyle(DesignTokens.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
                .accessibilityIdentifier("transactions.countLine")
        }
    }

    /// Needs Review banner (owner, Nov 26, 2026 — approved from
    /// the mockup): a soft-blue strip at the top of the list,
    /// shown only when pending review items exist, so they cannot
    /// be missed. Tapping it opens the Review page — the same
    /// destination as the "···" menu's Review entry, with the
    /// same admin gate, so it never leads nowhere for a member.
    /// Title Case, short and plain.
    /// Banner slot (owner, Dec 16, 2026 — the banner arrived
    /// after the list and bumped it down): while the Review
    /// state is unknown the slot reserves the banner's last
    /// settled height as a skeleton, so the list below never
    /// moves; once settled the real banner swaps into that
    /// height, or the slot collapses smoothly. Settled means
    /// Review has loaded once this session (the queues survive
    /// tab switches in the shell view model, so re-entry shows
    /// the banner at once) or this entry's refresh attempt has
    /// finished. Members never reserve: the banner is
    /// admin-only, so for them there is no slot at all.
    private var reviewBannerSlotContent: BannerSlot.Content {
        guard viewModel.isAdmin else { return .none }
        return BannerSlot.content(
            isSettled: reviewViewModel.reviewHasLoadedOnce || reviewReady,
            hasBanner: reviewViewModel.reviewCount > 0,
            cachedHeight: cachedReviewBannerSlotHeight,
            standardHeight: BannerSlot.transactionsStandardHeight)
    }

    /// Record the banner's laid-out height as the next cold
    /// entry's reserve. Ignored until settled — the reserved
    /// skeleton's own height must never overwrite the cached
    /// decision — and written only on a real change.
    private func recordReviewBannerSlotHeight(_ height: CGFloat) {
        guard reviewViewModel.reviewHasLoadedOnce || reviewReady,
              let sanitized = BannerSlot.sanitized(Double(height)) else { return }
        if let cached = cachedReviewBannerSlotHeight, abs(cached - sanitized) <= 0.5 { return }
        cachedReviewBannerSlotHeight = sanitized
        BannerSlotCache.save(
            key: "hb-transactions-review-banner-slot-height-\(viewModel.householdId.uuidString)",
            height: sanitized)
    }

    @ViewBuilder
    private var needsReviewBanner: some View {
        switch reviewBannerSlotContent {
        case .none:
            EmptyView()
        case .reserved(let reservedHeight):
            BannerSlotSkeleton(height: reservedHeight)
        case .banner:
            Button {
                onShowReview?()
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            // Dark theme (owner, Nov 29, 2026): the
                            // white checkmark sits on this fill, so
                            // it takes the fixed primary fill — white
                            // on the lightened dark-mode primary
                            // would fail contrast.
                            .fill(DesignTokens.primaryFill)
                            .frame(width: 22, height: 22)
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(reviewBannerTitle)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(DesignTokens.ink)
                        Text(reviewBannerSubtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(DesignTokens.muted)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(DesignTokens.infoBackground)
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("transactions.needsReviewBanner")
            // Walkthrough anchor (Nov 26, 2026): the Needs
            // Review banner — the step is skipped when there is
            // nothing to review (see isSkippable).
            .tourAnchor(.needsReviewBanner, tour: appState.tour)
            .id(TourAnchor.needsReviewBanner)
            // Measured for the next cold entry's reserve (see
            // `BannerSlot`): the settled banner reports its
            // laid-out height; no banner reports the key's 0.
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: BannerSlotHeightKey.self, value: proxy.size.height)
                }
            )
        }
    }

    private var reviewBannerTitle: String {
        let n = reviewViewModel.reviewCount
        return n == 1 ? "1 thing needs review" : "\(n) things need review"
    }

    /// The banner subtitle names what is actually waiting (Dec 3,
    /// 2026 — R-P12): the count can be all P2P, split refunds or
    /// rule conflicts, which the old static "Duplicates and
    /// refunds" never said. Falls back to the old copy when
    /// nothing is counted (unreachable while the banner shows,
    /// which is gated on reviewCount > 0).
    private var reviewBannerSubtitle: String {
        var parts: [String] = []
        func add(_ count: Int, _ singular: String, _ plural: String) {
            guard count > 0 else { return }
            parts.append(count == 1 ? "1 \(singular)" : "\(count) \(plural)")
        }
        add(reviewViewModel.pendingDuplicates.count, "duplicate", "duplicates")
        add(reviewViewModel.pendingP2PReview.count, "payment to people", "payments to people")
        add(reviewViewModel.pendingSplitRefundReview.count, "split refund", "split refunds")
        add(reviewViewModel.ruleConflicts.count, "rule conflict", "rule conflicts")
        add(reviewViewModel.pendingHeldRefunds.count, "held refund", "held refunds")
        add(reviewViewModel.refundSuggestions.count, "unlinked refund", "unlinked refunds")
        add(reviewViewModel.merchantPairCandidates.count, "possible same merchant", "possible same merchants")
        guard !parts.isEmpty else { return "Duplicates and refunds waiting for you" }
        return parts.joined(separator: " · ") + " waiting for you"
    }

    /// The transaction ids in a pending duplicate pair (owner,
    /// Nov 26, 2026 — Needs Review dots): both sides of every
    /// pending duplicate candidate, so the row marks itself. Read
    /// live from the review view model, which refreshes on appear.
    private var pendingDuplicateIds: Set<UUID> {
        Set(reviewViewModel.pendingDuplicates.flatMap {
            [$0.canonicalTransactionId, $0.duplicateTransactionId]
        })
    }

    /// Skeleton rows while the list loads (build 47 — owner, Nov
    /// 19, 2026: three rows left a large empty white area below
    /// while loading). A FULL page: ten fills the viewport on
    /// iPhone, sixteen on iPad — the same fix as Home's Recent
    /// list (owner, Nov 15, 2026 — ten rows there).
    private var loadingSkeletonCount: Int {
        horizontalSizeClass == .regular ? 16 : 10
    }

    // MARK: - List

    /// Shimmer skeletons shaped like the loaded list — one white
    /// card with skeleton rows and dividers, no spinner (owner
    /// loading language, Nov 12, 2026). Shown for `.idle` /
    /// `.loading` only: the list reveals as soon as rows land
    /// (Dec 15, 2026), and the Review banner holds its own
    /// reserved slot above it (Dec 16, 2026 — `BannerSlot`), so
    /// nothing below first paint ever moves.
    private var loadingSkeleton: some View {
        VStack(spacing: 0) {
            ForEach(0..<loadingSkeletonCount, id: \.self) { index in
                TransactionRowSkeleton()
                    .padding(14)
                if index < loadingSkeletonCount - 1 {
                    Divider()
                        .padding(.leading, 64)
                }
            }
        }
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .accessibilityLabel("Loading transactions")
    }

    /// Internal (not private) so TransactionSearchTests can
    /// HOST the real list and assert its rendered height —
    /// the build 166/167 empty list passed every view-model
    /// and row-type pin while rendering a thin bar on device.
    @ViewBuilder
    var listContent: some View {
        switch viewModel.loadState {
        case .idle, .loading:
            loadingSkeleton
        case .failed(let error):
            VStack(alignment: .leading, spacing: 12) {
                if error == .sessionExpired {
                    Text("Your sign-in expired — sign in again to see transactions.")
                        .font(.system(size: 15))
                        .foregroundStyle(DesignTokens.errorText)
                    Button("Sign In Again") {
                        viewModel.onSignInAgain?()
                    }
                    .buttonStyle(SmallPrimaryButtonStyle())
                } else {
                    Text("Could not load transactions — the server did not answer. Nothing here is a complete list.")
                        .font(.system(size: 15))
                        .foregroundStyle(DesignTokens.errorText)
                    Button("Try Again") {
                        Task { await viewModel.load() }
                    }
                    .buttonStyle(SmallPrimaryButtonStyle())
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DesignTokens.errorBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .stroke(DesignTokens.errorBorder, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 20))
        case .loaded:
            // Owner, Dec 15, 2026: reveal as soon as rows land;
            // the Review banner fills in behind the list.
            loadedListContent
        }
    }

    /// The loaded list, in the exact container shape build 165
    /// rendered rows in (the last build whose list showed on
    /// device): a `@ViewBuilder` body whose `let`s feed an
    /// if/else, and a `LazyVStack` card. Builds 166/167
    /// (owner screenshots Dec 15–16, 2026: "108 transactions",
    /// Review banner and Load More on screen, ZERO rows, the
    /// list a thin bar) changed three things here at once and
    /// the row-builder fix alone (8946f6d) did not restore
    /// rows on device:
    ///   1. the if/else branch became a `do {}` block;
    ///   2. the `LazyVStack` became an eager `VStack` (the
    ///      0aaee76 "lazy stack collapsed" diagnosis — wrong:
    ///      the thin bar was the dividers-only card left by
    ///      the EmptyView row builder, and LazyVStack had
    ///      rendered this list since Dec 1, 2026);
    ///   3. each row gained an infinite-scroll `.onAppear`.
    /// (2)+(3) together are a definite defect on their own:
    /// in an eager VStack every row's onAppear fires at once,
    /// on-screen or not, so the last row's onAppear called
    /// loadMore immediately on tab entry, the cap grew
    /// 25→50→75→… and pages fetched until the whole history
    /// was in hand — mutating matchLimit and invalidating
    /// the observed shown/allMatches caches on every cycle,
    /// a render storm on entry that defeats the 25-row cap.
    /// Dec 16, 2026 (owner — build 168 still started with too
    /// many rows and the bottom auto-load looked laggy): the
    /// onAppear auto-load (3) is REMOVED outright, lazy stack
    /// or not — no row appearance can grow the list; only the
    /// manual Load More button below it appends the next 25.
    /// The LazyVStack itself stays (build 165's container; it
    /// also defers off-screen row builds), no `do {}` wrapper.
    /// clipShape, the tour `.id`, ForEach transaction identity
    /// and the row body are byte-identical to build 165.
    /// Regression: TransactionSearchTests hosts this list in
    /// a ScrollView and asserts its rendered content height
    /// (25 rows ≈ 1,700pt, never a thin bar).
    @ViewBuilder
    private var loadedListContent: some View {
        let shown = viewModel.shownTransactions
        // Speed (owner, Dec 15, 2026): these sets were
        // rebuilt inside every row (25x per render).
        // Hoisted once per list pass.
        let duplicateIds = pendingDuplicateIds
        let refundedIds = viewModel.isWeekMode ? viewModel.refundedChargeIds : []
        if shown.isEmpty {
            emptyState
        } else {
            // ONE continuous list (owner, Nov 11, 2026): a single
            // white card with a divider between rows — not a
            // separate card per transaction. The divider insets to
            // the text column (row padding 14 + icon 40 + gap 10).
            // Lazy (speed, Dec 1, 2026 — the search-typing lag;
            // restored Dec 16, 2026 — see the note above): only
            // visible rows build. NO onAppear on any row: rows
            // appearing must never append more rows (owner,
            // Dec 16, 2026 — manual Load More only).
            LazyVStack(spacing: 0) {
                ForEach(shown) { transaction in
                    transactionRow(transaction, isFirst: shown.first?.id == transaction.id,
                                   duplicateIds: duplicateIds, refundedIds: refundedIds)
                    if transaction.id != shown.last?.id {
                        Divider()
                            .padding(.leading, 64)
                    }
                }
            }
            .background(DesignTokens.surface)
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
            // Walkthrough anchor (build 48): the list itself.
            .tourAnchor(.transactionsList, tour: appState.tour)
            .id(TourAnchor.transactionsList)
        }
    }

    /// One list row, with its walkthrough anchor (build 48): the
    /// first row — the tour points at it and expands it for the
    /// "open a row" step — reports its frame via `.tourFrame`.
    /// Dec 15, 2026 (owner — Seforim Nook in Tzedaka gifts, not
    /// tappable): the first row must NOT carry a constant
    /// `.id(TourAnchor.firstRow)`. That overrode the transaction
    /// identity, so after a filter change SwiftUI could keep the
    /// previous first row's rendered content (a $20.67 charge)
    /// in the slot now holding the first charity gift, and taps
    /// landed on a row that no longer matched what was drawn.
    /// Every row keeps the ForEach's own (transaction) identity,
    /// unique per row; the tour reads the frame anchor only.
    ///
    /// Build 166 regression (owner video, Dec 15, 2026 — header
    /// "108 transactions", Review banner and Load More on screen,
    /// NO rows): the Dec 15 identity fix deleted the
    /// `if isFirst { row.id(...) } else { row }` tail but left
    /// `let row = TransactionRowView(...)` as the body's only
    /// statement. Under `@ViewBuilder` a body holding only a
    /// declaration builds `EmptyView`, so every row rendered
    /// empty while the count/total (from `allMatches`) and Load
    /// More (from non-empty `shownTransactions`) stayed correct —
    /// and it compiled green. This is therefore deliberately NOT
    /// `@ViewBuilder` and NOT bound to a `let`: the row is the
    /// single returned expression, so removing it is a compile
    /// error, never a silently empty list. Internal (not
    /// private) so TransactionSearchTests can pin that each
    /// shown transaction builds a real `TransactionRowView`.
    func transactionRow(_ transaction: Transaction, isFirst: Bool,
                        duplicateIds: Set<UUID>, refundedIds: Set<UUID>) -> some View {
        TransactionRowView(
            transaction: transaction,
            institutionName: transaction.cardSuffix == "0000"
                ? nil : viewModel.institutionBySuffix[transaction.cardSuffix],
            isExpanded: viewModel.expandedTransactionId == transaction.id,
            hasActions: viewModel.hasActions(for: transaction),
            searchQuery: viewModel.filters.search,
            // Build 52 (week mode): a charge with a
            // linked refund shows a "Refunded" mark
            // — its amount nets to $0 in the header
            // total, and the row keeps its original
            // amount. Only in week mode, where the
            // week's rows plus the refunds from the
            // week start onward are loaded, so the
            // mark is exact (build 53: the fetch is
            // date-range filtered, not whole-history).
            isRefunded: refundedIds.contains(transaction.id),
            // Owner, Nov 26, 2026 (Needs Review):
            // a row in a pending duplicate pair
            // carries a blue dot on its icon.
            isPendingDuplicate: duplicateIds.contains(transaction.id),
            // Event funds (owner, Nov 28, 2026 —
            // core): the small label for which fund
            // the row is on, resolved from the
            // loaded funds (nil when untagged).
            eventFundName: viewModel.eventFundName(for: transaction),
            // Split purchase (owner, Dec 1, 2026):
            // the "Split" label + the parts in the
            // detail, from the loaded splits.
            splitParts: viewModel.splitParts(for: transaction),
            refundDestinationLabel: viewModel.refundDestinationLabel(for: transaction),
            // Display names (owner, Dec 2, 2026 —
            // display follows aliases): the row title
            // resolves through the rules + aliases, so
            // a merged bank row reads under its rule's
            // display name.
            merchantRules: viewModel.merchantRules,
            merchantAliases: viewModel.merchantAliases,
            onToggle: {
                if viewModel.expandedTransactionId == transaction.id {
                    viewModel.expandedTransactionId = nil
                } else {
                    viewModel.expandedTransactionId = transaction.id
                }
            },
            onActions: { actionsTransaction = transaction }
        )
        // Walkthrough anchor (build 48): the first
        // row — the tour points at it and expands it
        // for the "open a row" step. Nov 28, 2026
        // (tour highlight FALLBACK): this anchor
        // reports a VALUE-based frame (GeometryReader
        // + TourAnchorFrameKey — the v2 mechanism),
        // not an anchorPreference — the shell overlay
        // receives nothing for .firstRow through
        // TourAnchorKey (diagnostic runs 46082844316
        // and 46086053282; the leaf move onto the
        // header Button inside the row did not arrive
        // either).
        .tourFrame(
            isFirst ? .firstRow : nil,
            tour: appState.tour
        )
        .tourAnchor(isFirst ? .firstRow : nil, tour: appState.tour)
        .id(transaction.id)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(emptyStateText)
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.muted)
            if viewModel.filters.isSearchOrFilterActive {
                Button("Clear Search and Filters") {
                    viewModel.clearSearchAndFilters()
                }
                .buttonStyle(SmallTertiaryButtonStyle())
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
    }

    private var emptyStateText: String {
        if viewModel.filters.amountRangeInvalid {
            return "Minimum amount is above the maximum amount — change one of them to see transactions."
        }
        if viewModel.filters.status == .refunds, viewModel.filters.isSearchOrFilterActive {
            return "No refunds in this list yet."
        }
        if viewModel.filters.status == .charity, viewModel.filters.isSearchOrFilterActive {
            return "No charity gifts in this list yet — record one from Add, or mark a posted donation as a gift."
        }
        if viewModel.filters.isSearchOrFilterActive {
            // Dec 5, 2026 (owner — Load More visibility): an empty
            // result never offers Load More (see `showsLoadMore`),
            // so the no-match copy never points at it. The Dec 3
            // T-14 sentence ("load more below to search the rest")
            // is gone: it only ever rendered on an empty list,
            // where Load More no longer appears — and telling the
            // user to load more to search the rest, under a list
            // with no rows, is what the owner called funny. To
            // search older rows, clear the search and tap Load More
            // on the full list.
            return "No matching transactions. Try a different search, or clear the search and filters."
        }
        return "No transactions here yet — add one by hand above, or connect a bank account and sync."
    }

    @ViewBuilder
    private var loadMoreButton: some View {
        // Build 99 (loading audit): hidden until the page has
        // revealed (`reviewReady`) — it belongs to the loaded list,
        // not to the skeleton. Dec 5, 2026 (owner — Load More
        // visibility): `showsLoadMore` also requires a non-empty
        // shown list — an empty result never shows the button,
        // even when older rows are still unloaded. Dec 5, 2026
        // (audit P2): while a Load More fetch is in flight the
        // button reads "Loading…" — taps during the fetch are
        // ignored by loadMore's guard, and the button used to look
        // exactly the same while loading, so a second tap silently
        // did nothing. The label is the feedback; the button is
        // never greyed out (PrimaryButtonStyle has no disabled
        // treatment), so it reads as busy, not dead. Owner,
        // Dec 16, 2026: this button is the ONLY way the list
        // grows (no auto-load), so its slot is height-stable —
        // the idle and loading labels occupy the same fixed
        // minimum height in the same place below the list, the
        // existing rows never move while it loads, and the
        // appended rows land above it, pushing it down by
        // exactly their height. It hides entirely when no more
        // rows remain (`showsLoadMore` false).
        if viewModel.showsLoadMore {
            Button(viewModel.isLoadingMore || viewModel.isSearchingAllHistory ? "Loading…" : "Load More") {
                Task { await viewModel.loadMore() }
            }
            .buttonStyle(PrimaryButtonStyle())
            .frame(minHeight: 44)
            .disabled(viewModel.isLoadingMore || viewModel.isSearchingAllHistory)
            .accessibilityLabel(viewModel.isLoadingMore || viewModel.isSearchingAllHistory ? "Loading more transactions" : "Load more transactions")
        }
    }
}

/// Small grey-outline style for the Transactions header "⋯" menu
/// button (build 65, item 12): white background, 1pt grey #6b7280
/// border, ink text — the third treatment in the header trio
/// (solid blue "+ Add" / grey-fill "Filters" / grey outline "⋯"),
/// so no two header buttons share a colour or look very similar.
/// Same sizing as `SmallTertiaryButtonStyle` (14pt semibold,
/// 8pt vertical / 12pt horizontal, 8pt radius). Deliberately NOT
/// the shared `OutlineButtonStyle` — that one is brand-blue
/// border + text, which would read as a second blue button next
/// to "+ Add".
public struct SmallGreyOutlineButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(DesignTokens.ink)
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .background(DesignTokens.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(DesignTokens.muted, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

// MARK: - Filters sheet (§7.3)

/// Bottom sheet: handle bar, heading "Filters" (RETHOUGHT, Nov 11,
/// 2026 — owner: "this page needs to be rethought"). One clear
/// control per question, nothing fighting anything else:
/// - When: ONE button ("Choose Dates" / "This Week" / "This Month" /
///   "Nov 8 – Nov 14") that opens ONE calendar — tap a start date,
///   then an end date. Quick picks (This Week / This Month) sit at
///   the top of the calendar; Clear lives in the calendar toolbar
///   (owner, Nov 12, 2026 — All Time is gone, Clear does that job).
///   No month dropdown, no "This week" toggle, no From/To fields on
///   this page.
/// - Status select: All transactions / Charity gifts / Spending /
///   Extra Fund / Pending / Posted / Refunds — plus one entry per
///   active event fund (Chanuka…), built from the household's funds
///   (Dec 5, 2026 — Item C, Half 1), so a new fund's filter appears
///   with no code change. Card / Account select ("All cards" default).
/// - Amount: Min / Max side by side (placeholders `$0.00`). Bounds
///   compare to the SIGNED amount; either end alone works; blank /
///   unparseable = no limit; min > max is a validation state, not an
///   empty result.
/// - Sort by: ONE picker with all four options (Newest / Oldest /
///   High to low / Low to high). Amount sort
///   is by absolute value. Sort persists (`hb-tx-sort`); month/card
///   persist (`hb-tx-month`, `hb-tx-card`).
/// - Fields: clean neutral — white with a light border, dark ink
///   lettering (the pale blue fill + blue lettering the owner called
///   ugly is gone; the dark-ink lettering is his narrower fix, kept).
///   Every control shares the same height (40pt minimum), squarish
///   with rounded edges (cornerRadius 10) — no round pills.
/// - Everything is draft-held: nothing applies until Apply. Apply
///   commits the whole draft and closes; Cancel restores the snapshot
///   taken on open and leaves the list unchanged; Reset (a small plain
///   link under the buttons, not a third button) clears everything to
///   defaults and closes.
/// - Bottom row: Apply (primary) / Cancel (tertiary) only.
/// The Filters sheet's scroll-content height, measured from the
/// real layout — the two scroll sections (fields + action bar)
/// each report their height and the key sums them; the detent
/// adds the gap between them (see `filterFirstDetent`).
private struct FilterSheetContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value += nextValue()
    }
}

/// The sheet's bottom safe-area inset (home-indicator zone),
/// measured from the real layout — the detent must include it
/// or the last row is short by exactly this much.
private struct FilterSheetBottomSafeInsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

public struct TransactionsFilterSheet: View {
    @Bindable var viewModel: TransactionsViewModel
    let onDismiss: () -> Void
    /// Custom fund names (build 37 — fund rename, owner Nov 16,
    /// 2026): the household's `fund_names` map, so the Status
    /// picker shows a renamed fund's name. [:] means the defaults.
    let fundNames: [String: String]

    /// Snapshot taken on open; Cancel restores it.
    @State private var snapshot: TransactionFilters
    /// The Status picker's selection (Dec 5, 2026 — Item C, Half 1):
    /// a fixed status, or one event fund. One picker, one list —
    /// the fund entries sit under the fixed statuses, so a new
    /// fund's filter appears with no code change and an ended
    /// fund's entry drops off. Sheet-held like the rest; Apply
    /// commits it, Reset clears it, Cancel restores the snapshot.
    private enum StatusPick: Hashable {
        case status(TransactionStatusFilter)
        case fund(UUID)
    }
    /// Sheet-held values: nothing commits until Apply.
    @State private var draftStatusPick: StatusPick
    @State private var draftWhen: WhenSelection
    @State private var draftCard: String
    /// P2P payments only (owner, Nov 29, 2026): one toggle for
    /// the whole P2P category (Zelle, PayPal, Venmo, Cash App
    /// together) — the payment-method filter, independent of
    /// kind/classification. Draft-held like the rest; Apply
    /// commits it, Reset clears it, Cancel restores the snapshot.
    @State private var draftP2P: Bool
    @State private var draftSort: TransactionSort
    @State private var minText: String = ""
    @State private var maxText: String = ""
    /// Which amount field holds the keyboard — the decimal pad
    /// has no return key, so the keyboard toolbar's Done button
    /// is the only way out (owner, Nov 13, 2026).
    @FocusState private var focusedField: AmountField?
    /// Measured scroll-content height + bottom safe-area inset,
    /// for the sheet's first detent (see `sheetDetents` below).
    @State private var contentHeight: CGFloat = 0
    @State private var bottomSafeInset: CGFloat = 0

    private enum AmountField: Hashable { case min, max }

    public init(viewModel: TransactionsViewModel, fundNames: [String: String] = [:], onDismiss: @escaping () -> Void) {
        self.viewModel = viewModel
        self.fundNames = fundNames
        self.onDismiss = onDismiss
        _snapshot = State(initialValue: viewModel.filters)
        if let fundId = viewModel.filters.eventFundId {
            _draftStatusPick = State(initialValue: .fund(fundId))
        } else {
            _draftStatusPick = State(initialValue: .status(viewModel.filters.status))
        }
        _draftWhen = State(initialValue: viewModel.filters.whenSelection)
        _draftCard = State(initialValue: viewModel.filters.card)
        _draftP2P = State(initialValue: viewModel.filters.p2pOnly)
        _draftSort = State(initialValue: viewModel.filters.sort)
        _minText = State(initialValue: viewModel.filters.minCents.map { String(format: "%.2f", Double($0) / 100.0) } ?? "")
        _maxText = State(initialValue: viewModel.filters.maxCents.map { String(format: "%.2f", Double($0) / 100.0) } ?? "")
    }

    /// The sheet's detents, measured from the real layout
    /// (owner, Dec 1, 2026 — the fitted sheet collapsed to one
    /// field on device, the third flag on this sheet).
    /// `.presentationSizing(.fitted)` cannot size a sheet whose
    /// content is a ScrollView: a ScrollView reports no intrinsic
    /// content height in the fitting pass, so the sheet sized to
    /// a fraction of its fields (on build 138: only the Spending
    /// picker showed). The same failure class as the merchant
    /// editor's fitted height — so this mirrors the Actions
    /// sheet's working pattern instead: the scroll content's
    /// real height, plus the chrome around it, capped at 92% of
    /// the screen, as the first detent; `.large` stays the second
    /// detent. Until the first layout pass measures it,
    /// `.fraction(0.8)` is the fallback — and the set changes
    /// shape (fraction → height) once measured, which a
    /// presented sheet reliably applies.
    private var sheetDetents: Set<PresentationDetent> {
        if let first = filterFirstDetent {
            return [first, .large]
        }
        return [.fraction(0.8), .large]
    }

    /// The first detent: tall enough to show every field plus
    /// Apply + Reset Filters with no scrolling on a normal phone,
    /// and no taller — the content fills the sheet, no huge empty
    /// middle (owner, Nov 27, 2026). Nil until the content is
    /// measured, so the caller falls back to the fixed fractions.
    private var filterFirstDetent: PresentationDetent? {
        guard contentHeight > 0 else { return nil }
        let screenHeight = UIScreen.main.bounds.height
        guard screenHeight > 0 else { return nil }
        // Chrome above/below the scroll content: the inline nav
        // bar (44pt) + the drag indicator (~20pt) + the bottom
        // safe-area inset + 16pt slack — 8pt for the gap between
        // the fields section and the action bar (the summed
        // content height does not include it) and 8pt so the
        // last row can never sit half-clipped by rounding.
        let chrome = 44 + 20 + bottomSafeInset + 16
        let fitted = contentHeight + chrome
        return .height(min(fitted, screenHeight * 0.92))
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                // Compact (owner, Nov 14, 2026): the section
                // headers are gone — each field's own value says
                // what it is ("All transactions", "Choose Dates",
                // "All cards", "Newest") — and the fields
                // are shorter (40pt, was 44pt), so the whole sheet
                // fits on one screen without scrolling. Only the
                // Min / Max labels stay: two side-by-side amount
                // fields need them to tell the ends apart.
                VStack(alignment: .leading, spacing: 12) {
                    // Status — the picker value says it.
                    // Build 65: `.tzedaka` is NOT offered here — it
                    // needs the accrual id set, which only the
                    // Tzedaka sheet handoff supplies. A list that
                    // arrived pre-filtered to Tzedaka keeps its
                    // status (the picker just shows "Status" until
                    // another pick is made). Dec 5, 2026 (Item C):
                    // the same grace for a fund pick — a list that
                    // arrived pre-filtered to a fund keeps its pick
                    // while the fund is still active; an ended fund
                    // just shows "Status" until another pick is made.
                    Picker("Status", selection: $draftStatusPick) {
                        ForEach(TransactionStatusFilter.allCases.filter { $0 != .tzedaka }, id: \.self) { status in
                            Text(status.label(customNames: fundNames)).tag(StatusPick.status(status))
                        }
                        // Dec 5, 2026 (Item C, Half 1): one entry
                        // per active event fund, under the fixed
                        // statuses — the list is built from the
                        // household's funds at open, so a new fund
                        // appears on its own and an ended fund's
                        // entry drops off (its rows stay under All).
                        ForEach(viewModel.filterableEventFunds) { fund in
                            Text(fund.name).tag(StatusPick.fund(fund.id))
                        }
                    }
                    .pickerStyle(.menu)
                    // Owner, Nov 13, 2026: the picked value
                    // reads black, not blue — the menu label
                    // follows the tint.
                    .tint(DesignTokens.ink)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    // Owner, Nov 27, 2026 (item 3): the whole row
                    // opens the menu, not just the label text — a
                    // menu Picker's hit area is only its label, so
                    // tapping the empty right side did nothing.
                    .contentShape(Rectangle())
                    .padding(.horizontal, 14)
                    .background(DesignTokens.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(DesignTokens.border, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    // When — ONE button + ONE calendar (owner, Nov 11,
                    // 2026). The button shows the range; the calendar
                    // picks a start date, then an end date.
                    NavigationLink {
                        DateRangeCalendarView(selection: $draftWhen)
                    } label: {
                        HStack {
                            Text(draftWhen.label)
                                .font(.system(size: 15))
                                .foregroundStyle(DesignTokens.ink)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(DesignTokens.muted)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .background(DesignTokens.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(DesignTokens.border, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }

                    // Card / Account — the picker value says it.
                    // Dec 5, 2026 (audit P3): the options come from
                    // the full history, not the loaded page — a card
                    // whose rows are all older than page 1 still
                    // appears (same derivation as the export view).
                    Picker("Card", selection: $draftCard) {
                        Text("All cards").tag("all")
                        ForEach(viewModel.cardsForFilterSheet, id: \.self) { card in
                            Text(card).tag(card)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(DesignTokens.ink)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    // Owner, Nov 27, 2026 (item 3): the whole row
                    // opens the menu, not just the label text (see
                    // the Status picker above).
                    .contentShape(Rectangle())
                    .padding(.horizontal, 14)
                    .background(DesignTokens.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(DesignTokens.border, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    // P2P payments only (owner, Nov 29, 2026): one
                    // toggle for the whole P2P category — Zelle,
                    // PayPal, Venmo and Cash App together, by
                    // payment method, regardless of kind or
                    // classification. There is no payment-method
                    // section yet, so it sits here, after Card
                    // (the payment-source filter) — the two
                    // payment filters together. Same full-width
                    // rounded-row treatment as the pickers above.
                    Toggle(isOn: $draftP2P) {
                        Text("P2P payments only")
                            .font(.system(size: 15))
                            .foregroundStyle(DesignTokens.ink)
                    }
                    .tint(DesignTokens.primary)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .padding(.horizontal, 14)
                    .background(DesignTokens.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(DesignTokens.border, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    // Amount + Sort on one row where they fit
                    // (owner Nov 15, 2026): the iPad sheet is wide
                    // enough for the shrunk sort box beside the
                    // Min/Max fields; on iPhone the row would not
                    // fit (343pt), so it stays stacked. The "Sort"
                    // label only appears on the shared row — stacked,
                    // the picker's own value says what it is, like
                    // the other fields (owner, Nov 14, 2026).
                    // Dec 17, 2026 popup audit: this was keyed on
                    // the regular size class, which a presented
                    // sheet never has (iPad sheets are compact), so
                    // the shared row never appeared. Keyed on the
                    // actual width now: the row needs 300 + 12 +
                    // 180pt, which the ~540pt iPad sheet has and
                    // the 390pt iPhone sheet does not.
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 12) {
                            amountBlock
                                .frame(minWidth: 300)
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Sort")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(DesignTokens.ink)
                                sortPicker
                            }
                            .frame(minWidth: 180, maxWidth: .infinity)
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            amountBlock
                            sortPicker
                        }
                    }

                }
                .padding()
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: FilterSheetContentHeightKey.self, value: proxy.size.height)
                    }
                )
                // The action bar lives INSIDE the scroll content
                // (owner, Dec 1, 2026 — the Filters sheet cut
                // "Reset Filters" off at its bottom edge): the bar
                // used to be pinned below the fields with
                // safeAreaInset (build 75, F-10), but a
                // NavigationStack + ScrollView + safeAreaInset bar
                // is not counted in the fitted sheet's measured
                // height, so the bottom button was clipped at the
                // sheet's edge. Inside the content, the measured
                // detent includes Apply + Reset too, so they can
                // never be cut off. The sheet sizes to its content
                // (no scrolling on a normal phone), so the buttons
                // stay visible without scrolling, exactly as the
                // pinned bar showed them.
                VStack(alignment: .leading, spacing: 12) {
                    Divider()
                    // Build 70, item 5 (owner, Nov 24, 2026): the
                    // Cancel button is gone — the top-left Back
                    // button + swipe-right dismiss without applying,
                    // so Cancel was a third redundant way out.
                    Button("Apply") { apply() }
                        .buttonStyle(PrimaryButtonStyle())
                        // Audit (Dec 1, 2026 — owner rule: no
                        // greyed-out buttons, only buttons that
                        // work): Apply used to disable + dim to 0.6
                        // while the amount range was invalid, so
                        // the sheet sat with a dead button. It stays
                        // tappable now — a tap with an invalid
                        // range answers with a red toast (see
                        // apply()) and the sheet stays open; the
                        // error box above already says why.
                    // Reset is a real button (owner, Nov 14, 2026):
                    // as a plain grey link under Apply / Cancel it
                    // did not read as tappable. Full-width outline,
                    // below the Apply / Cancel row — a third button
                    // in a different treatment, so no two adjacent
                    // buttons share a colour.
                    Button("Reset Filters") { reset() }
                        .buttonStyle(OutlineButtonStyle())
                }
                .padding()
                .background(DesignTokens.surface)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: FilterSheetContentHeightKey.self, value: proxy.size.height)
                    }
                )
            }
            // Dragging the sheet dismisses the keyboard too — the
            // number pad has no return key, so Done + drag are
            // the two ways out (owner, Nov 13, 2026).
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
        }
        .toolbar {
            // Build 70, item 2 (owner, Nov 24, 2026): a back
            // button top left — the Filters cover had none, so
            // Cancel was the only way out. Back dismisses
            // without applying, exactly like Cancel did (item 5
            // removes the Cancel button now that Back exists).
            ToolbarItem(placement: .topBarLeading) {
                // Build 129: 44pt here, not the 60pt default — a
                // 60pt frame inside a toolbar item would distort
                // the navigation bar, and this sheet was verified
                // fine.
                BackButton(action: cancel, hitSize: 44)
            }
            // Keyboard Done (owner, Nov 13, 2026): the decimal
            // pad has no return key and no other way to dismiss
            // it — this button resigns the amount field.
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focusedField = nil }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DesignTokens.primary)
            }
        }
        // iPad width (owner, Nov 12, 2026): 600pt in the regular
        // size class, full-width on iPhone — same treatment as the
        // Weekly Budget sheet. The calendar pushed from here also
        // gets the extra width for its month grid.
        .popupSheetWidth()
        // Build 70, item 2 (owner, Nov 24, 2026): swipe-right
        // dismisses the Filters cover (matching the new Back
        // button), and re-enables the navigation pop gesture so
        // swipe-right also pops the Choose Dates page back to
        // Filters. The Filters cover has no SheetHeader, so
        // neither gesture comes from there.
        .sheetSwipeBack()
        .enableSwipeBack()
        .presentationDetents(sheetDetents)
        .onPreferenceChange(FilterSheetContentHeightKey.self) { contentHeight = $0 }
        .onPreferenceChange(FilterSheetBottomSafeInsetKey.self) { bottomSafeInset = $0 }
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: FilterSheetBottomSafeInsetKey.self, value: proxy.safeAreaInsets.bottom)
            }
        )
    }

    /// Draft amount bounds are invalid when both ends parse and
    /// min > max — a validation state, not an empty result.
    private var draftAmountInvalid: Bool {
        guard let min = TransactionFormatting.parseDollarsStrict(minText),
              let max = TransactionFormatting.parseDollarsStrict(maxText) else { return false }
        return min > max
    }

    /// Amount — draft-held like the rest; the validation reads the
    /// draft text, not the live filter. Min / Max carry visible
    /// labels above the fields (T-P1-4), and the fields share the
    /// sheet rows' fill (sheetRowFieldFill = surface, owner
    /// Dec 14, 2026 — the lighter field fill blended into the
    /// sheet) + 1pt border + cornerRadius 12, 48pt tall like
    /// the rows above (T-P2-4). The $ is a fixed prefix inside the field
    /// (owner, Nov 13, 2026) — display only, never part of the typed
    /// text, so parsing is unchanged. No "Amount" header (owner,
    /// Nov 14, 2026): the Min / Max labels say what the fields are.
    private var amountBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Min")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    HStack(spacing: 2) {
                        Text("$")
                            .font(.system(size: 17))
                            .foregroundStyle(DesignTokens.ink)
                        TextField("0.00", text: $minText)
                            .foregroundColor(DesignTokens.ink)
                            .keyboardType(.decimalPad)
                            .focused($focusedField, equals: .min)
                    }
                        .padding(.horizontal, 14)
                        .frame(maxWidth: 140, minHeight: 48, alignment: .leading)
                        .background(DesignTokens.sheetRowFieldFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(DesignTokens.border, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Max")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    HStack(spacing: 2) {
                        Text("$")
                            .font(.system(size: 17))
                            .foregroundStyle(DesignTokens.ink)
                        TextField("0.00", text: $maxText)
                            .foregroundColor(DesignTokens.ink)
                            .keyboardType(.decimalPad)
                            .focused($focusedField, equals: .max)
                    }
                        .padding(.horizontal, 14)
                        .frame(maxWidth: 140, minHeight: 48, alignment: .leading)
                        .background(DesignTokens.sheetRowFieldFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(DesignTokens.border, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            if draftAmountInvalid {
                SoftErrorBox("Minimum amount is above the maximum amount — change one of them to see transactions.")
            }
        }
    }

    /// Sort — one picker with all four options (was a "Date" /
    /// "Amount" dropdown plus a separate direction button). The
    /// picker value says it.
    private var sortPicker: some View {
        Picker("Sort by", selection: $draftSort) {
            ForEach(TransactionSort.allCases, id: \.self) { sort in
                Text(sort.label).tag(sort)
            }
        }
        .pickerStyle(.menu)
        .tint(DesignTokens.ink)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        // Owner, Nov 27, 2026 (item 3): the whole row opens the
        // menu, not just the label text (see the Status picker).
        .contentShape(Rectangle())
        .padding(.horizontal, 14)
        .background(DesignTokens.surface)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    /// Apply commits the whole draft (status, when, card, P2P,
    /// sort, amount bounds) and closes. The when choice goes through
    /// `setWhenSelection`, so the applied filter holds exactly one
    /// date choice — never This week ON with dates set.
    /// Audit (Dec 1, 2026 — owner rule: no greyed-out buttons):
    /// Apply is never disabled — with an invalid amount range the
    /// tap answers with a red toast and the sheet stays open
    /// instead of applying (the error box above already says why).
    private func apply() {
        guard !draftAmountInvalid else {
            viewModel.showConfirmation("Minimum amount is above the maximum amount.", kind: .error)
            return
        }
        switch draftStatusPick {
        case .status(let status):
            viewModel.filters.status = status
            viewModel.filters.eventFundId = nil
            viewModel.filters.eventFundName = nil
        case .fund(let id):
            // A fund pick clears a kind-ish status (a Spending
            // status requires eventFundId == nil, so the two
            // together match nothing) and records the fund's name
            // for the chip label.
            viewModel.filters.status = .all
            viewModel.filters.eventFundId = id
            viewModel.filters.eventFundName = viewModel.filterableEventFunds.first(where: { $0.id == id })?.name
        }
        viewModel.filters.setWhenSelection(draftWhen)
        viewModel.filters.card = draftCard
        viewModel.filters.p2pOnly = draftP2P
        viewModel.filters.sort = draftSort
        viewModel.filters.minCents = TransactionFormatting.parseDollarsStrict(minText)
        viewModel.filters.maxCents = TransactionFormatting.parseDollarsStrict(maxText)
        viewModel.filterChanged()
        onDismiss()
    }

    /// Reset clears everything to defaults — including the search
    /// box, via `clearSearchAndFilters` (T-P1-1).
    private func reset() {
        viewModel.clearSearchAndFilters()
        let defaults = TransactionFilters()
        draftStatusPick = .status(defaults.status)
        draftWhen = defaults.whenSelection
        draftCard = defaults.card
        draftP2P = defaults.p2pOnly
        draftSort = defaults.sort
        minText = ""
        maxText = ""
        viewModel.filterChanged()
        onDismiss()
    }

    /// Cancel restores the snapshot taken on open and leaves the list
    /// unchanged. Build 53 (audit C7): filterChanged() now exits
    /// week mode, so Cancel must NOT call it — it restores the
    /// snapshot and persists only, and the list (including week
    /// mode) stays exactly as it was.
    private func cancel() {
        viewModel.filters = snapshot
        viewModel.persistFilters()
        onDismiss()
    }
}

/// ONE date control (owner, Nov 11, 2026): one button opens one
/// calendar; tap a start date, then an end date. Quick picks (This
/// Week / This Month) sit at the top; a third tap restarts the
/// range. The chosen range feeds the one date-range chip on the
/// Transactions page ("Nov 8 – Nov 14").
///
/// Shared (owner, Nov 12, 2026): the History date filter
/// (`HistoryDateFilterCard`, Past Weeks + Activity) presents this
/// same calendar in a sheet, bound to a `WhenSelection` it commits
/// into From/To drafts — there is exactly one range calendar.
/// Not private: SettingsShared.swift uses it; its internals stay
/// private to the struct.
///
/// Reworked Nov 12, 2026 (owner): the system graphical DatePicker
/// cannot render a range fill, so this is a custom month grid —
/// start and end are solid blue circles, the days between carry a
/// light-blue band, hotel-style. All Time is gone (Clear does that
/// job); Clear lives in the toolbar top-right, by the back arrow,
/// so Done is full-width and centered at the bottom.
struct DateRangeCalendarView: View {
    @Binding var selection: WhenSelection
    @Environment(\.dismiss) private var dismiss

    /// The range being built: first tap = start, second tap = end.
    @State private var pendingStart: Date?
    @State private var pendingEnd: Date?
    /// First day of the month currently shown.
    @State private var visibleMonth: Date = Calendar.current.date(
        from: Calendar.current.dateComponents([.year, .month], from: Date())
    ) ?? Date()

    private static let monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMMM yyyy"
        return formatter
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Quick Picks")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                    HStack(spacing: 10) {
                        // Build 64 (F-23): the quick picks were two
                        // adjacent identical outline buttons — the
                        // exact shape the no-adjacent-same-treatment
                        // rule forbids. Now one is primary blue and
                        // the other a quiet text link. The primary
                        // is compact (same padding as the soft
                        // button), not the full-width PrimaryButton
                        // treatment — the two picks share one row.
                        Button("This Week") { choose(.thisWeek) }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.vertical, 6)
                            .padding(.horizontal, 10)
                            .background(DesignTokens.primaryFill)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        Button("This Month") { choose(.thisMonth) }
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.primary)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    pendingLabel
                    monthHeader
                    weekdayHeader
                    monthGrid
                }

                Button("Done") { done() }
                    .buttonStyle(PrimaryButtonStyle())
            }
            .padding()
        }
        .navigationTitle("Choose Dates")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            // T-P2-10: the owner Back treatment (light blue #3b82f6,
            // bold 700, 15px), not the system back button. Bare
            // chevron, no text (owner, Nov 15, 2026): "← Back"
            // truncated to "←…" here — the centred title + trailing
            // Clear squeeze the leading item — and a truncated
            // button must never ship. A symbol cannot truncate.
            ToolbarItem(placement: .topBarLeading) {
                // Build 124 (owner, Nov 29, 2026): the shared
                // BackButton — the bare chevron here was ~9x15pt
                // and nearly untappable. Build 129: 44pt here, not
                // the 60pt default — a 60pt frame inside a toolbar
                // item would distort the navigation bar, and this
                // page was verified fine.
                BackButton(action: { dismiss() }, hitSize: 44)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Clear") { choose(.allTime) }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.primary)
            }
        }
        .onAppear {
            // Seed the pending range from the current selection
            // (stored as YYYY-MM-DD strings) — for This Week /
            // This Month too (T-P2-9), so the calendar opens with
            // the range highlighted and the label showing it,
            // instead of opening blank.
            switch selection {
            case .custom(let from, let to):
                pendingStart = TransactionFormatting.dateFromString(from)
                pendingEnd = TransactionFormatting.dateFromString(to)
            case .thisWeek:
                let bounds = TransactionFormatting.currentWeekBounds()
                pendingStart = TransactionFormatting.dateFromString(bounds.start)
                pendingEnd = TransactionFormatting.dateFromString(bounds.end)
            case .thisMonth:
                let bounds = TransactionFormatting.currentMonthBounds()
                pendingStart = TransactionFormatting.dateFromString(bounds.start)
                pendingEnd = TransactionFormatting.dateFromString(bounds.end)
            case .allTime:
                break
            }
            if let start = pendingStart,
               let firstOfMonth = Calendar.current.date(
                from: Calendar.current.dateComponents([.year, .month], from: start)) {
                visibleMonth = firstOfMonth
            }
        }
        // Build 70, item 2 (owner, Nov 24, 2026): the hidden
        // system back button turns the navigation pop gesture off,
        // so swipe-right did nothing on this page. Re-enable it —
        // the page is pushed from the Filters and Export sheets,
        // and from the Settings calendar cover (where it is the
        // root, so the gesture is harmless there).
        .enableSwipeBack()
    }

    // MARK: - Range label

    /// Start-only reads "Nov 19 – Pick end date" with the start
    /// date in blue until the end is picked (owner, Nov 12, 2026).
    @ViewBuilder
    private var pendingLabel: some View {
        switch (pendingStart, pendingEnd) {
        case (nil, _):
            Text("Tap a start date")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
        case (let start?, nil):
            Text(TransactionFormatting.displayDay(TransactionFormatting.string(from: start)))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DesignTokens.primary)
            + Text(" – Pick end date")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
        case (let start?, let end?):
            let from = TransactionFormatting.string(from: start)
            let to = TransactionFormatting.string(from: end)
            if start == end {
                Text(TransactionFormatting.displayDay(from))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
            } else {
                Text("\(TransactionFormatting.displayDay(from)) – \(TransactionFormatting.displayDay(to))")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
            }
        }
    }

    // MARK: - Custom calendar grid

    private var monthHeader: some View {
        HStack {
            Button { shiftMonth(by: -1) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.primary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Previous month")
            Spacer()
            Text(Self.monthFormatter.string(from: visibleMonth))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
            Spacer()
            Button { shiftMonth(by: 1) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.primary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Next month")
        }
    }

    /// SUN–SAT headers, rotated to the device calendar's first
    /// weekday so they line up with the grid below.
    private var weekdayHeader: some View {
        HStack(spacing: 0) {
            ForEach(weekdaySymbols, id: \.self) { symbol in
                Text(symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DesignTokens.muted)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var weekdaySymbols: [String] {
        let symbols = Calendar.current.shortWeekdaySymbols.map { $0.uppercased() }
        let start = Calendar.current.firstWeekday - 1
        guard start > 0 else { return symbols }
        return Array(symbols[start...] + symbols[..<start])
    }

    private var monthGrid: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7),
            spacing: 4
        ) {
            // Enumerated by position: the leading blanks are all nil
            // and would collide as ForEach ids.
            ForEach(Array(daysInVisibleMonth().enumerated()), id: \.offset) { _, day in
                if let day {
                    dayCell(day)
                } else {
                    Color.clear.frame(height: 44)
                }
            }
        }
    }

    /// The visible month's days as [Date?], with nil leading blanks
    /// so the 1st lands under the right weekday header.
    private func daysInVisibleMonth() -> [Date?] {
        let calendar = Calendar.current
        guard let monthInterval = calendar.dateInterval(of: .month, for: visibleMonth),
              let dayRange = calendar.range(of: .day, in: .month, for: visibleMonth)
        else { return [] }
        let firstWeekday = calendar.component(.weekday, from: monthInterval.start)
        let leadingBlanks = (firstWeekday - calendar.firstWeekday + 7) % 7
        var days: [Date?] = Array(repeating: nil, count: leadingBlanks)
        for day in dayRange {
            if let date = calendar.date(byAdding: .day, value: day - 1, to: monthInterval.start) {
                days.append(date)
            }
        }
        return days
    }

    /// Start / end: solid blue circle, white number. Days strictly
    /// between: light-blue fill band across the whole cell, so the
    /// picked range reads as one hotel-style span.
    private func dayCell(_ date: Date) -> some View {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: date)
        let isStart = pendingStart.map { calendar.isDate($0, inSameDayAs: day) } ?? false
        let isEnd = pendingEnd.map { calendar.isDate($0, inSameDayAs: day) } ?? false
        let inRange: Bool = {
            guard let start = pendingStart, let end = pendingEnd else { return false }
            return day >= start && day <= end
        }()
        return Button { pick(day) } label: {
            ZStack {
                if inRange {
                    Rectangle().fill(DesignTokens.paleBlue)
                }
                if isStart || isEnd {
                    Circle()
                        // Dark theme (owner, Nov 29, 2026): the
                        // white day number sits on this fill, so it
                        // takes the fixed primary fill — white on
                        // the lightened dark-mode primary would
                        // fail contrast.
                        .fill(DesignTokens.primaryFill)
                        .frame(width: 36, height: 36)
                }
                Text("\(calendar.component(.day, from: day))")
                    .font(.system(size: 16, weight: (isStart || isEnd) ? .semibold : .regular))
                    .foregroundStyle((isStart || isEnd) ? .white : DesignTokens.ink)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            // Whole-cell tap target (owner, Nov 15, 2026 app-wide
            // pass): an ordinary day is just a number with no
            // background, so without this only the digits respond.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(TransactionFormatting.displayDay(TransactionFormatting.string(from: day)))\(isStart ? ", range start" : "")\(isEnd ? ", range end" : "")")
    }

    private func shiftMonth(by months: Int) {
        if let shifted = Calendar.current.date(byAdding: .month, value: months, to: visibleMonth) {
            visibleMonth = shifted
        }
    }

    private func pick(_ date: Date) {
        let day = Calendar.current.startOfDay(for: date)
        if pendingStart == nil || pendingEnd != nil {
            // First tap, or a third tap restarts the range.
            pendingStart = day
            pendingEnd = nil
        } else if let start = pendingStart {
            if day < start {
                // Tapped earlier than the start: the range is day–start.
                pendingEnd = start
                pendingStart = day
            } else {
                pendingEnd = day
            }
        }
    }

    private func choose(_ when: WhenSelection) {
        selection = when
        dismiss()
    }

    private func done() {
        if let start = pendingStart, let end = pendingEnd {
            selection = .custom(
                from: TransactionFormatting.string(from: start),
                to: TransactionFormatting.string(from: end)
            )
        } else if let start = pendingStart {
            // One date only: a single-day range.
            let day = TransactionFormatting.string(from: start)
            selection = .custom(from: day, to: day)
        }
        dismiss()
    }
}
