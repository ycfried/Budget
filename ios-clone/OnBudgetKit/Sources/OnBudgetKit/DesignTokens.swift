#if canImport(SwiftUI)
import SwiftUI
#endif
import Foundation

/// Design tokens from the live web app (v66), carried over verbatim.
/// Single source of truth for brand colours — screens must use these,
/// never hard-coded hex values.
public enum DesignTokens {
    // MARK: - Brand blues

    public static let primaryHex = "#2f6bff"
    public static let deepHex = "#1d4ed8"
    public static let midHex = "#3b82f6"
    public static let lightHex = "#60a5fa"
    public static let paleHex = "#bfdbfe"

    // MARK: - STAGE wordmark (owner, Nov 18, 2026 — build 47:
    // STAG → STAGE). The S logo IS the S of STAGE, so the
    // wordmark text is only "T · A · G · E": the letters AND the
    // centered-dot separators in one uniform blue #0288dd (owner,
    // Nov 19, 2026), the same size/height as the logo beside them.
    // Never the S logo next to the full word "STAGE" (no second
    // S). StageWordmarkText (StageWordmark.swift) renders this.

    public static let brandGreenHex = "#20392f"
    public static let brandGoldHex = "#b08d57"

    /// The STAGE wordmark blue (owner, Nov 19, 2026): the whole
    /// lockup — S logo, letters AND dots — is one uniform blue
    /// #0288dd, so it reads as one word S · T · A · G · E. The
    /// old spec colours (dark green letters #20392f, gold dots
    /// #b08d57) are retired for the wordmark; brandGreen/brandGold
    /// stay only where they are still used elsewhere.
    public static let stageBlueHex = "#0288dd"

    // MARK: - Neutrals

    public static let backgroundHex = "#ffffff"
    public static let inkHex = "#0f172a"
    /// Muted secondary text (#6b7280) and the info-box background
    /// (#eef4ff) — tokens since audit X-P2-8 (Nov 12 2026); screens
    /// must use these, never the raw hex.
    public static let mutedHex = "#6b7280"
    /// Grey tertiary button fill (#e5e7eb), ink text — the second
    /// button in two-button rows (owner button rule, Nov 3–4,
    /// 2026). Build 41 (owner, Nov 16, 2026 — "The 3 card header
    /// bars should be the same color as the 3 buttons schem we
    /// have"): the Savings banner IS this grey now — the three
    /// visible fund headers use the three button colours (primary
    /// blue / pale / tertiary grey), so the dark #6b7280 banner is
    /// gone. NOTE: the failed-load banner is the same #e5e7eb — a
    /// loaded Savings card and a failed card share the header
    /// colour; they still tell apart by the amount (real ink
    /// numbers vs a static grey block) and the red "Could not
    /// load" line in the white body.
    public static let tertiaryHex = "#e5e7eb"
    /// Light grey banner for the Extra Fund (owner, Nov 16, 2026 —
    /// build 38: the medium grey #6b7280 banner was the wrong
    /// colour; the fund's banner is light grey #d1d5db, with dark
    /// ink text on it). RETIRED from banners in build 39 (owner,
    /// Nov 16, 2026 — "Coloring still doesn't look great"): the
    /// light grey read as washed-out and as an empty/dead card at
    /// $0.00 — Extra Fund is muted grey #6b7280 with white text
    /// again. The token stays (tokens are never deleted), but no
    /// fund card reads it any more.
    public static let bannerLightGreyHex = "#d1d5db"
    /// Loading-banner background (owner, Nov 16, 2026 — build 40):
    /// REVERTED to WHITE. The pale brand-blue tint #dbeafe (build
    /// 38) was "horrendous" — the original way, a WHITE background
    /// with the light grey skeleton shapes on it, was nicest. So
    /// while loading the banner is plain white and the shimmer
    /// skeleton blocks (#ececf1) are the only loading sign — no
    /// tinted background at all. The failed/error banner stays the
    /// muted grey #e5e7eb, so a failed load still reads as distinct
    /// from loading.
    public static let loadingBannerHex = "#ffffff"
    public static let infoBackgroundHex = "#eef4ff"

