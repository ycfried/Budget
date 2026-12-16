import XCTest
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
