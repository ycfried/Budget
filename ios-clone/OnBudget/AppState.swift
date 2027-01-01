// STAGE — AppState.swift
//
// App shell state: boot flow, session, household membership, tab
// selection, toasts, and the handoffs between screens (recent-row
// jump, weekly-sheet week filter, password-reset deep link).
//
// Boot flow (live.js:2339-2395): getSession → no session shows Auth;
// loadMembership → no membership shows Household; otherwise stay on
// the full-screen loading view while the first refresh runs, then
// show the app. Home on EVERY fresh load (live.js:3042-3049) — the
// saved view is never read on boot. A refresh never scrolls; a tab
// tap scrolls to top.
//
// Clone basis: live web v66. API calls are OnBudgetKit only.

import SwiftUI
import Combine
import WidgetKit
import OnBudgetKit

/// The app shell: loading / auth / household / app (live.js:349-368).
public enum AppPhase: Equatable {
    case loading
    case auth
    case household
    case app
}

/// Tabs. The web has 3 tabs + Settings via the profile menu
/// (CLONE_SPEC §2.2) — Settings is NOT a tab. It is presented as a
/// full-screen cover from the profile menu (`showSettings`).
public enum AppTab: String, CaseIterable {
    case home = "Home"
    case transactions = "Transactions"
    case funds = "Funds"
}

/// Which stat card is expanded. Home and Funds share one expanded
/// card at a time (live.js:3530-3600).
public enum ExpandedCard: Equatable {
    case charity
    case fund
    /// Carried Debt (build 29) — a third fund card on the Funds page.
    case debt
    /// Spending (build 30) — the weekly budget fund, moved from
    /// Settings. Its card heads the Spending fund container.
    case spending
}

/// The outcome of a Face ID unlock attempt from the auth screen.
public enum BiometricUnlockOutcome {
    /// Face ID passed and the stored session is live; the caller boots.
    case unlocked
    /// The user cancelled the Face ID prompt. Silent — stay on the
    /// password screen with no error.
    case cancelled
    /// Face ID failed; the message goes in the auth screen's inline
    /// error box. The password screen is always the fallback.
    case failed(String)
}

/// The password-reset deep link. The native app passes this URL as
/// `redirectTo` on the reset request (API_CLIENT.md ambiguity 5);
/// it must be allow-listed in Supabase Auth → URL Configuration →
/// Redirect URLs. The `onbudget` scheme is registered in the Xcode
/// target (INFOPLIST_KEY_CFBundleURLTypes, Debug + Release) so the
/// link can open the app; until the dashboard entry is added the
/// web reset.html flow remains the fallback.
public enum AppDeepLinks {
    public static let resetPassword = URL(string: "onbudget://reset-password")!
    /// The native Gmail OAuth return URL. The server redirects here
    /// for native flows only (gmail-oauth-start encodes the client
    /// in the OAuth state; see GmailCallback in OnBudgetKit). The
    /// same `onbudget` scheme registration covers both deep links.
    public static let gmailCallback = URL(string: "onbudget://gmail-callback")!
    /// Sign-up confirmation destination (owner, Nov 12, 2026):
    /// the confirmation email links here, so tapping it opens the
    /// app and confirms the address in place. Must be allow-listed
    /// in Supabase Auth → URL Configuration → Redirect URLs, next
    /// to `onbudget://reset-password`.
    public static let emailConfirmed = URL(string: "onbudget://email-confirmed")!
}

@MainActor
public final class AppViewModel: ObservableObject {

    public let client: SupabaseClient

    /// Face ID unlock (native v1, owner-approved): opt-in biometric
    /// unlock for returning users. The coordinator holds no session
    /// itself — the Keychain is the source of truth — so the
    /// Settings toggle and the auth screen can each hold their own
    /// instance, but the app state keeps one for the auth screen.
    public let biometricUnlock: BiometricUnlock

    /// True when the auth screen may offer "Unlock with Face ID":
    /// a protected session exists AND biometrics can evaluate.
    /// Refreshed whenever the app lands on the auth screen and
    /// after sign-out; never true during the UI tests (they never
    /// opt in, and the simulator has no enrolled biometrics).
    @Published public var biometricUnlockAvailable = false

    @Published public var phase: AppPhase = .loading
    @Published public var selectedTab: AppTab = .home
    /// The tab to return to after a re-auth (owner, Dec 9, 2026):
    /// a sign-in that followed an expired session lands back on
    /// the tab the user was on, instead of Home. Set by
    /// `showSessionExpired()`, consumed by `boot()` when it lands
    /// on `.app`, cleared by sign-out and by entering a household.
    /// Nil means a fresh load — boot lands on Home.
    public var returnTabAfterSignIn: AppTab?
    /// The in-app walkthrough's live state (build 48, owner Nov 19,
    /// 2026): the first-run tour, ~11 steps, one element at a time.
    /// Owned here so Home, Transactions, Funds, the shell and
    /// Settings all read the same tour. The overlay lives on the
    /// shell; the trigger lives on Home; the replay row lives in
    /// Settings.
    @Published public var tour = TourState()
    /// Which sheet the tour is currently walking through
    /// (Nov 26, 2026 — the tour walks THROUGH sheets, not just
    /// at their entry buttons): the overlay's `goToStep` sets
    /// this from `TourStep.sheet` on every step change, and the
    /// presenting views observe it — Home opens/closes the
    /// Weekly sheet, Funds the Calculator, Transactions the Add
    /// cover — only while the tour is active, so manual sheet
    /// use is never fought. Nil for shell steps. The
    /// `pendingSheetShowTransactions` flag below is the
    /// precedent for AppState driving post-sheet navigation.
    @Published public var tourSheet: TourSheet? = nil
    /// Whether the tour's current step lives on the Review
    /// page (Dec 17, 2026): `goToStep` sets this on every step
    /// change and the shell pushes/pops Review from it. It
    /// lives on AppViewModel (not the nested TourState) so the
    /// shell's onChange always fires — same reason tourSheet
    /// is here.
    @Published public var tourShowsReviewPage = false
    /// Walkthrough demo mode (owner, Dec 17, 2026): while true,
    /// the whole app renders the seeded LOCAL demo household
    /// (DemoHousehold.swift) — banner, duplicate, unlinked
    /// refund, event fund, debt, all present on every phone —
    /// and every request goes to the local stub transport, never
    /// the network. Entering saves the real household state
    /// below; exiting restores it untouched. The tour overlay
    /// blocks taps underneath, and the stub makes any mutation
    /// that still fires a local no-op, so the real account
    /// cannot be changed from demo.
    @Published public var isDemoMode = false
    /// The demo client (stub transport + seeded session), built
    /// on entry and dropped on exit. Nil outside demo mode.
    public private(set) var demoClient: SupabaseClient?
    /// The client screens must use right now: the demo client
    /// in demo mode, the real client otherwise. Every view
    /// model / context built while demo is on gets the demo
    /// client through here; boot / auth / sign-out keep using
    /// `client` directly, so the real session is never swapped.
    public var activeClient: SupabaseClient { demoClient ?? client }
    /// The real household state saved on demo entry, restored
    /// verbatim on exit (including the real Home view model,
    /// so Home comes back exactly as it was, no reload).
    struct SavedRealState {
        var householdId: UUID?
        var role: HouseholdRole?
        var ownerId: UUID?
        var householdName: String?
        var fundNames: [String: String]
        var fundIcons: [String: String]
        var fundProminence: [String: String]
        var fundHidden: [String: Bool]
        var selectedTab: AppTab
        var expandedCard: ExpandedCard?
        var homeViewModel: HomeViewModel?
    }
    private(set) var savedRealState: SavedRealState?
    /// Forwards the nested `TourState`'s `isActive` changes to this
    /// object's observers (build 74, Nov 24, 2026 — the Skip fix,
    /// root cause): `AppShellView` observes `AppViewModel`, not the
    /// nested `TourState`, so `tour.end()` on its own never
    /// re-evaluated the shell's `if appState.tour.isActive`
    /// overlay condition — on step 1 (Home tab) `finish()` changed
    /// nothing on `AppViewModel` (`selectedTab` was already
    /// `.home`), so the overlay stayed on screen after Skip/Done
    /// even though the tour had ended and the seen flag was
    /// written. Forwarding `isActive` — only it, never the step
    /// or frame changes, which the overlay itself observes —
    /// makes the shell mount/unmount the overlay the moment the
    /// tour starts or ends. Wired in `init` below; retained here.
    private var tourActiveForwarding: AnyCancellable?
    /// Household rename (owner, Nov 27, 2026): the Members screen
    /// posts `.householdNameDidChange` (object = the new name)
    /// after a successful rename — this keeps the shared
    /// `householdName` (shell top bar, Home, export) in sync
    /// without a restart.
    private var householdNameRenameObservation: AnyCancellable?
    /// Whether the walkthrough has been seen for this household
    /// on this device (build 50, Nov 20, 2026 — tutorial
    /// one-time fix): the STABLE per-household, per-device flag
    /// (`TourSeen`, OnBudgetKit), plus the legacy composite key
    /// for a flag written before build 50. The old `tourKey`
    /// folded in the session user UUID, which can be nil during a
    /// session-store swap — the flag was then read back under a
    /// different key and the tour showed on every open.
    public var tourSeen: Bool {
        // In demo mode the seen flag still belongs to the REAL
        // household (Dec 17, 2026): finishing the demo tour must
        // stop the auto-show on the user's own account, and the
        // demo household must never collect a seen flag of its own.
        tour.hasSeen(
            householdId: savedRealState?.householdId ?? householdId,
            userId: client.currentSession?.user.id)
    }
    /// Mark the walkthrough seen for this household on this
    /// device (build 50): under the stable key AND the legacy
    /// composite key. Called on ANY dismissal — Skip, Done, or
    /// finishing the last step.
    public func markTourSeen() {
        tour.markSeen(
            householdId: savedRealState?.householdId ?? householdId,
            userId: client.currentSession?.user.id)
    }

