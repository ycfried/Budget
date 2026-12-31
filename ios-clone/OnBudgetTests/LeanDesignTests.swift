import XCTest
import SwiftUI
import UIKit
@testable import OnBudget
import OnBudgetKit

/// Lean design tokens + page select (build 63, owner Nov 23,
/// 2026). Pins the values so a later change to the Lean palette
/// or the page-select options is a deliberate edit, not drift.
/// Shipped in build 63 under the owner's TestFlight approval
/// (Nov 23, 2026 — "Push everything to TestFlight as long as it
/// can later be undone if we decide").
final class LeanDesignTests: XCTestCase {
    /// Resolve a SwiftUI Color to its "#rrggbb" hex (sRGB).
    private func hex(of color: Color) -> String? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return String(format: "#%02x%02x%02x", Int(round(r * 255)), Int(round(g * 255)), Int(round(b * 255)))
    }

    func testLeanSoftTokens() {
        // Between-style secondary: a pale soft-blue fill with a
        // hairline border — never a bare outline, never a solid
        // blue block.
        XCTAssertEqual(DesignTokens.softFillHex, "#e9effe")
        XCTAssertEqual(DesignTokens.softBorderHex, "#bfdbfe")
        XCTAssertEqual(hex(of: DesignTokens.softFill), "#e9effe")
        XCTAssertEqual(hex(of: DesignTokens.softBorder), "#bfdbfe")
        // The soft fill is lighter than the pale middle tier.
        XCTAssertNotEqual(DesignTokens.softFillHex, DesignTokens.paleHex)
    }

    func testLeanPageSelectTokens() {
        // White floater on a light-grey track — never a blue fill.
        XCTAssertEqual(DesignTokens.trackHex, "#eef0f3")
        XCTAssertEqual(DesignTokens.segmentInactiveHex, "#5b6a84")
        XCTAssertEqual(hex(of: DesignTokens.track), "#eef0f3")
        XCTAssertEqual(hex(of: DesignTokens.segmentInactive), "#5b6a84")
        // The track is not the tertiary grey and not white.
        XCTAssertNotEqual(DesignTokens.trackHex, DesignTokens.tertiaryHex)
        XCTAssertNotEqual(DesignTokens.trackHex, DesignTokens.backgroundHex)
    }

    func testPageSelectOptionsAreHomeTransactionsFunds() {
        // The page select's three options, in this order — the
        // mockup's segPro order. Do not substitute Activity for
        // Transactions or reorder.
        XCTAssertEqual(AppTab.allCases.map(\.rawValue), ["Home", "Transactions", "Funds"])
    }

    /// Owner, Dec 14, 2026: neighbouring segmented bars must
    /// match in thickness — the Calculator's Expected Tzedaka
    /// % bar and Set Aside On/Off bar rendered at different
    /// heights because one sized to content and the other took
    /// a per-caller minimum. One shared token set now drives
    /// SquarishPicker and SegmentedPill; pin it so a change is
    /// deliberate and both bars move together.
    func testSegmentedBarMetricsAreShared() {
        XCTAssertEqual(DesignTokens.segmentedBarHeight, 52)
        XCTAssertEqual(DesignTokens.segmentedBarInset, 4)
        XCTAssertEqual(DesignTokens.segmentedBarTrackRadius, 10)
        XCTAssertEqual(DesignTokens.segmentedBarThumbRadius, 8)
        // Segment = bar minus the track inset: a 44pt tap target.
        XCTAssertEqual(DesignTokens.segmentedBarCellHeight, 44)
        XCTAssertEqual(
            DesignTokens.segmentedBarCellHeight + DesignTokens.segmentedBarInset * 2,
            DesignTokens.segmentedBarHeight
        )
        // Thumb curve nests inside the track curve.
        XCTAssertLessThan(
            DesignTokens.segmentedBarThumbRadius,
            DesignTokens.segmentedBarTrackRadius
        )
    }

    /// Owner, Dec 14, 2026: the sign-in email clear × sat too
    /// close to the field's end while the password eye below it
    /// sat comfortably inside. One token set now drives both:
    /// 14pt field padding, 44pt hit frame, 18pt glyph, so the
    /// glyph inset matches and clear-× fields reserve exactly
    /// padding + button of trailing text space.
    func testFieldTrailingIconMetricsAreShared() {
        XCTAssertEqual(DesignTokens.fieldHorizontalPadding, 14)
        XCTAssertEqual(DesignTokens.fieldTrailingIconButtonSize, 44)
        XCTAssertEqual(DesignTokens.fieldTrailingIconGlyphSize, 18)
        XCTAssertEqual(DesignTokens.fieldClearTextTrailingPadding, 58)
        XCTAssertEqual(DesignTokens.fieldTrailingIconGlyphInset, 27)
        // Glyph sits well inside the edge, not on it (was ~9pt).
        XCTAssertGreaterThan(DesignTokens.fieldTrailingIconGlyphInset, 14)
    }

    /// Owner, Dec 14, 2026: the Filters Min/Max amount fields
    /// were hard to see — their lighter field fill blended into
    /// the sheet beside the solid dark picker rows. Amount
    /// fields among sheet rows now take the rows' own fill
    /// (surface: white light / near-black #1c1c1e dark), never
    /// the lighter fieldBackground step.
    func testSheetRowFieldFillMatchesRowSurface() {
        XCTAssertEqual(hex(of: DesignTokens.sheetRowFieldFill), hex(of: DesignTokens.surface))
        XCTAssertEqual(DesignTokens.surfaceDarkHex, "#1c1c1e")
        XCTAssertNotEqual(DesignTokens.surfaceDarkHex, DesignTokens.fieldBackgroundDarkHex)
    }

    /// Owner, Dec 30, 2026: password dots/revealed text were
    /// black in Dark Mode. Auth fields use adaptive .primary
    /// (system label) directly on each Text/SecureField; pin
    /// the resolved colours: white on dark field, near-black
    /// on white field.
    func testAuthFieldTextIsAdaptivePrimary() {
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        let light = UITraitCollection(userInterfaceStyle: .light)
        XCTAssertEqual(
            UIColor.label.resolvedColor(with: dark),
            UIColor.white.resolvedColor(with: dark))
        XCTAssertNotEqual(
            UIColor.label.resolvedColor(with: light),
            UIColor.white.resolvedColor(with: light))
        XCTAssertEqual(DesignTokens.inkDarkHex, "#ffffff")
        XCTAssertEqual(DesignTokens.fieldBackgroundDarkHex, "#2c2c2e")
        XCTAssertEqual(DesignTokens.fieldBackgroundHex, "#ffffff")
    }

    func testPrimaryButtonHeightMatchesAuthFields() {
        XCTAssertEqual(DesignTokens.primaryButtonHeight, 52)
    }

    func testLeanDeepPrimaryIsDeepBlue() {
        // The one filled primary in a Lean action group is the
        // deep blue, not the brighter primary blue.
        XCTAssertEqual(DesignTokens.deepHex, "#1d4ed8")
        XCTAssertNotEqual(DesignTokens.deepHex, DesignTokens.primaryHex)
    }
}
