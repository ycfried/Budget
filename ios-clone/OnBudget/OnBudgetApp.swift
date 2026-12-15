import SwiftUI
import WidgetKit
import OnBudgetKit

/// OnBudget native iOS clone — app entry point.
/// Clone basis: live web v66 (branch ios-clone-v66). The app uses
/// the same live backend as the web app (same Supabase project,
/// Edge Functions, RPCs, auth). No mocks in shipped code, no
/// WKWebView wrapper.
@main
struct OnBudgetApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppViewModel()
    @Environment(\.scenePhase) private var scenePhase
    /// Appearance (owner, Nov 29, 2026): the Settings row stores
    /// Light / Dark / System here; the root applies it at once.
    /// The `-uitest-dark-mode` flag keeps precedence (it forces
    /// Dark Mode for the UI test, independent of the stored value).
    @AppStorage(AppearanceStore.key) private var appearanceRaw: String = AppAppearance.system.rawValue

    init() {
        // Build 65: the `UseFloatingTabBar` = false default is
        // GONE — it existed only to force a plain TabView's tabs
        // to the bottom tab bar on iPad (owner, Nov 11 2026: the
        // top segmented pill "throws me off"). Build 65 removes
        // the app's last TabView (AppShellView switches on
        // `selectedTab` and renders one PageSelectControl), so no
        // TabView reads this default any more and the bottom tab
        // bar itself is gone. History: build 64's
        // `.tabViewStyle(.tabBarOnly)` did not hold — the
        // duplicate page select was still seen on Home and Funds
        // — hence the removal rather than another TabView tweak.
        // Build 57 (owner, Nov 22, 2026 — no more guessed icons):
        // clear the retired guessed-icon data (remembered guesses
        // + cleared-guess list) left by builds 52–53, so a device
        // that remembered THE Timepiece's clock cannot resurface
        // it. Idempotent — safe on every launch.
        TransactionIconLookup.clearStaleGuessedIconData()
        // Owner, Dec 1, 2026 (merchant icons): warm the
        // server-curated + lookup icon lists from the on-device
        // cache, so the resolver has them before the first
        // network fetch of the session completes.
        TransactionIconLookup.warmServerIconLists()
    }

    /// Mirror the Appearance setting into the App Group (owner,
    /// Dec 7, 2026 — widget dark mode): the widget extension
    /// cannot read the app's standard UserDefaults, so the app
    /// writes its Light / Dark / System choice into the shared
    /// container (WidgetSnapshotStore, same "hb-appearance" key)
    /// and the widget renders in that scheme. Timelines reload
    /// only when the stored value actually changed — a launch
    /// with an unchanged setting costs no reload budget, and a
    /// change in Settings re-renders the widget at once. Called
    /// on launch (below) so a Dark already set before this build
    /// syncs the first time the app opens, and on every change of
    /// `appearanceRaw`. The `-uitest-dark-mode` flag is NOT
    /// mirrored: it lives in the app process's launch arguments,
    /// which the widget extension never sees, and the dark-mode
    /// UI test asserts on the app, not the widget.
    private func syncAppearanceToWidget() {
        guard WidgetSnapshotStore.readAppearance() != appearanceRaw else { return }
        WidgetSnapshotStore.writeAppearance(appearanceRaw)
        WidgetCenter.shared.reloadAllTimelines()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
                // UI tests only (owner, Nov 29, 2026 — dark theme):
                // the dark-mode test launches with
                // `-uitest-dark-mode`, and the app forces Dark Mode
                // at the root. XCUIDevice appearance alone proved
                // unreliable — the simulator did not apply it before
                // launch in run 46287163526, and the dark test's
                // Home screenshot rendered light. The flag is never
                // passed in production, so shipped behaviour is
                // unchanged (nil = follow the system).
                // Appearance (owner, Nov 29, 2026): the stored
                // Light / Dark / System choice from Settings —
                // System is nil (follow the device). The test flag
                // above keeps precedence over the stored choice.
                .preferredColorScheme(
                    ProcessInfo.processInfo.arguments.contains("-uitest-dark-mode")
                        ? .dark
                        : (AppAppearance(rawValue: appearanceRaw) ?? .system).colorScheme
                )
                // Widget timelines (owner, Nov 15, 2026 — the XL
                // widget sat on its placeholder and never loaded):
                // Home refresh already reloads timelines after a
                // successful load, but a widget added while the app
                // was closed — or a Home refresh that failed — never
                // got that signal. Reload on launch and on every
                // foreground too, so a stuck widget gets a fresh
                // timeline the next time the app opens. WidgetKit
                // coalesces the calls; the snapshot itself is
                // untouched (a failed load writes nothing).
                // Build 43: schedule the background widget refresh
                // alongside, so a missed or failed schedule is
                // repaired every time the app opens.
                .task {
                    // Build 54: gated — reload only when the stored
                    // snapshot actually changed (launch always
                    // reloads once; see AppViewModel).
                    appState.reloadWidgetTimelinesIfSnapshotChanged()
                    WidgetBackgroundRefreshTask.schedule()
                    // Dec 7, 2026 (widget dark mode): mirror the
                    // Appearance setting into the App Group so the
                    // widget renders in the app's scheme. Reloads
                    // timelines only when the stored value changed.
                    syncAppearanceToWidget()
                }
                // Dec 7, 2026 (widget dark mode): the user changed
                // Light / Dark / System in Settings — mirror it to
                // the App Group and re-render the widget at once.
                .onChange(of: appearanceRaw) { _, _ in
                    syncAppearanceToWidget()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .background {
                        // Dec 14, 2026 — widget auto-update: ask
                        // for the next background refresh as the
                        // app leaves, not only when it returns —
                        // a rarely-opened app may not return for
                        // days, and this is the last chance to
                        // keep the chain alive.
                        WidgetBackgroundRefreshTask.schedule()
                    }
                    if newPhase == .active {
                        appState.reloadWidgetTimelinesIfSnapshotChanged()
                        WidgetBackgroundRefreshTask.schedule()
                        // Freshness on foreground (build 50, owner
                        // Nov 20, 2026; widened Dec 14, 2026):
                        // foregrounding pulls fresh bank + email
                        // data and refreshes the CURRENT tab —
                        // Home through the open sync (throttled,
                        // silent, best-effort; see HomeViewModel
                        // syncBankOnOpenIfDue), Transactions and
                        // Funds through their own guarded entry
                        // points, so returning to the app never
                        // shows pre-background figures on any tab.
                        // The hourly cron stays as the backstop.
                        appState.refreshCurrentTabOnForeground()
                    }
                }
                .onOpenURL { url in
                    // Deep links on the `onbudget` scheme (registered
                    // in ios-clone/OnBudget/Info.plist):
                    // - onbudget://reset-password?code=… → recovery
                    // - onbudget://email-confirmed#access_token=… →
                    //   sign-up confirmation (adopts the session)
                    // - onbudget://gmail-callback?gmail=connected|failed
                    //   → recorded on AppViewModel. The live Gmail
                    //   connect needs no forwarding: the active
                    //   ASWebAuthenticationSession completes by itself.
                    // - onbudget://home → the widget (build 40, owner
                    //   Nov 16, 2026): tapping the widget always
                    //   opens the HOME main page.
                    // - onbudget://widget-sync → the widget sync
                    //   fallback (build 54, owner Nov 21, 2026):
                    //   the widget button's primary path is the
                    //   in-place intent, but the owner's iPad tap
                    //   never reached it — opening the app through
                    //   this URL runs a snapshot refresh + timeline
                    //   reload, so the widget updates. Lands on
                    //   Home, like onbudget://home.
                    // - onbudget://transactions → the widget
                    //   Spending side (background task, owner
                    //   Nov 25, 2026): the full Transactions
                    //   list, filters cleared.
                    // - onbudget://funds → the widget Tzedaka
                    //   side (background task, owner Nov 25,
                    //   2026): the Funds tab, Tzedaka fund open.
                    if url.host == "gmail-callback" {
                        Task { @MainActor in _ = appState.handleGmailDeepLink(url) }
                    } else if url.host == "home" {
                        appState.goHome()
                    } else if url.host == "widget-sync" {
                        appState.goHome()
                        Task {
                            _ = await WidgetSnapshotRefresher.refreshSnapshot()
                            WidgetCenter.shared.reloadAllTimelines()
                        }
                    } else if url.host == "transactions" {
                        appState.goTransactions()
                    } else if url.host == "funds" {
                        appState.goTzedakaFund()
                    } else if url.host == "reset-password" {
                        Task { await appState.handleResetDeepLink(url) }
                    } else if url.host == "email-confirmed" {
                        Task { await appState.handleEmailConfirmationDeepLink(url) }
                    }
                }
                // Universal Link (owner, Nov 29, 2026 — password
                // reset should open the app, not the site): a
                // https://getstag.us/reset.html (or reset-app.html,
                // Dec 1, 2026) link opens the app when the
                // associated-domains entitlement + the site's
                // apple-app-site-association file are in place. It carries the same recovery code
                // (?code= PKCE or #access_token hash) as the
                // onbudget:// link, so it reuses the exact same
                // recovery handling — no duplicated logic. If the
                // app is not installed, or the link does not open
                // the app, Safari falls back to the website
                // reset.html, which keeps working unchanged.
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    guard let url = activity.webpageURL else { return }
                    Task { await appState.handleResetDeepLink(url) }
                }
        }
    }
}