    // MARK: - Soft-red errors (owner rule, Nov 5 2026: light background,
    // dark red text — never a hard red fill)

    public static let errorBackgroundHex = "#fef2f2"
    public static let errorTextHex = "#dc2626"
    public static let errorBorderHex = "#fecaca"

    // MARK: - Hero over-budget red (owner rule, Nov 14 2026: the
    // Spending hero's negative figure + progress bar in the bright
    // error red #dc2626 were too stark — "too much colors". This
    // quieter, deeper muted red is the over-budget signal ONLY on
    // the hero figure and its progress bar. The bright errorText
    // above stays for error text, toasts, and failed loads.)

    public static let heroOverBudgetHex = "#991b1b"

    // MARK: - Success green (owner rule, Nov 11 2026: success toasts
    // are GREEN, not blue — native only; the web app keeps brand-blue
    // toasts. Info toasts were brand blue until build 77 (owner,
    // Nov 25, 2026): they are soft light blue now, same soft-tint
    // style as the green and red toasts. Owner, Nov 14, 2026: the
    // green was too dark — #16a34a → #22c55e, lighter and brighter,
    // white text still readable on banners. Charity keeps its own
    // deeper green below (charityHex) — the card outline does NOT
    // follow this token.)

    public static let successHex = "#22c55e"

    // Toast success colours (owner, Nov 15, 2026): the success toast
    // used to be a solid #22c55e bar with white text — the owner
    // said it was the wrong green and pointed at the Posted status
    // badge. Success toasts now use the badge treatment: light green
    // background #dcfce7 with dark green text #166534 (the same pair
    // TransactionIconView uses for the Posted pill). The money-in
    // green (successHex) does NOT move — only the toast does.
    public static let toastSuccessBackgroundHex = "#dcfce7"
    public static let toastSuccessTextHex = "#166534"

    // Toast info colours (owner, Nov 25, 2026 — build 77): the info
    // toast used to be a solid brand-blue bar (#2f6bff) with white
    // text, which did not match the soft-tint success/error toasts.
    // Info toasts now use the same soft-tint treatment: light blue
    // background #dbeafe with dark blue text #1d4ed8 (the Income
    // deep blue).
    public static let toastInfoBackgroundHex = "#dbeafe"
    public static let toastInfoTextHex = "#1d4ed8"

    // MARK: - Stat-card deep colours (owner direction, Nov 12 2026,
    // corrected ~2:02 PM the same day: the Home/Funds Charity +
    // Extra Fund cards are bigger and more colourful, but NOT a
    // wash — a coloured OUTLINE on a white card, like the Weekly
    // Budget hero. Charity keeps a green identity, Extra Fund an
    // amber one (Nov 12 ~9:55 PM: amber, not blue like the hero,
    // so the two cards tell apart). SUPERSEDED Nov 14, 2026
    // (~11:28 PM, "too much colors"): the deep amount/icon colours
    // below NO LONGER colour the card faces — amounts and icons
    // are ink, chevrons muted grey, and ONLY the coloured outline
    // keeps colour. The deep hexes stay as tokens (a smoke test
    // pins fundDeepHex), not as card-face colours. The widget used
    // charityDeep for its charity figure until Nov 15, 2026
    // (widget polish: charity is ink there now). The soft-wash tokens that the
    // first pass added (charityTint/fundTint, charityChip/fundChip)
    // are REMOVED: nothing else referenced them — they only
    // duplicated the success/info backgrounds (#f0fdf4 / #eef4ff)
    // — and no wash remains on these cards. Text stays dark ink.

    public static let skeletonHex = "#ececf1"
    public static let charityDeepHex = "#15803d"

    /// Charity card outline green (owner, Nov 14, 2026): the
    /// success green went lighter (#22c55e), but the Charity card
    /// outline stays the deeper #16a34a — it has its own token now
    /// so the success change cannot move it.
    public static let charityHex = "#16a34a"
    public static let fundHex = "#d97706"
    public static let fundDeepHex = "#b45309"