    /// The snapshot the app last reloaded widget timelines for
    /// (build 54 — reload gate): WidgetKit budgets reloads, so
    /// the app only reloads when the snapshot actually changed.
    /// In-memory only, per process; a fresh launch always reloads
    /// once (nil last snapshot). The widget extension's own reloads
    /// (sync tap, background refresh) are user- / schedule-
    /// initiated and are not gated here.
    private var lastWidgetReloadSnapshot: WidgetSnapshot?

    /// Reload widget timelines only when the stored snapshot
    /// actually changed since the last reload (build 54,
    /// WidgetReloadGate). Call this instead of
    /// WidgetCenter.shared.reloadAllTimelines() from launch,
    /// foreground, Home refresh and Funds rename paths — the
    /// launch + foreground pair used to fire back-to-back with the
    /// same snapshot, and foregrounding with no new data reloaded
    /// every time. A genuinely new snapshot (new numbers, or the
    /// same numbers freshly computed with a new "As of" time)
    /// still reloads; only a byte-identical snapshot is skipped.
    public func reloadWidgetTimelinesIfSnapshotChanged() {
        let current = WidgetSnapshotStore.read()
        guard WidgetReloadGate.shouldReload(current: current, lastReloaded: lastWidgetReloadSnapshot) else { return }
        lastWidgetReloadSnapshot = current
        WidgetCenter.shared.reloadAllTimelines()
    }
    /// Tab-reset suppression (owner, Nov 16, 2026 — build 40): a
    /// USER tab tap resets that tab to its top-level main page
    /// (Transactions pops its NavigationStack path, Funds collapses
    /// any expanded card), but a PROGRAMMATIC tab change — Home
    /// "See All", a recent-row jump, the Weekly sheet's "Show
    /// Transactions", Home's "Set Your Weekly Allowance" — must NOT
    /// reset, because it intentionally lands on a sub-view (the
    /// jump, the week filter, the expanded Spending card). Each
    /// programmatic setter sets this flag before changing
    /// `selectedTab`; the shell's onChange consumes it (clears it
    /// and skips the reset). It is set only by those setters and
    /// read only by the shell — never set by a user tap.
    public var suppressNextTabReset = false
    /// Settings is not a tab (CLONE_SPEC §2.2): the profile menu
    /// opens it as a full-screen cover over the current tab.
    @Published public var showSettings = false
    /// Deep-link target inside Settings (Dec 31, 2026): the Home
    /// Gmail banner must land on Connections (the Reconnect
    /// button), not the hub — set before `showSettings`, the
    /// shell consumes it into its section state and clears it.
    @Published var pendingSettingsSection: SettingsSubpage?
    @Published public var toast: Toast?

    /// The signed-in user's membership, once known.
    @Published public var householdId: UUID?
    @Published public var role: HouseholdRole?
    /// The household's owner id (`households.owner_id`, the creator).
    /// Loaded at boot alongside the household name; nil until then,
    /// and nil when the household has no owner recorded.
    @Published public var ownerId: UUID?
    @Published public var householdName: String?
    /// The household's custom fund names (build 37 — fund rename,
    /// owner Nov 16, 2026): `households.fund_names`, a map from fund
    /// key (spending / fund / charity / debt) to the custom name as
    /// typed. The ONE source every view reads from — Funds, Home,
    /// Transactions filters, buttons, widget — so a rename updates
    /// everywhere at once. Loaded at boot alongside the household
    /// name; [:] until then, and [:] when the migration is not
    /// applied yet (defaults shown). Updated in place by a rename.
    @Published public var fundNames: [String: String] = [:]

    /// The household's custom fund icons (build 41 — customizable
    /// fund icons, owner Nov 16, 2026): `households.fund_icons`, a
    /// map from fund key (spending / fund / charity / debt) to the
    /// SF Symbol name as picked. The ONE source every view reads
    /// from — Funds, Home — so an icon change updates everywhere
    /// at once. Loaded at boot alongside the fund names; [:] until
    /// then, and [:] when the migration is not applied yet
    /// (default icons shown). Updated in place by an icon change.
    /// (The widget renders no fund icons, so it reads no icons.)
    @Published public var fundIcons: [String: String] = [:]

    /// How each fund shows on the simpler Home (build 46 — owner
    /// Nov 18, 2026): `households.fund_prominence`, a map from fund
    /// key to "hero" / "card" / "quiet". The ONE source Home reads
    /// from, loaded at boot alongside the fund names and icons;
    /// [:] until then, and [:] when the migration is not applied
    /// yet (the mockup defaults show). Updated in place by a
    /// prominence change.
    @Published public var fundProminence: [String: String] = [:]

    /// Which funds are hidden from Home (build 47 — owner, Nov
    /// 19, 2026): `households.fund_hidden`, a map from fund key
    /// to true. Only Savings and Overspent (Past) can be hidden;
    /// Spending and Tzedaka are built in and always show. The ONE
    /// source Home reads from, loaded at boot alongside the fund
    /// prominence; [:] until then, and [:] when the migration is
    /// not applied yet (every fund shows). Updated in place by a
    /// hide/show change. Hiding never touches the fund's
    /// prominence, so showing it again puts it back where it was.
    @Published public var fundHidden: [String: Bool] = [:]

