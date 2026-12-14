import XCTest
@testable import OnBudget

/// The Review page skeleton must fill the visible page with
/// full-size cards (owner, Dec 14, 2026 — "small and thin
/// skeletons, need to be full screen length and thick enough..
/// shouldn't look tiny": four short cards with fixed-width bars
/// ended mid-screen on iPad with a large empty gap below).
/// The count rule: enough cards to fill the visible page (the
/// last card fits whole, never half-cut at the fold), or the
/// previous pending count capped at the seven Pending
/// sections, whichever is larger. Pure logic, no network, no UI.
final class ReviewSkeletonTests: XCTestCase {

    func testIPhoneFillsWithTwoCards() {
        // iPhone viewport (~852pt): first card 300 + one 214
        // card + spacing fits under the ~300pt of page chrome;
        // a third card would be half-cut at the fold.
        XCTAssertEqual(
            ReviewPageSkeleton.cardCount(screenHeight: 852, previousItemCount: 0),
            2)
    }

    func testIPadFillsWithFourCards() {
        // iPad viewport (~1366pt): the owner's screenshot case
        // — four cards now fill the page at full card height
        // instead of ending mid-screen.
        XCTAssertEqual(
            ReviewPageSkeleton.cardCount(screenHeight: 1366, previousItemCount: 0),
            4)
    }

    func testSmallPhoneStillShowsFirstCardWhole() {
        // Small iPhone (~667pt): only the tall first card fits
        // whole below the chrome — never zero, never half-cut.
        XCTAssertEqual(
            ReviewPageSkeleton.cardCount(screenHeight: 667, previousItemCount: 0),
            1)
    }

    func testPreviousPendingCountNeverShrinksSkeleton() {
        // Reload with items still in memory: the skeleton
        // mirrors the list it is about to replace.
        XCTAssertEqual(
            ReviewPageSkeleton.cardCount(screenHeight: 852, previousItemCount: 5),
            5)
    }

    func testPreviousCountCappedAtPendingSections() {
        // The loaded Pending tab has seven sections at most,
        // however many items wait inside them.
        XCTAssertEqual(
            ReviewPageSkeleton.cardCount(screenHeight: 852, previousItemCount: 40),
            7)
    }

    func testFillFloorBeatsSmallPreviousCount() {
        // A small previous list must not shrink the skeleton
        // below the screen-fill floor.
        XCTAssertEqual(
            ReviewPageSkeleton.cardCount(screenHeight: 1366, previousItemCount: 2),
            4)
    }
}
