import XCTest
@testable import OnBudget
import OnBudgetKit

/// Delete Account in Profile (build 163, Dec 14, 2026 — Apple
/// rejected 1.0 build 134 under Guideline 5.1.1(v) saying the
/// app has no account-deletion option; it existed, buried at
/// the bottom of Household & Members, and the reviewer never
/// found it). Delete Account now sits directly under Sign Out
/// in Profile, the Settings hub subtitle names it, and both
/// entries run the one shared two-step handler
/// (`AccountDeletion`). These tests pin that seam so a future
/// Settings reshuffle cannot quietly bury it again. The
/// rendered button itself is the owner's device check.
@MainActor
final class DeleteAccountProfileTests: XCTestCase {

    /// The hub row tells the reviewer where deletion lives
    /// before Profile is even opened.
    func testProfileHubSubtitleMentionsDeleteAccount() {
        XCTAssertTrue(
            SettingsSubpage.profile.subtitle.lowercased().contains("delete account"),
            "Profile subtitle must name Delete Account, got: \(SettingsSubpage.profile.subtitle)")
    }

    /// Profile's entry starts the same two-confirm flow:
    /// start → confirm, step one → confirm-everything, and the
    /// dialog wording is the shared one.
    func testProfileDeleteFlowIsTwoStep() {
        let viewModel = makeProfileViewModel(transport: DeleteStubTransport())
        XCTAssertNil(viewModel.deleteStep)
        viewModel.startDelete()
        XCTAssertEqual(viewModel.deleteStep, .confirmDelete)
        viewModel.confirmDeleteStepOne()
        XCTAssertEqual(viewModel.deleteStep, .confirmEverything)

        let first = AccountDeletion.dialogConfig(step: .confirmDelete, onStepOne: {}, onStepTwo: {})
        XCTAssertEqual(first.title, "Delete Account")
        XCTAssertEqual(first.primaryTitle, "Delete Account")
        let second = AccountDeletion.dialogConfig(step: .confirmEverything, onStepOne: {}, onStepTwo: {})
        XCTAssertEqual(second.title, "Delete Everything?")
        XCTAssertEqual(second.primaryTitle, "Delete Everything")
    }

    /// Step two triggers the same handler Household & Members
    /// uses: the `delete-account` function is called, then the
    /// signed-out handoff fires with the deleted message.
    func testProfileDeleteStepTwoCallsDeleteAccountHandler() async {
        let transport = DeleteStubTransport()
        var deletedMessage: String?
        let viewModel = makeProfileViewModel(transport: transport) { deletedMessage = $0 }
        viewModel.startDelete()
        viewModel.confirmDeleteStepOne()
        await viewModel.confirmDeleteStepTwo()
        XCTAssertTrue(
            transport.paths.contains { $0.contains("delete-account") },
            "expected a delete-account call, got: \(transport.paths)")
        XCTAssertEqual(deletedMessage, "Your account was deleted.")
        XCTAssertNil(viewModel.deleteStep)
        XCTAssertFalse(viewModel.isDeletingAccount)
    }

    /// A failed deletion leaves the user signed in, shows the
    /// plain failure dialog, and never fires the handoff.
    func testProfileDeleteFailureShowsFailedStep() async {
        let transport = DeleteStubTransport(deleted: false)
        var deletedMessage: String?
        let viewModel = makeProfileViewModel(transport: transport) { deletedMessage = $0 }
        viewModel.startDelete()
        viewModel.confirmDeleteStepOne()
        await viewModel.confirmDeleteStepTwo()
        XCTAssertEqual(viewModel.deleteStep, .failed)
        XCTAssertNil(deletedMessage)
    }

    /// Household-less pending account (Dec 30, 2026): wording
    /// must not claim a household, and deletion runs with no
    /// SettingsContext/household at all.
    func testHouseholdlessDeleteWordingAndPerform() async {
        let first = AccountDeletion.dialogConfig(
            step: .confirmDelete, hasHousehold: false, onStepOne: {}, onStepTwo: {})
        XCTAssertTrue(first.message.contains("not created or joined a household"))
        let second = AccountDeletion.dialogConfig(
            step: .confirmEverything, hasHousehold: false, onStepOne: {}, onStepTwo: {})
        XCTAssertFalse(second.message.contains("household"))

        let transport = DeleteStubTransport()
        let client = SupabaseClient(store: InMemorySessionStore(), transport: transport)
        client.restoreSession(AuthSession(
            accessToken: "test-access", refreshToken: "test-refresh",
            tokenType: "bearer", expiresAt: Date().addingTimeInterval(3600),
            user: AuthUser(id: UUID(), email: "pending@example.com")))
        var deletedMessage: String?
        let deleted = await AccountDeletion.perform(client: client) { deletedMessage = $0 }
        XCTAssertTrue(deleted)
        XCTAssertTrue(transport.paths.contains { $0.contains("delete-account") })
        XCTAssertEqual(deletedMessage, "Your account was deleted.")
        XCTAssertFalse(client.isSignedIn)
    }

    func testHouseholdlessDeleteFailureKeepsSession() async {
        let transport = DeleteStubTransport(deleted: false)
        let client = SupabaseClient(store: InMemorySessionStore(), transport: transport)
        client.restoreSession(AuthSession(
            accessToken: "test-access", refreshToken: "test-refresh",
            tokenType: "bearer", expiresAt: Date().addingTimeInterval(3600),
            user: AuthUser(id: UUID(), email: "pending@example.com")))
        var deletedMessage: String?
        let deleted = await AccountDeletion.perform(client: client) { deletedMessage = $0 }
        XCTAssertFalse(deleted)
        XCTAssertNil(deletedMessage)
        XCTAssertTrue(client.isSignedIn)
    }

