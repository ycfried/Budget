import XCTest
import SwiftUI
@testable import OnBudget
import OnBudgetKit

/// Widget palette explicit colour resolution (owner, Dec 8, 2026 —
/// widget dark mode fix).
///
/// The build 154 fix (`.preferredColorScheme` + dynamic DesignTokens)
/// did not darken the widget: the app is on Dark, the widget is newly
/// added, the phone was restarted, and the widget still rendered light.
/// Root cause: the dynamic `DesignTokens` colours are `UIColor { traits
/// in ... }` providers, and they resolve against the trait collection.
/// In a WidgetKit render that trait collection follows the DEVICE
/// (light), and `.preferredColorScheme` does not reliably override the
/// `userInterfaceStyle` the provider sees — so every token resolved
/// light even with `.preferredColorScheme(.dark)` applied. The fix is
/// `WidgetPalette`, which resolves each token EXPLICITLY from the stored
/// appearance: Dark forces the dark hex as a FIXED colour, Light forces
/// the light hex, System (or nothing stored) returns the dynamic colour
/// so the widget follows the device.
///
/// These tests pin that mapping. The owner's exact case is
/// `testDarkAppearanceResolvesDarkEvenWithLightTraitCollection`: app
/// Dark, device Light — the palette must still return the dark hex.

final class WidgetPaletteTests: XCTestCase {
    private var lightTraits: UITraitCollection { UITraitCollection(userInterfaceStyle: .light) }
    private var darkTraits: UITraitCollection { UITraitCollection(userInterfaceStyle: .dark) }

