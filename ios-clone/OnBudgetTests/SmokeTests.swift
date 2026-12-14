import XCTest
import UIKit
import OnBudgetKit

/// Scaffold smoke tests — prove the skeleton compiles, links and runs
/// on a simulator. Screen builders add their own tests per screen.
final class SmokeTests: XCTestCase {
    func testTitleCaseKeepsMinorWordsLowercase() {
        XCTAssertEqual(TitleCase.apply(to: "spend from fund"), "Spend from Fund")
        XCTAssertEqual(TitleCase.apply(to: "mark as charity"), "Mark as Charity")
        XCTAssertEqual(TitleCase.apply(to: "or join a household"), "Or Join a Household")
    }

    func testTitleCaseSignInException() {
        XCTAssertEqual(TitleCase.apply(to: "sign in"), "Sign In")
    }

    func testTitleCaseFirstWordAlwaysCapitalised() {
        XCTAssertEqual(TitleCase.apply(to: "the week of oct 25, 2026"), "The Week of Oct 25, 2026")
        XCTAssertEqual(TitleCase.apply(to: ""), "")
    }

    func testDesignTokenHexValues() {
        XCTAssertEqual(DesignTokens.primaryHex, "#2f6bff")
        XCTAssertEqual(DesignTokens.deepHex, "#1d4ed8")
        XCTAssertEqual(DesignTokens.midHex, "#3b82f6")
        XCTAssertEqual(DesignTokens.lightHex, "#60a5fa")
        XCTAssertEqual(DesignTokens.paleHex, "#bfdbfe")
        XCTAssertEqual(DesignTokens.backgroundHex, "#ffffff")
        XCTAssertEqual(DesignTokens.inkHex, "#0f172a")
        XCTAssertEqual(DesignTokens.mutedHex, "#6b7280")
        XCTAssertEqual(DesignTokens.tertiaryHex, "#e5e7eb")
        XCTAssertEqual(DesignTokens.errorBackgroundHex, "#fef2f2")
        XCTAssertEqual(DesignTokens.errorTextHex, "#dc2626")
        XCTAssertEqual(DesignTokens.errorBorderHex, "#fecaca")
    }

    func testSupabaseConfigurationPresent() {
        XCTAssertEqual(Configuration.supabaseURL, "https://tnkhvdkmwmwiogiienee.supabase.co")
        XCTAssertFalse(Configuration.supabaseAnonKey.isEmpty)
        XCTAssertTrue(Configuration.supabaseAnonKey.hasPrefix("sb_publishable_"))
    }

    func testToastStyleColours() {
        // Build 77 (owner, Nov 25, 2026): info toasts are soft
        // light blue (#dbeafe bg / #1d4ed8 text), the same soft-tint
        // style as the green/red toasts — NOT the brand-blue
        // primary. The old primaryHex expectation is stale.
        XCTAssertEqual(ToastStyle.backgroundHex(for: .info), DesignTokens.toastInfoBackgroundHex)
        XCTAssertEqual(ToastStyle.textHex(for: .info), DesignTokens.toastInfoTextHex)
        // Success is GREEN on native (owner, Nov 11, 2026: "green like
        // all success messages") — the old brand-blue rule for success
        // toasts is superseded for native only; the web app keeps blue.
        // Build 30 (F): the green is the Posted badge treatment
        // (light #dcfce7 bg, dark #166534 text), not the solid
        // #22c55e that was decided Nov 14.
        XCTAssertEqual(ToastStyle.backgroundHex(for: .success), DesignTokens.toastSuccessBackgroundHex)
        XCTAssertEqual(ToastStyle.textHex(for: .success), DesignTokens.toastSuccessTextHex)
        XCTAssertEqual(ToastStyle.backgroundHex(for: .error), DesignTokens.errorBackgroundHex)
        XCTAssertEqual(ToastStyle.textHex(for: .error), DesignTokens.errorTextHex)
        XCTAssertEqual(ToastStyle.placement, "top")
        // Dec 14, 2026: every kind follows the theme — the error
        // toast no longer stays light in Dark Mode (white pill
        // over a dark sheet, owner report). Dark pairs pinned so
        // a future token edit cannot silently revert to the
        // unreadable #2d1215 maroon.
        XCTAssertEqual(DesignTokens.errorBackgroundDarkHex, "#451a1e")
        XCTAssertEqual(DesignTokens.errorTextDarkHex, "#fca5a5")
        XCTAssertEqual(DesignTokens.errorBorderDarkHex, "#b91c1c")
        XCTAssertEqual(DesignTokens.toastSuccessBackgroundDarkHex, "#0d2b18")
        XCTAssertEqual(DesignTokens.toastInfoBackgroundDarkHex, "#16233d")
    }

    func testStatCardIconSymbolsResolve() {
        // Owner, Nov 12 2026: the Charity card icon is a giving
        // hand (handshake), not a heart; Extra Fund keeps its
        // banknote. An unknown systemName renders as nothing with
        // no compile error, so the glyphs must resolve at runtime.
        // (StatCardTheme itself lives in the app target, which
        // this bundle cannot import — no host app — so this
        // asserts the symbol names resolve; the mapping is the
        // one-line change in SharedViews.swift.)
        // "handshake.fill" FAILED here (run 43356758932,
        // SmokeTests.swift:62) while "banknote.fill" on the next
        // line passed; the unfilled "handshake" then FAILED too
        // (run 43365940363, SmokeTests.swift:67). The handshake
        // glyph is not available as a system symbol here, so the
        // mapping uses "gift.fill" — a gift box reads as giving.
        // Do not re-try "handshake" in either form.
        XCTAssertNotNil(UIImage(systemName: "gift.fill"), "gift.fill must resolve")
        XCTAssertNotNil(UIImage(systemName: "banknote.fill"), "banknote.fill must resolve")
    }

    func testExtraFundAccentIsAmber() {
        // Owner, Nov 12 2026: Extra Fund is amber, not blue like
        // the Weekly Budget hero. Outline amber-600; the deep tint
        // amber-700 hex is retained as a token (pinned here) but
        // since Nov 14, 2026 ("too much colors") it no longer
        // colours the card face — only the outline keeps colour.
        XCTAssertEqual(DesignTokens.fundHex, "#d97706")
        XCTAssertEqual(DesignTokens.fundDeepHex, "#b45309")
    }

    func testHeroOverBudgetIsMutedRed() {
        // Owner, Nov 14 2026 ("too much colors"): the Spending
        // hero's over-budget figure + progress circle use a quieter,
        // deeper muted red — NOT the bright error red, which stays
        // for error text, toasts, and failed loads.
        XCTAssertEqual(DesignTokens.heroOverBudgetHex, "#991b1b")
        XCTAssertEqual(DesignTokens.errorTextHex, "#dc2626")
    }

    func testEveryFundIconOptionResolves() {
        // Build 41 — the icon picker must only offer symbols that
        // actually render (Nov 16 handshake lesson: not every SF
        // Symbol name resolves on the device SDK).
        for symbol in FundIconOptions.all {
            XCTAssertNotNil(
                UIImage(systemName: symbol),
                "Fund icon option does not resolve: \(symbol)"
            )
        }
    }
}