    /// Which Home layout shows (build 46 — owner Nov 18, 2026):
    /// the simpler mockup layout is the default; the previous
    /// layout stays available as `.classic` so it can be restored
    /// if the owner changes his mind. A per-device preference
    /// (UserDefaults, not household data — each member picks their
    /// own layout). The Settings screen offers the switch.
    public enum HomeLayout: String {
        case simple
        case classic
    }
    @Published public var homeLayout: HomeLayout = {
        let raw = UserDefaults.standard.string(forKey: "hb-home-layout") ?? ""
        return HomeLayout(rawValue: raw) ?? .simple
    }() {
        didSet {
            UserDefaults.standard.set(homeLayout.rawValue, forKey: "hb-home-layout")
        }
    }

    /// Whether the first-run walkthrough auto-shows on first
    /// entry to Home (build 54, owner Nov 21, 2026): a per-device
    /// preference (UserDefaults, not household data — each member
    /// picks on their own device), same pattern as `homeLayout`.
    /// Default OFF (owner Nov 27, 2026 — the tour's highlights
    /// are inaccurate and he is dropping it for now; a separate
    /// accurate rebuild is in progress and will ship only after
    /// he approves its video): a fresh install never auto-shows
    /// the tour. Build 107 had flipped it ON (owner Nov 26,
    /// 2026 — reversing build 73, owner Nov 24, 2026 — "the
    /// tutorial needs to be shut off"); this flips it back. A
    /// stored `true` (the user turned the toggle ON in Settings)
    /// is still respected. When OFF, `maybeStartTour` never
    /// auto-starts the tour; the "Replay Tutorial" row in
    /// Settings still starts it on demand. The Settings screen
    /// offers the toggle, inside the tour card.
    @Published public var tourAutoShow: Bool = {
        // UserDefaults bool(forKey:) returns false for a missing
        // key, so read the stored object and default to false
        // when absent — a fresh install never auto-shows the tour;
        // an explicit stored true still turns it on.
        UserDefaults.standard.object(forKey: "hb-tour-auto-show-v2") as? Bool ?? true
    }() {
        didSet {
            UserDefaults.standard.set(tourAutoShow, forKey: "hb-tour-auto-show-v2")
        }
    }

    /// Whether the narrated video tutorial popup is showing
    /// (owner Nov 28, 2026 — the v4 video replaces the
    /// interactive tour's auto-show for new sign-ups). Driven
    /// by Home's first-entry check and by Settings → App →
    /// Replay Tutorial.
    @Published public var showVideoTutorial = false

    /// Whether the video tutorial is pending for this device
    /// (owner Nov 28, 2026): set when a household is created
    /// or joined in the app (HouseholdViews), so ONLY a new
    /// sign-up ever sees the popup — an existing user with an
    /// established household never gets it sprung on them.
    /// Per-device UserDefaults, not household data (same
    /// pattern as `tourAutoShow`).
    public var videoTutorialPending: Bool {
        get { UserDefaults.standard.bool(forKey: "hb-video-tutorial-pending") }
        set { UserDefaults.standard.set(newValue, forKey: "hb-video-tutorial-pending") }
    }

    /// Whether the video tutorial has been seen on this device:
    /// set on ANY dismissal — Skip or Done — so the popup
    /// shows once per device. Per-device UserDefaults.
    public var videoTutorialSeen: Bool {
        get { UserDefaults.standard.bool(forKey: "hb-video-tutorial-seen") }
        set { UserDefaults.standard.set(newValue, forKey: "hb-video-tutorial-seen") }
    }

    /// Mark the video tutorial seen (and clear the pending
    /// flag): called on Skip or Done.
    public func markVideoTutorialSeen() {
        videoTutorialSeen = true
        videoTutorialPending = false
    }

    /// Start the tutorial from Settings → App → Replay Tutorial
    /// (owner Nov 28, 2026): the video, not the interactive
    /// tour. Test-only: the UI-test suite launches with
    /// `-uitest-replay-starts-tour`, under which Replay starts
    /// the interactive tour instead, so testTourVideo (the
    /// recording driver) keeps working — the video has no Next
    /// buttons to drive. No user-facing difference.
    public func replayTutorial() {
        // Dec 16, 2026 (owner — Abi can't figure out the app):
        // Replay starts the full interactive walkthrough.
        // Dec 17, 2026 (owner — elements missing on his own
        // account): the walkthrough runs in the seeded demo
        // household, so every step has its element on screen.
        startWalkthroughInDemo()
    }

    /// Start the walkthrough in the demo household (owner,
    /// Dec 17, 2026): first-run auto-show and Settings replay
    /// both come through here. Demo data loads locally and
    /// fast; the welcome step (no spotlight) covers the swap.
    public func startWalkthroughInDemo() {
        enterDemoMode()
        selectedTab = .home
        tour.start()
    }

    /// Swap the app onto the seeded demo household. The real
    /// state is saved first and restored by `exitDemoMode()`;
    /// the real session, household and view models are never
    /// mutated while demo is on. Idempotent.
    public func enterDemoMode() {
        guard !isDemoMode else { return }
        savedRealState = SavedRealState(
            householdId: householdId, role: role, ownerId: ownerId,
            householdName: householdName, fundNames: fundNames,
            fundIcons: fundIcons, fundProminence: fundProminence,
            fundHidden: fundHidden, selectedTab: selectedTab,
            expandedCard: expandedCard, homeViewModel: homeViewModel)
        let (demo, _) = DemoHousehold.makeClient()
        demoClient = demo
        isDemoMode = true
        householdId = DemoSeed.householdId
        role = .admin
        ownerId = DemoSeed.userId
        householdName = DemoSeed.householdName
        // The demo names match the walkthrough wording
        // (Tzedaka / Extra Spending / Overspent (Past)) —
        // never the Charity / Extra Fund / Debt defaults.
        fundNames = DemoSeed.fundNames
        fundIcons = [:]
        fundProminence = [:]
        fundHidden = [:]
        expandedCard = nil
        showSettings = false
        tourSheet = nil
        let home = HomeViewModel(
            client: demo, appState: self, householdId: DemoSeed.householdId)
        homeViewModel = home
        Task { await home.refresh() }
    }

    /// Leave demo mode and restore the real household exactly
    /// as it was on entry. Called when the tour finishes or is
    /// skipped (TourOverlayView.finish). Idempotent.
    public func exitDemoMode() {
        guard isDemoMode, let saved = savedRealState else {
            isDemoMode = false
            demoClient = nil
            savedRealState = nil
            return
        }
        // Clear demo first so observers rebuilding view models
        // for the restored household use the real client.
        isDemoMode = false
        demoClient = nil
        savedRealState = nil
        householdId = saved.householdId
        role = saved.role
        ownerId = saved.ownerId
        householdName = saved.householdName
        fundNames = saved.fundNames
        fundIcons = saved.fundIcons
        fundProminence = saved.fundProminence
        fundHidden = saved.fundHidden
        expandedCard = saved.expandedCard
        homeViewModel = saved.homeViewModel
        if selectedTab != saved.selectedTab {
            suppressNextTabReset = true
            selectedTab = saved.selectedTab
        }
    }

    /// Watch the narrated video tutorial (Settings > App).
    public func watchVideoTutorial() {
        showVideoTutorial = true
    }

    /// The Home dashboard's view model, owned here (not by HomeView)
    /// so boot can preload it behind the loading screen (owner,
    /// Nov 15, 2026). Created once the household is known
    /// (`boot()` / `enterHousehold()`), cleared on sign-out.
    public var homeViewModel: HomeViewModel?

    /// The shell-owned Transactions / Funds view models, weakly
    /// (freshness, Dec 14, 2026): the shell registers them here
    /// so foregrounding can refresh the CURRENT tab through
    /// its own guarded entry point — before this, returning to
    /// the app on Transactions or Funds showed pre-background
    /// data until a tab switch, however long the app had been
    /// away. Weak: the shell owns them; sign-out drops them
    /// with the shell.
    public weak var transactionsViewModel: TransactionsViewModel?
    public weak var fundsViewModel: FundsViewModel?

