import XCTest
@testable import OnBudget
import OnBudgetKit

/// Owner, Dec 15, 2026 — load only what is necessary (slice B):
/// Review loads PENDING first and the Decided history only when
/// the Decided tab opens; fund mutations reload only the load
/// groups they moved instead of the full refresh. These tests
/// count requests against a stubbed transport (no network):
/// every read answers `[]`, so counts are the empty-queue base
/// (paged loads answer one page, by-id row fetches skip).
@MainActor
final class LoadNecessaryReviewMutationsTests: XCTestCase {

    private func makeViewModel() -> (FundsViewModel, CountingTransport) {
        let transport = CountingTransport()
        let client = SupabaseClient(store: InMemorySessionStore(), transport: transport)
        client.restoreSession(AuthSession(
            accessToken: "test-access", refreshToken: "test-refresh",
            tokenType: "bearer", expiresAt: Date().addingTimeInterval(3600),
            user: AuthUser(id: UUID(), email: "test@example.com")
        ))
        let viewModel = FundsViewModel(context: FundsContext(
            client: client, householdId: UUID(), role: .admin, userId: UUID()))
        return (viewModel, transport)
    }

    // MARK: - Review pending-first

    /// Opening Review (and the badge count behind it) must not
    /// fetch decided history: no restorations, no resolved
    /// duplicates/P2P/conflicts/split refunds. The rules +
    /// aliases pair is fetched ONCE for the whole load (pairs
    /// and suggestions share it — it used to be fetched three
    /// times), and the merchant names derive from the shared
    /// history instead of a distinct-merchants scan. 12 requests
    /// with empty queues, down from 21.
    func testRefreshReviewLoadsPendingOnly() async {
        let (viewModel, transport) = makeViewModel()
        await viewModel.refreshReview(force: true)
        let paths = transport.paths
        XCTAssertEqual(paths.count, 12, "pending load paths: \(paths)")
        XCTAssertFalse(paths.contains { $0.contains("restoration_entries") })
        // The decided conflicts TABLE read must not run; the
        // pending detect RPC (…/rpc/detect_merchant_rule_conflicts)
        // must — its path contains the table name as a substring,
        // so match the table path exactly, not the substring.
        XCTAssertFalse(paths.contains { $0.hasSuffix("/merchant_rule_conflicts") })
        XCTAssertEqual(paths.filter { $0.hasSuffix("/rpc/detect_merchant_rule_conflicts") }.count, 1)
        XCTAssertEqual(paths.filter { $0.contains("duplicate_candidates") }.count, 1)
        XCTAssertEqual(paths.filter { $0.contains("p2p_review_items") }.count, 1)
        XCTAssertEqual(paths.filter { $0.contains("split_refund_review_items") }.count, 1)
        XCTAssertEqual(paths.filter { $0.contains("merchant_rules") }.count, 1)
        XCTAssertEqual(paths.filter { $0.contains("merchant_aliases") }.count, 1)
        // The one duplicate-candidates read is the pending one.
        XCTAssertTrue(transport.queries.contains { $0.contains("status=eq.pending") })
        XCTAssertFalse(transport.queries.contains { $0.contains("status=neq.pending") })
        XCTAssertFalse(viewModel.decidedReviewLoaded)
        XCTAssertEqual(viewModel.reviewCount, 0)
    }

    /// Banner slot (owner, Dec 16, 2026): the Transactions
    /// Needs Review banner settles from this flag, which lives
    /// in the shell view model and survives the per-entry view
    /// rebuild — false until the first successful Review load,
    /// true from then on, so re-entry shows the banner at once
    /// instead of inserting it above the revealed list.
    func testReviewHasLoadedOnceAfterFirstSuccessfulLoad() async {
        let (viewModel, _) = makeViewModel()
        XCTAssertFalse(viewModel.reviewHasLoadedOnce)
        await viewModel.refreshReview(force: true)
        XCTAssertTrue(viewModel.reviewHasLoadedOnce)
    }

