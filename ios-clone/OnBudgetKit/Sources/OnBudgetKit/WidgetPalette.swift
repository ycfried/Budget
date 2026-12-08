// OnBudgetKit — WidgetPalette.swift
//
// Widget-side colour palette (owner, Dec 8, 2026 — widget dark mode fix).
//
// The build 154 fix (`.preferredColorScheme` + dynamic DesignTokens) did
// not darken the widget: the app is on Dark, the widget is newly added,
// the phone was restarted, and the widget still renders light — background
// AND text. The dynamic `DesignTokens` colours are `UIColor { traits in
// ... }` providers, and they resolve against the trait collection. In a
// WidgetKit render that trait collection follows the DEVICE (light), and
// SwiftUI's `.preferredColorScheme` does not reliably override the
// `userInterfaceStyle` the provider sees — so every token resolved light
// even with `.preferredColorScheme(.dark)` applied. That is the whole
// bug: the scheme never reached the colours.
//
// This palette resolves each token EXPLICITLY from the stored appearance
// ("hb-appearance" in the App Group, mirrored there by the app): Dark
// forces the dark hex as a FIXED colour, Light forces the light hex, and
// System (or nothing stored yet) returns the dynamic DesignTokens colour,
// so the widget follows the device exactly like the app. The widget uses
// this palette instead of `DesignTokens` directly; the app is untouched
// (its trait collection already follows its own scheme, and it keeps
// working as before).
//
// The mapping is pure and pinned by `WidgetPaletteTests` (app tests):
// Dark must resolve dark even against a LIGHT trait collection — that is
// the owner's exact case (app Dark, device Light).

#if canImport(SwiftUI)
import SwiftUI

/// The widget's colours, resolved explicitly from the stored appearance.
public enum WidgetPalette {
    /// Map a stored appearance value to an explicit scheme. Pure — tested.
    /// "dark" forces Dark, "light" forces Light, anything else (System,
    /// unknown, nothing stored) returns nil so the widget follows the device.
    public static func scheme(for appearance: String?) -> ColorScheme? {
        switch appearance {
        case "dark": return .dark
        case "light": return .light
        default: return nil
        }
    }

    /// The live scheme, from the appearance the app mirrored into the
    /// App Group. Single source of truth — `WidgetView.effectiveColorScheme`
    /// reads this, so the preferred scheme and the palette can never disagree.
    public static var scheme: ColorScheme? {
        scheme(for: WidgetSnapshotStore.readAppearance())
    }

    /// Resolve a light/dark hex pair for an explicit appearance value.
    /// Pure — tested. Dark forces the dark hex as a FIXED colour, Light
    /// forces the light hex, and nil (System) returns the dynamic
    /// DesignTokens colour, which follows the device trait collection.
    public static func color(lightHex: String, darkHex: String, appearance: String?) -> Color {
        // if/else, not a switch: ColorScheme is a non-frozen enum, so a
        // switch over it without a default is a compile error (Swift 6).
        let scheme = scheme(for: appearance)
        if scheme == .dark {
            return Color(hex: darkHex)
        } else if scheme == .light {
            return Color(hex: lightHex)
        } else {
            return Color(lightHex: lightHex, darkHex: darkHex)
        }
    }

    /// Resolve a light/dark hex pair for the live stored appearance.
    public static func color(lightHex: String, darkHex: String) -> Color {
        color(lightHex: lightHex, darkHex: darkHex, appearance: WidgetSnapshotStore.readAppearance())
    }

    // MARK: - Tokens the widget uses (same hex pairs as DesignTokens)

    public static var background: Color { color(lightHex: DesignTokens.backgroundHex, darkHex: DesignTokens.backgroundDarkHex) }
    public static var ink: Color { color(lightHex: DesignTokens.inkHex, darkHex: DesignTokens.inkDarkHex) }
    public static var muted: Color { color(lightHex: DesignTokens.mutedHex, darkHex: DesignTokens.mutedDarkHex) }
    public static var primary: Color { color(lightHex: DesignTokens.primaryHex, darkHex: DesignTokens.primaryDarkHex) }
    public static var deep: Color { color(lightHex: DesignTokens.deepHex, darkHex: DesignTokens.deepDarkHex) }
    public static var pale: Color { color(lightHex: DesignTokens.paleHex, darkHex: DesignTokens.paleDarkHex) }
    public static var paleBlue: Color { color(lightHex: DesignTokens.paleBlueHex, darkHex: DesignTokens.paleBlueDarkHex) }
    public static var errorText: Color { color(lightHex: DesignTokens.errorTextHex, darkHex: DesignTokens.errorTextDarkHex) }
    public static var heroOverBudget: Color { color(lightHex: DesignTokens.heroOverBudgetHex, darkHex: DesignTokens.heroOverBudgetDarkHex) }
    /// Success green is fixed #22c55e in both modes (same as DesignTokens.success).
    public static var success: Color { DesignTokens.success }
    public static var skeleton: Color { color(lightHex: DesignTokens.skeletonHex, darkHex: DesignTokens.skeletonDarkHex) }
}
#endif