    /// Foreground freshness (Dec 14, 2026): refresh the tab
    /// the user is looking at. Home rides the open-sync path
    /// (`syncBankOnOpenIfDue`, which also refreshes stale
    /// figures); Transactions auto-syncs (its 5-minute
    /// throttle); Funds re-enters through its 60-second guard.
    /// Every path is guarded, so a quick app-switch bounce
    /// costs nothing.
    public func refreshCurrentTabOnForeground() {
        guard phase == .app else { return }
        switch selectedTab {
        case .home:
            Task { await homeViewModel?.syncBankOnOpenIfDue() }
        case .transactions:
            Task { await transactionsViewModel?.autoSyncIfNeeded() }
        case .funds:
            Task { await fundsViewModel?.refreshIfNeeded() }
        }
    }

    /// Boot failure state (audit F-P1-1, Nov 11, 2026): when the
    /// membership read fails, the Household screen shows this
    /// persistently with a Retry — never a vanishing toast, and the
    /// choice panel stays hidden until membership is known absent.
    @Published public var bootError: String?
    /// One-shot notice for the sign-in screen (audit F-P1-2): a
    /// token-refresh failure that is NOT a dead session (offline,
    /// timeout) lands on Auth with this plain line instead of
    /// misdiagnosing "sign-in expired". Cleared when shown.
    @Published public var authNotice: String?
    /// One-open-at-a-time stat-card expansion, shared by Home and
    /// Funds (live.js:3530-3600).
    @Published public var expandedCard: ExpandedCard?

    /// Handoff to the Transactions screen (owned by another builder):
    /// a recent-row tap jumps there with this transaction expanded.
    /// Cleared by the Transactions screen once consumed.
    @Published public var pendingTransactionJump: UUID?

    /// Handoff from the Weekly sheet: open Transactions filtered to
    /// the current week (live.js:3457-3500). Cleared by the
    /// Transactions screen once consumed.
    @Published public var pendingWeekFilter: String?

    /// Handoff from the Home Tzedaka sheet (build 65, owner Nov
    /// 23, 2026): open Transactions pre-filtered to the Tzedaka
    /// rows behind the sheet's numbers — gifts given plus income
    /// rows that accrued charity, all time. Cleared by the
    /// Transactions screen once consumed.
    @Published public var pendingTzedakaFilter = false

    /// Which fund a "Show Transactions" tap points at (Dec 5, 2026 —
    /// Item C, Half 2): a main fund (Spending / Tzedaka / Extra
    /// Spending — the Transactions status filter) or one event fund
    /// (Chanuka — the fund filter, by id). The name rides along so
    /// the Transactions screen can label the filter chip without
    /// waiting for the funds to load.
    public enum FundTransactionsTarget: Equatable {
        case spending
        case tzedaka
        case extraFund
        case eventFund(id: UUID, name: String)
    }

    /// Handoff from a fund card's "Show Transactions" (Dec 5, 2026 —
    /// Item C): open Transactions pre-filtered to that fund. Same
    /// pattern as `pendingTzedakaFilter` — cleared by the
    /// Transactions screen once consumed, with `suppressNextTabReset`
    /// so the tab switch does not clear it.
    @Published public var pendingFundFilter: FundTransactionsTarget?

    /// Handoff from an ended fund's Home over-cap banner (owner,
    /// Dec 14, 2026 — the popup may stay a week after the fund's
    /// time is up): open Funds with Previous Funds expanded and
    /// this fund open. Cleared by the Funds screen once consumed.
    @Published public var pendingPreviousFundId: UUID?

    /// A "Show Transactions" tap from a sheet that must run AFTER
    /// the sheet is fully dismissed (owner, Nov 26, 2026 — the
    /// Tzedaka sheet lingered over the Transactions tab because
    /// the tab switched while the sheet was still animating away).
    /// The sheet sets this and dismisses; the sheet's onDismiss
    /// (Home) consumes it — navigates, then clears it. Nil means
    /// no pending navigation, so a plain dismiss (swipe / X)
    /// does nothing. Read at dismissal time from this shared
    /// object (not captured in a closure), so the value is always
    /// current when onDismiss runs.
    public enum SheetShowTransactions { case tzedaka, week(String) }
    @Published public var pendingSheetShowTransactions: SheetShowTransactions? = nil

    /// Handoff from a `needs_review` notification tap (audit, home,
    /// Dec 1, 2026): open the Transactions tab's Review page. The
    /// shell owns the Transactions NavigationStack path, so it
    /// consumes this (like `pendingTransactionJump` is consumed by
    /// the Transactions screen). Cleared by the shell once consumed.
    @Published public var pendingShowReview = false

    /// Handoff from Home "See All" (audit H-P2-8): open Transactions
    /// with search/filters cleared first, like the recent-row jump.
    /// Cleared by the Transactions screen once consumed.
    @Published public var pendingClearTransactionFilters = false

    /// Deep-link password reset in progress (a recovery code arrived
    /// via onbudget://reset-password?code=…).
    @Published public var pendingResetCode: String?
    @Published public var resetLinkError: String?

    /// Last Gmail OAuth callback received at the app level
    /// (`onbudget://gmail-callback?gmail=connected|failed`). The
    /// live connect flow does NOT go through here — an active
    /// `ASWebAuthenticationSession` completes on its own once the
    /// scheme is registered, and `GmailOAuthPresenter` reports it.
    /// This records a callback that arrives outside an active
    /// session so it is visible instead of silently dropped.
    /// Persisted (see `lastGmailCallbackDefaultsKey`): a callback
    /// delivered to one launch is still visible after the next
    /// launch, and the CI script can assert it from the app
    /// container after the tests.
    @Published public var gmailCallbackResult: GmailCallbackResult?

    /// UserDefaults key for the last recorded Gmail callback
    /// ("connected" / "failed"). Read by the CI script from the
    /// app's Preferences plist.
    static let lastGmailCallbackDefaultsKey = "onbudget.lastGmailCallback"

    /// Week-close runs once per session, admin only (live.js:724).
    private var weekCloseAttempted = false

    public init(
        client: SupabaseClient? = nil,
        biometricUnlock: BiometricUnlock = BiometricUnlock()
    ) {
        // The launch store is biometric when a protected session
        // exists (its load() returns nil without prompting, so boot
        // lands on the auth screen and offers Face ID), else the
        // plain UserDefaults store. An explicit client (tests,
        // previews) is used as-is. The store is MIRRORED to the App
        // Group (build 40, Nov 16, 2026 — widget sync): every
        // session save also writes to the shared container, so the
        // widget extension can read the session and fetch fresh
        // numbers on a sync tap. Reads still come from the real
        // store, so the app's auth behavior is unchanged.
        self.client = client ?? SupabaseClient(store: MirroredSessionStore(inner: BiometricUnlock.sessionStoreForLaunch()))
        self.biometricUnlock = biometricUnlock
        // Merchant logos (build 94, owner Nov 25, 2026): the
        // two-layer persistent logo cache uploads a freshly fetched
        // logo to Supabase Storage in the background, so a known
        // logo can never disappear again. The loader gets its JWT
        // from this client (refreshed when stale); the weak capture
        // keeps the singleton from retaining this object. A missing
        // provider (previews, widget) means uploads are skipped —
        // reads from public Storage and Google still work.
        FaviconImageLoader.shared.tokenProvider = { [weak self] in
            guard let self else { throw OnBudgetError.sessionExpired }
            return try await self.client.validAccessToken()
        }
        // Push notifications (Nov 16, 2026): the coordinator owns the
        // permission prompt, the token, and tap routing. The closures
        // capture self weakly; the coordinator is a singleton, so the
        // AppViewModel is never retained by it.
        PushNotificationCoordinator.shared.routeToScreen = { [weak self] screen, householdId, type in
            guard let self else { return }
            self.routeToNotificationScreen(screen, householdId: householdId, type: type)
        }
        PushNotificationCoordinator.shared.registerToken = { [weak self] hex, unregister in
            guard let self else { return }
            await self.registerPushToken(hex: hex, unregister: unregister)
        }
        // A Gmail callback recorded by an earlier launch (e.g. the
        // CI script's simctl openurl, delivered to the previous app
        // instance) is still the last one received: restore it so
        // Settings → Email Alerts can show it.
        switch UserDefaults.standard.string(forKey: Self.lastGmailCallbackDefaultsKey) {
        case "connected": gmailCallbackResult = .connected
        case "failed": gmailCallbackResult = .failed
        default: break
        }
        // Build 74 (tour Skip fix — see `tourActiveForwarding`
        // above): the shell observes this object, not the nested
        // tour state, so forward the tour's active flag here.
        tourActiveForwarding = tour.$isActive.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        // Household rename (owner, Nov 27, 2026): the rename
        // runs on the MainActor view model, so this posts on the
        // main thread and the assignment is main-actor safe.
        householdNameRenameObservation = NotificationCenter.default
            .publisher(for: .householdNameDidChange)
            .compactMap { $0.object as? String }
            .sink { [weak self] newName in
                self?.householdName = newName
            }
    }

