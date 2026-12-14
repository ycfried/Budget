import XCTest
@testable import OnBudget
import OnBudgetKit

/// Restore instead of Exclude on an excluded row (owner, Dec 9, 2026 —
/// "Add restore option instead of exclude again"): the Actions sheet
/// on a trash row offered "Exclude" again — a dead action, since the
/// row is already excluded (and `exclude_transaction` is idempotent
/// server-side, so it just re-audited). A trash row now offers
/// "Restore" instead, which calls the existing restore path; a live
/// row still offers "Exclude".
///
/// The decision (`removeActionId`) and the Restore presentation are
/// pure statics on the sheet, pinned here. The group composition
/// itself (which actions a row offers) is verified by code review +
/// the owner's device check — the sheet needs a view model to build,
/// so it is not unit-tested here (same as TransactionActionsSheetTests).
/// The restore path is driven against a stubbed transport (no network),
/// mirroring ReclassifyToastTests.
@MainActor
final class RestoreActionExcludedTests: XCTestCase {

    // MARK: - Decision: trash offers Restore, live offers Exclude

    func testTrashedRowOffersRestoreNotExclude() throws {
        let trashed = try makeTransaction(excluded: true, state: "verified", snapshot: "verified")
        XCTAssertEqual(
            TransactionActionsSheet.removeActionId(for: trashed),
            .restore
        )
    }

    func testAutoMergedShellOffersNeitherRestoreNorExclude() throws {
        // Owner, Dec 14, 2026: a merged shell is backend only —
        // Restore would double-count, Exclude is already done.
        let shell = try makeTransaction(
            excluded: true, state: "excluded", snapshot: "verified",
            excludeReason: "Auto-merged into bank row abc; same purchase, email alert kept as evidence, not deleted."
        )
        XCTAssertTrue(shell.isAutoMergedShell)
        XCTAssertNil(TransactionActionsSheet.removeActionId(for: shell))
    }

    func testLiveRowOffersExcludeNotRestore() throws {
        let live = try makeTransaction(excluded: false, state: "verified", snapshot: nil)
        XCTAssertEqual(
            TransactionActionsSheet.removeActionId(for: live),
            .exclude
        )
    }

    func testReversedRowOffersExclude() throws {
        // Reversed is not trash (`isInTrash` is `excluded || state
        // == .excluded`), so it still offers Exclude.
        let reversed = try makeTransaction(excluded: false, state: "reversed", snapshot: nil)
        XCTAssertEqual(
            TransactionActionsSheet.removeActionId(for: reversed),
            .exclude
        )
    }

    // MARK: - Restore presentation: ink, never destructive red

    func testRestoreActionReadsRestoreInInk() {
        let action = TransactionActionsSheet.restoreAction()
        XCTAssertEqual(action.id, .restore)
        XCTAssertEqual(action.label, "Restore")
        XCTAssertEqual(action.subline, "Puts it back in the spending math")
        XCTAssertEqual(action.colorHex, DesignTokens.inkHex)
        XCTAssertNotEqual(action.colorHex, DesignTokens.errorTextHex)
        XCTAssertFalse(action.icon.isEmpty)
    }

    // MARK: - The tap calls the existing restore path

    /// Tapping Restore calls `viewModel.restore` → `restoreTransaction`:
    /// the RPC runs, the success toast fires once, and the row is
    /// restored. The sheet's tap is a one-liner over this path, so
    /// driving the path pins what the tap does.
    func testRestoreCallsRestoreTransactionRPC() async throws {
        let (viewModel, transport, box) = makeViewModel(rpcStatus: 200, rpcBody: Data())
        let trashed = try makeTransaction(excluded: true, state: "verified", snapshot: "verified")
        let successExpectation = expectation(description: "success toast fires after the RPC")
        box.onRecord = { message, kind in
            if kind == .success, message == "Transaction restored." {
                successExpectation.fulfill()
            }
        }

        let ok = await viewModel.restore(trashed)
        XCTAssertTrue(ok)

        await fulfillment(of: [successExpectation], timeout: 5.0)
        XCTAssertTrue(transport.restoreCalled)
        XCTAssertEqual(box.messages.filter { $0 == "Transaction restored." }.count, 1)
        XCTAssertEqual(box.successCount, 1)
    }

