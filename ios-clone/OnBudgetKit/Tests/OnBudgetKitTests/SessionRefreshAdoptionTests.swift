import Foundation
import XCTest
@testable import OnBudgetKit

/// Refresh-token adoption (owner, Dec 9, 2026): the widget
/// extension shares the session store and rotates the refresh
/// token when it refreshes (WidgetSnapshotRefresher); the app's
/// in-memory copy then goes stale, its next refresh is refused
/// (400/401), and the app clears a live session — the "sign-in
/// expired" the owner hit overnight. `performRefresh` must adopt
/// a newer stored session for the same user before refreshing.
/// No network — the transport is stubbed; the store is in-memory.
/// `StubTransport`, `testConfiguration()` and `jsonBody(of:)` live
/// in APIRequestTests.swift (same test target).
final class SessionRefreshAdoptionTests: XCTestCase {

    private func session(userId: UUID, refreshToken: String, expiresIn: TimeInterval) -> AuthSession {
        AuthSession(
            accessToken: "access-\(refreshToken)",
            refreshToken: refreshToken,
            tokenType: "bearer",
            expiresAt: Date().addingTimeInterval(expiresIn),
            user: AuthUser(id: userId, email: "test@example.com", userMetadata: [:])
        )
    }

    /// A successful token refresh returning a fresh session for
    /// the given user. The sent refresh token is read back from
    /// the transport's recorded requests after the call.
    private func successTransport(userId: UUID) -> StubTransport {
        StubTransport(handler: { _ in
            StubTransport.json(
                ["access_token": "acc-new", "refresh_token": "ref-new",
                 "token_type": "bearer", "expires_in": 3600,
                 "user": ["id": userId.uuidString,
                          "email": "test@example.com",
                          "user_metadata": [:]]],
                status: 200)
        })
    }

    private func sentRefreshTokens(_ transport: StubTransport) -> [String] {
        transport.requests.compactMap { jsonBody(of: $0)["refresh_token"] as? String }
    }

    func testRefreshAdoptsNewerStoredSessionForSameUser() async throws {
        // The app loaded an expired session, then the widget
        // rotated the token (same user, later expiry). The refresh
        // must use the rotated token, not the stale in-memory one.
        let userId = UUID()
        let store = InMemorySessionStore()
        store.save(session(userId: userId, refreshToken: "refresh-old", expiresIn: -60))
        let transport = successTransport(userId: userId)
        let client = SupabaseClient(
            configuration: testConfiguration(),
            store: store,
            transport: transport
        )
        store.save(session(userId: userId, refreshToken: "refresh-new", expiresIn: 3600))

        let token = try await client.validAccessToken()

        XCTAssertEqual(token, "acc-new")
        XCTAssertEqual(sentRefreshTokens(transport), ["refresh-new"], "the refresh must use the rotated token from the shared store")
        XCTAssertEqual(client.currentSession?.refreshToken, "ref-new")
    }

    func testRefreshUsesInMemoryTokenWhenStoreMatches() async throws {
        let userId = UUID()
        let store = InMemorySessionStore()
        store.save(session(userId: userId, refreshToken: "refresh-old", expiresIn: -60))
        let transport = successTransport(userId: userId)
        let client = SupabaseClient(
            configuration: testConfiguration(),
            store: store,
            transport: transport
        )

        _ = try await client.validAccessToken()

        XCTAssertEqual(sentRefreshTokens(transport), ["refresh-old"])
    }

    func testRefreshNeverAdoptsAnotherUsersSession() async throws {
        let userId = UUID()
        let store = InMemorySessionStore()
        store.save(session(userId: userId, refreshToken: "refresh-old", expiresIn: -60))
        let transport = successTransport(userId: userId)
        let client = SupabaseClient(
            configuration: testConfiguration(),
            store: store,
            transport: transport
        )
        store.save(session(userId: UUID(), refreshToken: "refresh-other-user", expiresIn: 3600))

        _ = try await client.validAccessToken()

        XCTAssertEqual(sentRefreshTokens(transport), ["refresh-old"], "a stored session for another user must never be adopted")
    }

    func testRefreshNeverAdoptsOlderStoredSession() async throws {
        let userId = UUID()
        let store = InMemorySessionStore()
        store.save(session(userId: userId, refreshToken: "refresh-old", expiresIn: -60))
        let transport = successTransport(userId: userId)
        let client = SupabaseClient(
            configuration: testConfiguration(),
            store: store,
            transport: transport
        )
        store.save(session(userId: userId, refreshToken: "refresh-older", expiresIn: -3600))

        _ = try await client.validAccessToken()

        XCTAssertEqual(sentRefreshTokens(transport), ["refresh-old"], "an older stored session cannot be newer than the in-memory copy")
    }
}