    /// The Decided history loads on first open only; after
    /// that, plain calls are free and a forced review refresh
    /// keeps it fresh alongside pending.
    func testDecidedHistoryLoadsOnlyWhenOpened() async {
        let (viewModel, transport) = makeViewModel()
        await viewModel.refreshReview(force: true)
        transport.reset()

        await viewModel.loadDecidedReview()
        // Restorations, resolved duplicates, resolved P2P,
        // decided rule conflicts, decided split refunds, and
        // refund destination decisions (Dec 16, 2026: reloaded
        // here so a Home-decided destination shows in Decided).
        XCTAssertEqual(transport.paths.count, 6, "decided paths: \(transport.paths)")
        XCTAssertTrue(viewModel.decidedReviewLoaded)

        transport.reset()
        await viewModel.loadDecidedReview()
        XCTAssertEqual(transport.paths.count, 0, "second open must not refetch")

        transport.reset()
        await viewModel.refreshReview(force: true)
        XCTAssertEqual(transport.paths.count, 18, "pending 12 + decided 6: \(transport.paths)")
    }

    // MARK: - Mutation targeted refresh

    /// The threshold save updates its stored copy locally —
    /// the RPC is the only request, no reload behind it.
    func testThresholdSaveMakesNoReloadRequests() async {
        let (viewModel, transport) = makeViewModel()
        await viewModel.setLargePurchaseThreshold(cents: 15000)
        XCTAssertEqual(viewModel.largePurchaseThresholdCents, 15000)
        XCTAssertEqual(transport.paths.count, 1, "paths: \(transport.paths)")
        XCTAssertTrue(transport.paths[0].contains("set_large_purchase_threshold"))
    }

    /// Creating an event fund reloads only the fund list in
    /// the background — not the whole history and every card.
    func testCreateEventFundReloadsOnlyEventFunds() async {
        let (viewModel, transport) = makeViewModel()
        let created = await viewModel.createEventFund(
            name: "Chanuka", amountCents: 50000, durationType: "lifetime")
        XCTAssertNotNil(created)
        // The targeted reload runs in a background Task.
        for _ in 0..<100 where transport.paths.count < 2 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(transport.paths.count, 2, "paths: \(transport.paths)")
        XCTAssertTrue(transport.paths.contains { $0.contains("create_event_fund") })
        XCTAssertTrue(transport.paths.contains { $0.contains("event_funds") })
        XCTAssertFalse(transport.paths.contains { $0.contains("transactions") })
    }

    /// A targeted reload fetches exactly its scope.
    func testRefreshTargetedFetchesOnlyItsScope() async {
        let (viewModel, transport) = makeViewModel()
        await viewModel.refreshTargeted([.eventFunds])
        XCTAssertEqual(transport.paths.count, 1, "paths: \(transport.paths)")
        XCTAssertTrue(transport.paths[0].contains("event_funds"))
        await viewModel.refreshTargeted([])
        XCTAssertEqual(transport.paths.count, 1, "empty scope must not fetch")
    }

    // MARK: - Scope request counts

    /// The scope counts are the before/after evidence: the
    /// full Funds refresh is 32 base requests (plus history
    /// pages); every mutation scope and the recompute pass
    /// stay far below it, and cannot silently grow back.
    func testScopeBaseRequestCounts() {
        let fullFunds: FundsRefreshScope = [
            .transactions, .fund, .topups, .savings, .charity,
            .allowance, .debt, .merchantRules, .expenses,
            .eventFunds, .calculatorIncome,
        ]
        XCTAssertEqual(fullFunds.baseRequestCount, 32)
        XCTAssertEqual(FundsRefreshScope.afterWeekRecompute.baseRequestCount, 19)
        XCTAssertEqual(FundsRefreshScope.charity.baseRequestCount, 9)
        XCTAssertEqual(FundsRefreshScope.debt.baseRequestCount, 7)
        XCTAssertEqual(FundsRefreshScope.allowance.baseRequestCount, 5)
        XCTAssertEqual(([.fund, .topups] as FundsRefreshScope).baseRequestCount, 4)
        XCTAssertEqual(([.debtWeek] as FundsRefreshScope).baseRequestCount, 1)
        XCTAssertEqual(([] as FundsRefreshScope).baseRequestCount, 0)
    }
}

/// Records every request path + query; answers `[]` to reads
/// and a quoted UUID to the create-event-fund RPC.
private final class CountingTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _paths: [String] = []
    private var _queries: [String] = []

    var paths: [String] {
        lock.lock(); defer { lock.unlock() }
        return _paths
    }

    var queries: [String] {
        lock.lock(); defer { lock.unlock() }
        return _queries
    }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        _paths = []
        _queries = []
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        lock.lock()
        _paths.append(url.path)
        _queries.append(url.query ?? "")
        lock.unlock()
        let body: Data
        if url.path.contains("create_event_fund") {
            body = Data("\"\(UUID().uuidString)\"".utf8)
        } else {
            body = Data("[]".utf8)
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (body, response)
    }
}
