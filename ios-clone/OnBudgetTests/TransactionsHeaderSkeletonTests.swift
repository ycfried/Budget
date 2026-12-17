import XCTest
import SwiftUI
import UIKit
@testable import OnBudget

/// The Transactions count-line skeleton must mirror the loaded
/// line (owner, Dec 15, 2026 — "What's this?": one very long
/// bar under the title looked broken). Loaded: short centered
/// 13pt text, e.g. "216 transactions · Total +$2,481.56".
/// The old skeleton was 0.62 of the screen width, left-aligned
/// inside its container — far wider than the text it stood in
/// for, and against the left edge instead of centered.
final class TransactionsHeaderSkeletonTests: XCTestCase {

    func testBarMirrorsLoadedCountLineWidth() {
        // ~200pt at 13pt for the owner's loaded line — a fixed
        // width, never a screen fraction that grows on iPad.
        XCTAssertEqual(TransactionsCountLineSkeleton.barWidth, 200)
        XCTAssertLessThan(TransactionsCountLineSkeleton.barWidth, 260)
    }

    func testBarHeightMatchesTextSizeAndSlotMatchesLineHeight() {
        // Bar as tall as the 13pt glyphs; slot as tall as the
        // loaded line, so the swap does not move the search box.
        XCTAssertEqual(TransactionsCountLineSkeleton.barHeight, 13)
        XCTAssertEqual(TransactionsCountLineSkeleton.slotHeight, 16)
        XCTAssertLessThanOrEqual(
            TransactionsCountLineSkeleton.barHeight,
            TransactionsCountLineSkeleton.slotHeight)
    }
}

/// Notice-banner slot (owner, Dec 16, 2026 — Home and
/// Transactions banners arrived after the page loaded and
/// bumped the content below them down): while banner state is
/// unknown the slot reserves the last settled height as a
/// skeleton; settled, the real banner swaps into that height
/// or the slot is gone. These pin the decision matrix, the
/// cache's unknown-vs-known-none distinction, and the
/// skeleton's rendered height — the three things that must
/// hold for the content below to stay put.
final class BannerSlotTests: XCTestCase {

    private func content(
        settled: Bool, banner: Bool, cached: CGFloat?
    ) -> BannerSlot.Content {
        BannerSlot.content(
            isSettled: settled, hasBanner: banner,
            cachedHeight: cached,
            standardHeight: BannerSlot.transactionsStandardHeight)
    }

    /// Settled: the real state wins, whatever was cached — a
    /// banner shows, no banner leaves no slot (and no spacing).
    func testSettledShowsRealState() {
        XCTAssertEqual(content(settled: true, banner: true, cached: nil), .banner)
        XCTAssertEqual(content(settled: true, banner: true, cached: 0), .banner)
        XCTAssertEqual(content(settled: true, banner: true, cached: 59), .banner)
        XCTAssertEqual(content(settled: true, banner: false, cached: nil), .none)
        XCTAssertEqual(content(settled: true, banner: false, cached: 0), .none)
        XCTAssertEqual(content(settled: true, banner: false, cached: 59), .none)
    }

    /// Unsettled with a cached banner: reserve exactly its
    /// settled height — the swap then moves nothing. Partial
    /// arrivals (hasBanner already true mid-load) still wait
    /// for the settle, so banners never insert one by one.
    func testUnsettledReservesCachedHeightExactly() {
        XCTAssertEqual(
            content(settled: false, banner: false, cached: 59),
            .reserved(height: 59))
        XCTAssertEqual(
            content(settled: false, banner: true, cached: 59),
            .reserved(height: 59))
        XCTAssertEqual(
            content(settled: false, banner: false, cached: 172),
            .reserved(height: 172))
    }

    /// Unsettled and known to have no banner: reserve nothing,
    /// so the common no-banner page has no gap. A genuinely new
    /// banner animates in at settle instead of bumping.
    func testUnsettledKnownNoneReservesNothing() {
        XCTAssertEqual(content(settled: false, banner: false, cached: 0), .none)
        XCTAssertEqual(content(settled: false, banner: true, cached: 0), .none)
    }

