import XCTest
@testable import OnBudget
import OnBudgetKit

/// Home load resilience (owner, Dec 14, 2026): one slow load
/// painted three red boxes — allowance inside Spending, Tzedaka
/// failed by cascade from the transactions fetch, and Recent
/// Transactions — and the failed Tzedaka contents collapsed to
/// the top of its card. The fix: charity decoupled from
/// transactions, one automatic retry on transient failure,
/// last-known figures kept (in memory and across reopen), and
/// ONE slim banner instead of per-card red boxes. The failed
/// card bodies render the shared skeleton slots (still), so the
/// two cards stay symmetrical in every state — that part is
/// layout, pinned by the device check; the state rules are
/// pinned here.
@MainActor
final class HomeLoadResilienceTests: XCTestCase {

    // MARK: - Pure rules

    func testRetryableOnlyTransient() {
        XCTAssertTrue(HomeLoadResilience.isRetryable(.timedOut))
        XCTAssertTrue(HomeLoadResilience.isRetryable(.networkError("reset")))
        XCTAssertTrue(HomeLoadResilience.isRetryable(.serverError(status: 503, message: "down")))
        XCTAssertFalse(HomeLoadResilience.isRetryable(.networkOffline))
        XCTAssertFalse(HomeLoadResilience.isRetryable(.serverError(status: 400, message: "bad")))
        XCTAssertFalse(HomeLoadResilience.isRetryable(.adminOnly("admin only")))
        XCTAssertFalse(HomeLoadResilience.isRetryable(.decodingError("nope")))
        XCTAssertFalse(HomeLoadResilience.isRetryable(.sessionExpired))
    }

    /// Dec 31, 2026: a slow first attempt reveals its failure
    /// instead of paying a second full load behind skeletons.
    func testRetryOnlyAfterFastFailure() {
        XCTAssertTrue(HomeLoadResilience.shouldRetry(elapsedSeconds: 2))
        XCTAssertTrue(HomeLoadResilience.shouldRetry(elapsedSeconds: 11.9))
        XCTAssertFalse(HomeLoadResilience.shouldRetry(elapsedSeconds: 12))
        XCTAssertFalse(HomeLoadResilience.shouldRetry(elapsedSeconds: 28))
    }

    func testBannerMessageSinglePlainLine() {
        XCTAssertNil(HomeLoadResilience.bannerMessage(errors: [], showingLastKnown: false))
        // Timeout never blames the user's connection.
        XCTAssertEqual(
            HomeLoadResilience.bannerMessage(errors: [.timedOut, .timedOut], showingLastKnown: true),
            "Couldn't refresh — showing your last numbers.")
        XCTAssertEqual(
            HomeLoadResilience.bannerMessage(errors: [.timedOut], showingLastKnown: false),
            "Couldn't load Home right now.")
        XCTAssertEqual(
            HomeLoadResilience.bannerMessage(errors: [.networkOffline], showingLastKnown: true),
            "You're offline — showing your last numbers.")
        XCTAssertEqual(
            HomeLoadResilience.bannerMessage(errors: [.networkOffline], showingLastKnown: false),
            "You're offline.")
        // Mixed offline + timeout is not "you're offline".
        XCTAssertEqual(
            HomeLoadResilience.bannerMessage(errors: [.networkOffline, .timedOut], showingLastKnown: false),
            "Couldn't load Home right now.")
    }

    // MARK: - View model against a failing transport

    private func makeViewModel(
        transport: HomeFailingTransport,
        householdId: UUID = UUID()
    ) -> HomeViewModel {
        let client = SupabaseClient(store: InMemorySessionStore(), transport: transport)
        client.restoreSession(AuthSession(
            accessToken: "test-access", refreshToken: "test-refresh",
            tokenType: "bearer", expiresAt: Date().addingTimeInterval(3600),
            user: AuthUser(id: UUID(), email: "test@example.com")))
        return HomeViewModel(client: client, appState: AppViewModel(client: client), householdId: householdId)
    }

    private func sampleWeek() throws -> WeekResult {
        let json = """
        {"week_start":"2026-12-13","base_cents":40000,
         "base_available_cents":40000,"temp_cents":0,
         "fund_returns_cents":0,"override_cents":null,"carried_debt_cents":0,
         "debt_payment_cents":0,"charges_cents":4741,"available_cents":27759,
         "weekly_set_aside_cents":7500,"allowance_out_cents":0,
         "allowance_to_fund_cents":null,"set_aside_remaining_cents":null,
         "set_aside_credited_cents":null,"week_locked":false,
         "pending_refund_excluded_cents":0,"unlinked_excess_cents":0}
        """
        return try JSONDecoder().decode(WeekResult.self, from: Data(json.utf8))
    }