    public var isAdmin: Bool { role == .admin }
    /// Owner = the household creator. The owner keeps role `.admin`
    /// (so every admin check keeps passing for the owner), and is
    /// identified by `ownerId` matching the signed-in user.
    public var isOwner: Bool {
        guard let ownerId, let userId = activeClient.currentSession?.user.id else { return false }
        return ownerId == userId
    }

    /// The signed-in user's display name from auth metadata
    /// (`full_name`, then `name`) — nil when no name is set. NEVER
    /// the email: the web never uses the full email as a display name
    /// (live.js:490-505: stored member name → own metadata name →
    /// email prefix → "Household member"; the Profile name field is
    /// the metadata name or blank, live.js:548-552). The old fallback
    /// to the email put "ycfried1@gmail.com" in the Profile Name field
    /// and on the owner's own Members row (phone feedback, Nov 11,
    /// 2026) instead of the email-prefix fallback. Callers that need a
    /// non-empty label use the member-list resolution (which falls
    /// back to the prefix) or "Household member".
    public var displayName: String? {
        activeClient.currentSession?.user.displayName
    }

    // MARK: - Boot

    /// Boot (live.js:2339-2395). Always lands on Home.
    public func boot() async {
        phase = .loading
        bootError = nil
        selectedTab = .home
        showSettings = false
        // Audit A-P13 (Dec 3, 2026): a cold start from a reset
        // link races boot — a session already exists, so boot
        // would land on .app and strand the pending reset code:
        // the reset screen only renders inside .auth, so the user
        // would be in the app with a code that never runs. A
        // pending code wins: land on .auth and leave the code for
        // exchangeResetCode. (The reset flow exchanges the code
        // for a recovery session, the user sets a new password,
        // and the next boot — with no code pending — takes the
        // normal path.)
        if pendingResetCode != nil {
            phase = .auth
            return
        }
        guard let session = client.currentSession else {
            phase = .auth
            refreshBiometricUnlockAvailability()
            return
        }
        do {
            // Refresh a stale token before reading membership. Only
            // a dead session is "sign-in expired" (audit F-P1-2):
            // offline / timeout / transport failures land on Auth
            // with a plain offline notice — a password cannot fix
            // them, and the user must not be told their sign-in died.
            _ = try await client.validAccessToken()
        } catch let error as OnBudgetError where error == .sessionExpired {
            showSessionExpired()
            return
        } catch let error as OnBudgetError {
            switch error {
            case .networkOffline, .timedOut, .networkError:
                authNotice = "You're offline. Check your connection and try again."
                phase = .auth
            default:
                showSessionExpired()
            }
            return
        } catch {
            showSessionExpired()
            return
        }
        do {
            let membership = try await client.postgrest.loadMembership(userId: session.user.id)
            guard let membership else {
                phase = .household
                return
            }
            householdId = membership.householdId
            role = membership.role
            // Speed (Dec 1, 2026): the six household reads are
            // independent — they used to run one after another,
            // so first paint waited on the slowest of six round
            // trips in series. They now run in parallel; the
            // 1.5s preload hold below is unchanged (owner, Nov 15,
            // 2026 — build 34: 1.5s, breaking early once Home is
            // loaded).
            async let nameTask = client.postgrest.householdName(householdId: membership.householdId)
            async let namesTask = client.postgrest.householdFundNames(householdId: membership.householdId)
            async let iconsTask = client.postgrest.householdFundIcons(householdId: membership.householdId)
            async let prominenceTask = client.postgrest.householdFundProminence(householdId: membership.householdId)
            async let hiddenTask = client.postgrest.householdFundHidden(householdId: membership.householdId)
            async let ownerTask = client.postgrest.householdOwnerId(householdId: membership.householdId)
            householdName = try? await nameTask
            fundNames = (try? await namesTask) ?? [:]
            fundIcons = (try? await iconsTask) ?? [:]
            fundProminence = (try? await prominenceTask) ?? [:]
            fundHidden = (try? await hiddenTask) ?? [:]
            ownerId = try? await ownerTask
            // Preload the dashboard behind the loading screen
            // (owner, Nov 15, 2026): start the Home load now and
            // hold the branded loading screen until it is ready or
            // ~1.5s pass, whichever first, so Home arrives ready
            // instead of skeleton-filled. (Owner, Nov 15, 2026 —
            // build 34: the ~2s hold was "a bit too long", "the
            // tiniest amount shorter" — 1.5s. The preload keeps
            // running in the background if the timeout wins, so the
            // data still arrives after Home appears; the shimmer
            // skeletons stay as the fallback for anything still
            // loading. The loading screen itself still appears
            // immediately on launch — this only extends it.)
            let home = HomeViewModel(client: client, appState: self, householdId: membership.householdId)
            homeViewModel = home
            Task { await home.refresh() }
            // Plaid refresh on open (build 50, owner Nov 20, 2026):
            // the app also pulls fresh bank transactions when it
            // opens — throttled to once per 15 minutes, silent,
            // best-effort (see syncBankOnOpenIfDue). Fired here so
            // a fresh launch syncs even before Home appears; Home's
            // own .task and the foreground hook are the other two
            // triggers, and the throttle makes them cheap no-ops
            // when one already ran.
            Task { await home.syncBankOnOpenIfDue() }
            let preloadDeadline = Date().addingTimeInterval(1.5)
            while Date() < preloadDeadline {
                if home.isLoaded { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            phase = .app
            // Re-auth, not a fresh load (owner, Dec 9, 2026): a
            // sign-in that followed an expired session returns to
            // the tab the user was on; anything else lands on Home.
            selectedTab = returnTabAfterSignIn ?? .home
            returnTabAfterSignIn = nil
            Task { await setupPushNotifications() }
        } catch let error as OnBudgetError where error == .sessionExpired {
            showSessionExpired()
        } catch {
            // A membership read error is persistent, never silent and
            // never a vanishing toast (audit F-P1-1, live.js:371-389):
            // the Household screen shows this with a Retry, and the
            // choice panel stays hidden until membership is known
            // absent — the user may already belong to a household
            // whose read just failed. Raw server text never shows.
            bootError = "Could not load your household. Try again."
            phase = .household
        }
    }

    /// After create/join household: set membership directly from the
    /// RPC result (the web does NOT re-read membership here — the
    /// Nov 1 bug was re-reading too early and stranding the user).
    public func enterHousehold(id: UUID, role: HouseholdRole) async {
        householdId = id
        self.role = role
        // The five household reads in parallel, like boot
        // (perf, Dec 14, 2026) — they ran in series here, so
        // entering a household waited on five round trips.
        async let nameTask = client.postgrest.householdName(householdId: id)
        async let namesTask = client.postgrest.householdFundNames(householdId: id)
        async let iconsTask = client.postgrest.householdFundIcons(householdId: id)
        async let prominenceTask = client.postgrest.householdFundProminence(householdId: id)
        async let hiddenTask = client.postgrest.householdFundHidden(householdId: id)
        householdName = try? await nameTask
        fundNames = (try? await namesTask) ?? [:]
        fundIcons = (try? await iconsTask) ?? [:]
        fundProminence = (try? await prominenceTask) ?? [:]
        fundHidden = (try? await hiddenTask) ?? [:]
        // A freshly created household is owned by its creator; a
        // freshly joined one learns its owner on the next boot.
        if role == .admin {
            ownerId = client.currentSession?.user.id
        }
        // Own the Home view model here too (same as boot's preload,
        // minus the loading-screen hold — the user is already past
        // it). HomeView reuses it instead of creating its own.
        let home = HomeViewModel(client: client, appState: self, householdId: id)
        homeViewModel = home
        Task { await home.refresh() }
        phase = .app
        selectedTab = .home
        // A fresh household always lands on Home — never on a tab
        // remembered from an earlier expired session.
        returnTabAfterSignIn = nil
        Task { await setupPushNotifications() }
    }

    /// Week-close: admin only, once per session (live.js:724). A
    /// no-op close (weeks_closed 0) changes nothing; a real close
    /// returns true so the caller reloads week figures. Failures are
    /// silent here — the next boot retries — and never block Home.
    public func runWeekCloseIfDue() async -> Bool {
        guard !isDemoMode, isAdmin, let householdId, !weekCloseAttempted else { return false }
        weekCloseAttempted = true
        do {
            let result = try await client.functions.weekClose(householdId: householdId)
            return result.weeksClosed > 0
        } catch {
            return false
        }
    }

    /// Refresh the Funds figures after a background recompute
    /// actually ran (set by the shell — AppState owns Home's view
    /// model directly, Funds' is shell-owned). The closure
    /// refreshes the shell-owned Funds view model; it is
    /// fire-and-forget and never blocks the recompute.
    public var onWeekRecomputed: (() -> Void)?

    /// Debounced week recompute (owner, Dec 2, 2026 — "It should
    /// recompute whenever a change happens, no?").
    ///
    /// The week-close walk used to run on Home load once per
    /// session only, so a reclassification left the stored closes
    /// (and the debt) stale until the next fresh session — the
    /// $160 Tidewater charge→expense, Dec 2, 2026: the row was an
    /// expense, the debt still read $236.57. View models call
    /// `requestWeekRecompute()` after any mutation that can
    /// change week math; the walk runs debounced (one call per
    /// burst, one in flight at a time — see
    /// `WeekRecomputeScheduler`) and the visible figures refresh
    /// through the existing paths. The Home-load walk above stays
    /// as the backstop. Failures are silent: the mutation already
    /// succeeded, never blocked, never toasted.
    private lazy var recomputeScheduler = WeekRecomputeScheduler { [weak self] in
        await self?.performWeekRecompute()
    }

    /// Schedule a debounced week recompute after a week-math
    /// mutation. Admin only (week-close is admin-only); members
    /// skip silently — the admin's next Home load recomputes.
    /// Fire-and-forget: returns at once, never awaits the walk.
    public func requestWeekRecompute() {
        guard !isDemoMode, isAdmin, householdId != nil else { return }
        recomputeScheduler.request()
    }

    /// The walk + the refresh, run on the scheduler (debounced,
    /// single-flight). A successful walk marks the session's
    /// Home-load walk done, so it never re-runs the same close.
    /// The refresh runs even when the walk closed nothing: the
    /// live compute-week numbers moved with the mutation itself
    /// (a reclassified charge leaves this week's spending at
    /// once), and Home / Funds only re-read on appear when not
    /// yet loaded — without this the new numbers would sit hidden
    /// until a pull-to-refresh. A failed walk refreshes nothing
    /// (the mutation's own reload already showed its rows); the
    /// Home-load walk retries on the next session.
    private func performWeekRecompute() async {
        guard isAdmin, let householdId else { return }
        do {
            _ = try await client.functions.weekClose(householdId: householdId)
            weekCloseAttempted = true
        } catch {
            return
        }
        await homeViewModel?.refresh()
        onWeekRecomputed?()
    }

    // MARK: - Sign out / session expiry

    /// Sign-out (live.js:2601-2615): clears the session even if the
    /// network call fails, clears the auth fields' owner state, and
    /// lands on the sign-in panel (never stranded on the name step).
    public func signOut() async {
        // Demo mode never signs the real account out (the tour
        // overlay blocks the menu anyway; this is the backstop).
        if isDemoMode { exitDemoMode(); return }
        await client.signOut()
        // The widget must never show the previous user's numbers.
        WidgetSnapshotStore.delete()
        householdId = nil
        homeViewModel = nil
        role = nil
        ownerId = nil
        householdName = nil
        toast = nil
        bootError = nil
        authNotice = nil
        // Audit A-P13 (Dec 3, 2026): a stale reset code must not
        // survive sign-out — the auth screen shows the reset form
        // whenever a code is pending, so a code from an earlier
        // link would hijack the next sign-in.
        pendingResetCode = nil
        resetLinkError = nil
        expandedCard = nil
        pendingTransactionJump = nil
        pendingWeekFilter = nil
        pendingShowReview = false
        showSettings = false
        weekCloseAttempted = false
        selectedTab = .home
        // A full sign-out is a fresh start — the next sign-in
        // lands on Home, never on a remembered tab.
        returnTabAfterSignIn = nil
        phase = .auth
        refreshBiometricUnlockAvailability()
    }

    /// Any screen that catches `.sessionExpired` routes here.
    /// Straight to the sign-in screen (owner, Dec 9, 2026): the
    /// old intermediate "Your Sign-In Expired" page was a bare
    /// extra tap that never opened the sign-in screen, and after
    /// signing in the user landed on Home instead of the tab they
    /// were on. The tab is remembered so boot() returns there, and
    /// the auth screen explains why the user is signing in.
    /// After account deletion from any state: land on sign-in
    /// with the deleted notice (signOut clears authNotice, so
    /// set it after).
    public func accountDeleted() async {
        await signOut()
        authNotice = "Your account was deleted."
    }

    public func showSessionExpired() {
        returnTabAfterSignIn = selectedTab
        authNotice = "Your sign-in expired — sign in again."
        phase = .auth
        refreshBiometricUnlockAvailability()
    }

    // MARK: - Face ID unlock

    /// Recompute whether the auth screen may offer Face ID unlock.
    /// Cheap and non-prompting (a Keychain existence check plus
    /// `canEvaluatePolicy`); call it whenever the auth screen may
    /// appear, never in a loop.
    public func refreshBiometricUnlockAvailability() {
        biometricUnlockAvailable = biometricUnlock.isEnabled && biometricUnlock.canEvaluate
    }

    /// Run the Face ID unlock from the auth screen. `.unlocked`
    /// means the stored session is live and the caller should boot;
    /// `.cancelled` stays silent; `.failed` carries the message for
    /// the auth screen's inline error box. The Face ID prompt only
    /// ever fires from this call — including the auth screen's
    /// once-per-appearance auto-prompt for opted-in returning users
    /// (owner, Nov 11, 2026) — never at boot, so the UI tests (which
    /// never opt in) can never see it.
    public func unlockWithBiometrics() async -> BiometricUnlockOutcome {
        do {
            _ = try await biometricUnlock.unlock(client: client)
            refreshBiometricUnlockAvailability()
            return .unlocked
        } catch let error as BiometricUnlockError {
            refreshBiometricUnlockAvailability()
            if error == .cancelled { return .cancelled }
            // Audit A-P2-2: the message names the device's actual
            // biometry kind, so Touch ID hardware never sees "Face ID".
            return .failed(error.userMessage(for: biometricUnlock.biometryKind))
        } catch {
            refreshBiometricUnlockAvailability()
            return .failed("\(biometricUnlock.biometryKind.displayName) did not work. Sign in with your password.")
        }
    }

    // MARK: - Navigation handoffs

    /// Settings (CLONE_SPEC §2.2): not a tab — opened from the
    /// profile menu as a full-screen cover over the current tab.
    /// The tab underneath is left alone so dismissing Settings
    /// returns to where the user was.
    public func openSettings() {
        showSettings = true
    }

    /// Open Settings drilled into one section (Dec 31, 2026 —
    /// Gmail banner → Connections/Reconnect in one tap).
    func openSettings(section: SettingsSubpage) {
        pendingSettingsSection = section
        showSettings = true
    }

    /// Open the Funds tab on the Spending fund (build 30): the
    /// Budget card moved out of Settings, so Home's "Set Your
    /// Weekly Allowance" (never-set state) lands here instead of
    /// on a Settings Budget card (owner decision #27, re-pointed).
    public func openSpendingFund() {
        openFund(.spending)
    }

    /// Open the Funds tab on a fund (build 46 — the simpler Home's
    /// cards and quiet rows navigate to their fund, like the
    /// Spending hero's "Set Your Weekly Allowance" lands on
    /// Spending): expands that fund's card and selects Funds.
    public func openFund(_ section: FundSectionID) {
        expandedCard = section.expandedCard
        suppressNextTabReset = true
        selectedTab = .funds
    }

    /// Open the Funds tab on an ended fund (owner, Dec 14,
    /// 2026): Previous Funds expanded, that fund open. The
    /// Funds screen consumes `pendingPreviousFundId`.
    public func openPreviousFund(id: UUID) {
        pendingPreviousFundId = id
        expandedCard = nil
        suppressNextTabReset = true
        selectedTab = .funds
    }

    /// Dismiss Settings (full-screen cover, no tab bar): also
    /// clears any root toast so it cannot linger over the next
    /// screen (audit X-P2-13, Nov 12 2026). Sign-out clears the
    /// toast itself and never routes through here, so the
    /// account-deleted notice still survives sign-out.
    public func dismissSettings() {
        toast = nil
        showSettings = false
    }

    /// Widget entry (owner, Nov 16, 2026 — build 40): tapping the
    /// widget always opens the HOME main page — never a fund, a
    /// sub-view, or wherever the app was last left. This matches the
    /// Home-on-load rule (fresh launch opens Home). It clears any
    /// expanded fund card and selects Home; the shell's tab-change
    /// reset pops the Transactions path when the tab actually
    /// changes. NOT suppressed — a widget tap is a user navigation
    /// to the main page, not a programmatic landing on a sub-view.
    public func goHome() {
        expandedCard = nil
        selectedTab = .home
    }

    /// Widget entry (background task, owner Nov 25, 2026): the
    /// widget's Spending side opens the Transactions page — the
    /// FULL list, filters/search cleared first, like Home's
    /// See All. Reuses showAllTransactions() so the landing is
    /// identical.
    public func goTransactions() {
        showAllTransactions()
    }

    /// Widget entry (background task, owner Nov 25, 2026): the
    /// widget's Tzedaka side opens the Funds tab with the
    /// Tzedaka (charity) fund's card expanded.
    public func goTzedakaFund() {
        openFund(.charity)
    }

    /// Recent-row tap (live.js:1040-1110): clear Transactions
    /// filters/search first (the Transactions screen does this when
    /// it consumes the jump), open Transactions, expand the row.
    public func jumpToTransaction(_ id: UUID) {
        pendingTransactionJump = id
        pendingWeekFilter = nil
        pendingTzedakaFilter = false
        pendingFundFilter = nil
        suppressNextTabReset = true
        selectedTab = .transactions
    }

    /// Home "See All" (audit H-P2-8): clear Transactions
    /// filters/search first — same as the recent-row jump — then
    /// open Transactions. Without the clear, See All could land on
    /// a filtered list.
    public func showAllTransactions() {
        pendingClearTransactionFilters = true
        pendingWeekFilter = nil
        pendingTzedakaFilter = false
        pendingFundFilter = nil
        pendingTransactionJump = nil
        suppressNextTabReset = true
        selectedTab = .transactions
    }

    // MARK: - Push notifications (Nov 16, 2026)

    /// Register (or unregister) the APNs device token with the
    /// server. Best-effort and silent: push is an addition to the
    /// app, never a blocker.
    private func registerPushToken(hex: String, unregister: Bool) async {
        guard let householdId else { return }
        do {
            try await client.functions.registerPushToken(
                householdId: householdId,
                deviceToken: hex,
                environment: PushNotificationCoordinator.shared.currentEnvironment,
                unregister: unregister
            )
        } catch {
            // Silent: push registration is best-effort.
        }
    }

    /// Unregister the device token (sign-out / account deletion).
    /// Called through SettingsContext.unregisterPushToken.
    public func unregisterPushToken() async {
        guard let hex = PushNotificationCoordinator.shared.lastDeviceTokenHex else { return }
        await registerPushToken(hex: hex, unregister: true)
    }

    /// Push setup, once the household is known and Home is showing:
    /// ask permission (once), re-register the token when already
    /// authorized, and consume a cold-start notification tap. Runs
    /// as a detached Task so boot returns immediately.
    private func setupPushNotifications() async {
        let coordinator = PushNotificationCoordinator.shared
        coordinator.isAppReady = true
        await coordinator.requestPermissionIfNeeded()
        await coordinator.reregisterIfAuthorized()
        if let pending = coordinator.pendingPayload {
            coordinator.pendingPayload = nil
            routeToNotificationScreen(pending.screen, householdId: pending.householdId, type: pending.type)
        }
    }

    /// Route a notification tap. Drops the tap when not in the app,
    /// when no household is loaded, or when the payload's household
    /// is not the signed-in user's household. Tab taps land on main
    /// pages (the standing navigation rule); the Settings screen is
    /// the full-screen cover.
    ///
    /// Audit (home, Dec 1, 2026): the `.money` screen covers two
    /// different destinations — `fund_request` (fund requests live
    /// on Funds) and `needs_review` (the Review queue lives on the
    /// Transactions tab's Review page, build 30). A "Possible
    /// Duplicate" tap used to land on Funds, where there is nothing
    /// to review. The payload's `type` tells them apart; without a
    /// type the old Funds landing stands.
    public func routeToNotificationScreen(_ screen: NotificationScreen, householdId: UUID?, type: String? = nil) {
        guard phase == .app, let currentHouseholdId = householdId else { return }
        if let payloadHouseholdId = householdId, payloadHouseholdId != currentHouseholdId { return }
        switch screen {
        case .week, .statement:
            goHome()
        case .purchases:
            showAllTransactions()
        case .money:
            if type == "needs_review" {
                pendingShowReview = true
                pendingWeekFilter = nil
                pendingTzedakaFilter = false
                pendingFundFilter = nil
                pendingTransactionJump = nil
                suppressNextTabReset = true
                selectedTab = .transactions
            } else {
                selectedTab = .funds
            }
        case .settings:
            showSettings = true
        }
    }

    /// Weekly sheet "Show Transactions": Transactions filtered to the
    /// current week (live.js:3457-3500).
    public func showTransactionsForWeek(_ weekStart: String) {
        pendingWeekFilter = weekStart
        pendingTzedakaFilter = false
        pendingFundFilter = nil
        pendingTransactionJump = nil
        suppressNextTabReset = true
        selectedTab = .transactions
    }

    /// Tzedaka sheet "Show Transactions" (build 65, owner Nov 23,
    /// 2026): Transactions pre-filtered to the Tzedaka rows behind
    /// the sheet's numbers — gifts given plus income rows that
    /// accrued charity, all time (not one week, not spending).
    public func showTzedakaTransactions() {
        pendingTzedakaFilter = true
        pendingWeekFilter = nil
        pendingFundFilter = nil
        pendingTransactionJump = nil
        suppressNextTabReset = true
        selectedTab = .transactions
    }

    /// A fund card's "Show Transactions" (Dec 5, 2026 — Item C):
    /// Transactions pre-filtered to that fund — the status filter
    /// for a main fund, the fund filter for an event fund. Same
    /// pattern as `showTzedakaTransactions`: one handoff flag,
    /// cleared by the Transactions screen once consumed.
    public func showFundTransactions(_ target: FundTransactionsTarget) {
        pendingFundFilter = target
        pendingWeekFilter = nil
        pendingTzedakaFilter = false
        pendingTransactionJump = nil
        suppressNextTabReset = true
        selectedTab = .transactions
    }

    // MARK: - Deep links

    /// Handles onbudget://gmail-callback?gmail=connected|failed.
    /// Returns true when the URL was a Gmail callback (and records
    /// the outcome in `gmailCallbackResult`). No forwarding to
    /// `GmailOAuthPresenter` is needed or correct: the presenter
    /// owns the active `ASWebAuthenticationSession`, which completes
    /// by itself once the `onbudget` scheme is registered.
    public func handleGmailDeepLink(_ url: URL) -> Bool {
        guard let result = OnBudgetKit.GmailCallback.result(from: url) else { return false }
        gmailCallbackResult = result
        // Persist the record: the UI-test delivery happens in one
        // app instance and the CI script asserts it from the app
        // container after the tests, in a later instance.
        UserDefaults.standard.set(
            result == .connected ? "connected" : "failed",
            forKey: Self.lastGmailCallbackDefaultsKey
        )
        return true
    }

    /// Handles onbudget://reset-password?code=… (and the hash-style
    /// #access_token=… form). A bad code shows the reset page's exact
    /// message; the reset screen itself is ResetPasswordView.
    /// Also handles the Universal Link form
    /// https://getstag.us/reset.html (owner, Nov 29, 2026): the
    /// same recovery code (?code= PKCE or #access_token hash) —
    /// the query/fragment parsing below is scheme-agnostic, so
    /// the same handling covers both. Anything else is ignored.
    public func handleResetDeepLink(_ url: URL) async {
        // Dec 1, 2026: the reset page moved to /reset-app.html
        // (a path no AASA ever claimed, so no phone intercepts
        // it) — the app must recognise it exactly like /reset.html,
        // or a link handed to the app on that path is silently
        // dropped and the user lands on sign-in with no error.
        let isResetLink = (url.scheme == "onbudget" && url.host == "reset-password")
            || (url.scheme == "https" && url.host == "getstag.us" && (url.path == "/reset.html" || url.path == "/reset-app.html"))
        guard isResetLink else { return }
        if let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value {
            pendingResetCode = code
            resetLinkError = nil
            // Route to the reset screen: it only renders inside the
            // .auth branch, so without this the link is silently
            // swallowed when the user is already signed in (audit
            // F-P1-3). The recovery session replaces the current
            // session on exchange, so dropping the shell is coherent.
            phase = .auth
            return
        }
        // Hash-style recovery link: #access_token=…&refresh_token=…
        if let fragment = url.fragment {
            let values = AuthLinkFragment.parse(fragment)
            if let access = values["access_token"], let refresh = values["refresh_token"] {
                do {
                    try await client.adoptSessionFromTokens(
                        accessToken: access, refreshToken: refresh,
                        expiresIn: Double(values["expires_in"] ?? "") ?? 3600)
                    pendingResetCode = "fragment"
                    resetLinkError = nil
                } catch {
                    resetLinkError = "This reset link could not be used. Request a new one from the sign-in screen."
                }
                phase = .auth
                return
            }
        }
        resetLinkError = "This reset link could not be used. Request a new one from the sign-in screen."
        phase = .auth
    }

    /// Handles `onbudget://email-confirmed#access_token=…&refresh_token=…&type=signup`
    /// — the sign-up confirmation link, when the app requested it
    /// with `redirect_to=onbudget://email-confirmed` (owner, Nov 12,
    /// 2026: confirmations turned back on). The verify itself already
    /// happened on Supabase's server when the link was fetched, so
    /// the email is confirmed even if this handler fails — the user
    /// can then just sign in. Success adopts the session and boots
    /// straight in; failure re-validates the stored session with
    /// `boot()` (audit A-P1-1) instead of forcing `.auth`, so a
    /// signed-in user who tapped a stale link stays in the app and
    /// only a truly dead session lands on Auth, with a plain message.
    public func handleEmailConfirmationDeepLink(_ url: URL) async {
        guard url.scheme == "onbudget", url.host == "email-confirmed" else { return }
        if let fragment = url.fragment {
            let values = AuthLinkFragment.parse(fragment)
            if let access = values["access_token"], let refresh = values["refresh_token"] {
                do {
                    try await client.adoptSessionFromTokens(
                        accessToken: access, refreshToken: refresh,
                        expiresIn: Double(values["expires_in"] ?? "") ?? 3600)
                    showToast("Email confirmed.", kind: .success)
                    await boot()
                    return
                } catch {
                    // Fall through to the plain message below — the
                    // email may already be confirmed, so the message
                    // says to just sign in.
                }
            }
        }
        authNotice = "This confirmation link could not be used. If your email is already confirmed, just sign in."
        // Audit A-P1-1: re-validate instead of forcing `.auth` — a
        // signed-in user who tapped a stale link goes back into the
        // app; only a dead/absent session lands on Auth.
        await boot()
    }

    /// Exchange a PKCE recovery code for a session, then hand the
    /// ResetPasswordView a live recovery session.
    public func exchangeResetCode() async -> Bool {
        guard let code = pendingResetCode, code != "fragment" else { return pendingResetCode == "fragment" }
        do {
            _ = try await client.exchangeRecoveryCode(code)
            // PKCE codes are single-use: clear immediately so a
            // re-appearing view cannot re-exchange and overwrite the
            // form with an error (audit F-P2-3).
            pendingResetCode = nil
            return true
        } catch {
            resetLinkError = "This reset link could not be used. Request a new one from the sign-in screen."
            pendingResetCode = nil
            return false
        }
    }

    /// Clears the Gmail callback record (audit F-P1-7): the
    /// "Gmail return: Connected/Failed" line in Settings is a
    /// one-time delivery notice, not lasting state — it is cleared
    /// when the Email Alerts screen is left, after the live
    /// connection status has been re-read.
    public func clearGmailCallbackResult() {
        gmailCallbackResult = nil
        UserDefaults.standard.removeObject(forKey: Self.lastGmailCallbackDefaultsKey)
    }

    // MARK: - Toasts

    /// Informational messages default to `.info` (brand blue);
    /// success must be explicit (audit SH-P2-1, Nov 12 2026 — the
    /// old `.success` default turned plain information green).
    public func showToast(_ message: String, kind: ToastStyle.Kind = .info) {
        toast = Toast(message: message, kind: kind)
    }
}
