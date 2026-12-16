import XCTest
@testable import OnBudget
import OnBudgetKit

/// First-switch lag (owner, Dec 16, 2026): the first switch to
/// Transactions lagged ~1s because the shell-owned view model
/// sat empty/idle until TransactionsView's boot ran on that
/// switch — skeleton, first-page fetch, first row render, icon
/// loads, Review and Trash all landed in the same second.
/// The shell now preloads the first page (and warms its icons)
/// during Home idle, defers Review/Trash behind it, and boot
/// defers Review/Trash behind a cold list load. These tests pin
/// the view-model and icon-target halves: preload loads the
/// first page exactly once, joins an in-flight load instead of
/// restarting it, never refetches a loaded page, never syncs,
/// and a background failure resets for a cold retry on entry
/// instead of greeting the user with an error box.
final class TransactionsPreloadTests: XCTestCase {

    /// Stub transport: counts first-page requests (transactions,
    /// limit=26 — pageSize 25 + the hasMore probe), whole-history
    /// requests (limit=1000), Trash queries (the excluded OR
    /// filter) and edge-function calls (sync); every other read
    /// answers `[]` so the detached extras settle best-effort.
    private final class CountingTransport: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var pageRequests = 0
        private(set) var historyRequests = 0
        private(set) var trashRequests = 0
        private(set) var functionRequests = 0
        var shouldFail = false
        let rowsJSON: String

