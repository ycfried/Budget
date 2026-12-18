// STAGE — AppShellView.swift
//
// App shell + page select (CLONE_SPEC §0.1–0.2, §2.2).
// Home on EVERY fresh load (app start, login, reopen), never on
// in-app navigation. Build 65: there is NO TabView and NO bottom
// tab bar any more. The shell switches on `appState.selectedTab`
// (home / transactions / funds) and renders ONE PageSelectControl
// (SharedViews) below the top bar, above the switched content —
// the single Home/Transactions/Funds control for all three tabs,
// on iPhone and iPad. History: the TabView rendered as a top
// segmented pill on iPad (regular size class) above Home's /
// Funds' own PageSelectControl floaters — two page selects at
// once. Build 64's `.tabViewStyle(.tabBarOnly)` did not hold —
// the duplicate was still seen on Home AND Funds — so build 65
// removes the TabView outright (and the per-page floaters with
// it). Losing swipe-between-tabs is accepted: the owner
// navigates via the page select. The `UseFloatingTabBar` default
// was removed from OnBudgetApp.init with the TabView — see
// that file.
// The top bar keeps just the title
// (household name) + the profile menu, plus the bank-sync button
// on the left on the Home tab (build 71 — it moved off the
// Spending card).
// Settings is NOT a tab — reached from the profile menu only, as a
// full-screen cover over the current tab.
// Top bar: white, bottom hairline, title centred, profile button
// right (white bg, dark icon, light-grey border, no blue fill).
// The profile menu offers Settings and Sign Out.
//
// Wiring (integration, Nov 9, 2026 — the placeholders are gone):
// - Home: `HomeView(appState:householdId:)` (Auth/Home builder).
// - Transactions: `TransactionsView(viewModel:appState:)`; the view
//   model is created here once the household is known and consumes
//   the shell handoffs `pendingWeekFilter` / `pendingTransactionJump`.
//   The tab owns its own NavigationStack (neither the Settings-cover
//   stack nor the Filters sheet's stack inside TransactionsView owns
//   this tab): the "Past Weeks" / "Activity" links push
//   PastWeeksView / ActivityView as subpages, the native equivalent
//   of the web's full pages, sharing one HistoryFilterState. A Past
//   Week tap pops back to the list and then applies the week filter.
//   Trash is reached from the Transactions "Trash (N)" link only
//   (CLONE_SPEC §11; admin-only, hidden at 0).
// - Funds: `FundsView(context:appState:)`; shares `expandedCard`
//   with Home.
// - Settings: `SettingsView` in a full-screen cover; its context
//   carries `onShowWeekTransactions` → `showTransactionsForWeek`
//   (Past Weeks tap opens Transactions filtered to that week).
// Toasts render at the ContentView root so they also show on the
// Auth screen (account-created / account-deleted notices).
// Build 64 (C-5): the app-shell toast is ALSO attached here
// (shell root + inside the Settings cover). While both
// attachments live, the ContentView call stays gated to the
// non-.app phases (see ContentView) or the toast renders twice
// in-app. (Build 74: the Nov 23 branded confirmation popup is
// retired — the top toast is the one confirmation style, owner
// Nov 24, 2026.)
//
// Clone basis: live web v66.

import SwiftUI
import OnBudgetKit