    /// Muted slate for the Actions sheet fund pair (build 62,
    /// owner Nov 22, 2026): "Cover with Savings" / "Add to
    /// Savings" share one slate family so they read as a pair,
    /// distinct from the kind colours.
    public static let actionSlateHex = "#475569"

    // MARK: - Lean (build 63, owner Nov 23, 2026)

    /// Pale soft-blue fill for secondary buttons (Between-style:
    /// a soft fill with a hairline border, never a bare outline
    /// and never a solid blue block). Pairs with softBorderHex.
    public static let softFillHex = "#e9effe"
    /// Hairline border for soft buttons (the pale blue #bfdbfe).
    public static let softBorderHex = "#bfdbfe"
    /// Light-grey track for the page-select segmented control
    /// (Lean: a white floater on this track, never a blue fill).
    public static let trackHex = "#eef0f3"
    /// Inactive segment text on the page select.
    public static let segmentInactiveHex = "#5b6a84"

    // Soft-green inline success box (owner decision, Nov 12, 2026:
    // inline success states are GREEN like the success toasts):
    // pale background, dark green text, soft border — the green
    // mirror of the soft-red error tokens above.
    public static let successBackgroundHex = "#f0fdf4"
    public static let successTextHex = "#15803d"
    public static let successBorderHex = "#bbf7d0"

    // MARK: - Dark theme (owner, Nov 29, 2026 — full dark theme)
    //
    // The light values above are UNCHANGED (kit tests pin the
    // *Hex strings, and light mode must look exactly as today).
    // These dark values pair with them: the Color vars below
    // resolve to the light hex in Light Mode and the dark hex in
    // Dark Mode. The palette follows the iOS system dark values:
    // page black, cards #1c1c1e, fields #2c2c2e, hairlines
    // #38383a, primary text white, secondary text #9ca3af.
    // Brand blues stay #2f6bff for FILLS (white text on them);
    // as TEXT they lighten in dark (primaryDarkHex/deepDarkHex)
    // so they keep contrast on dark surfaces. `primaryFill` is
    // the fixed fill for solid blue buttons.
    public static let backgroundDarkHex = "#000000"
    public static let surfaceHex = "#ffffff"
    public static let surfaceDarkHex = "#1c1c1e"
    public static let fieldBackgroundHex = "#ffffff"
    public static let fieldBackgroundDarkHex = "#2c2c2e"
    public static let borderHex = "#e5e7eb"
    public static let borderDarkHex = "#38383a"
    public static let inkDarkHex = "#ffffff"
    public static let mutedDarkHex = "#9ca3af"
    public static let tertiaryDarkHex = "#2c2c2e"
    public static let bannerLightGreyDarkHex = "#2c2c2e"
    public static let loadingBannerDarkHex = "#1c1c1e"
    public static let infoBackgroundDarkHex = "#16233d"
    // Dec 14, 2026: brightened from #2d1215 — the old pair was
    // hard to read on a dark sheet, which is why the error toast
    // stayed light in both modes until the owner called the white
    // pill off-theme. #451a1e bg / #fca5a5 text / #b91c1c border
    // reads clearly as an error on black and on #1c1c1e cards.
    public static let errorBackgroundDarkHex = "#451a1e"
    public static let errorTextDarkHex = "#fca5a5"
    public static let errorBorderDarkHex = "#b91c1c"
    public static let heroOverBudgetDarkHex = "#f87171"
    public static let successBackgroundDarkHex = "#0d2b18"
    public static let successTextDarkHex = "#4ade80"
    public static let successBorderDarkHex = "#14532d"
    public static let toastSuccessBackgroundDarkHex = "#0d2b18"
    public static let toastSuccessTextDarkHex = "#4ade80"
    public static let toastInfoBackgroundDarkHex = "#16233d"
    public static let toastInfoTextDarkHex = "#7db3ff"
    // The dark skeleton was #2c2c2e — on a pure-black sheet
    // background it read as blank (owner, Dec 1, 2026 — the
    // merchant editor opened "blank" in dark mode while
    // loading). #3a3a3c is still a neutral skeleton grey, but
    // unmistakably visible on black.
    public static let skeletonDarkHex = "#3a3a3c"
    public static let softFillDarkHex = "#1c2b4d"
    public static let softBorderDarkHex = "#2c3d5c"
    public static let trackDarkHex = "#3a3a3c"
    public static let segmentInactiveDarkHex = "#9ca3af"
    public static let actionSlateDarkHex = "#94a3b8"
    public static let primaryDarkHex = "#7aa5ff"
    public static let deepDarkHex = "#60a5fa"
    public static let paleDarkHex = "#1c2b4d"
    /// Inset sub-panels inside cards (Review cards, Funds
    /// section header + expanded detail): #f9fafb in Light Mode
    /// (a hair below the white card), #2c2c2e in Dark Mode (a
    /// hair above the #1c1c1e card).
    public static let insetHex = "#f9fafb"
    public static let insetDarkHex = "#2c2c2e"
    /// Grey chip / search-box fill (icon-picker unselected
    /// icons, the Expenses search box): #f3f4f6 in Light Mode,
    /// #2c2c2e in Dark Mode.
    public static let chipHex = "#f3f4f6"
    public static let chipDarkHex = "#2c2c2e"
    /// Pale-blue track (spending donut track, date-range
    /// in-range highlight): #dbeafe in Light Mode, #1c2b4d in
    /// Dark Mode (white day numbers still read on it).
    public static let paleBlueHex = "#dbeafe"
    public static let paleBlueDarkHex = "#1c2b4d"
    /// Dark-slate secondary titles (event-fund row names):
    /// #3c4654 in Light Mode, #cbd5e1 in Dark Mode.
    public static let slateHex = "#3c4654"
    public static let slateDarkHex = "#cbd5e1"