    /// Unsettled and never recorded (first load / first load
    /// after this fix): reserve one standard banner, so an
    /// existing banner does not bump on that first load either.
    func testUnsettledUnknownReservesStandardHeight() {
        XCTAssertEqual(
            content(settled: false, banner: false, cached: nil),
            .reserved(height: BannerSlot.transactionsStandardHeight))
        XCTAssertEqual(BannerSlot.transactionsStandardHeight, 59)
        XCTAssertEqual(BannerSlot.homeStandardHeight, 78)
    }

    /// A corrupt persisted height never reserves a screenful:
    /// negative / non-finite read as unknown, huge clamps.
    func testSanitizedHeights() {
        XCTAssertNil(BannerSlot.sanitized(nil))
        XCTAssertNil(BannerSlot.sanitized(-12))
        XCTAssertNil(BannerSlot.sanitized(.nan))
        XCTAssertNil(BannerSlot.sanitized(.infinity))
        XCTAssertEqual(BannerSlot.sanitized(0), 0)
        XCTAssertEqual(BannerSlot.sanitized(59.5), 59.5)
        XCTAssertEqual(BannerSlot.sanitized(10_000), 480)
    }

    /// The cache distinguishes unknown (no key) from known
    /// no-banner (stored 0) — collapsing them would either gap
    /// every no-banner page or bump every banner page.
    func testCacheRoundTripsUnknownVsKnownNone() {
        let key = "hb-banner-slot-test-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        XCTAssertNil(BannerSlotCache.load(key: key))
        BannerSlotCache.save(key: key, height: 0)
        XCTAssertEqual(BannerSlotCache.load(key: key), 0)
        BannerSlotCache.save(key: key, height: 78)
        XCTAssertEqual(BannerSlotCache.load(key: key), 78)
    }

    /// The reserved skeleton renders at exactly the reserved
    /// height (hosted, laid out — not just a constant pin):
    /// taller or shorter would move the content below at the
    /// swap, which is the bug.
    @MainActor
    func testReservedSkeletonRendersAtExactHeight() {
        for height in [BannerSlot.transactionsStandardHeight,
                       BannerSlot.homeStandardHeight, 172] {
            let host = UIHostingController(
                rootView: BannerSlotSkeleton(height: height))
            let size = host.sizeThatFits(in: CGSize(width: 390, height: 844))
            XCTAssertEqual(size.height, height, accuracy: 0.5,
                           "skeleton reserved \(height)pt rendered \(size.height)pt")
        }
    }
}

/// Home launch jump (owner video, Dec 16, 2026): Past Weeks
/// and Recent Transactions shifted up 16pt ~1s after launch.
/// Cause: the event-fund slot rendered an EMPTY VStack while
/// loading with last-known count 0 — a real child of Home's
/// 16pt-spaced column claiming one spacing slot — then became
/// EmptyView on settle and the spacing collapsed. Pin: zero
/// funds, loading or settled, is no slot at all.
final class HomeEventFundSlotTests: XCTestCase {
    func testZeroFundsIsNoSlotLoadingOrSettled() {
        XCTAssertEqual(
            HomeEventFundSlot.content(visibleCount: 0, loaded: false, lastKnownCount: 0),
            .none)
        XCTAssertEqual(
            HomeEventFundSlot.content(visibleCount: 0, loaded: true, lastKnownCount: 0),
            .none)
        XCTAssertEqual(
            HomeEventFundSlot.content(visibleCount: 0, loaded: true, lastKnownCount: 2),
            .none)
    }
    func testSkeletonOnlyForLastKnownFundsWhileLoading() {
        XCTAssertEqual(
            HomeEventFundSlot.content(visibleCount: 0, loaded: false, lastKnownCount: 2),
            .skeleton(count: 2))
        XCTAssertEqual(
            HomeEventFundSlot.content(visibleCount: 1, loaded: false, lastKnownCount: 0),
            .cards)
    }
}
