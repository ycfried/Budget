import XCTest
@testable import OnBudget

/// Owner, Dec 15, 2026: fund cards were visible but not
/// tappable for seconds. Reveal must wait until cards are
/// interactive; a stale re-entry skeletons instead of showing
/// dead cards, a fresh cache shows real cards at once.
final class FundsTappableRevealTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testFreshCacheShowsRealCards() {
        XCTAssertFalse(FundsViewModel.reentryShowsSkeleton(
            cardsReady: true, lastRefreshAt: now.addingTimeInterval(-30), now: now))
    }

    func testStaleCacheSkeletonsUntilReload() {
        XCTAssertTrue(FundsViewModel.reentryShowsSkeleton(
            cardsReady: true, lastRefreshAt: now.addingTimeInterval(-61), now: now))
    }

    func testFirstLoadSkeletons() {
        XCTAssertTrue(FundsViewModel.reentryShowsSkeleton(
            cardsReady: false, lastRefreshAt: nil, now: now))
    }
}
