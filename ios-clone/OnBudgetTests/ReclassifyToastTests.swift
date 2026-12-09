import XCTest
@testable import OnBudget
import OnBudgetKit

/// Reclassify success toast ordering (Dec 9, 2026 — N-F4): the
/// success toast used to fire BEFORE the RPC, so a close landing
/// between the pre-check and the RPC showed success AND a failure
/// alert together. The toast now fires only AFTER the RPC succeeds
/// — a banner only claims success when true (standing rule) — like
/// delete / exclude / restore / link / unlink.
///
/// These tests drive the real `reclassify` against a stubbed
/// transport (no network): the RPC answers success or a 400, and
/// every other read answers `[]`, so the post-mutation reload
/// lands on empty rows. The row is dated today, so the closed-week
/// pre-check short-circuits without a read.
@MainActor
final class ReclassifyToastTests: XCTestCase {

    // MARK: - Harness

    private func makeViewModel(
        rpcStatus: Int, rpcBody: Data
    ) -> (TransactionsViewModel, StubTransport, ToastBox) {
        let transport = StubTransport(rpcStatus: rpcStatus, rpcBody: rpcBody)
        let client = SupabaseClient(store: InMemorySessionStore(), transport: transport)
        client.restoreSession(AuthSession(
            accessToken: "test-access", refreshToken: "test-refresh",
            tokenType: "bearer", expiresAt: Date().addingTimeInterval(3600),
            user: AuthUser(id: UUID(), email: "test@example.com")
        ))
        let viewModel = TransactionsViewModel(client: client, householdId: UUID(), isAdmin: true)
        let box = ToastBox()
        viewModel.appToast = { message, kind in box.record(message, kind: kind) }
        return (viewModel, transport, box)
    }

    private func makeTransaction() throws -> Transaction {
        // Same JSON shape the app decodes from Supabase; dated
        // today so the closed-week pre-check short-circuits.
        let json: [String: Any] = [
            "id": UUID().uuidString,
            "household_id": UUID().uuidString,
            "date": TransactionFormatting.nyTodayString(),
            "merchant": "TEST MERCHANT",
            "amount_cents": 1000,
            "card_suffix": "1005",
            "source": "plaid",
            "state": "verified",
            "kind": "charge",
            "fund_allocation_cents": 0,
            "excluded": false,
            "exclude_reason": "",
            "late": false,
            "external_id": NSNull(),
            "dedupe_hash": "h",
            "original_purchase_id": NSNull(),
            "pre_exclusion_state": NSNull(),
            "plaid_pending_transaction_id": NSNull(),
            "plaid_transaction_id": NSNull(),
            "created_at": "2026-12-09T00:00:00Z",
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(Transaction.self, from: data)
    }

    // MARK: - Failure: no success toast, ever

    /// The N-F4 regression, pinned: before the fix the success
    /// toast fired before the RPC, so it was already recorded by
    /// the time `reclassify` returned — while the RPC then failed
    /// and the failure alert fired too. Now nothing claims success
    /// until the RPC succeeds, so a failed RPC shows only the
    /// failure toast + alert.
    func testFailedReclassifyNeverShowsSuccessToast() async throws {
        let errorBody = Data(#"{"message": "reclassify refused"}"#.utf8)
        let (viewModel, transport, box) = makeViewModel(rpcStatus: 400, rpcBody: errorBody)
        let transaction = try makeTransaction()
        let errorExpectation = expectation(description: "error toast fires after the failed RPC")
        box.onRecord = { _, kind in
            if kind == .error { errorExpectation.fulfill() }
        }

        let ok = await viewModel.reclassify(transaction, to: .income, reason: "test")
        XCTAssertTrue(ok)
        // The sheet still dismisses at once (return is immediate)
        // — but no success has been claimed yet: the RPC has not
        // run at this point.
        XCTAssertFalse(box.contains("Transaction reclassified."))
        XCTAssertEqual(box.successCount, 0)

        await fulfillment(of: [errorExpectation], timeout: 5.0)
        XCTAssertTrue(transport.rpcCalled)
        XCTAssertFalse(box.contains("Transaction reclassified."))
        XCTAssertEqual(box.successCount, 0)
        XCTAssertEqual(viewModel.alertTitle, "Could Not Reclassify")
        XCTAssertTrue(viewModel.showAlert)
    }

    // MARK: - Success: toast only after the RPC

    /// On success the toast still arrives — just after the RPC,
    /// not before it: nothing is recorded when `reclassify`
    /// returns, and exactly one success toast lands once the
    /// background RPC completes.
    func testSuccessfulReclassifyToastsOnlyAfterRPC() async throws {
        let (viewModel, transport, box) = makeViewModel(rpcStatus: 200, rpcBody: Data())
        let transaction = try makeTransaction()
        let successExpectation = expectation(description: "success toast fires after the RPC")
        box.onRecord = { message, kind in
            if kind == .success, message == "Transaction reclassified." {
                successExpectation.fulfill()
            }
        }

        let ok = await viewModel.reclassify(transaction, to: .income, reason: "test")
        XCTAssertTrue(ok)
        XCTAssertFalse(box.contains("Transaction reclassified."))
        XCTAssertEqual(box.successCount, 0)

        await fulfillment(of: [successExpectation], timeout: 5.0)
        XCTAssertTrue(transport.rpcCalled)
        XCTAssertEqual(box.messages.filter { $0 == "Transaction reclassified." }.count, 1)
        XCTAssertEqual(box.successCount, 1)
    }
}

// MARK: - Harness (file scope, nonisolated: the stub transport
// must satisfy the nonisolated `HTTPTransport` requirement, which
// a type nested in the @MainActor test class cannot do)

/// Thread-safe toast recorder: the view model fires toasts from
/// its background Task, so the box guards its list.
private final class ToastBox: @unchecked Sendable {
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

/// Stub transport: the reclassify RPC answers with the configured
/// status; every other request answers `[]`.
private final class StubTransport: HTTPTransport, @unchecked Sendable {
    let rpcStatus: Int
    let rpcBody: Data
    private let lock = NSLock()
    private var _rpcCalled = false
    var rpcCalled: Bool {
        lock.lock(); defer { lock.unlock() }
        return _rpcCalled
    }

    init(rpcStatus: Int, rpcBody: Data) {
        self.rpcStatus = rpcStatus
        self.rpcBody = rpcBody
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        if url.path.contains("reclassify_transaction") {
            lock.lock(); _rpcCalled = true; lock.unlock()
            let response = HTTPURLResponse(url: url, statusCode: rpcStatus, httpVersion: nil, headerFields: nil)!
            return (rpcBody, response)
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data("[]".utf8), response)
    }
}