    /// Resolve a SwiftUI Color to RGB against an explicit trait collection.
    /// Fixed colours ignore the traits; dynamic colours resolve through them.
    private func rgb(of color: Color, traits: UITraitCollection) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let resolved = UIColor(color).resolvedColor(with: traits)
        var r: CGFloat = -1, g: CGFloat = -1, b: CGFloat = -1, a: CGFloat = -1
        XCTAssertTrue(resolved.getRed(&r, green: &g, blue: &b, alpha: &a), "colour should resolve to RGBA")
        return (r, g, b)
    }

    /// "#rrggbb" to RGB doubles, so a test can state the expected hex plainly.
    private func rgb(ofHex hex: String) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        var value: UInt64 = 0
        XCTAssertTrue(Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&value))
        return (
            CGFloat((value >> 16) & 0xFF) / 255.0,
            CGFloat((value >> 8) & 0xFF) / 255.0,
            CGFloat(value & 0xFF) / 255.0
        )
    }

    private func assertRGB(_ actual: (r: CGFloat, g: CGFloat, b: CGFloat), equalsHex hex: String, file: StaticString = #filePath, line: UInt = #line) {
        let expected = rgb(ofHex: hex)
        XCTAssertEqual(actual.r, expected.r, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.g, expected.g, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(actual.b, expected.b, accuracy: 0.01, file: file, line: line)
    }

    // MARK: - Mechanism: dynamic DesignTokens follow the trait collection

    func testDynamicBackgroundFollowsTraitCollection() {
        // The build 154 mechanism, pinned: DesignTokens.background is a
        // dynamic provider. Against a light trait collection it resolves
        // white; against dark it resolves black. It follows the traits it
        // is resolved with — nothing else — which is why a widget rendered
        // with the device (light) traits stayed light.
        assertRGB(rgb(of: DesignTokens.background, traits: lightTraits), equalsHex: "#ffffff")
        assertRGB(rgb(of: DesignTokens.background, traits: darkTraits), equalsHex: "#000000")
    }

    // MARK: - Scheme mapping

    func testSchemeMapping() {
        XCTAssertEqual(WidgetPalette.scheme(for: "dark"), .dark)
        XCTAssertEqual(WidgetPalette.scheme(for: "light"), .light)
        XCTAssertNil(WidgetPalette.scheme(for: "system"))
        XCTAssertNil(WidgetPalette.scheme(for: nil))
        XCTAssertNil(WidgetPalette.scheme(for: "bogus"))
    }

    // MARK: - Explicit resolution

    func testDarkAppearanceResolvesDarkEvenWithLightTraitCollection() {
        // The owner's exact case: app Dark, device Light. The palette must
        // return the FIXED dark hex, so resolving it against a LIGHT trait
        // collection still gives the dark colour.
        let color = WidgetPalette.color(lightHex: "#ffffff", darkHex: "#000000", appearance: "dark")
        assertRGB(rgb(of: color, traits: lightTraits), equalsHex: "#000000")
    }

    func testLightAppearanceResolvesLightEvenWithDarkTraitCollection() {
        // Mirror case: app Light, device Dark — the fixed light hex must win.
        let color = WidgetPalette.color(lightHex: "#ffffff", darkHex: "#000000", appearance: "light")
        assertRGB(rgb(of: color, traits: darkTraits), equalsHex: "#ffffff")
    }

    func testSystemAppearanceFollowsDeviceTraitCollection() {
        // System (and nothing stored) keeps the dynamic colour: light device
        // gives the light hex, dark device gives the dark hex.
        let system = WidgetPalette.color(lightHex: "#ffffff", darkHex: "#000000", appearance: "system")
        assertRGB(rgb(of: system, traits: lightTraits), equalsHex: "#ffffff")
        assertRGB(rgb(of: system, traits: darkTraits), equalsHex: "#000000")
        let nothingStored = WidgetPalette.color(lightHex: "#ffffff", darkHex: "#000000", appearance: nil)
        assertRGB(rgb(of: nothingStored, traits: lightTraits), equalsHex: "#ffffff")
        assertRGB(rgb(of: nothingStored, traits: darkTraits), equalsHex: "#000000")
    }

    // MARK: - Real tokens: every dynamic token the widget uses

    func testWidgetTokensResolveDarkWhenAppearanceIsDark() {
        // Each dynamic token the widget uses, with its real DesignTokens hex
        // pair: appearance "dark" resolved against a LIGHT trait collection
        // must give the dark hex. (Success green is fixed #22c55e in both
        // modes, so it is covered by testFixedSuccessGreenIsUnchanged.)
        let tokens: [(String, String, String)] = [
            ("background", DesignTokens.backgroundHex, DesignTokens.backgroundDarkHex),
            ("ink", DesignTokens.inkHex, DesignTokens.inkDarkHex),
            ("muted", DesignTokens.mutedHex, DesignTokens.mutedDarkHex),
            ("primary", DesignTokens.primaryHex, DesignTokens.primaryDarkHex),
            ("deep", DesignTokens.deepHex, DesignTokens.deepDarkHex),
            ("pale", DesignTokens.paleHex, DesignTokens.paleDarkHex),
            ("paleBlue", DesignTokens.paleBlueHex, DesignTokens.paleBlueDarkHex),
            ("errorText", DesignTokens.errorTextHex, DesignTokens.errorTextDarkHex),
            ("heroOverBudget", DesignTokens.heroOverBudgetHex, DesignTokens.heroOverBudgetDarkHex),
            ("skeleton", DesignTokens.skeletonHex, DesignTokens.skeletonDarkHex),
        ]
        for (name, lightHex, darkHex) in tokens {
            let color = WidgetPalette.color(lightHex: lightHex, darkHex: darkHex, appearance: "dark")
            assertRGB(rgb(of: color, traits: lightTraits), equalsHex: darkHex)
            _ = name
        }
    }

    func testWidgetTokensResolveLightWhenAppearanceIsLight() {
        // Mirror: appearance "light" resolved against a DARK trait collection
        // must give the light hex for every dynamic token the widget uses.
        let tokens: [(String, String, String)] = [
            ("background", DesignTokens.backgroundHex, DesignTokens.backgroundDarkHex),
            ("ink", DesignTokens.inkHex, DesignTokens.inkDarkHex),
            ("muted", DesignTokens.mutedHex, DesignTokens.mutedDarkHex),
            ("primary", DesignTokens.primaryHex, DesignTokens.primaryDarkHex),
            ("deep", DesignTokens.deepHex, DesignTokens.deepDarkHex),
            ("pale", DesignTokens.paleHex, DesignTokens.paleDarkHex),
            ("paleBlue", DesignTokens.paleBlueHex, DesignTokens.paleBlueDarkHex),
            ("errorText", DesignTokens.errorTextHex, DesignTokens.errorTextDarkHex),
            ("heroOverBudget", DesignTokens.heroOverBudgetHex, DesignTokens.heroOverBudgetDarkHex),
            ("skeleton", DesignTokens.skeletonHex, DesignTokens.skeletonDarkHex),
        ]
        for (name, lightHex, darkHex) in tokens {
            let color = WidgetPalette.color(lightHex: lightHex, darkHex: darkHex, appearance: "light")
            assertRGB(rgb(of: color, traits: darkTraits), equalsHex: lightHex)
            _ = name
        }
    }

    func testFixedSuccessGreenIsUnchanged() {
        // Success green is fixed #22c55e in both modes — the palette must not
        // change it, whatever the appearance or the device traits.
        assertRGB(rgb(of: WidgetPalette.success, traits: lightTraits), equalsHex: "#22c55e")
        assertRGB(rgb(of: WidgetPalette.success, traits: darkTraits), equalsHex: "#22c55e")
    }
}
