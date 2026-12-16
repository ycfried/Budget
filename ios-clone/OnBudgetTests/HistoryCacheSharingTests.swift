import XCTest
@testable import OnBudget
import OnBudgetKit

/// Speed (owner, Dec 15, 2026 — load only what's necessary):
/// Funds, Review and Transactions share ONE whole-history copy
/// (`TransactionHistoryCache`) instead of each fetching the same
/// rows. These tests pin the wiring at the view-model level:
/// a Review load warms the cache, the Transactions filter-card
/// load and Trash then cost no history request, export forces a
/// fresh fetch, and invalidation (mutation/sync) makes Trash
/// fall back to its dedicated query.
final class HistoryCacheSharingTests: XCTestCase {

    /// Counts whole-history requests (transactions, limit=1000,
    /// no trash OR filter) separately from the dedicated trash
    /// query; every other read answers `[]`.
    private final class CountingTransport: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var historyRequests = 0
        private(set) var trashRequests = 0
        let rowsJSON: String

        init(rowsJSON: String) { self.rowsJSON = rowsJSON }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = request.url!
            let query = url.query ?? ""
            let isTransactions = url.path.hasSuffix("/transactions")
            lock.lock()
            if isTransactions, query.contains("or=") {
                trashRequests += 1
            } else if isTransactions, query.contains("limit=1000") {
                historyRequests += 1
            }
            lock.unlock()
            let body = isTransactions ? rowsJSON : "[]"
            let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Range": "0-1/2"])!
            return (Data(body.utf8), response)
        }
    }

    private func rowsJSON(householdId: UUID) -> String {
        """
        [{"id":"\(UUID().uuidString)","household_id":"\(householdId.uuidString)",
          "date":"2026-12-10","merchant":"AMAZON","amount_cents":2500,
          "card_suffix":"1636","source":"plaid","state":"verified","kind":"charge",
          "fund_allocation_cents":0,"excluded":false,"exclude_reason":"","late":false,
          "external_id":null,"dedupe_hash":"h1","original_purchase_id":null,
          "event_fund_id":null,"pre_exclusion_state":null,
          "plaid_pending_transaction_id":null,"plaid_transaction_id":null,
          "p2p_method":null,"logo_url":null,"created_at":"2026-12-10T00:00:00Z"},
         {"id":"\(UUID().uuidString)","household_id":"\(householdId.uuidString)",
          "date":"2026-12-09","merchant":"OLD SHOP","amount_cents":900,
          "card_suffix":"1636","source":"plaid","state":"excluded","kind":"charge",
          "fund_allocation_cents":0,"excluded":true,"exclude_reason":"not spending","late":false,
          "external_id":null,"dedupe_hash":"h2","original_purchase_id":null,
          "event_fund_id":null,"pre_exclusion_state":"verified",
          "plaid_pending_transaction_id":null,"plaid_transaction_id":null,
          "p2p_method":null,"logo_url":null,"created_at":"2026-12-09T00:00:00Z"}]
        """
    }

    @MainActor
    func testReviewWarmsCacheForTransactionsAndTrash() async throws {
        let householdId = UUID()
        let transport = CountingTransport(rowsJSON: rowsJSON(householdId: householdId))
        let client = SupabaseClient(store: InMemorySessionStore(), transport: transport)
        client.restoreSession(AuthSession(
            accessToken: "test-access", refreshToken: "test-refresh",
            tokenType: "bearer", expiresAt: Date().addingTimeInterval(3600),
            user: AuthUser(id: UUID(), email: "test@example.com")))
        let cache = TransactionHistoryCache()

        // Review entry fetches the history once.
        let review = FundsViewModel(context: FundsContext(
            client: client, householdId: householdId, role: .admin, userId: UUID()))
        review.historyCache = cache
        await review.refreshReview()
        XCTAssertEqual(review.allTransactions.count, 2)
        XCTAssertEqual(transport.historyRequests, 1)

        // A second Funds/Review instance inside the TTL reuses it.
        let funds = FundsViewModel(context: FundsContext(
            client: client, householdId: householdId, role: .admin, userId: UUID()))
        funds.historyCache = cache
        await funds.refreshReview()
        XCTAssertEqual(funds.allTransactions.count, 2)
        XCTAssertEqual(transport.historyRequests, 1,
                       "second screen inside the TTL must not refetch the history")

        // Transactions filter cards + Trash ride the warm cache.
        let transactions = TransactionsViewModel(
            client: client, householdId: householdId, isAdmin: true)
        transactions.historyCache = cache
        await transactions.loadCardsInHistory()
        XCTAssertEqual(transactions.cardsInHistory, ["1636"])
        await transactions.loadTrash()
        XCTAssertEqual(transactions.trashTransactions.map(\.merchant), ["OLD SHOP"])
        XCTAssertEqual(transport.historyRequests, 1)
        XCTAssertEqual(transport.trashRequests, 0,
                       "warm cache serves Trash with no dedicated query")

        // Export forces a fresh whole-history fetch.
        let exported = try await transactions.fetchExportRows(scope: .all)
        XCTAssertEqual(exported.count, 2)
        XCTAssertEqual(transport.historyRequests, 2,
                       "export must read the server, never a TTL copy")

        // After a mutation/sync invalidation, Trash falls back to
        // its dedicated query instead of serving stale rows.
        cache.invalidate()
        await transactions.loadTrash()
        XCTAssertEqual(transport.trashRequests, 1)
        XCTAssertEqual(transactions.trashTransactions.map(\.merchant), ["OLD SHOP"])
    }
}