    // MARK: - Segmented bar metrics (owner, Dec 14, 2026)
    //
    // ONE height for every segmented selector bar in the app —
    // the Calculator's Expected Tzedaka % bar and its Set Aside
    // On/Off bar sat near each other at different thicknesses
    // (one sized to its content, the other forced taller by a
    // per-caller minimum) and the owner called it out: "These
    // two bars are near each other but different thicknesses it
    // doesn't look good, please match them." Every segmented
    // control (SquarishPicker, SegmentedPill) now reads these
    // tokens and takes NO per-caller height, so two bars can
    // never drift apart again — a redesign inherits the match
    // by using the same components. 52pt total = a 44pt segment
    // (the minimum comfortable tap target) inside a 4pt track
    // inset top and bottom; it also matches the 52pt editor
    // fields the bars sit above on the Funds page.
    public static let segmentedBarHeight: Double = 52
    /// Track inset around the segments (the selected thumb's
    /// inset from the track edge), all four sides.
    public static let segmentedBarInset: Double = 4
    /// Outer track corner radius.
    public static let segmentedBarTrackRadius: Double = 10
    /// Selected thumb corner radius (track radius − inset, so
    /// the thumb's curve nests inside the track's).
    public static let segmentedBarThumbRadius: Double = 8
    /// One segment's height: the bar minus the track inset.
    public static var segmentedBarCellHeight: Double {
        segmentedBarHeight - segmentedBarInset * 2
    }

    // MARK: - Text-field trailing icons (owner, Dec 14, 2026)
    //
    // The sign-in email clear × sat almost on the field's edge
    // (its 36pt overlay frame put the 18pt glyph ~9pt from the
    // edge) while the password eye below it sits comfortably
    // inside (44pt button inside 14pt field padding). One token
    // set for every trailing field icon — clear × and eye alike
    // — so they always line up: 14pt field padding, a 44pt hit
    // frame, an 18pt glyph. Clear-× callers reserve
    // fieldClearTextTrailingPadding of trailing text padding so
    // typed text never runs under the button.
    /// Full-width primary/secondary buttons match auth fields:
    /// 52pt, never slimmer than the fields above them
    /// (owner, Dec 30, 2026 — Choose Your Name Create Account).
    public static let primaryButtonHeight: Double = 52
    public static let fieldHorizontalPadding: Double = 14
    public static let fieldTrailingIconButtonSize: Double = 44
    public static let fieldTrailingIconGlyphSize: Double = 18
    /// Trailing text padding a clear-× field reserves: field
    /// padding + the button's hit frame.
    public static var fieldClearTextTrailingPadding: Double {
        fieldHorizontalPadding + fieldTrailingIconButtonSize
    }
    /// Glyph edge inset from the field edge, same for × and eye.
    public static var fieldTrailingIconGlyphInset: Double {
        fieldHorizontalPadding
            + (fieldTrailingIconButtonSize - fieldTrailingIconGlyphSize) / 2
    }

