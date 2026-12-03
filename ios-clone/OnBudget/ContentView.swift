import SwiftUI

/// App entry view. Switches the app shell (live.js:349-368):
/// loading / auth / household / app / session-expired. Home on
/// EVERY fresh load — boot always opens Home and never reads a
/// saved view. Clone basis: live web v66.
struct ContentView: View {
    @EnvironmentObject private var appState: AppViewModel

    var body: some View {
        Group {
            switch appState.phase {
            case .loading:
                LoadingView()
            case .auth:
                if appState.pendingResetCode != nil || appState.resetLinkError != nil {
                    ResetPasswordView()
                } else {
                    AuthView(appState: appState)
                }
            case .household:
                HouseholdView(appState: appState)
            case .app:
                AppShellView(appState: appState)
            case .sessionExpired:
                SessionExpiredView(appState: appState)
            }
        }
        .task {
            await appState.boot()
        }
        // Toasts at the root so they also show on Auth / Household
        // (account-created confirmation, account-deleted notice) —
        // not only inside the app shell. Top popup toast (owner,
        // Nov 20, 2026 — build 50); no bottom anchoring, so
        // no tab-bar clearance any more.
        // Build 64 (C-5): disabled in the .app phase — AppShellView
        // renders the same toast (shell root + inside covers), so
        // leaving the root toast on would render every
        // confirmation twice. (Owner, Dec 2, 2026 — the toast
        // window: the modifier no longer draws the banner itself,
        // it drives `ToastWindowPresenter`, so the shell root is
        // the only driver in the .app phase and this one is the
        // only driver outside it.)
        .toastOverlay($appState.toast, enabled: appState.phase != .app)
    }
}

#Preview {
    ContentView()
        .environmentObject(AppViewModel())
}