    /// A refused restore claims no success: no success toast, and
    /// the failure alert names the problem — a failed tap is never
    /// silent (standing rule).
    func testRestoreRefusalShowsAlertNotSuccess() async throws {
        let errorBody = Data(#"{"message": "restore refused"}"#.utf8)
        let (viewModel, transport, box) = makeViewModel(rpcStatus: 400, rpcBody: errorBody)
        let trashed = try makeTransaction(excluded: true, state: "verified", snapshot: "verified")
        let errorExpectation = expectation(description: "error toast fires after the failed RPC")
        box.onRecord = { _, kind in
            if kind == .error { errorExpectation.fulfill() }
        }

        let ok = await viewModel.restore(trashed)
        XCTAssertFalse(ok)
        XCTAssertFalse(box.contains("Transaction restored."))
        XCTAssertEqual(box.successCount, 0)

        await fulfillment(of: [errorExpectation], timeout: 5.0)
        XCTAssertTrue(transport.restoreCalled)
        XCTAssertFalse(box.contains("Transaction restored."))
        XCTAssertEqual(box.successCount, 0)
        XCTAssertEqual(viewModel.alertTitle, "Could Not Restore")
        XCTAssertTrue(viewModel.showAlert)
    }

    // MARK: - Harness

    private func makeViewModel(
        rpcStatus: Int, rpcBody: Data
    ) -> (TransactionsViewModel, RestoreStubTransport, RestoreToastBox) {
        let transport = RestoreStubTransport(rpcStatus: rpcStatus, rpcBody: rpcBody)
        let client = SupabaseClient(store: InMemorySessionStore(), transport: transport)
        client.restoreSession(AuthSession(
            accessToken: "test-access", refreshToken: "test-refresh",
            tokenType: "bearer", expiresAt: Date().addingTimeInterval(3600),
            user: AuthUser(id: UUID(), email: "test@example.com")
        ))
        let viewModel = TransactionsViewModel(client: client, householdId: UUID(), isAdmin: true)
        let box = RestoreToastBox()
        viewModel.appToast = { message, kind in box.record(message, kind: kind) }
        return (viewModel, transport, box)
    }

    private func makeTransaction(
        excluded: Bool, state: String, snapshot: String?,
        excludeReason: String = ""
    ) throws -> Transaction {
        // Same JSON shape the app decodes from Supabase; dated
        // today so the closed-week pre-check short-circuits.
        var json: [String: Any] = [
            "id": UUID().uuidString,
            "household_id": UUID().uuidString,
            "date": TransactionFormatting.nyTodayString(),
            "merchant": "TEST MERCHANT",
            "amount_cents": 1000,
            "card_suffix": "1005",
            "source": "plaid",
            "state": state,
            "kind": "charge",
            "fund_allocation_cents": 0,
            "excluded": excluded,
            "exclude_reason": excludeReason,
            "late": false,
            "external_id": NSNull(),
            "dedupe_hash": "h",
            "original_purchase_id": NSNull(),
            "pre_exclusion_state": NSNull(),
            "plaid_pending_transaction_id": NSNull(),
            "plaid_transaction_id": NSNull(),
            "created_at": "2026-12-09T00:00:00Z",
        ]
        if let snapshot { json["pre_exclusion_state"] = snapshot }
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(Transaction.self, from: data)
    }
}

// MARK: - Harness (file scope, nonisolated: the stub transport
// must satisfy the nonisolated `HTTPTransport` requirement, which
// a type nested in the @MainActor test class cannot do)

/// Thread-safe toast recorder: the view model fires toasts from
/// its background Task, so the box guards its list.
private final class RestoreToastBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _messages: [(String, ToastStyle.Kind)] = []
    var onRecord: ((String, ToastStyle.Kind) -> Void)?
    func record(_ message: String, kind: ToastStyle.Kind) {
        lock.lock()
        _messages.append((message, kind))
        let handler = onRecord
        lock.unlock()
        handler?(message, kind)
    }
    var messages: [String] {
        lock.lock(); defer { lock.unlock() }
        return _messages.map(\.0)
    }
    func contains(_ message: String) -> Bool { messages.contains(message) }
    var successCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _messages.filter { $0.1 == .success }.count
    }
}

/// Stub transport: the restore RPC answers with the configured
/// status; every other request answers `[]`.
private final class RestoreStubTransport: HTTPTransport, @unchecked Sendable {
    let rpcStatus: Int
    let rpcBody: Data
    private let lock = NSLock()
    private var _restoreCalled = false
    var restoreCalled: Bool {
        lock.lock(); defer { lock.unlock() }
        return _restoreCalled
    }

    init(rpcStatus: Int, rpcBody: Data) {
        self.rpcStatus = rpcStatus
        self.rpcBody = rpcBody
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        if url.path.contains("restore_transaction") {
            lock.lock(); _restoreCalled = true; lock.unlock()
            let response = HTTPURLResponse(url: url, statusCode: rpcStatus, httpVersion: nil, headerFields: nil)!
            return (rpcBody, response)
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data("[]".utf8), response)
    }
}
