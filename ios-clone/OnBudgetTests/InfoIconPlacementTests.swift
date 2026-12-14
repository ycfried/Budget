import XCTest
import SwiftUI
@testable import OnBudget

/// Info icons before the words (owner, Dec 14, 2026 — Weekly
/// Allowance sheet screenshot): "Info icons should be before the
/// words, not after.. that way it looks uniform.." After the
/// label, each ⓘ landed wherever that label's length put it, so
/// the six sheet rows showed a ragged column of icons. Before
/// the words, the icons form one uniform column and every label
/// starts at the same x. These tests pin the shared seam
/// (InfoFirstLabel / InfoGlyphButton) that every label + ⓘ
/// pairing now renders through, so the order, the blue glyph's
/// 44pt tap target, and the one-line row height cannot drift
/// between screens. The rendered column itself is SwiftUI
/// layout — covered by the owner's device check, not here.
final class InfoIconPlacementTests: XCTestCase {

    /// The whole point of the change: icon first, words second.
    func testInfoIconRendersBeforeTheLabel() {
        XCTAssertEqual(InfoFirstLabel<Text>.elementOrder, [.infoIcon, .label])
    }

    /// The tap target stays at the HIG minimum even though the
    /// glyph lays out at natural size in an overlay.
    func testTapTargetStays44Points() {
        XCTAssertEqual(InfoGlyphButton.tapTargetSize, 44)
    }

    /// Defaults match the sheet/breakdown rows: 6pt between icon
    /// and words, 16pt glyph (the build-160 row treatment).
    func testDefaultsMatchTheSheetRows() {
        let pairing = InfoFirstLabel(action: {}, accessibilityLabel: "About Spent") {
            Text("Spent")
        }
        XCTAssertEqual(pairing.spacing, 6)
        XCTAssertEqual(pairing.glyphSize, 16)
        XCTAssertEqual(pairing.accessibilityLabel, "About Spent")
    }

    /// Callers keep their existing glyph sizes (14pt editor
    /// headers, 17pt calculator headers) — only the order and
    /// the tap-target mechanics changed, never the look.
    func testCallerGlyphSizesArePreserved() {
        let editor = InfoFirstLabel(glyphSize: 14, action: {}, accessibilityLabel: "About the weekly allowance") {
            Text("Weekly Allowance")
        }
        let header = InfoFirstLabel(glyphSize: 17, action: {}, accessibilityLabel: "About recurring expenses") {
            Text("Recurring Expenses")
        }
        XCTAssertEqual(editor.glyphSize, 14)
        XCTAssertEqual(header.glyphSize, 17)
    }

    /// The Funds breakdown row's ⓘ defaults: "About <label>"
    /// spoken label, 16pt glyph; a caller with a pre-existing
    /// spoken label keeps it exactly.
    func testBreakdownRowInfoDefaultsAndOverride() {
        let row = FundsBreakdownRow("Spent", value: "$386.50", onInfo: {})
        XCTAssertNil(row.onInfoAccessibilityLabel)
        XCTAssertEqual(row.onInfoGlyphSize, 16)

        let rate = FundsBreakdownRow(
            "Default Tzedaka Rate", value: "10%",
            onInfo: {}, onInfoAccessibilityLabel: "How it works", onInfoGlyphSize: 17
        )
        XCTAssertEqual(rate.onInfoAccessibilityLabel, "How it works")
        XCTAssertEqual(rate.onInfoGlyphSize, 17)
    }
}