    // MARK: - SwiftUI colours

    #if canImport(SwiftUI)
    /// Primary blue as TEXT / accent: #2f6bff in Light Mode, a
    /// lighter #7aa5ff in Dark Mode so it keeps contrast on dark
    /// surfaces. Solid blue BUTTON fills must use `primaryFill`
    /// instead — white text on the lightened dark blue would fail
    /// contrast.
    public static var primary: Color { Color(lightHex: primaryHex, darkHex: primaryDarkHex) }
    /// The solid primary fill (blue buttons): fixed #2f6bff in
    /// both modes — white text on it passes contrast either way.
    public static var primaryFill: Color { Color(hex: primaryHex) }
    /// The solid Income deep-blue fill (the Spending fund-card
    /// banner): fixed #1d4ed8 in both modes — white text on the
    /// lightened dark-mode `deep` would fail contrast.
    public static var deepFill: Color { Color(hex: deepHex) }
    /// Income deep blue as TEXT / accent: #1d4ed8 in Light Mode,
    /// #60a5fa in Dark Mode.
    public static var deep: Color { Color(lightHex: deepHex, darkHex: deepDarkHex) }
    public static var mid: Color { Color(hex: midHex) }
    public static var light: Color { Color(hex: lightHex) }
    public static var pale: Color { Color(lightHex: paleHex, darkHex: paleDarkHex) }
    public static var brandGreen: Color { Color(hex: brandGreenHex) }
    public static var brandGold: Color { Color(hex: brandGoldHex) }
    public static var stageBlue: Color { Color(hex: stageBlueHex) }
    public static var background: Color { Color(lightHex: backgroundHex, darkHex: backgroundDarkHex) }
    /// Card / sheet / top-bar surface: white in Light Mode,
    /// #1c1c1e in Dark Mode — always a step above `background`.
    public static var surface: Color { Color(lightHex: surfaceHex, darkHex: surfaceDarkHex) }
    /// Text-field fill: white in Light Mode, #2c2c2e in Dark
    /// Mode — a step above `surface`, so fields read as fields
    /// on dark cards and sheets too.
    public static var fieldBackground: Color { Color(lightHex: fieldBackgroundHex, darkHex: fieldBackgroundDarkHex) }
    /// Fill for amount fields that sit among picker/toggle rows
    /// in a sheet (Filters + Export Min/Max, owner Dec 14,
    /// 2026): the SAME fill as those rows (`surface` — white in
    /// Light Mode, near-black #1c1c1e in Dark Mode), not
    /// `fieldBackground`. On the Filters sheet's translucent
    /// material the lighter #2c2c2e field fill blended into the
    /// sheet and the Min/Max boxes were hard to see beside the
    /// solid dark rows; matching the row fill makes every
    /// control in the sheet read as one family.
    public static var sheetRowFieldFill: Color { surface }
    /// Hairline borders / dividers: #e5e7eb in Light Mode,
    /// #38383a in Dark Mode.
    public static var border: Color { Color(lightHex: borderHex, darkHex: borderDarkHex) }
    public static var ink: Color { Color(lightHex: inkHex, darkHex: inkDarkHex) }
    public static var muted: Color { Color(lightHex: mutedHex, darkHex: mutedDarkHex) }
    public static var tertiary: Color { Color(lightHex: tertiaryHex, darkHex: tertiaryDarkHex) }
    public static var bannerLightGrey: Color { Color(lightHex: bannerLightGreyHex, darkHex: bannerLightGreyDarkHex) }
    public static var loadingBanner: Color { Color(lightHex: loadingBannerHex, darkHex: loadingBannerDarkHex) }
    public static var infoBackground: Color { Color(lightHex: infoBackgroundHex, darkHex: infoBackgroundDarkHex) }
    public static var errorBackground: Color { Color(lightHex: errorBackgroundHex, darkHex: errorBackgroundDarkHex) }
    public static var errorText: Color { Color(lightHex: errorTextHex, darkHex: errorTextDarkHex) }
    public static var errorBorder: Color { Color(lightHex: errorBorderHex, darkHex: errorBorderDarkHex) }
    public static var heroOverBudget: Color { Color(lightHex: heroOverBudgetHex, darkHex: heroOverBudgetDarkHex) }
    public static var success: Color { Color(hex: successHex) }
    public static var successBackground: Color { Color(lightHex: successBackgroundHex, darkHex: successBackgroundDarkHex) }
    public static var successText: Color { Color(lightHex: successTextHex, darkHex: successTextDarkHex) }
    public static var successBorder: Color { Color(lightHex: successBorderHex, darkHex: successBorderDarkHex) }
    public static var toastSuccessBackground: Color { Color(lightHex: toastSuccessBackgroundHex, darkHex: toastSuccessBackgroundDarkHex) }
    public static var toastSuccessText: Color { Color(lightHex: toastSuccessTextHex, darkHex: toastSuccessTextDarkHex) }
    public static var toastInfoBackground: Color { Color(lightHex: toastInfoBackgroundHex, darkHex: toastInfoBackgroundDarkHex) }
    public static var toastInfoText: Color { Color(lightHex: toastInfoTextHex, darkHex: toastInfoTextDarkHex) }
    public static var skeleton: Color { Color(lightHex: skeletonHex, darkHex: skeletonDarkHex) }
    public static var charity: Color { Color(hex: charityHex) }
    public static var charityDeep: Color { Color(hex: charityDeepHex) }
    public static var fund: Color { Color(hex: fundHex) }
    public static var fundDeep: Color { Color(hex: fundDeepHex) }
    public static var actionSlate: Color { Color(lightHex: actionSlateHex, darkHex: actionSlateDarkHex) }
    public static var softFill: Color { Color(lightHex: softFillHex, darkHex: softFillDarkHex) }
    public static var softBorder: Color { Color(lightHex: softBorderHex, darkHex: softBorderDarkHex) }
    public static var track: Color { Color(lightHex: trackHex, darkHex: trackDarkHex) }
    public static var segmentInactive: Color { Color(lightHex: segmentInactiveHex, darkHex: segmentInactiveDarkHex) }
    public static var inset: Color { Color(lightHex: insetHex, darkHex: insetDarkHex) }
    public static var chip: Color { Color(lightHex: chipHex, darkHex: chipDarkHex) }
    public static var paleBlue: Color { Color(lightHex: paleBlueHex, darkHex: paleBlueDarkHex) }
    public static var slate: Color { Color(lightHex: slateHex, darkHex: slateDarkHex) }
    #endif
}