/// The Settings hub's measured content height, carried by a
/// preference from the sheet content (owner, Nov 30, 2026 —
/// item 1: the iPhone Settings popup opened tall with dead
/// space). Only the hub's height is ever stored (see
/// settingsCover) — a section's ScrollView fills the sheet,
/// so its height is the sheet's, not the content's.
private struct SettingsSheetHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Fitted sheet sizing with an iPhone hub pin (owner, Nov 30,
/// 2026 — item 1). A measured height pins the sheet to the
/// hub's content on iPhone; nil keeps `.presentationSizing
/// (.fitted)` (iPad, and every section — sections scroll
/// inside the popup, so fitted is their sizing).
private extension View {
    @ViewBuilder func settingsSheetSizing(pinnedHeight: CGFloat?, isSection: Bool = false) -> some View {
        if isSection {
            // Dec 17, 2026 (owner — Connections sheet text ran
            // narrow and vertical): a section's root is a
            // ScrollView, and `.presentationSizing(.fitted)`
            // measures a ScrollView's ideal size, which
            // collapses to a narrow strip on iPad (the Dec 16
            // money-move popup lesson). Sections use standard
            // detents — the system sizes the sheet and the
            // ScrollView fills it, in both size classes. The
            // hub keeps fitted / its measured pin: it is a
            // plain VStack with a real intrinsic size.
            // Owner, Dec 17, 2026: a section (Connections
            // above all) opens FULL size — large detent only,
            // in the tour and in normal iPad/iPhone use. The
            // medium detent squeezed/clipped the bank + email
            // cards and looked funny; content scrolls inside
            // the full sheet instead.
            self.presentationDetents([.large])
        } else if let height = pinnedHeight {
            self.presentationDetents([.height(height)])
        } else {
            self.presentationSizing(.fitted)
        }
    }
}

/// A Transactions-tab subpage (CLONE_SPEC §7 page links). Pushed
/// onto the Transactions NavigationStack — the native equivalent of
/// the web's full Past Weeks / Activity pages.
enum TransactionsSubpage: Hashable {
    case pastWeeks
    case activity
    /// Build 30: Review moved off the Funds page to its own page
    /// here (Transactions "Review" button with a count badge).
    case review
    /// Build 34: Merchant Names moved out of Settings to its own
    /// page here (Transactions "Merchants" chip).
    case merchantNames
}

public struct AppShellView: View {
    @ObservedObject var appState: AppViewModel
    @State private var transactionsViewModel: TransactionsViewModel?
    /// The Review page's FundsViewModel, owned by the shell so the
    /// Transactions tab's Review badge and the Review page share
    /// one live instance (build 30). It only ever loads review
    /// data (`refreshReview()`), never the fund loads.
    @State private var reviewViewModel: FundsViewModel?
    /// The Funds tab's FundsViewModel, owned by the shell so it
    /// survives tab switches (Dec 1, 2026 — Funds 15s: the tab
    /// used to build its own view model inside `FundsView`, and
    /// the plain view switch destroys it on every tab change —
    /// so every Funds visit paid the full reload from skeletons.
    /// Same household-change guard as the Transactions and Review
    /// view models; the tab reads its cards through
    /// `refreshIfNeeded()`'s 60s re-entry guard).
    @State private var fundsViewModel: FundsViewModel?
    /// The Transactions tab's navigation path. Owned by the shell
    /// (not the tab) so it survives tab switches and the week-tap
    /// pop in `historyContext()` can reach it.
    @State private var transactionsPath: [TransactionsSubpage] = []
    /// One date filter shared by Past Weeks and Activity, as on the
    /// web (`HistoryFilterState`).
    @StateObject private var historyFilter = HistoryFilterState()
    /// Toasts for the history subpages (e.g. the week-tap "Showing
    /// transactions…" line). Owned here so the toast survives the
    /// pop back to the list.
    @StateObject private var historyToast = ToastState()
    /// The Settings popup's open section (owner, Nov 29, 2026 —
    /// the ENTIRE Settings page is a popup, not a full page): nil
    /// is the hub; a value drills into that section inside the
    /// popup. The tour drives it to `.connections` for the
    /// Connect steps and back to nil (the hub) otherwise — see
    /// `syncSettingsSectionForTour`. Manual Settings use never
    /// touches it (the sync guards on the tour being active),
    /// and the popup's onDismiss resets it.
    @State private var settingsSection: SettingsSubpage? = nil
    /// Hoisted Settings section view models (speed, Dec 15,
    /// 2026): shell-owned like the tab view models above, so
    /// reopening Settings serves warm sections inside their
    /// TTL instead of skeleton + refetch. Keyed by household
    /// + user + role inside the store.
    @StateObject private var settingsSections = SettingsSectionStore()
    /// The Settings hub's measured content height (owner, Nov 30,
    /// 2026 — item 1): on iPhone the fitted sheet rendered tall
    /// with the hub content centred in dead space, while iPad
    /// looked right. The hub content is a fixed short list, so
    /// its height is measured once laid out and the sheet is
    /// pinned to it on the compact size class (see
    /// settingsCover). Sections keep fitted sizing — they scroll
    /// inside the popup, so their height is the sheet's, not the
    /// content's, and the pin only ever applies on the hub.
    @State private var settingsHubHeight: CGFloat = 0
    /// Walkthrough demo mode (Dec 17, 2026): the real tab view
    /// models, stashed while the demo household's view models
    /// are on screen and restored verbatim on exit, so the real
    /// account comes back exactly as it was — no reload, no
    /// lost filters or scroll state in the view models.
    @State private var stashedTransactionsViewModel: TransactionsViewModel?
    @State private var stashedReviewViewModel: FundsViewModel?
    @State private var stashedFundsViewModel: FundsViewModel?

    /// iPad content width (build 36): the shell's page-select row
    /// reads as part of the centred 900pt column on the regular
    /// size class, like the tab content below it.
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    public init(appState: AppViewModel) { self.appState = appState }

    public var body: some View {
        VStack(spacing: 0) {
            topBar
            // Build 77 (owner, Nov 25, 2026): the pages bar
            // (Home / Transactions / Funds) sits at the BOTTOM
            // now, not the top — easier to reach, and the top
            // reads cleaner. The bar itself is unchanged
            // (floating white card); only its place in the
            // VStack moved. The content takes the remaining
            // height above the bar, so no row hides under it.
            selectedTabContent
                // Tab-switch glitch (owner, Nov 26, 2026 — build
                // 100; again Dec 15, 2026 — build 166 video: the
                // previous page ghosted/overlapped the new one
                // and the bottom slider sat between tabs): the
                // switch is INSTANT. PageSelectControl no longer
                // animates its indicator at all (no
                // matchedGeometry glide to strand between tabs)
                // and this content carries no switch animation,
                // so content and slider change in the same frame.
                // The Dec 15 per-tab `.id(selectedTab)` teardown
                // is REMOVED (Dec 16, 2026 — build 167 still
                // showed zero Transactions rows): it was
                // redundant for identity (the switch already
                // changes the content's view type per tab) and
                // it forced the Transactions NavigationStack +
                // ScrollView hierarchy to be torn down and
                // rebuilt on every entry, resetting the page's
                // @State (reviewReady) each time — a container
                // delta from build 165, the last build whose
                // list rendered, that the empty-list hunt does
                // not need. Build 165's shell shape is restored.
                .animation(nil, value: appState.selectedTab)
            pageSelectRow
        }
        // The walkthrough's coordinate space (build 48): the three
        // FALLBACK anchors (.charityRules, .debtRule, .firstRow)
        // report their frames in "tourSpace" (see tourFrame in
        // WalkthroughTour.swift), and the overlay below draws in
        // the same space — anchorPreference never delivers those
        // three, so they use the value-based path (Nov 28, 2026).
        .coordinateSpace(name: "tourSpace")
        // Nov 28, 2026 (tour highlight fallback): collect the
        // fallback anchors' preference frames into the tour state
        // (see tourFrameCollector in WalkthroughTour.swift) — the
        // overlay below reads them from there when the anchor is
        // absent from its anchor dict.
        .tourFrameCollector(tour: appState.tour)
        // The walkthrough overlay (Nov 27, 2026 — highlight fix,
        // second attempt): the overlay resolves the current step's
        // anchor in its own layout pass (see TourAnchorKey in
        // WalkthroughTour.swift), so the cutout always draws the
        // anchor's CURRENT rect — falling back to the stored frame
        // for the three anchors anchorPreference never delivers
        // (see targetFrame in TourOverlayView).
        .overlayPreferenceValue(TourAnchorKey.self) { anchors in
            // Tour fix (Nov 27, 2026 — owner: duplicate tooltip +
            // misplaced highlight on sheet steps, e.g. step 15
            // calcSuggestion): this shell overlay renders ONLY
            // for shell steps (`sheet == nil`). The sheet steps
            // each render their OWN overlay inside their sheet.
            // Without this gate both rendered at once — and a
            // medium-detent / fitted sheet leaves the presenting
            // view visible above it, so the shell overlay's
            // tooltip showed over Home while the sheet overlay's
            // showed inside the sheet (the huge empty white box).
            if appState.tour.isActive, appState.tour.currentStep.sheet == nil {
                TourOverlayView(
                    tour: appState.tour,
                    appState: appState,
                    transactionsViewModel: transactionsViewModel,
                    reviewViewModel: reviewViewModel,
                    anchors: anchors
                )
            }
        }
        // Build 64 (C-5): the toast is driven at the APP-SHELL
        // level, above the tab content — so a confirmation fired
        // from Home / Transactions / Funds is seen. (Owner,
        // Dec 2, 2026 — the toast rendered BEHIND an open sheet:
        // the banner now renders in its own window
        // (`ToastWindowPresenter`, SharedViews), above every sheet,
        // cover, popup and alert, so no per-sheet attachment is
        // needed any more — the Settings popup's and
        // TransactionsView's covers' own attachments are gone.)
        // (Build 74: the Nov 23 branded popup card is retired —
        // the top toast is the one confirmation style, owner
        // Nov 24, 2026.)
        .toastOverlay($appState.toast)
        // Owner, Nov 29, 2026 — Settings is a POPUP (a fitted
        // sheet sized to its content), not a full-screen cover:
        // the full page left the hub card filling only the top
        // third with empty black space below. The popup's own
        // SheetHeader supplies the X (hub) / back (section) +
        // swipe-right; the sheet is fitted, not a detent.
        .sheet(isPresented: $appState.showSettings, onDismiss: {
            // The tour's manual-dismiss safety net for Settings:
            // the popup is gone, so the section resets to the hub
            // for the next manual open. (Nov 27, 2026 — highlight
            // fix, second attempt: no stored frames to clear any
            // more — the anchors leave with the popup.)
            settingsSection = nil
        }) {
            settingsCover
                .interactiveDismissDisabled(appState.tour.isActive)
        }
        // The tour's Settings section (Nov 26, 2026 — the Connect
        // steps live on the Connections section, not the hub):
        // drive the popup to Connections for the settings steps
        // and back to the hub otherwise. Best-effort on the step
        // change too — the tourSheet change is the one that
        // always fires (it is a @Published on AppViewModel).
        .onChange(of: appState.tourSheet) { _, _ in syncSettingsSectionForTour() }
        .onChange(of: appState.tour.stepIndex) { _, _ in
            syncSettingsSectionForTour()
        }
        .onChange(of: appState.tourShowsReviewPage) { _, _ in
            syncReviewPageForTour()
        }
        .onChange(of: appState.tourShowsMerchantPage) { _, _ in
            syncMerchantPageForTour()
        }
        // Root toasts clear on tab change (audit X-P2-13): a toast
        // fired on one tab must not linger over the next screen
        // for the rest of its 4s. The history toast is a separate
        // ToastState owned here and deliberately survives the
        // Past-Weeks → Transactions pop (see transactionsTab) —
        // this clears only the root `appState.toast`.
        // Tab reset (owner, Nov 16, 2026 — build 40): a USER tab tap
        // always lands on that tab's TOP-LEVEL MAIN page — the
        // Transactions NavigationStack path pops back to the main
        // list, and any expanded fund card collapses — so a tab
        // never resumes a leftover sub-view. A PROGRAMMATIC tab
        // change (Home "See All", a recent-row jump, the Weekly
        // sheet's "Show Transactions", "Set Your Weekly Allowance")
        // sets `suppressNextTabReset` first and skips this reset,
        // because it intentionally lands on a sub-view. The
        // accordion/expand behavior WITHIN a page is unchanged —
        // this only resets when LEAVING a tab and coming back.
        .onChange(of: appState.selectedTab) { oldTab, newTab in
            appState.toast = nil
            if appState.suppressNextTabReset {
                appState.suppressNextTabReset = false
            } else {
                transactionsPath = []
                appState.expandedCard = nil
                // Filters live only on the Transactions page
                // (owner, Dec 1, 2026): leaving the tab resets
                // Transactions to zero filters — kind, dates,
                // search, all cleared — so the page never resumes
                // a stale filter. In-page sheets (Actions, Filters,
                // export, Add) never change the tab, so they never
                // reset; a programmatic jump TO Transactions sets
                // suppressNextTabReset and lands on its own filter
                // (week / jump), so it is unaffected — this only
                // fires when LEAVING Transactions.
                if oldTab == .transactions {
                    transactionsViewModel?.clearSearchAndFilters()
                }
            }
            // Build 42 (owner, Nov 17, 2026 — Home stale after
            // Funds changes): Home's figures load once at boot
            // and `refreshIfNeeded()` is a no-op once loaded, so
            // coming back from Funds showed stale fund numbers
            // (e.g. Tzedaka $663.00 after Add to Charity / Record
            // a Gift). Reload Home whenever the Home tab becomes
            // active. `refresh()` coalesces with an in-flight
            // load, so a fast tab switch never doubles the fetch,
            // and it never blanks loaded cards (performRefresh
            // keeps last-known values on screen until the new ones
            // land).
            if newTab == .home {
                // Speed (owner, Dec 15, 2026 — no lagging): a
                // full Home refresh is ~30 fetches; bouncing
                // tabs seconds apart re-ran all of them.
                // Mutations already refresh Home through the
                // week-recompute path, so a tab return only
                // re-reads when figures are 15s+ old.
                // Pull-to-refresh stays forced.
                Task { await appState.homeViewModel?.refreshIfStale(maxAge: 15) }
            }
        }
        .task { ensureTransactionsViewModel(); ensureReviewViewModel(); ensureFundsViewModel() }
        .onChange(of: appState.householdId) { _, _ in ensureTransactionsViewModel(); ensureReviewViewModel(); ensureFundsViewModel() }
        // First-switch lag (owner, Dec 16, 2026): preload the
        // Transactions first page during Home idle, once per
        // household — see preloadTransactionsDuringHomeIdle.
        // Keyed on the household so a sign-out / household
        // change cancels the old schedule and starts a fresh
        // one for the new household's view models.
        .task(id: appState.householdId?.uuidString ?? "") {
            await preloadTransactionsDuringHomeIdle()
        }
        // Audit (home, Dec 1, 2026): a `needs_review` notification
        // tap lands on the Transactions tab's Review page, not the
        // Funds tab — the Review queue moved to Transactions in
        // build 30. AppState sets `pendingShowReview` and selects
        // Transactions; the shell pushes Review onto the tab's
        // NavigationStack once (never a duplicate when it is
        // already open). The flag clears here, so a later tab
        // switch never re-pushes it.
        .onChange(of: appState.pendingShowReview) { _, showReview in
            guard showReview else { return }
            appState.pendingShowReview = false
            if appState.selectedTab == .transactions,
               !transactionsPath.contains(.review) {
                transactionsPath.append(.review)
            }
        }
        // Build 43 (owner, Nov 17, 2026 — item 16): the shell-owned
        // view models compose toasts/alerts with the funds' CURRENT
        // display names — a rename must reach them too, not just
        // the views that read `appState.fundNames` directly.
        .onChange(of: appState.fundNames) { _, names in
            transactionsViewModel?.fundNames = names
            reviewViewModel?.fundNames = names
            fundsViewModel?.fundNames = names
        }
        // Build 77 (owner, Nov 25, 2026): the transaction jump
        // lands with the row ALREADY open. Tapping a Home row
        // first showed the Transactions page as-is, then the row
        // expanded a beat later (consumeHandoffs runs in
        // onAppear, after first paint) — it felt slow. The
        // Transactions view model is shell-owned and long-lived,
        // so when a jump is set, pre-expand the row here if it
        // is already in the loaded page — the first Transactions
        // frame then renders with the row open. The async jump in
        // consumeHandoffs stays as the fallback: it clears
        // filters and loads the full list when the row is not in
        // the loaded page.
        .onChange(of: appState.pendingTransactionJump) { _, jumpId in
            guard let jumpId,
                  let viewModel = transactionsViewModel,
                  viewModel.loadedPage.contains(where: { $0.id == jumpId }) else { return }
            viewModel.expandedTransactionId = jumpId
        }
    }

    /// Settings as a popup (owner, Nov 29, 2026 — CLONE_SPEC
    /// §2.2, revised: the ENTIRE Settings page is a compact fitted
    /// sheet, not a tab and not a full page). The tab underneath
    /// is left alone so dismissing Settings returns to where the
    /// user was. A plain VStack root (no NavigationStack — a stack
    /// reports an unbounded ideal height and the fitted sheet
    /// renders tall and mostly empty, the Nov 14 rule); the popup
    /// sizes to its content and the drag indicator shows.
    ///
    /// Owner, Nov 30, 2026 (item 1): on iPhone the fitted sheet
    /// still opened tall with the hub content centred in dead
    /// space (iPad looked right). The hub's height is measured
    /// once laid out (SettingsSheetHeightKey, hub only — a
    /// section's ScrollView fills the sheet, so its height is
    /// the sheet's, not the content's) and, on the compact size
    /// class, the sheet is pinned to that measured height with a
    /// `.height` detent. iPad (regular) keeps `.presentationSizing
    /// (.fitted)` exactly as before. Drilling into a section
    /// drops the pin and goes back to fitted (sections scroll);
    /// coming back to the hub re-applies the cached height at
    /// once, so there is no re-settle.
    private var settingsCover: some View {
        Group {
            if let context = settingsContext() {
                SettingsView(
                    context: context,
                    appState: appState,
                    sections: settingsSections,
                    onBack: {
                        appState.dismissSettings()
                    },
                    plaidLauncher: PlaidLinkKitLauncher(),
                    selectedSection: $settingsSection
                )
            } else {
                LoadingView()
            }
        }
        // The hub's measured content height (see the
        // settingsHubHeight state above). The background
        // GeometryReader measures the content, not the sheet —
        // the Group sizes to its content — so the hub reports
        // its short intrinsic height even while the sheet is
        // still tall; sections report the sheet height and are
        // ignored here (the gate below).
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: SettingsSheetHeightKey.self, value: proxy.size.height)
            }
        )
        .onPreferenceChange(SettingsSheetHeightKey.self) { height in
            if settingsSection == nil, height > 0 {
                settingsHubHeight = height
            }
        }
        // Fitted sheet (owner, Nov 29, 2026): sized to the
        // content — the hub is a short list, so the popup is
        // compact with no empty space. Same treatment as the
        // Funds rules / Expenses fitted sheets. On the compact
        // size class the hub instead pins to its measured height
        // (see above); sections and iPad keep fitted.
        .settingsSheetSizing(pinnedHeight: settingsHubPinnedHeight, isSection: settingsSection != nil)
        .presentationDragIndicator(.visible)
        .presentationBackground(DesignTokens.surface)
        // The walkthrough inside Settings (Nov 26, 2026 — the
        // Connect steps): the popup's own overlay (the shell
        // overlay sits behind the popup, invisible), gated on
        // the current step belonging to Settings. The anchors
        // live on the Connections section, which the tour opens
        // by driving `settingsSection` (see
        // syncSettingsSectionForTour).
        // Nov 27, 2026 (highlight fix, second attempt): the
        // overlay resolves the step's anchor in its own layout
        // pass (see TourAnchorKey) — no stored frames.
        .overlayPreferenceValue(TourAnchorKey.self) { anchors in
            if appState.tour.isActive, appState.tour.currentStep.sheet == .settings {
                TourOverlayView(tour: appState.tour, appState: appState, anchors: anchors)
            }
        }
        // (Owner, Dec 2, 2026 — the toast window: the shell-root
        // `.toastOverlay` above drives the toast in its own window,
        // above every sheet and cover, so this popup needs no
        // toast attachment of its own any more.)
    }

    /// The hub's pinned sheet height, if any (owner, Nov 30,
    /// 2026 — item 1). Only on the compact size class (iPhone),
    /// only on the hub, and only once a height has been measured
    /// — otherwise nil, which keeps `.presentationSizing(.fitted)`
    /// (iPad, and every section). A stale measurement is never
    /// reused for a section: the pin drops the moment a section
    /// opens, and the cached hub height re-applies on the way
    /// back, so the sheet shrinks to the hub at once.
    private var settingsHubPinnedHeight: CGFloat? {
        guard horizontalSizeClass == .compact,
              settingsSection == nil,
              settingsHubHeight > 0 else { return nil }
        return settingsHubHeight
    }

    /// The Settings context the shell owns: session + household from
    /// AppViewModel, handoffs back into the shell. Past Weeks taps
    /// land on Transactions filtered to that week.
    private func settingsContext() -> SettingsContext? {
        guard let householdId = appState.householdId,
              let role = appState.role else { return nil }
        return SettingsContext(
            // Demo mode (Dec 17, 2026): Settings sections read
            // the seeded demo household through the local stub,
            // never the real account.
            client: appState.activeClient,
            householdId: householdId,
            isAdmin: appState.isAdmin,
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
            onShowWeekTransactions: { appState.showTransactionsForWeek($0) },
            unregisterPushToken: { await appState.unregisterPushToken() },
            onWeekMathChanged: { [weak appState] in appState?.requestWeekRecompute() }
        )
    }

    /// Build 65: the ONE page select for all three tabs — Home /
    /// Transactions / Funds, the current page active as a white
    /// floater — rendered here in the shell, below the top bar and
    /// above the switched tab content, so it can never render
    /// twice. It stays pinned while the tab content scrolls
    /// beneath it (it used to scroll away with the Home/Funds
    /// content). Build 66 (owner, Nov 23, 2026): CENTRED and
    /// floating — the control is a white floating card (see
    /// PageSelectControl) and sits in the middle of the row, not
    /// left-aligned — the Lean look was nicer. Inside the same
    /// centred 900pt iPad column as the tab content below (see
    /// `mainContentWidth`). It still carries the `.pageSelect`
    /// tour anchor (no step points at it since the v3 tour —
    /// section 1 points at each page's own content instead —
    /// but the anchor stays for any future step that needs it).
    private var pageSelectRow: some View {
        HStack {
            Spacer()
            PageSelectControl(selectedTab: $appState.selectedTab)
                .tourAnchor(.pageSelect, tour: appState.tour)
            Spacer()
        }
        .padding(.horizontal, 16)
        // Build 77 (owner, Nov 25, 2026): the bar moved to the
        // BOTTOM. The build-76 12pt bottom padding was for the
        // top position (the card's bottom edge + shadow were
        // painted over by the content below). At the bottom the
        // mirror applies: 12pt ABOVE gives the card's rounded
        // top + shadow room against the content above, and 2pt
        // below (owner, Nov 27, 2026 — approved 8pt → 2pt; the
        // 8pt sat on top of the device's ~20pt bottom safe-area
        // inset, so the pill floated ~28pt above the screen edge
        // and looked too high) keeps the floating card clear of
        // the home indicator / screen edge with room for its
        // shadow. The safe area itself is untouched.
        .padding(.top, 12)
        .padding(.bottom, 2)
        .background(DesignTokens.background)
        .mainContentWidth(horizontalSizeClass: horizontalSizeClass)
    }

    /// Build 65: plain view switch on `appState.selectedTab` — no
    /// TabView, so no system tab bar is rendered anywhere (the
    /// build-64 `.tabBarOnly` fix did not hold). The Transactions
    /// tab's own NavigationStack lives inside `transactionsTab`
    /// and is unaffected. Swipe-between-tabs is gone; the owner
    /// navigates via the page select below.
    @ViewBuilder
    private var selectedTabContent: some View {
        switch appState.selectedTab {
        case .home:
            homeTab
        case .transactions:
            transactionsTab
        case .funds:
            fundsTab
        }
    }

    private var topBar: some View {
        // Title stays centred via the ZStack (the right-hand
        // profile icon is the only control, so an HStack with a
        // matching left spacer would drift it).
        // Profile: bigger, easily tappable icon (28pt glyph in a
        // 44pt hit target, icon alone — owner, Nov 12, 2026: "No
        // need to write profile next to the icon"; reverses the
        // Nov 11 "Profile" text-label addition).
        // The Menu still opens Profile → Settings / Sign Out.
        ZStack {
            HStack(spacing: 8) {
                Text(appState.householdName ?? "STAGE")
                if appState.isDemoMode {
                    Text("Demo")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(DesignTokens.primary)
                        .clipShape(Capsule())
                        .accessibilityIdentifier("shell.demoPill")
                }
            }
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(DesignTokens.ink)
                .lineLimit(1)
                .truncationMode(.tail)
                // 56pt per side clears the 44pt icon plus a 12pt
                // gap (matching the bar's outer padding); the old
                // 110pt reservation matched the icon + "Profile"
                // label (~110pt) and truncated longer household
                // names early on narrow phones (audit H-P2-10).
                .padding(.horizontal, 56)
            HStack {
                // Build 71: the Home-level bank sync, left of the
                // title — Home tab only (it refreshes Home's
                // figures; the other tabs have no use for it). The
                // 44pt button balances the 44pt profile icon on
                // the right, so the centred title stays centred.
                // It used to live on the Spending card (build 48),
                // where its 44pt frame made the Spending header
                // taller than the Tzedaka header — the main reason
                // the two Home cards looked different.
                if appState.selectedTab == .home, let homeViewModel = appState.homeViewModel {
                    TopBarSyncButton(viewModel: homeViewModel)
                }
                Spacer()
                Menu {
                    Button("Settings") { appState.openSettings() }
                    // Build 69 (owner, Nov 24, 2026): Sign Out sits
                    // right under Settings with nothing between
                    // them — too easy to tap by accident. A divider
                    // separates it.
                    // Dec 7, 2026 (owner: "Sign out should be
                    // red"): the old `.foregroundStyle(errorText)`
                    // on this Button rendered BLACK — a native Menu
                    // item ignores foregroundStyle, so the #dc2626
                    // never showed. `role: .destructive` is the only
                    // way a Menu item renders red (system red, not
                    // exactly #dc2626 — a platform limit, not a
                    // choice; the in-app Sign Out button still uses
                    // FundsDangerButton #dc2626).
                    Divider()
                    Button("Sign Out", role: .destructive) {
                        Task { await appState.signOut() }
                    }
                } label: {
                    Image(systemName: "person.circle")
                        .font(.system(size: 28))
                        .foregroundStyle(DesignTokens.ink)
                        .frame(width: 44, height: 44)
                        .background(DesignTokens.surface)
                        .overlay(
                            Circle().stroke(DesignTokens.border, lineWidth: 1)
                        )
                        .clipShape(Circle())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Profile")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(DesignTokens.surface)
        .overlay(
            Rectangle()
                .fill(DesignTokens.skeleton)
                .frame(height: 1),
            alignment: .bottom
        )
    }

    /// Build 71: the bank-sync button — one Home-level refresh in
    /// the shell top bar (Home tab only), not on the Spending card.
    /// Same look and behaviour as the card button it replaces: a
    /// plain arrow in deep blue (ink while no allowance is set),
    /// 44pt hit target, spinning while syncing, visible to every
    /// role (build 64, F-19 — syncBank() itself is open to
    /// members). It observes the HomeViewModel directly, so the
    /// spin and the disabled state stay live.
    private struct TopBarSyncButton: View {
        @ObservedObject var viewModel: HomeViewModel

        var body: some View {
            Button { Task { await viewModel.syncBank() } } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 20, weight: .semibold))
                    // Deep-blue arrow when an allowance is set; dark
                    // ink when not set — both read on white, and the
                    // states still tell apart (audit H-P1-1:
                    // white-on-grey was ~1.1:1 and effectively
                    // invisible).
                    .foregroundStyle(viewModel.allowanceSet == true ? DesignTokens.deep : DesignTokens.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    // Repeating linear spin while syncing: a plain
                    // 0°→360° rotation with no animation renders
                    // identically at both ends, so it never
                    // visibly spun (audit H-P1-2).
                    .rotationEffect(.degrees(viewModel.isSyncing ? 360 : 0))
                    .animation(
                        viewModel.isSyncing
                            ? .linear(duration: 0.9).repeatForever(autoreverses: false)
                            : .default,
                        value: viewModel.isSyncing)
            }
            .disabled(viewModel.isSyncing)
            .accessibilityLabel(viewModel.isSyncing ? "Syncing Bank" : "Sync Bank")
        }
    }

    @ViewBuilder
    private var homeTab: some View {
        if let householdId = appState.householdId {
            HomeView(appState: appState, householdId: householdId)
        } else {
            LoadingView()
        }
    }

    /// The Transactions tab owns its own NavigationStack (neither
    /// the Settings-cover stack above nor the Filters sheet's stack
    /// inside TransactionsView owns this tab): the "Past Weeks" /
    /// "Activity" links push PastWeeksView / ActivityView as
    /// subpages. The system navigation bar stays hidden throughout
    /// the stack — each screen renders its own "← Back" button, as
    /// the web clone does — and the history toast overlay sits on
    /// the stack so the week-tap toast survives the pop.
    /// Build 68 (item 18): the hidden bar turns the edge swipe
    /// back off, so `.enableSwipeBack()` re-enables it on the
    /// stack root and on every subpage (SwiftUI re-disables it
    /// when a new screen is pushed).
    @ViewBuilder
    private var transactionsTab: some View {
        if let viewModel = transactionsViewModel,
           let reviewViewModel = reviewViewModel {
            NavigationStack(path: $transactionsPath) {
                TransactionsView(
                    viewModel: viewModel,
                    appState: appState,
                    reviewViewModel: reviewViewModel,
                    onShowPastWeeks: { transactionsPath.append(.pastWeeks) },
                    onShowActivity: { transactionsPath.append(.activity) },
                    onShowReview: { transactionsPath.append(.review) },
                    onShowMerchantNames: { transactionsPath.append(.merchantNames) }
                )
                .enableSwipeBack()
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: TransactionsSubpage.self) { page in
                    transactionsSubpage(page)
                }
            }
            .toastOverlay(historyToast)
        } else {
            LoadingView()
        }
    }

    @ViewBuilder
    private func transactionsSubpage(_ page: TransactionsSubpage) -> some View {
        if let context = historyContext() {
            switch page {
            case .pastWeeks:
                PastWeeksView(context: context, toast: historyToast, filter: historyFilter, onBack: popTransactionsSubpage)
                    .enableSwipeBack()
                    .toolbar(.hidden, for: .navigationBar)
            case .activity:
                ActivityView(context: context, filter: historyFilter, onBack: popTransactionsSubpage)
                    .enableSwipeBack()
                    .toolbar(.hidden, for: .navigationBar)
            case .review:
                if let reviewViewModel = reviewViewModel {
                    ReviewPageView(viewModel: reviewViewModel, appState: appState, onBack: popTransactionsSubpage)
                        .enableSwipeBack()
                        .toolbar(.hidden, for: .navigationBar)
                } else {
                    LoadingView()
                }
            case .merchantNames:
                MerchantListView(context: context, toast: historyToast, onBack: popTransactionsSubpage)
                    .enableSwipeBack()
                    .toolbar(.hidden, for: .navigationBar)
            }
        } else {
            LoadingView()
        }
    }

    /// The Settings context for the history subpages: the shell's
    /// own context, except a Past Week tap pops back to the list
    /// first and THEN applies the week filter — otherwise the
    /// filtered list would sit hidden under the subpage.
    private func historyContext() -> SettingsContext? {
        guard var context = settingsContext() else { return nil }
        context.onShowWeekTransactions = { [self] week in
            popTransactionsSubpage()
            appState.showTransactionsForWeek(week)
        }
        return context
    }

    private func popTransactionsSubpage() {
        guard !transactionsPath.isEmpty else { return }
        transactionsPath.removeLast()
    }

    /// Drive the Settings popup's section for the tour (Nov 26,
    /// 2026): the Connect steps (Bank, Email) live on the
    /// Connections section, not the hub, so the tour opens the
    /// popup straight onto it and returns to the hub when the
    /// tour leaves the Settings steps. Tour-only — when the
    /// tour is off, manual navigation is untouched.
    /// Drive the Review page for the tour (Dec 17, 2026): the
    /// Duplicates / Refunds steps live ON the Review page, so
    /// the shell pushes it for those steps and pops it for
    /// every other step — the tour never points at a banner
    /// and describes a page the user cannot see. Tour-only;
    /// manual navigation is untouched.
    private func syncReviewPageForTour() {
        let wantsReview = appState.tour.isActive && appState.tourShowsReviewPage
        if wantsReview {
            if !transactionsPath.contains(.review) {
                transactionsPath.append(.review)
            }
        } else if transactionsPath.contains(.review) {
            transactionsPath.removeAll { $0 == .review }
        }
    }

    /// Drive the Merchants page for the tour (Dec 17, 2026):
    /// same push/pop as Review, for the Merchants-page step.
    private func syncMerchantPageForTour() {
        let wantsMerchants = appState.tour.isActive && appState.tourShowsMerchantPage
        if wantsMerchants {
            if !transactionsPath.contains(.merchantNames) {
                transactionsPath.append(.merchantNames)
            }
        } else if transactionsPath.contains(.merchantNames) {
            transactionsPath.removeAll { $0 == .merchantNames }
        }
    }

    private func syncSettingsSectionForTour() {
        guard appState.tour.isActive else { return }
        let target: SettingsSubpage? = appState.tour.currentStep.settingsSubpage
        if settingsSection != target {
            settingsSection = target
        }
    }

    @ViewBuilder
    private var fundsTab: some View {
        if let fundsViewModel = fundsViewModel {
            FundsView(
                viewModel: fundsViewModel,
                appState: appState
            )
        } else {
            LoadingView()
        }
    }

    /// The Transactions view model is owned by the shell (one per
    /// household session) so the tab keeps its loaded page + filters
    /// across tab switches. A dead session routes straight to the
    /// sign-in screen (owner, Dec 9, 2026 — "Sign In Again" must
    /// open the sign-in screen, not an intermediate page).
    private func ensureTransactionsViewModel() {
        guard let householdId = appState.householdId,
              let userId = appState.activeClient.currentSession?.user.id else { return }
        // Recreate when the household changes (sign-out + sign-in as
        // a different household must not reuse the old page).
        guard transactionsViewModel?.householdId != householdId else { return }
        // Demo mode (Dec 17, 2026): stash the real view model
        // on entry, restore it verbatim on exit.
        if appState.isDemoMode {
            if stashedTransactionsViewModel == nil {
                stashedTransactionsViewModel = transactionsViewModel
            }
        } else if let stashed = stashedTransactionsViewModel,
                  stashed.householdId == householdId {
            stashedTransactionsViewModel = nil
            transactionsViewModel = stashed
            appState.transactionsViewModel = stashed
            return
        }
        let viewModel = TransactionsViewModel(
            client: appState.activeClient,
            householdId: householdId,
            isAdmin: appState.isAdmin,
            currentUserId: userId
        )
        viewModel.onSignInAgain = { appState.showSessionExpired() }
        viewModel.onWeekMathChanged = { [weak appState] in appState?.requestWeekRecompute() }
        viewModel.fundNames = appState.fundNames
        transactionsViewModel = viewModel
        appState.transactionsViewModel = viewModel
    }

    /// Preload Transactions during Home idle (owner, Dec 16,
    /// 2026 — the first switch to Transactions lagged ~1s).
    /// Diagnosis: the view models were already constructed here
    /// at launch (cheap — UserDefaults reads), but the
    /// Transactions view model sat empty/idle and its view does
    /// not exist until the tab is first selected, so that switch
    /// paid everything at once: first construction of the tab's
    /// hierarchy, the skeleton, the first-page fetch, the first
    /// render of real rows, every row icon's disk/Storage/Google
    /// load — with the Review load (whole history + pending
    /// queues), the Trash query and the detached extras all
    /// competing in the same second. Later switches were fast
    /// because the shell-owned view model kept the loaded page.
    ///
    /// The fix moves that cost to Home idle, staged so it never
    /// competes with Home's own reveal:
    /// 1. Wait for Home to reveal and settle (its sections
    ///    loaded, capped so a hung Home load cannot starve the
    ///    preload), then a short settle beat.
    /// 2. Essential: the first page (`preloadFirstPageIfNeeded`
    ///    — joins an in-flight boot load, never refetches a
    ///    loaded page) plus warming the first page's icons.
    ///    The detached row-data/extras `load()` spawns warm
    ///    aliases, institutions and rule icons alongside.
    /// 3. Nonessential, deferred further: the Review count and
    ///    Trash, only if the user is still on Home after another
    ///    idle beat — so the banner/menu are ready on first
    ///    entry without the Review load ever competing with
    ///    Home's reveal or the first page. Navigating away
    ///    skips this stage; Transactions boot then loads them
    ///    on entry exactly as before (deferred behind the list
    ///    load there — see TransactionsView.boot).
    /// A pending handoff (week / fund / Tzedaka / jump) skips
    /// the preload entirely: the user is being routed into a
    /// filtered list whose own load boot owns, and preloading
    /// page 1 under it would only be cancelled/replaced.
    /// Cancellation (sign-out, household change) stops the
    /// schedule between stages; a fetch already in flight
    /// finishes into its (discarded) view model harmlessly.
    private func preloadTransactionsDuringHomeIdle() async {
        guard appState.householdId != nil else { return }
        ensureTransactionsViewModel()
        ensureReviewViewModel()
        guard let viewModel = transactionsViewModel else { return }
        // Home reveal settle: poll like boot's preload hold,
        // capped at ~5s. Cached figures make isLoaded true
        // immediately on reopen; the settle beat below still
        // keeps the preload off the reveal frame.
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !(appState.homeViewModel?.isLoaded ?? true) {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }
        }
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled,
              transactionsViewModel === viewModel,
              appState.pendingWeekFilter == nil,
              appState.pendingFundFilter == nil,
              !appState.pendingTzedakaFilter,
              appState.pendingTransactionJump == nil else { return }
        await viewModel.preloadFirstPageIfNeeded()
        guard !Task.isCancelled, transactionsViewModel === viewModel else { return }
        if case .failed = viewModel.loadState, appState.selectedTab != .transactions {
            // Nobody saw this failure — let the first entry
            // retry cold instead of greeting the user with it.
            viewModel.resetFailedPreloadForRetry()
            return
        }
        TransactionIconView.preloadIcons(
            for: viewModel.shownTransactions,
            institutionBySuffix: viewModel.institutionBySuffix
        )
        // Nonessential stage: Review + Trash, deferred behind
        // another idle beat and only while still on Home.
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled,
              transactionsViewModel === viewModel,
              appState.selectedTab == .home,
              let reviewViewModel else { return }
        await reviewViewModel.refreshReview()
        guard !Task.isCancelled, transactionsViewModel === viewModel else { return }
        // After Review, the shared history is warm, so Trash
        // reads from it instead of its dedicated query.
        await viewModel.loadTrash()
    }

    /// Build 30: the shell-owned FundsViewModel behind the
    /// Transactions "Review" badge and the Review page. Same
    /// household-change guard as the Transactions view model, and
    /// the same FundsContext the Funds tab builds for itself.
    private func ensureReviewViewModel() {
        guard let householdId = appState.householdId,
              let role = appState.role,
              let userId = appState.activeClient.currentSession?.user.id else { return }
        guard reviewViewModel?.context.householdId != householdId else { return }
        if appState.isDemoMode {
            if stashedReviewViewModel == nil {
                stashedReviewViewModel = reviewViewModel
            }
        } else if let stashed = stashedReviewViewModel,
                  stashed.context.householdId == householdId {
            stashedReviewViewModel = nil
            reviewViewModel = stashed
            return
        }
        let review = FundsViewModel(context: FundsContext(
            client: appState.activeClient,
            householdId: householdId,
            role: role,
            userId: userId
        ))
        review.onWeekMathChanged = { [weak appState] in appState?.requestWeekRecompute() }
        review.fundNames = appState.fundNames
        reviewViewModel = review
    }

    /// Dec 1, 2026 — Funds 15s: the shell-owned FundsViewModel
    /// behind the Funds tab. Same household-change guard as the
    /// Review view model, and the same FundsContext the tab used
    /// to build for itself — the only change is ownership: the
    /// instance now survives tab switches instead of being
    /// destroyed with the tab's view.
    private func ensureFundsViewModel() {
        guard let householdId = appState.householdId,
              let role = appState.role,
              let userId = appState.activeClient.currentSession?.user.id else { return }
        guard fundsViewModel?.context.householdId != householdId else { return }
        if appState.isDemoMode {
            if stashedFundsViewModel == nil {
                stashedFundsViewModel = fundsViewModel
            }
        } else if let stashed = stashedFundsViewModel,
                  stashed.context.householdId == householdId {
            stashedFundsViewModel = nil
            fundsViewModel = stashed
            appState.fundsViewModel = stashed
            return
        }
        let funds = FundsViewModel(context: FundsContext(
            client: appState.activeClient,
            householdId: householdId,
            role: role,
            userId: userId
        ))
        funds.loadsReviewOnRefresh = false
        funds.onWeekMathChanged = { [weak appState] in appState?.requestWeekRecompute() }
        funds.fundNames = appState.fundNames
        fundsViewModel = funds
        appState.fundsViewModel = funds
        // After a background recompute ran, the Funds figures
        // refresh targeted (owner, Dec 15, 2026 — load only
        // what is necessary): the walk rewrote the stored
        // closes/releases/ledger, so those groups reload; the
        // full reload behind every recompute re-fetched the
        // whole history and every card. Home's view model is
        // owned by AppState directly and refreshes there.
        appState.onWeekRecomputed = { [weak funds] in
            Task { await funds?.refreshTargeted(.afterWeekRecompute) }
        }
    }
}
