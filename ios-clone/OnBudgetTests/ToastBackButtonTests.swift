import XCTest
import SwiftUI
@testable import OnBudget

/// Back buttons dead while a toast was up (owner, Dec 14, 2026):
/// "you can't press back buttons when a toast is up or while a
/// proceed is happening after pressing a button". The toast
/// banner's layout frame spans the full width at header height,
/// and the toast window used that whole strip as its hit area —
/// the transparent ends covered the back/X button underneath
/// and swallowed its taps for the toast's whole 4 seconds (the
/// same strip sat over sheet headers in the Funds/Settings
/// overlays). Only the visible pill may take touches now; these
/// tests pin that seam. The rendered pass-through itself is
/// UIKit hit-testing — covered by the owner's device check.
final class ToastBackButtonTests: XCTestCase {

    /// A pill centred at the top of a 390pt phone, header row
    /// underneath it: the back button at top-left is OUTSIDE
    /// the pill and must pass through.
    func testBackButtonCornerPassesThrough() {
        let pill = CGRect(x: 95, y: 59, width: 200, height: 44)
        XCTAssertFalse(ToastBanner.pillContains(CGPoint(x: 38, y: 81), pillFrame: pill))
        XCTAssertFalse(ToastBanner.pillContains(CGPoint(x: 352, y: 81), pillFrame: pill))
        XCTAssertFalse(ToastBanner.pillContains(CGPoint(x: 195, y: 140), pillFrame: pill))
    }

    /// The pill itself (and its X at the right end) still
    /// takes touches, so dismissal keeps working.
    func testPillItselfStillTakesTouches() {
        let pill = CGRect(x: 95, y: 59, width: 200, height: 44)
        XCTAssertTrue(ToastBanner.pillContains(CGPoint(x: 195, y: 81), pillFrame: pill))
        XCTAssertTrue(ToastBanner.pillContains(CGPoint(x: 273, y: 81), pillFrame: pill))
    }

    /// No pill laid out yet (new toast, or toast gone): the
    /// window takes nothing at all — a stale frame from the
    /// previous toast must never block the page.
    func testZeroPillFrameTakesNothing() {
        XCTAssertFalse(ToastBanner.pillContains(CGPoint(x: 38, y: 81), pillFrame: .zero))
        XCTAssertFalse(ToastBanner.pillContains(.zero, pillFrame: .zero))
    }

    /// Back/close controls carry no busy disabling: a save in
    /// progress disables only its own action button (duplicate
    /// submits stay guarded in the view models), never the way
    /// out. The header controls construct with no busy input.
    func testBackControlsHaveNoBusyGate() {
        let back = BackButton(action: {})
        XCTAssertEqual(back.hitSize, 60)
        let header = SheetHeader(title: "Weekly Allowance", onClose: {})
        XCTAssertEqual(header.title, "Weekly Allowance")
    }
}