#if canImport(SwiftUI)
public extension Color {
    /// Initialise a SwiftUI Color from a "#rrggbb" hex string.
    /// Falls back to `.clear` for malformed input — never crashes.
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        var value: UInt64 = 0
        guard cleaned.count == 6,
              Scanner(string: cleaned).scanHexInt64(&value) else {
            self = .clear
            return
        }
        let red = Double((value >> 16) & 0xFF) / 255.0
        let green = Double((value >> 8) & 0xFF) / 255.0
        let blue = Double(value & 0xFF) / 255.0
        self.init(red: red, green: green, blue: blue)
    }

    /// Adaptive colour: `light` in Light Mode, `dark` in Dark
    /// Mode (owner, Nov 29, 2026 — full dark theme). Built on a
    /// UIColor dynamic provider, so the colour follows the live
    /// trait collection — including a device that switches mode
    /// while the app is running. Where UIKit is unavailable
    /// (macOS kit tests) it resolves to the light colour.
    init(light: Color, dark: Color) {
#if canImport(UIKit)
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
#else
        self = light
#endif
    }

    /// Adaptive colour from two "#rrggbb" hex strings.
    init(lightHex: String, darkHex: String) {
        self.init(light: Color(hex: lightHex), dark: Color(hex: darkHex))
    }
}
#endif