        init(rowsJSON: String) { self.rowsJSON = rowsJSON }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let url = request.url!
            let query = url.query ?? ""
            let isTransactions = url.path.hasSuffix("/transactions")
            lock.lock()
            if url.path.contains("/functions/") {
                functionRequests += 1
            } else if isTransactions, query.contains("or=") {
                trashRequests += 1
            } else if isTransactions, query.contains("limit=1000") {
                historyRequests += 1
            } else if isTransactions, query.contains("limit=26") {
                pageRequests += 1
            }
            let fail = shouldFail
            lock.unlock()
            if fail {
                throw URLError(.notConnectedToInternet)
            }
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
          "date":"2026-12-15","merchant":"AMAZON","amount_cents":2500,
          "card_suffix":"1636","source":"plaid","state":"verified","kind":"charge",
          "fund_allocation_cents":0,"excluded":false,"exclude_reason":"","late":false,
          "external_id":null,"dedupe_hash":"p1","original_purchase_id":null,
          "event_fund_id":null,"pre_exclusion_state":null,
          "plaid_pending_transaction_id":null,"plaid_transaction_id":null,
          "p2p_method":null,"logo_url":null,"created_at":"2026-12-15T00:00:00Z"},
         {"id":"\(UUID().uuidString)","household_id":"\(householdId.uuidString)",
          "date":"2026-12-14","merchant":"TARGET","amount_cents":900,
          "card_suffix":"1636","source":"plaid","state":"verified","kind":"charge",
          "fund_allocation_cents":0,"excluded":false,"exclude_reason":"","late":false,
          "external_id":null,"dedupe_hash":"p2","original_purchase_id":null,
          "event_fund_id":null,"pre_exclusion_state":null,
          "plaid_pending_transaction_id":null,"plaid_transaction_id":null,
          "p2p_method":null,"logo_url":null,"created_at":"2026-12-14T00:00:00Z"}]
        """
    }

    @MainActor
    private func makeViewModel(
        transport: CountingTransport, householdId: UUID
    ) -> TransactionsViewModel {
        let client = SupabaseClient(store: InMemorySessionStore(), transport: transport)
        client.restoreSession(AuthSession(
            accessToken: "test-access", refreshToken: "test-refresh",
            tokenType: "bearer", expiresAt: Date().addingTimeInterval(3600),
            user: AuthUser(id: UUID(), email: "test@example.com")))
        let viewModel = TransactionsViewModel(
            client: client, householdId: householdId, isAdmin: true)
        viewModel.historyCache = TransactionHistoryCache()
        // The init restores persisted sort/month/card filters;
        // the preload contract under test is the plain first
        // page, so start from default filters.
        viewModel.filters = TransactionFilters()
        return viewModel
    }

    @MainActor
    func testPreloadLoadsFirstPageOnceWithoutSyncReviewOrTrash() async {
        let householdId = UUID()
        let transport = CountingTransport(rowsJSON: rowsJSON(householdId: householdId))
        let viewModel = makeViewModel(transport: transport, householdId: householdId)

        await viewModel.preloadFirstPageIfNeeded()

        XCTAssertEqual(viewModel.loadedPage.map(\.merchant), ["AMAZON", "TARGET"])
        if case .loaded = viewModel.loadState {} else {
            XCTFail("preload must leave the list loaded, got \(viewModel.loadState)")
        }
        XCTAssertEqual(transport.pageRequests, 1)
        // Preload is the essential page only: no auto-sync edge
        // calls, no whole-history Review/search fetch, no Trash
        // query — those are the deferred stage / on-open work.
        XCTAssertEqual(transport.functionRequests, 0)
        XCTAssertEqual(transport.historyRequests, 0)
        XCTAssertEqual(transport.trashRequests, 0)

        // A second preload (or a tab return) never refetches.
        await viewModel.preloadFirstPageIfNeeded()
        XCTAssertEqual(transport.pageRequests, 1,
                       "preload of a loaded page must not refetch")
    }

    @MainActor
    func testPreloadJoinsInFlightLoadInsteadOfRestartingIt() async {
        let householdId = UUID()
        let transport = CountingTransport(rowsJSON: rowsJSON(householdId: householdId))
        let viewModel = makeViewModel(transport: transport, householdId: householdId)

        // The user taps Transactions mid-preload (or the preload
        // lands mid-boot): whichever starts the load, the other
        // joins it — one page fetch, never a cancel-and-restart.
        let loadTask = Task { await viewModel.load() }
        await viewModel.preloadFirstPageIfNeeded()
        await loadTask.value

        XCTAssertEqual(transport.pageRequests, 1)
        XCTAssertEqual(viewModel.loadedPage.count, 2)
    }

    @MainActor
    func testFailedPreloadResetsForColdRetryOnEntry() async {
        let householdId = UUID()
        let transport = CountingTransport(rowsJSON: rowsJSON(householdId: householdId))
        transport.shouldFail = true
        let viewModel = makeViewModel(transport: transport, householdId: householdId)

        await viewModel.preloadFirstPageIfNeeded()
        if case .failed = viewModel.loadState {} else {
            XCTFail("a failed preload must land in .failed, got \(viewModel.loadState)")
        }

        // Nobody saw the background failure: reset to idle so
        // the first entry retries cold, then the retry loads.
        viewModel.resetFailedPreloadForRetry()
        if case .idle = viewModel.loadState {} else {
            XCTFail("reset must return to .idle, got \(viewModel.loadState)")
        }
        transport.shouldFail = false
        await viewModel.preloadFirstPageIfNeeded()
        XCTAssertEqual(viewModel.loadedPage.count, 2)
        XCTAssertEqual(transport.pageRequests, 2)
    }

    @MainActor
    func testResetFailedPreloadLeavesLoadedPageAlone() async {
        let householdId = UUID()
        let transport = CountingTransport(rowsJSON: rowsJSON(householdId: householdId))
        let viewModel = makeViewModel(transport: transport, householdId: householdId)

        await viewModel.preloadFirstPageIfNeeded()
        viewModel.resetFailedPreloadForRetry()

        XCTAssertEqual(viewModel.loadedPage.count, 2)
        if case .loaded = viewModel.loadState {} else {
            XCTFail("reset must not touch a loaded page, got \(viewModel.loadState)")
        }
        XCTAssertEqual(transport.pageRequests, 1)
    }

    // MARK: - Icon preload targets

    private func row(
        merchant: String,
        kind: TransactionKind = .charge,
        cardSuffix: String = "1636",
        p2pMethod: String? = nil,
        logoUrl: String? = nil
    ) -> Transaction {
        Transaction(
            id: UUID(), householdId: UUID(), date: "2026-12-15",
            merchant: merchant, amountCents: 1000, cardSuffix: cardSuffix,
            source: .plaid, state: .verified, kind: kind,
            fundAllocationCents: 0, excluded: false, excludeReason: "",
            late: false, externalId: nil, dedupeHash: UUID().uuidString,
            originalPurchaseId: nil, preExclusionState: nil,
            plaidPendingTransactionId: nil, plaidTransactionId: nil,
            createdAt: "2026-12-15T00:00:00Z",
            p2pMethod: p2pMethod, logoUrl: logoUrl)
    }

    func testIconPreloadTargetsDedupeAndSkipBundledAndMonograms() {
        // A removed-icon state leaked from another test would
        // change resolution; start from the un-removed state.
        for domain in ["amazon.com", "zellepay.com", "cash.app", "chase.com"] {
            TransactionIconLookup.clearRemovedIconDomain(domain)
        }
        let rows = [
            row(merchant: "AMAZON"),
            row(merchant: "AMAZON"),              // same favicon: deduped
            row(merchant: "SOMEONE", p2pMethod: "zelle"),    // bundled Z
            row(merchant: "SOMEONE ELSE", p2pMethod: "cash_app"), // bundled tile
            row(merchant: "ZZZ UNKNOWN SHOP"),    // monogram: nothing to warm
            row(merchant: "CARD PAYMENT", kind: .payment),   // bank logo
            row(merchant: "LOCAL DELI", logoUrl: "https://example.com/deli.png"),
        ]
        let targets = TransactionIconView.iconPreloadTargets(
            for: rows, institutionBySuffix: ["1636": "Chase"])

        XCTAssertEqual(targets.count, 3)
        XCTAssertEqual(targets[0].domain, "amazon.com")
        XCTAssertEqual(targets[0].url, TransactionIconLookup.faviconURL(forDomain: "amazon.com"))
        XCTAssertEqual(targets[1].domain, "chase.com")
        XCTAssertEqual(targets[1].url, TransactionIconLookup.faviconURL(forDomain: "chase.com"))
        XCTAssertEqual(targets[2].url.absoluteString, "https://example.com/deli.png")
        XCTAssertNil(targets[2].domain,
                     "an unmapped merchant's Plaid logo has no Storage key")
    }

    func testIconPreloadTargetsRespectNoInstitutionSuffix() {
        TransactionIconLookup.clearRemovedIconDomain("chase.com")
        // Suffix "0000" is no institution in the list's row
        // builder, so a bank row on it warms nothing even when
        // the map somehow carries a name for it.
        let rows = [row(merchant: "CARD PAYMENT", kind: .payment, cardSuffix: "0000")]
        let targets = TransactionIconView.iconPreloadTargets(
            for: rows, institutionBySuffix: ["0000": "Chase"])
        XCTAssertTrue(targets.isEmpty)
    }
}