    private func makeProfileViewModel(
        transport: DeleteStubTransport,
        onAccountDeleted: @escaping (String) -> Void = { _ in }
    ) -> ProfileSettingsViewModel {
        let client = SupabaseClient(store: InMemorySessionStore(), transport: transport)
        client.restoreSession(AuthSession(
            accessToken: "test-access", refreshToken: "test-refresh",
            tokenType: "bearer", expiresAt: Date().addingTimeInterval(3600),
            user: AuthUser(id: UUID(), email: "test@example.com")))
        let context = SettingsContext(
            client: client,
            householdId: UUID(),
            isAdmin: true,
            isOwner: true,
            displayName: "Test User",
            email: "test@example.com",
            onAccountDeleted: onAccountDeleted)
        return ProfileSettingsViewModel(context: context, toast: ToastState())
    }
}

/// Records request paths and answers `delete-account` with the
/// configured result; everything else (logout) gets an empty 200.
private final class DeleteStubTransport: HTTPTransport, @unchecked Sendable {
    let deleted: Bool
    private let lock = NSLock()
    private var _paths: [String] = []

    init(deleted: Bool = true) { self.deleted = deleted }

    var paths: [String] {
        lock.lock(); defer { lock.unlock() }
        return _paths
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url?.path ?? ""
        lock.lock(); _paths.append(path); lock.unlock()
        let body = path.contains("delete-account")
            ? Data("{\"deleted\":\(deleted)}".utf8)
            : Data("{}".utf8)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (body, response)
    }
}

/// Speed (Dec 15, 2026): the fetch-heavy Settings section
/// view models are hoisted to the shell in a
/// SettingsSectionStore, warm inside a TTL. These tests pin
/// the identity keying (warm data never crosses households,
/// users, or roles) and that a FAILED load is never warm —
/// revisiting retries instead of serving the failure.
@MainActor
final class SettingsSectionStoreTests: XCTestCase {

    private func makeContext(
        transport: DeleteStubTransport,
        householdId: UUID,
        userId: UUID,
        isAdmin: Bool = true,
        isOwner: Bool = true
    ) -> SettingsContext {
        let client = SupabaseClient(store: InMemorySessionStore(), transport: transport)
        client.restoreSession(AuthSession(
            accessToken: "test-access", refreshToken: "test-refresh",
            tokenType: "bearer", expiresAt: Date().addingTimeInterval(3600),
            user: AuthUser(id: userId, email: "test@example.com")))
        return SettingsContext(
            client: client,
            householdId: householdId,
            isAdmin: isAdmin,
            isOwner: isOwner,
            currentUserId: userId,
            displayName: "Test User",
            email: "test@example.com")
    }

    func testStoreReusesViewModelsForSameIdentity() {
        let store = SettingsSectionStore()
        let context = makeContext(
            transport: DeleteStubTransport(), householdId: UUID(), userId: UUID())
        XCTAssertTrue(
            store.membersViewModel(context: context) === store.membersViewModel(context: context))
        XCTAssertTrue(
            store.notificationsViewModel(context: context)
                === store.notificationsViewModel(context: context))
        XCTAssertTrue(
            store.emailViewModel(context: context) === store.emailViewModel(context: context))
    }

    func testStoreRebuildsOnIdentityChange() {
        let store = SettingsSectionStore()
        let householdId = UUID()
        let userId = UUID()
        let first = store.membersViewModel(context: makeContext(
            transport: DeleteStubTransport(), householdId: householdId, userId: userId))
        // Different household: fresh view model.
        let otherHousehold = store.membersViewModel(context: makeContext(
            transport: DeleteStubTransport(), householdId: UUID(), userId: userId))
        XCTAssertFalse(first === otherHousehold)
        // Different user (sign-out/sign-in): fresh again.
        let otherUser = store.membersViewModel(context: makeContext(
            transport: DeleteStubTransport(), householdId: householdId, userId: UUID()))
        XCTAssertFalse(otherHousehold === otherUser)
        // Role change: fresh again.
        let demoted = store.membersViewModel(context: makeContext(
            transport: DeleteStubTransport(), householdId: householdId, userId: userId,
            isAdmin: false, isOwner: false))
        XCTAssertFalse(otherUser === demoted)
    }

    /// The stub answers `{}` to everything, so the section
    /// loads fail to decode: a failed load stamps no warm
    /// time, and loadIfStale retries on revisit.
    func testFailedSectionLoadIsNeverWarm() async {
        let transport = DeleteStubTransport()
        let store = SettingsSectionStore()
        let context = makeContext(
            transport: transport, householdId: UUID(), userId: UUID())
        let connected = store.connectedViewModel(
            context: context, plaidLauncher: PlaidLinkNotLinkedLauncher())
        await connected.load()
        XCTAssertTrue(connected.loadFailed)
        XCTAssertNil(connected.lastLoadedAt)
        let afterFirst = transport.paths.count
        XCTAssertGreaterThan(afterFirst, 0)
        await connected.loadIfStale()
        XCTAssertGreaterThan(transport.paths.count, afterFirst)
    }
}
