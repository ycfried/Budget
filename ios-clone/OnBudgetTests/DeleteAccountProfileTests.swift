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
        XCTAssertEqual(second.primaryTitle, "Yes, Delete Everything")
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