    /// Offline: no automatic retry (it cannot heal in a second),
    /// sections fail calmly, ONE banner.
    func testOfflineFailsOnceWithSingleBanner() async {
        let transport = HomeFailingTransport(error: .networkOffline)
        let viewModel = makeViewModel(transport: transport)
        await viewModel.refresh()
        XCTAssertEqual(viewModel.loadIssue, "You're offline.")
        XCTAssertTrue(viewModel.week.isFailed)
        XCTAssertTrue(viewModel.charity.isFailed)
        XCTAssertTrue(viewModel.recent.isFailed)
        let firstCount = transport.requestCount
        XCTAssertGreaterThan(firstCount, 0)
        // Dismiss works; the banner is the only error surface.
        viewModel.dismissLoadIssue()
        XCTAssertNil(viewModel.loadIssue)
    }

    /// Timeout: exactly one automatic retry — the second attempt
    /// doubles the request count — then the banner.
    func testTimeoutRetriesOnceThenBanner() async {
        let transport = HomeFailingTransport(error: .timedOut)
        let viewModel = makeViewModel(transport: transport)
        await viewModel.refresh()
        XCTAssertEqual(viewModel.loadIssue, "Couldn't load Home right now.")
        // Two attempts: count is even and at least 2x a single
        // core fetch. (Best-effort tail fetches ride along both
        // attempts, so the total doubles exactly.)
        XCTAssertEqual(transport.requestCount % 2, 0)
        XCTAssertGreaterThanOrEqual(transport.requestCount, 10)
    }

    /// Last-known figures survive a failed refresh: the week
    /// stays loaded, and the banner says the numbers are the
    /// last ones — never a blanked card.
    func testFailedRefreshKeepsLastKnownFigures() async throws {
        let transport = HomeFailingTransport(error: .networkOffline)
        let viewModel = makeViewModel(transport: transport)
        viewModel.week = .loaded(try sampleWeek())
        viewModel.charity = .loaded(CharitySummary(
            committedCents: 78000, givenCents: 10000, pendingGiftCents: 0, defaultRateBp: 1000))
        viewModel.recent = .loaded([])
        await viewModel.refresh()
        XCTAssertTrue(viewModel.week.isLoaded)
        XCTAssertTrue(viewModel.charity.isLoaded)
        XCTAssertTrue(viewModel.recent.isLoaded)
        XCTAssertEqual(viewModel.loadIssue, "You're offline — showing your last numbers.")
    }

    /// Stale-while-revalidate across reopen: a view model that
    /// loaded figures persists them; a fresh view model for the
    /// same household shows them immediately, before any load.
    func testCacheShowsOnReopen() async throws {
        let householdId = UUID()
        let transport = HomeFailingTransport(error: .networkOffline)
        let first = makeViewModel(transport: transport, householdId: householdId)
        first.week = .loaded(try sampleWeek())
        first.charity = .loaded(CharitySummary(
            committedCents: 78000, givenCents: 10000, pendingGiftCents: 0, defaultRateBp: 1000))
        await first.refresh() // fails, but writes the cache
        let reopened = makeViewModel(transport: transport, householdId: householdId)
        XCTAssertTrue(reopened.week.isLoaded)
        XCTAssertTrue(reopened.charity.isLoaded)
        if case .loaded(let week) = reopened.week {
            XCTAssertEqual(week.availableCents, 27759)
        } else {
            XCTFail("cached week missing")
        }
    }
    /// Foreground freshness (Dec 14, 2026): refreshIfStale is
    /// a no-op right after a completed load (a quick
    /// app-switch bounce costs no requests) and refreshes
    /// once the figures are older than the limit.
    func testRefreshIfStaleSkipsFreshAndRefreshesOld() async {
        let transport = HomeFailingTransport(error: .networkOffline)
        let viewModel = makeViewModel(transport: transport)
        await viewModel.refresh()
        let afterLoad = transport.requestCount
        XCTAssertGreaterThan(afterLoad, 0)
        await viewModel.refreshIfStale()
        XCTAssertEqual(transport.requestCount, afterLoad)
        await viewModel.refreshIfStale(maxAge: 0)
        XCTAssertGreaterThan(transport.requestCount, afterLoad)
    }
}

/// Speed (Dec 15, 2026) — Home render storm: banner
/// derivations memoize, UserDefaults-backed banner state
/// parses once and writes through, and section states
/// compare equal so a no-change refresh assigns nothing.
extension HomeLoadResilienceTests {

    func testSectionStateEquality() throws {
        let week = try sampleWeek()
        XCTAssertEqual(HomeSectionState.loaded(week), HomeSectionState.loaded(week))
        XCTAssertNotEqual(HomeSectionState<WeekResult>.loading, .loaded(week))
        XCTAssertEqual(
            HomeSectionState<WeekResult>.failed(.networkOffline),
            .failed(.networkOffline))
    }

