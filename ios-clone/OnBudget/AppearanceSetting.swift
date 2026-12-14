// STAGE — Appearance setting (owner, Nov 29, 2026).
//
// The app shipped a full dark theme in build 120 and users need a
// way to pick it: Light / Dark / System. The choice persists in
// UserDefaults (key below) and applies immediately — the app root
// (OnBudgetApp) reads it for `.preferredColorScheme`. System means
// "follow the device" (nil scheme), which is also the behaviour
// when nothing is stored yet. The `-uitest-dark-mode` launch flag
// keeps precedence at the root (it forces Dark Mode for the UI
// test), so the test never depends on the stored value.

import SwiftUI
import UIKit

/// Light / Dark / System — the Appearance row in Settings.
public enum AppAppearance: String, CaseIterable {
    case system
    case light
    case dark

    /// Title Case label, as shown in the picker.
    public var label: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    /// UIKit form, for windows outside the SwiftUI root (the
    /// toast window): `.unspecified` follows the system.
    public var uiStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// The scheme the root applies: nil follows the system.
    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// The UserDefaults key the setting lives under. Read by the app
/// root and by the Settings Appearance section (both through
/// @AppStorage, so a change in one place applies everywhere at
/// once).
public enum AppearanceStore {
    public static let key = "hb-appearance"

    /// The stored choice, defaulting to System when nothing is
    /// stored (or the stored value is unknown).
    public static var current: AppAppearance {
        AppAppearance(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
    }
}
