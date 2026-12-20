import XCTest
import SwiftUI
import UIKit
@testable import OnBudget

/// The Merchants list skeleton must fill the visible page (owner,
/// Dec 9, 2026 — six rows left a large empty area below: the live
/// household has 40+ merchants, so the skeleton showed six rows
/// and a long blank stretch). The rule: the screen-fill floor
/// (ten on iPhone, sixteen on iPad — the same fix as the
/// Transactions list, build 47) or the previous entry count,
/// whichever is larger, so a reload mirrors the list it is about
/// to replace. Pure logic, no network, no UI.
final class MerchantListSkeletonTests: XCTestCase {

    func testFirstLoadIPhoneShowsTenRows() {
        // First load, no previous entries: the floor fills an
        // iPhone viewport.
        XCTAssertEqual(
            MerchantListView.skeletonRowCount(previousEntryCount: 0, isRegularWidth: false),
            10)
    }

    func testFirstLoadIPadShowsSixteenRows() {
        // First load on a regular-width device: sixteen fills
        // the taller viewport.
        XCTAssertEqual(
            MerchantListView.skeletonRowCount(previousEntryCount: 0, isRegularWidth: true),
            16)
    }

    func testReloadWithFortyMerchantsMirrorsCount() {
        // The owner's live case: 40+ merchants. On a reload the
        // previous entries are still in memory, so the skeleton
        // shows all 40 — never the old six.
        XCTAssertEqual(
            MerchantListView.skeletonRowCount(previousEntryCount: 40, isRegularWidth: false),
            40)
        XCTAssertEqual(
            MerchantListView.skeletonRowCount(previousEntryCount: 43, isRegularWidth: true),
            43)
    }

    func testReloadWithFewMerchantsNeverBelowFill() {
        // A small previous list must not shrink the skeleton
        // below the screen-fill floor.
        XCTAssertEqual(
            MerchantListView.skeletonRowCount(previousEntryCount: 3, isRegularWidth: false),
            10)
        XCTAssertEqual(
            MerchantListView.skeletonRowCount(previousEntryCount: 12, isRegularWidth: true),
            16)
    }

    func testReloadWithExactlyFillCount() {
        // At the floor exactly, the count is the floor.
        XCTAssertEqual(
            MerchantListView.skeletonRowCount(previousEntryCount: 10, isRegularWidth: false),
            10)
        XCTAssertEqual(
            MerchantListView.skeletonRowCount(previousEntryCount: 16, isRegularWidth: true),
            16)
    }
}


/// Merchants header (owner, Dec 20, 2026): filters beside the
/// title, above search, compact on iPhone and iPad. Hosted at
/// real content widths (sheet width minus the page padding):
/// iPad keeps title + chips on ONE row; narrow iPhone either
/// fits one row or stacks chips under the title — never
/// wider than the page, never squeezed.
@MainActor
final class MerchantListHeaderLayoutTests: XCTestCase {
    private func hostedHeaderSize(contentWidth: CGFloat) -> CGSize {
        let host = UIHostingController(
            rootView: MerchantListHeader(filter: .constant(.all)))
        return host.sizeThatFits(in: CGSize(width: contentWidth, height: 200))
    }

    func testIPadHeaderIsOneRow() {
        // iPad sheet 540pt - 32pt page padding.
        let size = hostedHeaderSize(contentWidth: 508)
        XCTAssertLessThanOrEqual(size.width, 508)
        XCTAssertLessThanOrEqual(size.height, 50,
            "iPad header height \(size.height)pt — title and filters should share one row")
    }

    func testIPhoneHeaderNeverOverflows() {
        // iPhone 390pt - 32pt page padding.
        let size = hostedHeaderSize(contentWidth: 358)
        XCTAssertLessThanOrEqual(size.width, 358,
            "iPhone header width \(size.width)pt overflows the page")
        // One row (~41pt) or title over chips (~79pt) — never
        // a squeezed/wrapped third shape.
        XCTAssertLessThanOrEqual(size.height, 85,
            "iPhone header height \(size.height)pt")
        XCTAssertGreaterThan(size.height, 30)
    }
}
