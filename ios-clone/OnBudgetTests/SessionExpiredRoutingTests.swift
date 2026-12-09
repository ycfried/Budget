import XCTest
@testable import OnBudget
import OnBudgetKit

/// Sign-in-expired routing (owner, Dec 9, 2026): "Sign In Again"
/// must open the sign-in screen directly — no bare intermediate
/// page — and after signing in the app must return to the tab the
/// user was on. The routing is `AppViewModel.showSessionExpired()`:
/// it records the tab, explains why on the auth screen, and lands
/// on `.auth`; `boot()` consumes the remembered tab when it lands
/// on `.app`. No network — the client holds an empty in-memory
/// store, and sign-out with no session sends no request.
@MainActor
final class SessionExpiredRoutingTests: XCTestCase {
    private func appState() -> AppViewModel {
        AppViewModel(client: SupabaseClient(store: InMemorySessionStore()))
    }

    func testShowSessionExpiredGoesStraightToAuthAndRemembersTab() {
        let state = appState()
        state.selectedTab = .transactions
        state.phase = .app

        state.showSessionExpired()

        XCTAssertEqual(state.phase, .auth, "Sign In Again must open the sign-in screen directly, not an intermediate page")
        XCTAssertEqual(state.returnTabAfterSignIn, .transactions, "the tab the user was on must be remembered for after sign-in")
        XCTAssertEqual(state.authNotice, "Your sign-in expired — sign in again.")
    }

    func testShowSessionExpiredFromHomeRemembersHome() {
        let state = appState()
        state.selectedTab = .home
        state.phase = .app

        state.showSessionExpired()

        XCTAssertEqual(state.phase, .auth)
        XCTAssertEqual(state.returnTabAfterSignIn, .home)
    }

    func testSignOutClearsRememberedTab() async {
        let state = appState()
        state.selectedTab = .transactions
        state.phase = .app
        state.showSessionExpired()
        XCTAssertEqual(state.returnTabAfterSignIn, .transactions)

        await state.signOut()

        XCTAssertNil(state.returnTabAfterSignIn, "a full sign-out is a fresh start — the next sign-in lands on Home")
        XCTAssertEqual(state.phase, .auth)
    }
}