    func testMoneyMoveGroupsMemoTracksNotices() {
        let viewModel = makeViewModel(transport: HomeFailingTransport(error: .networkOffline))
        XCTAssertTrue(viewModel.moneyMoveGroups.isEmpty)
        viewModel.moneyMoveNotices = [
            MoneyMoveNotice(
                id: UUID(), householdId: UUID(),
                eventKey: "surplus:2026-12-06:3000:extra_spending", kind: .surplus,
                weekStart: "2026-12-06", amountCents: 3000,
                fromName: "Weekly leftover", toName: "Extra Spending"),
        ]
        XCTAssertEqual(viewModel.moneyMoveGroups.count, 1)
        // Memoized read is the same answer.
        XCTAssertEqual(viewModel.moneyMoveGroups, viewModel.moneyMoveGroups)
        viewModel.moneyMoveNotices = []
        XCTAssertTrue(viewModel.moneyMoveGroups.isEmpty)
    }

    /// The refund snooze writes through to UserDefaults (a
    /// fresh view model for the household reads it back) and
    /// the in-memory copy serves repeat reads.
    func testRefundSnoozePersistsThroughCache() {
        let householdId = UUID()
        let transport = HomeFailingTransport(error: .networkOffline)
        let refundId = UUID()
        let until = Date().addingTimeInterval(7 * 24 * 3600)
        let first = makeViewModel(transport: transport, householdId: householdId)
        first.refundSnoozedUntil = [refundId: until]
        XCTAssertEqual(
            first.refundSnoozedUntil[refundId]?.timeIntervalSince1970 ?? 0,
            until.timeIntervalSince1970, accuracy: 1)
        let reopened = makeViewModel(transport: transport, householdId: householdId)
        XCTAssertEqual(
            reopened.refundSnoozedUntil[refundId]?.timeIntervalSince1970 ?? 0,
            until.timeIntervalSince1970, accuracy: 1)
    }
}

/// Banner slot (owner, Dec 16, 2026 — Home banners arrived
/// after the page loaded and bumped the hero down): the slot
/// reserves its last settled height until the refresh tail
/// lands, then swaps in one step. Pinned here: the settle
/// flag's lifecycle and the height cache's write rules.
extension HomeLoadResilienceTests {

    /// Unsettled at birth (the slot reserves), settled once a
    /// refresh's tail has landed — even a failed refresh, whose
    /// best-effort tail still runs, so the reserve never sticks
    /// on screen as a permanent skeleton.
    func testBannerStateSettlesAfterRefresh() async {
        let viewModel = makeViewModel(
            transport: HomeFailingTransport(error: .networkOffline))
        XCTAssertFalse(viewModel.bannerStateSettled)
        await viewModel.refresh()
        XCTAssertTrue(viewModel.bannerStateSettled)
    }

    /// The reserved skeleton's height must never overwrite the
    /// cached decision: recording is ignored before the settle,
    /// then persists for the next cold load — including 0,
    /// known no-banner, which a fresh view model reads back as
    /// 0, not unknown.
    func testBannerSlotHeightRecordsOnlyAfterSettleAndPersists() async {
        let householdId = UUID()
        let transport = HomeFailingTransport(error: .networkOffline)
        let first = makeViewModel(transport: transport, householdId: householdId)
        XCTAssertNil(first.cachedBannerSlotHeight)
        first.recordBannerSlotHeight(78)
        XCTAssertNil(first.cachedBannerSlotHeight,
                     "pre-settle recording would cache the skeleton, not the banner")
        await first.refresh()
        XCTAssertTrue(first.bannerStateSettled)
        first.recordBannerSlotHeight(94)
        XCTAssertEqual(first.cachedBannerSlotHeight, 94)

        let reopened = makeViewModel(transport: transport, householdId: householdId)
        XCTAssertEqual(reopened.cachedBannerSlotHeight, 94)
        XCTAssertFalse(reopened.bannerStateSettled,
                       "a cold load reserves again until its own tail lands")

        await reopened.refresh()
        reopened.recordBannerSlotHeight(0)
        let settledNone = makeViewModel(transport: transport, householdId: householdId)
        XCTAssertEqual(settledNone.cachedBannerSlotHeight, 0,
                       "known no-banner must read back as 0, never unknown")
    }
}

/// Failing transport: every request throws the configured error.
/// Counts requests so the retry tests can see the second attempt.
private final class HomeFailingTransport: HTTPTransport, @unchecked Sendable {
    let error: OnBudgetError
    private let lock = NSLock()
    private var _requestCount = 0

    init(error: OnBudgetError) { self.error = error }

    var requestCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _requestCount
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock(); _requestCount += 1; lock.unlock()
        throw error
    }
}
