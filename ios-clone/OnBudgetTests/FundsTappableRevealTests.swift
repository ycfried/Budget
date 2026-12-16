import XCTest
import SwiftUI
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

    // MARK: - Build 166 layout ghost / first tap (owner, Dec 15, 2026)

    /// The on-appear event-funds reload must not storm over
    /// freshly revealed cards: fresh data is left alone, stale
    /// or never-loaded data reloads.
    func testFreshEventFundsSkipOnAppearReload() {
        XCTAssertTrue(FundsViewModel.eventFundsAreFresh(
            ready: true, lastLoadAt: now.addingTimeInterval(-30), now: now))
        XCTAssertFalse(FundsViewModel.eventFundsAreFresh(
            ready: true, lastLoadAt: now.addingTimeInterval(-61), now: now))
        XCTAssertFalse(FundsViewModel.eventFundsAreFresh(
            ready: false, lastLoadAt: now, now: now))
        XCTAssertFalse(FundsViewModel.eventFundsAreFresh(
            ready: true, lastLoadAt: nil, now: now))
    }

    /// A collapsed (or skeleton) fund card must not construct
    /// its expanded detail: constructing every card's detail
    /// on every render was the load-time render storm behind
    /// the dead first tap. The detail builds only on expand.
    func testCollapsedCardDoesNotBuildExpandedDetail() {
        var detailBuilds = 0
        _ = FundsExpandableCard(
            title: "Extra Spending",
            amountText: "$75.00",
            isExpanded: false,
            accessibilityLabel: "Extra Spending",
            onToggle: {}
        ) {
            detailBuilds += 1
            return Text("detail")
        }
        XCTAssertEqual(detailBuilds, 0)
    }
}
