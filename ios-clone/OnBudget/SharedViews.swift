// STAGE — SharedViews.swift
//
// Shared SwiftUI building blocks for the Auth + Home screens.
// Colours come from OnBudgetKit DesignTokens only — never hard-coded
// hex in a screen. Button rules (owner, Nov 3–4): two-button rows are
// primary blue first + grey tertiary second; pale #bfdbfe is the
// middle tier of a three-button row — and, since build 52 (owner,
// Nov 20, 2026), the full-width treatment for exactly two buttons
// that sit below a solid blue one (Top Up Budget under Calculate;
// Activity & Transactions under Add to Tzedaka); no two adjacent
// buttons share a colour/treatment. Back buttons are light blue
// #3b82f6, bold 700, 15px. Errors are soft red (bg #fef2f2, text
// #dc2626, border #fecaca). Toasts are a top popup (owner Nov 20,
// 2026), auto-dismiss 4s. Clone basis: live web v66.

import SwiftUI
#if canImport(UIKit)
import UIKit
import ObjectiveC
#endif
import OnBudgetKit


// MARK: - Search field

/// Shared search field (owner, Dec 16, 2026 — Review link
/// search was an ugly black roundedBorder rectangle):
/// magnifier, rounded surface fill, clear X, placeholder —
/// the Transactions search look everywhere.
public struct SharedSearchField: View {
    let placeholder: String
    @Binding var text: String
    public init(_ placeholder: String, text: Binding<String>) {
        self.placeholder = placeholder
        self._text = text
    }
    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(DesignTokens.muted)
            TextField(placeholder, text: $text)
                .font(.system(size: 17))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Color(hex: "#9ca3af"))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(Color(.systemGray6))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Buttons

/// Primary: #2f6bff fill, white text. Build 64 (P-3): full-width
/// buttons are 10pt radius.
public struct PrimaryButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.vertical, 13)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: DesignTokens.primaryButtonHeight)
            .background(DesignTokens.primaryFill)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// Grey tertiary: #e5e7eb fill, ink text. Second button in
/// two-button rows.
public struct TertiaryButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(DesignTokens.ink)
            .padding(.vertical, 13)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: DesignTokens.primaryButtonHeight)
            .background(DesignTokens.tertiary)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// Pale middle tier: #bfdbfe fill, ink text. As the middle tier
/// of a three-button row — never beside another pale button — and,
/// since build 52 (owner, Nov 20, 2026), as the full-width
/// treatment for exactly two buttons that sit below a solid blue
/// one (Top Up Allowance under Calculate; Activity & Transactions
/// under Add to Tzedaka). See `FundsPaleButton` (FundsShared) for
/// the Funds full-width version.
public struct PaleButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(DesignTokens.ink)
            .padding(.vertical, 13)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: DesignTokens.primaryButtonHeight)
            .background(DesignTokens.pale)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// Small variant of the Lean soft style for in-row actions
/// (e.g. the Transactions page-links row): a pale soft-blue
/// fill with a hairline border, ink text — a real button, not
/// a bare outline and not a solid blue block. Replaces the
/// outline and pale small styles (build 63, Lean).
public struct SmallSoftButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(DesignTokens.ink)
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            .background(DesignTokens.softFill)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(DesignTokens.softBorder, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// A two-or-more segment pill/slider (owner, Nov 29, 2026 — the
/// sign-in mode switch and the Appearance picker share it): the
/// selected segment is a solid primary-blue pill with white text,
/// the others plain ink on the track, and the pill SLIDES between
/// segments (matchedGeometryEffect, like PageSelectControl). The
/// mode is obvious at a glance — one action below, never two
/// side-by-side buttons to confuse. Each instance owns its
/// namespace, so two pills never share an indicator.
/// Owner, Dec 14, 2026: same shared segmented-bar metrics as
/// SquarishPicker (`DesignTokens.segmentedBar*`) — one height,
/// inset, and corner radii for every segmented bar in the app,
/// so neighbouring bars can never differ in thickness.
public struct SegmentedPill<Selection: Hashable>: View {
    @Binding var selection: Selection
    let options: [(Selection, String)]
    @Namespace private var indicatorNamespace

    public init(selection: Binding<Selection>, options: [(Selection, String)]) {
        self._selection = selection
        self.options = options
    }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let isSelected = selection == option.0
                Button {
                    selection = option.0
                } label: {
                    Text(option.1)
                        .font(.system(size: 15, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .white : DesignTokens.ink)
                        .lineLimit(1)
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity)
                        .frame(height: DesignTokens.segmentedBarCellHeight)
                        .background(
                            Group {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: DesignTokens.segmentedBarThumbRadius)
                                        .fill(DesignTokens.primaryFill)
                                        .matchedGeometryEffect(id: "segmentedPillIndicator", in: indicatorNamespace)
                                }
                            }
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("segmented.\(option.1.lowercased().replacingOccurrences(of: " ", with: "-"))")
            }
        }
        .padding(DesignTokens.segmentedBarInset)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.segmentedBarTrackRadius)
                .fill(DesignTokens.fieldBackground)
                .overlay(RoundedRectangle(cornerRadius: DesignTokens.segmentedBarTrackRadius).stroke(DesignTokens.border, lineWidth: 1))
        )
        .animation(.easeInOut(duration: 0.25), value: selection)
    }
}

// MARK: - Page select

/// Page select (build 63, Lean): the top segmented control on
/// Home and Funds — Home / Transactions / Funds, in that order,
/// the current page active. Build 66 (owner, Nov 23, 2026): a
/// WHITE floating card (soft shadow, centred in the shell by
/// AppShellView) instead of the build-65 grey left-aligned bar —
/// the Lean look was nicer — and the selected tab is a light-grey
/// floater on the white card (the old grey track colour, now the
/// pill, never a blue fill). Tapping a segment switches to that
/// tab. The selected pill SLIDES to the tapped tab (the Lean
/// glide, restored build 66 — build 65's instant jump read as
/// broken); the slide is the page-select exception to the
/// instant-change rule, which covers expand/collapse only.
/// Build 68 (owner, Nov 23, 2026 — "Header is small and ugly..
/// The slide bar is tiny.."): BIGGER and more prominent — larger
/// text (16pt), larger padding/tap targets, and a bigger/taller
/// sliding pill, so the header reads as a real control, not a
/// tiny sliver.
/// Owner, Nov 26, 2026 (approved treatment): MORE prominent
/// still — a stronger, softer shadow for lift, a hairline border
/// to define the edge, and slightly larger on iPad, where the
/// white pill blended into the large light background.
public struct PageSelectControl: View {
    @Binding var selectedTab: AppTab
    // Owner, Dec 15, 2026 (build 166 video): the sliding
    // indicator glided for 0.25s while the tab content had
    // already switched — and while the new tab's first render
    // was still running, the pill sat stranded between tabs,
    // overlapping both labels. The indicator is INSTANT now:
    // no matchedGeometryEffect, no .animation — the pill is
    // drawn under the selected tab in the same frame the
    // content switches, so it can never land on, or linger
    // over, the wrong tab. (The in-page pickers keep their
    // glide; this is the page switch, which is instant.)
    /// Owner, Nov 26, 2026: the regular size class is the iPad
    /// proxy — the control grows slightly there.
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    public init(selectedTab: Binding<AppTab>) {
        self._selectedTab = selectedTab
    }

    /// Slightly larger on iPad (regular size class): 17pt text
    /// and roomier tap targets instead of 16pt.
    private var isPad: Bool { horizontalSizeClass == .regular }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                let isSelected = selectedTab == tab
                // Build 77 (owner, Nov 25, 2026 — tap targets):
                // the whole segment must be tappable, not just
                // the centred label — same plain-button hit-area
                // fix as SquarishPicker.
                Button {
                    selectedTab = tab
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: isPad ? 17 : 16, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? DesignTokens.ink : DesignTokens.segmentInactive)
                        .lineLimit(1)
                        .padding(.vertical, isPad ? 14 : 12)
                        .padding(.horizontal, isPad ? 24 : 20)
                        .background(
                            Group {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(DesignTokens.track)
                                }
                            }
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("pageSelect.\(tab.rawValue.lowercased())")
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(DesignTokens.surface)
                // Owner, Nov 26, 2026 (approved treatment): more
                // lift — a stronger, softer shadow — plus a
                // hairline border, so the pill reads as floating
                // on the iPad's large light background instead of
                // blending into it.
                .shadow(color: Color.black.opacity(0.12), radius: 14, x: 0, y: 4)
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(DesignTokens.tertiary, lineWidth: 1)
                )
        )
        // No .animation on the tab switch (see the type note
        // above): content and indicator change in one frame.
    }
}

/// Distinct outline: white bg, brand-blue border + text, same
/// sizing as Primary / Tertiary. The second treatment in a pair
/// that must not share a colour with a grey tertiary neighbour
/// (owner button rule, Nov 3–4, 2026).
public struct OutlineButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(DesignTokens.primary)
            .padding(.vertical, 13)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: DesignTokens.primaryButtonHeight)
            .background(DesignTokens.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(DesignTokens.primary, lineWidth: 1.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// Small variant of the tertiary style for in-row actions.
public struct SmallTertiaryButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(DesignTokens.ink)
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .background(DesignTokens.tertiary)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// Plain row style with pressed-state dimming (audit X-P2-6):
/// a full-width tappable row (e.g. a Past Week) must give press
/// feedback, which `.buttonStyle(.plain)` does not. The label's
/// own styling is untouched — only opacity dips while pressed.
public struct DimOnPressButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Back buttons: light blue #3b82f6, bold 700, 15px, no background,
/// no border. This is the ONE back implementation (audit X-P2-7,
/// Nov 12 2026): the Funds inline duplicate and the
/// `BackButtonStyle()` toolbar call sites all route through here
/// now; the rendering itself lives in `BackButtonStyle`, used by
/// this view and nothing else.
/// Bare chevron, no text (owner, Nov 16, 2026 — build 40): the
/// "← Back" TEXT truncated to "← ..." on the Trash page — the
/// centred inline title squeezes the leading toolbar item — and
/// the owner confirmed "That needs to be fixed here and anywhere
/// else it exists.." The same truncation had already forced the
/// Choose Dates calendar toolbar to a bare chevron (owner, Nov 15,
/// 2026). A symbol cannot truncate, so every back button in the
/// app is now a clean chevron and the "..." cannot appear on any
/// screen. The style (light blue #3b82f6, bold 700, 15px,
/// top-left) is unchanged; only the label went from text to a
/// symbol.
public struct BackButton: View {
    public let action: () -> Void
    /// The tap-target size (owner, Nov 30, 2026 — the visible
    /// chevron is ~9x15pt and the tap target felt like the
    /// chevron, not the button): 60pt around the chevron on the
    /// pinned pages, so the whole top-left corner region is
    /// tappable. The chevron itself is unchanged — same glyph,
    /// same size, same colour — the frame grows symmetrically
    /// around it, and the pinned rows cut their padding by the
    /// same 8pt so the chevron lands exactly where it was (see
    /// the pinned back rows). Toolbar pages pass 44: a 60pt
    /// frame inside a toolbar item would distort the navigation
    /// bar, and those pages were verified fine.
    public let hitSize: CGFloat
    public init(action: @escaping () -> Void, hitSize: CGFloat = 60) {
        self.action = action
        self.hitSize = hitSize
    }
    public var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                // Build 124 (owner, Nov 29, 2026 — fourth report
                // of a hard-to-tap back chevron): the bare glyph
                // is ~9x15pt, far below the 44pt HIG minimum, so
                // the button was nearly untappable. Same chevron,
                // same colour, same size, same placement — only
                // the hit area grows to 44x44 (the SheetHeader
                // chevron already had this; the shared button
                // never did, so every call site inherited the
                // tiny target). Build 129 (owner, Nov 30, 2026):
                // 44pt still felt like the chevron, not the
                // button — the target is 60pt now (see hitSize).
                .frame(width: hitSize, height: hitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(BackButtonStyle())
        .accessibilityLabel("Back")
    }
}

/// One pinned page header (owner, Nov 30, 2026 — whole-app
/// audit): the shared back chevron (the 60pt-hit-area
/// BackButton) + an optional title, rendered ABOVE the
/// ScrollView via `safeAreaInset` — never as the first row of
/// scroll content. Rule going forward: no `BackButton(` inside
/// a `ScrollView {` block. The header owns the padding
/// compensation: the BackButton's 60pt hit area grows
/// symmetrically around the chevron, so the header's padding is
/// 8pt by default (8 + 30 = 38 — the chevron lands exactly
/// where the old 44pt button + 16pt padding put it). Pages whose
/// historic padding differs pass their own values (the auth
/// name step / panel: 12 horizontal, 4 top — 12 + 30 = 42,
/// 4 + 30 = 34, as before). The background keeps scrolled
/// content from showing through the header.
public struct PinnedPageHeader: View {
    public let title: String?
    public let horizontalPadding: CGFloat
    public let topPadding: CGFloat
    public let onBack: () -> Void

    public init(title: String? = nil, horizontalPadding: CGFloat = 8, topPadding: CGFloat = 8, onBack: @escaping () -> Void) {
        self.title = title
        self.horizontalPadding = horizontalPadding
        self.topPadding = topPadding
        self.onBack = onBack
    }

    public var body: some View {
        HStack(spacing: 12) {
            BackButton(action: onBack)
            if let title {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, topPadding)
        .background(DesignTokens.background)
    }
}

public extension View {
    /// One minimum hit-area rule (owner, Nov 30, 2026 —
    /// whole-app audit): every glyph button (ⓘ, pencil, X,
    /// chevron) gets a 44×44 hit area — the HIG minimum. The
    /// glyph itself is unchanged; the frame grows around it
    /// (centred) and the whole frame is tappable. Apply to the
    /// glyph inside the Button, replacing any 28pt frame — the
    /// 28pt treatment is retired. (BackButton carries its own
    /// 60pt frame; this is for every other glyph button.)
    func hitArea44() -> some View {
        frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

/// An ⓘ glyph button whose 44×44 hit area does NOT grow its row
/// (owner, Dec 9, 2026 — the Weekly Allowance sheet's Set Aside
/// row rendered thicker than the other rows because the inline
/// `.hitArea44()` frame made the row 44pt tall). The glyph lays
/// out at its natural size, and the 44×44 tappable Button lives
/// in an overlay — an overlay never changes the parent's layout
/// size — so the row stays one line of text tall while the icon
/// keeps the HIG-minimum tap target from the Nov 30 audit rule.
/// The whole row is tappable too, so the icon's tap and the row's
/// tap open the same thing; the icon signals it.
public struct InfoGlyphButton: View {
    /// The HIG-minimum tap target, carried in an overlay so it
    /// never grows the row (see above).
    public static let tapTargetSize: CGFloat = 44

    public let action: () -> Void
    public let accessibilityLabel: String
    public let glyphSize: CGFloat

    public init(action: @escaping () -> Void, accessibilityLabel: String, glyphSize: CGFloat = 16) {
        self.action = action
        self.accessibilityLabel = accessibilityLabel
        self.glyphSize = glyphSize
    }

    public var body: some View {
        Image(systemName: "info.circle")
            .font(.system(size: glyphSize, weight: .semibold))
            .foregroundStyle(DesignTokens.primary)
            .overlay {
                Button(action: action) {
                    Color.clear.frame(width: Self.tapTargetSize, height: Self.tapTargetSize)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityLabel)
            }
    }
}

/// The two elements of a label + ⓘ pairing, in render order.
public enum InfoLabelElement: Equatable {
    case infoIcon
    case label
}

/// A label with its ⓘ BEFORE the words (owner, Dec 14, 2026 —
/// "Info icons should be before the words, not after.. that way
/// it looks uniform.."). After the words, the icon's x position
/// depended on each label's length, so a list of rows showed a
/// ragged column of icons; before the words, every icon sits in
/// one uniform column and every label starts at the same x. This
/// is the one shared seam for label + ⓘ pairings cross-app, so
/// the order can never drift between screens. The glyph is an
/// InfoGlyphButton: blue, natural size, 44×44 tap target in an
/// overlay, so the row stays one line of text tall.
public struct InfoFirstLabel<Label: View>: View {
    /// Render order, pinned by InfoIconPlacementTests.
    public static var elementOrder: [InfoLabelElement] { [.infoIcon, .label] }

    public let spacing: CGFloat
    public let glyphSize: CGFloat
    public let action: () -> Void
    public let accessibilityLabel: String
    public let label: Label

    public init(spacing: CGFloat = 6, glyphSize: CGFloat = 16,
                action: @escaping () -> Void, accessibilityLabel: String,
                @ViewBuilder label: () -> Label) {
        self.spacing = spacing
        self.glyphSize = glyphSize
        self.action = action
        self.accessibilityLabel = accessibilityLabel
        self.label = label()
    }

    public var body: some View {
        HStack(alignment: .center, spacing: spacing) {
            InfoGlyphButton(action: action, accessibilityLabel: accessibilityLabel, glyphSize: glyphSize)
            label
        }
    }
}

/// One breakdown line in a row-info popup: label left, figure
/// right, with an optional muted subline showing the math.
public struct RowInfoLine: Equatable {
    public let label: String
    public let value: String
    public let detail: String?

    public init(label: String, value: String, detail: String? = nil) {
        self.label = label
        self.value = value
        self.detail = detail
    }
}

/// The content of one row-info popup, shared by the Weekly
/// Allowance sheet and the Funds Spending breakdown so the two
/// can never disagree. Identifiable by the row label — the six
/// row labels are unique within a sheet.
public struct RowInfoContent: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let explanation: String
    public let lines: [RowInfoLine]
    /// Emphasised total (Set Aside only): primary blue, larger.
    public let total: RowInfoLine?

    public init(title: String, explanation: String, lines: [RowInfoLine], total: RowInfoLine? = nil) {
        self.id = title
        self.title = title
        self.explanation = explanation
        self.lines = lines
        self.total = total
    }
}

/// The popup content for one Weekly Allowance / Funds breakdown
/// row (owner, Dec 9, 2026; seven rows Dec 14, 2026). The
/// figure is the row's own displayed value, so the popup can
/// never disagree with the row. Copy is short and plain — one
/// line, no paragraphs — and accurate: the Weekly Allowance is
/// the set allowance, Available to Spend is what the week had
/// to spend, the Balance is what is left. The Set
/// Aside breakdown reads the same WeekResult halves the row's
/// total comes from, and names only the destinations that
/// actually took money.
public enum RowInfo {
    public static func content(label: String, value: String, week: WeekResult?, fundNames: [String: String] = [:]) -> RowInfoContent {
        switch label {
        case "Set Aside":
            return setAsideContent(value: value, week: week, fundNames: fundNames)
        case "Weekly Allowance":
            return RowInfoContent(
                title: label,
                explanation: "Your set weekly allowance.",
                lines: [RowInfoLine(label: label, value: value)]
            )
        case "Added Allowance":
            return RowInfoContent(
                title: label,
                explanation: "Money added this week, returned from funds or added one time.",
                lines: [RowInfoLine(label: label, value: value)]
            )
        case "Available to Spend":
            return RowInfoContent(
                title: label,
                explanation: "Your allowance, plus additions, minus what was set aside.",
                lines: [RowInfoLine(label: label, value: value)]
            )
        case "Spent":
            // Owner, Dec 15, 2026: when a refund covered some
            // spending this row is the GROSS figure; the Refund
            // Applied and Net Spent rows below it carry the rest.
            return RowInfoContent(
                title: label,
                explanation: week?.spentBreakdown != nil
                    ? "What you spent this week, before refunds."
                    : "What you spent this week.",
                lines: [RowInfoLine(label: label, value: value)]
            )
        case "Refund Applied":
            return RowInfoContent(
                title: label,
                explanation: "Refund money counted against this week's spending.",
                lines: [RowInfoLine(label: label, value: value)]
            )
        case "Net Spent":
            return RowInfoContent(
                title: label,
                explanation: "Spending after refunds. This is what comes off your allowance.",
                lines: [RowInfoLine(label: label, value: value)]
            )
        case "Refund Held":
            return RowInfoContent(
                title: label,
                explanation: "Refund money above this week's spending. It is not counted yet — link it to a purchase or choose where it goes in Review.",
                lines: [RowInfoLine(label: label, value: value)]
            )
        case "Balance":
            return RowInfoContent(
                title: label,
                explanation: "What is left to spend.",
                lines: [RowInfoLine(label: label, value: value)]
            )
        case "Purchases":
            return RowInfoContent(
                title: label,
                explanation: "How many purchases you made this week.",
                lines: [RowInfoLine(label: label, value: value)]
            )
        default:
            return RowInfoContent(
                title: label,
                explanation: "",
                lines: [RowInfoLine(label: label, value: value)]
            )
        }
    }

    /// The Set Aside popup (owner, Dec 9, 2026): one short line,
    /// then the breakdown as clear lines showing the math, then
    /// the emphasised total. Debt and Extra Spending appear only
    /// when they actually took money.
    private static func setAsideContent(value: String, week: WeekResult?, fundNames: [String: String]) -> RowInfoContent {
        let explanation = "This left at the start of the week. It's already gone from what you can spend."
        guard let week, week.setAsideTotalCents > 0 else {
            return RowInfoContent(
                title: "Set Aside",
                explanation: explanation,
                lines: [RowInfoLine(label: "Set Aside", value: value)]
            )
        }
        var lines: [RowInfoLine] = []
        if week.setAsideDebtCents > 0 {
            lines.append(RowInfoLine(label: "\(fundNames["debt"] ?? "Overspent (Past)") Payment", value: MoneyFormat.formatCents(week.setAsideDebtCents)))
        }
        if week.setAsideExtraSpendingCents > 0 {
            let moved = week.setAsideMovedCents
            let detail = moved > 0
                ? "= \(MoneyFormat.formatCents(week.weeklySetAsideCents)) weekly target + \(MoneyFormat.formatCents(moved)) moved by hand"
                : nil
            lines.append(RowInfoLine(
                label: fundNames["fund"] ?? "Extra Spending",
                value: MoneyFormat.formatCents(week.setAsideExtraSpendingCents),
                detail: detail
            ))
        }
        return RowInfoContent(
            title: "Set Aside",
            explanation: explanation,
            lines: lines,
            total: RowInfoLine(label: "Total set aside", value: MoneyFormat.formatCents(week.setAsideTotalCents))
        )
    }
}

/// A short info popup for one Weekly Allowance / Funds breakdown
/// row (owner, Dec 9, 2026): bigger than the old system alert —
/// the figures large and coloured, the calculation easy to read
/// at a glance, the explanation one short line. Breakdown
/// figures are ink semibold at 17pt; the total is primary blue
/// bold at 20pt. Same size and colour treatment for every row.
/// The OK button dismisses; swipe-down works too.
public struct RowInfoSheet: View {
    public let content: RowInfoContent
    public let onClose: () -> Void

    public init(content: RowInfoContent, onClose: @escaping () -> Void) {
        self.content = content
        self.onClose = onClose
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: content.title, onClose: onClose)
            Text(content.explanation)
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.muted)
            VStack(spacing: 12) {
                ForEach(content.lines.indices, id: \.self) { index in
                    let line = content.lines[index]
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(line.label)
                                .font(.system(size: 17))
                            Spacer()
                            Text(line.value)
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(DesignTokens.ink)
                        }
                        if let detail = line.detail {
                            Text(detail)
                                .font(.system(size: 13))
                                .foregroundStyle(DesignTokens.muted)
                        }
                    }
                }
            }
            if let total = content.total {
                Divider()
                HStack {
                    Text(total.label)
                        .font(.system(size: 17, weight: .semibold))
                    Spacer()
                    Text(total.value)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(DesignTokens.primary)
                }
            }
            Button("OK") { onClose() }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.top, 8)
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 24)
        .popupSheetWidth()
        .presentationSizing(.fitted)
        .presentationDragIndicator(.visible)
        .presentationBackground(DesignTokens.surface)
    }
}

/// Sheet header (owner, Nov 14, 2026): an X close symbol at
/// top-left, the title centred, and a balancing 44pt spacer at
/// top-right so the title stays centred. Replaces the toolbar
/// "Cancel" text button, which truncated to "Ca…" in the sheet
/// toolbar, and the NavigationStack root, which broke
/// .presentationSizing(.fitted) — a NavigationStack reports an
/// unbounded ideal height, so fitted sheets rendered tall and
/// mostly empty (Add / Actions sheets, build 24). A plain VStack
/// root + this header keeps the content at the top of the sheet. When
/// onBack is given, the leading control is a back chevron that
/// returns to the previous step instead of closing. Build 70
/// (item 2): the header also attaches the swipe-right-to-dismiss
/// gesture (`.sheetSwipeBack()`), so every sheet/cover using it
/// gets swipe-right matching the top-left button — on a multi-step
/// sheet the swipe calls onBack instead of dismissing.
public struct SheetHeader: View {
    let title: String
    let onClose: () -> Void
    let onBack: (() -> Void)?

    public init(title: String, onClose: @escaping () -> Void, onBack: (() -> Void)? = nil) {
        self.title = title
        self.onClose = onClose
        self.onBack = onBack
    }

    public var body: some View {
        HStack {
            if let onBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.mid)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
            } else {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.mid)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            Spacer()
            // Build 74 (B24): headlines are Title Case — the
            // header applies it, so a raw-title call site can
            // never slip a capital minor word through again.
            // Dec 1, 2026 (Actions-sheet audit): the title
            // shrinks instead of truncating — a very long custom
            // fund name ("Mark as <charityName> Gift") clipped
            // on the narrowest phones. Same 0.8 floor the action
            // labels use.
            Text(TitleCase.apply(to: title))
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(DesignTokens.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        // Build 70, item 2 (owner, Nov 24, 2026): swipe-right
        // dismisses the sheet/cover, matching the top-left back /
        // close button. Every sheet/cover that uses a SheetHeader
        // gets it from here; covers whose root is a NavigationStack
        // or a plain VStack apply `.sheetSwipeBack()` directly.
        // The header's own onBack is passed through, so on a
        // multi-step sheet the swipe returns to the previous step
        // (like the back chevron) instead of dismissing.
        .sheetSwipeBack(onBack: onBack)
    }
}

// MARK: - Shared form fields (owner, Nov 15, 2026 — build 28)

/// Dollar amount field: a fixed "$" prefix inside the field —
/// display only, never part of the typed text, so parsing is
/// unchanged. Same white field + 1pt #e5e7eb border + cornerRadius
/// 10 treatment as the Filters Min/Max fields (owner, Nov 13,
/// 2026) and the other text fields. One implementation for every
/// $ entry field cross-app (Add Purchase / Add Donation, Record
/// Income, Add / Use / Ask Fund, Approve, Temporary Allowance,
/// base allowance, Extra Fund request).
public struct DollarTextField: View {
    @Binding public var text: String
    public let placeholder: String
    public let maxWidth: CGFloat?
    public let minHeight: CGFloat
    /// Build 77 (owner, Nov 25, 2026 — tap targets): the whole
    /// box focuses the field — tapping the "$" or the edge
    /// padding used to do nothing, only the field itself
    /// registered. Setting focus is idempotent, so a tap that
    /// also lands on the field itself is harmless.
    @FocusState private var isFocused: Bool
    /// Optional external focus (owner, Nov 30, 2026 — whole-app
    /// audit): when a form passes one, its keyboard toolbar's
    /// Done button resigns it — the decimal pad has no return
    /// key, so Done is the only way out. Nil keeps the internal
    /// focus — the field works exactly as before.
    private var externalFocus: FocusState<Bool>.Binding?
    /// First-keystroke wipe (owner, Dec 2, 2026 — "when typing a
    /// number here it should automatically wipe the current
    /// number"): the first digit typed after the field gains focus
    /// REPLACES the whole content — typing 292 into "$292.00"
    /// leaves $292.00, never $0.00292. The state machine arms on
    /// focus and feeds each text change to the kit's
    /// AmountFieldWipeState; once the user has typed into this
    /// field, leaving and coming back appends normally instead of
    /// wiping what they just typed.
    @State private var wipeState = AmountFieldWipeState()

    /// The focus binding actually driving this field — the external
    /// one when a form passes one, else the internal one.
    private var effectiveFocus: FocusState<Bool>.Binding { externalFocus ?? $isFocused }

    public init(text: Binding<String>, placeholder: String = "0.00", maxWidth: CGFloat? = 220, minHeight: CGFloat = 48, focus: FocusState<Bool>.Binding? = nil) {
        self._text = text
        self.placeholder = placeholder
        self.maxWidth = maxWidth
        self.minHeight = minHeight
        self.externalFocus = focus
    }

    public var body: some View {
        HStack(spacing: 2) {
            Text("$")
                .font(.system(size: 17))
                .foregroundStyle(DesignTokens.ink)
            TextField(placeholder, text: $text)
                // Dark theme (owner, Nov 29, 2026): the typed text
                // must use .foregroundColor, not .foregroundStyle —
                // foregroundStyle does not reliably reach
                // UITextField's textColor, so in Dark Mode the typed
                // text fell back to the system label colour (white)
                // on the field background and was invisible. The
                // field background and the foreground are set
                // together (fieldBackground + ink) so they always
                // adapt as a pair.
                .foregroundColor(DesignTokens.ink)
                .keyboardType(.decimalPad)
                .focused(effectiveFocus)
                .onChange(of: effectiveFocus.wrappedValue) { _, focused in
                    if focused { wipeState.focusGained(currentText: text) }
                }
                .onChange(of: text) { _, newText in
                    if let replacement = wipeState.textChanged(to: newText) {
                        text = replacement
                    }
                }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: maxWidth, minHeight: minHeight, alignment: .leading)
        .background(DesignTokens.fieldBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .onTapGesture { effectiveFocus.wrappedValue = true }
    }
}

/// Small frequency section header (owner, Dec 2, 2026 —
/// expenses grouped by frequency): a muted Title Case label
/// above each frequency's rows — "Yearly", "Monthly",
/// "Quarterly", "Weekly", "One-Time". Shared by the Recurring
/// Expenses list sheet and the Calculator's charges section, so
/// the grouping reads the same in both places.
public struct FrequencySectionHeader: View {
    public let title: String
    public init(_ title: String) { self.title = title }

    public var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(DesignTokens.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
            .padding(.bottom, 4)
    }
}

/// Date field (owner, Nov 15, 2026): the compact DatePicker
/// renders as a grey pill — off brand under the Nov 11 no-pills
/// rule, extended to date controls. This looks like the other
/// fields — squarish white field with border, ink text — and opens
/// a graphical calendar picker in a sheet. One implementation for
/// every date entry (Add Purchase / Add Donation / Record Income).
/// The Filters date-range calendar is already custom and stays
/// as it is.
public struct DateField: View {
    @Binding public var date: Date
    @State private var showingPicker = false

    public init(date: Binding<Date>) {
        self._date = date
    }

    private static let displayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, yyyy"
        return formatter
    }()

    public var body: some View {
        Button { showingPicker = true } label: {
            HStack {
                Text(Self.displayFormatter.string(from: date))
                    .font(.system(size: 17))
                    .foregroundStyle(DesignTokens.ink)
                Spacer()
                Image(systemName: "calendar")
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.muted)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(DesignTokens.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(DesignTokens.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12))
            // Whole-area tap target (owner, Nov 15, 2026 app-wide
            // pass): the padded box responds across its full frame.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Date, \(Self.displayFormatter.string(from: date))")
        // Build 43 (owner, Nov 17, 2026 — item 17): full-screen
        // cover, not a detent sheet — popups are always full size.
        .fullScreenCover(isPresented: $showingPicker) {
            VStack(alignment: .leading, spacing: 16) {
                SheetHeader(title: "Choose Date", onClose: { showingPicker = false })
                DatePicker("", selection: $date, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                Button("Done") { showingPicker = false }
                    .buttonStyle(PrimaryButtonStyle())
                // Build 43 (owner, Nov 17, 2026 — item 18): the
                // trailing Spacer top-anchors the content in the
                // full-screen cover — without it the picker and
                // button centre themselves vertically in the
                // full screen.
                Spacer()
            }
            .padding()
        }
    }
}

// MARK: - Error / info boxes

/// Inline soft-red error box (`.result.error` in the web app).
/// Sign-in / join failures stay in this box under the fields —
/// never in a toast, which vanishes before the fix.
public struct ErrorBox: View {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var body: some View {
        Text(message)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(DesignTokens.errorText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(DesignTokens.errorBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(DesignTokens.errorBorder, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// Error box that leaves on its own (owner rule, Nov 11 2026: an
/// error message that pops up must not stay for good). Tap dismisses
/// it, and it auto-dismisses after `ToastStyle.autoDismissSeconds`
/// (4s — the same shared value as the toasts). The caller passes
/// `onDismiss` to clear the underlying message, so the box never
/// reappears from stale state; a fresh failure shows a fresh box.
/// The timer restarts if the message changes (`.task(id:)`), and is
/// cancelled when the view goes away — so an error never lingers
/// across navigation either.
public struct DismissableErrorBox: View {
    public let message: String
    public let onDismiss: () -> Void
    public init(_ message: String, onDismiss: @escaping () -> Void) {
        self.message = message
        self.onDismiss = onDismiss
    }
    public var body: some View {
        ErrorBox(message)
            .onTapGesture(perform: onDismiss)
            .task(id: message) {
                try? await Task.sleep(for: .seconds(ToastStyle.autoDismissSeconds(kind: .error, message: message)))
                // A cancelled sleep (message changed, view gone) must
                // NOT dismiss the replacement message — the guard is
                // the whole point of the id: task.
                guard !Task.isCancelled else { return }
                onDismiss()
            }
    }
}

/// Inline info box (`.result`, info bg #eef4ff, ink text).
public struct InfoBox: View {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var body: some View {
        Text(message)
            .font(.system(size: 14))
            .foregroundStyle(DesignTokens.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(DesignTokens.infoBackground)
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// Inline soft-green success box: the green mirror of ErrorBox.
/// Inline success states are GREEN, like the success toasts (owner
/// decision, Nov 12, 2026) — never the blue InfoBox.
public struct SuccessBox: View {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var body: some View {
        Text(message)
            .font(.system(size: 14))
            .foregroundStyle(DesignTokens.successText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(DesignTokens.successBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(DesignTokens.successBorder, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Loading screen

/// Full-screen loading view (live.html:39-43): logo + blue ring,
/// S logo + "T · A · G · E" wordmark, "Spend Track And Give Easily"
/// (build 74 — bold initials spell STAGE; owner, Nov 26, 2026 —
/// "Spend Track And Give Easily" replaces "Spending Tracking And
/// Giving Easily").
/// Shown on first paint and kept until the first data load
/// completes or fails — never a blank or half-built page, and never
/// an endless spinner with no error. Build 65: logo + tagline
/// ONLY — no skeleton blocks at all (the owner read the three grey
/// bars below the wordmark as stray boxes / a bug, and the
/// BrandedLoader skeleton halo behind the logo the same way).
/// The skeletons belong on the Home screen itself (its
/// card-shaped skeletons), not on the splash. Build 66 (owner,
/// Nov 23, 2026): the splash WITHOUT any loading indicator read
/// as frozen — a subtle brand-blue arc ring circles the logo
/// while the app loads. This ring is the branded splash
/// exception to the no-spinner rule (a thin arc around the logo,
/// not a generic spinner); the three grey skeleton bars stay gone.
///
/// Lockup #2 wordmark/tagline blue (owner, Nov 26, 2026): #3854d8,
/// sampled from the new 5-bar icon's outer-right bar; sits next to
/// the app's deep blue #1d4ed8. Used ONLY for the splash lockup
/// wordmark + tagline — NOT a brand palette color (DesignTokens is
/// untouched).
private let splashLockupBlue = Color(red: 0x38/255.0, green: 0x54/255.0, blue: 0xd8/255.0)

public struct LoadingView: View {
    /// Drives the loading ring's rotation (false → true on appear,
    /// then repeating — the same pattern as the sync button's spin).
    @State private var ringSpinning = false
    public init() {}
    public var body: some View {
        VStack(spacing: 6) {
            // ONE horizontal line (owner, Nov 20, 2026 — build 50):
            // the logo + the word beside it, reading as one
            // lockup. Owner, Nov 26, 2026 (lockup #2): the 5-bar
            // icon (72pt, NOT shrunk) + the full word "Stage" in
            // Montserrat Bold, #3854d8, sized so it spans the
            // same width as the tagline below. The stacked layout
            // read as "S" then "TAGE" and is wrong.
            HStack(spacing: 4) {
                // The real logo (Assets.xcassets/AppLogo), not the "S"
                // placeholder ring (owner, Nov 11, 2026) — plain,
                // no skeleton halo: build 65, the splash holds no
                // skeleton blocks at all (the BrandedLoader halo
                // read as a stray box / bug, like the bars below).
                // BrandedLoader itself is untouched — it is still
                // used by other loading states (see its uses).
                // Build 66: a subtle loading ring circles the logo
                // (see the comment on LoadingView) — just the
                // brand-blue arc rotating slowly, so the splash
                // reads as loading, not frozen. Owner, Nov 26,
                // 2026: the light full-circle track ring is gone —
                // it read as an ugly pale circle; only the darker
                // arc moves around the logo now. (Build 74 FINAL:
                // the 48pt mark was wrong; the S is not shrunk.)
                // Owner, Nov 26, 2026 (new 5-bar icon): the logo
                // is a rounded SQUARE now, not a circle — the
                // circle clip is dropped so the outer bars are not
                // cropped. The ring is enlarged to 104pt so the
                // circular arc clears the square's corners (the
                // square's farthest corner is ~44pt from centre;
                // 104pt keeps the same ~7pt clearance the 86pt
                // ring had around the old circular logo).
                ZStack {
                    Circle()
                        .trim(from: 0, to: 0.3)
                        .stroke(DesignTokens.stageBlue, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .frame(width: 104, height: 104)
                        .rotationEffect(.degrees(ringSpinning ? 360 : 0))
                        .animation(.linear(duration: 1.2).repeatForever(autoreverses: false), value: ringSpinning)
                    Image("AppLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 72, height: 72)
                }
                .onAppear { ringSpinning = true }
                // Owner, Nov 26, 2026 (new 5-bar icon + lockup
                // #2): the splash lockup is the 5-bar icon + the
                // full word "Stage" in Montserrat Bold, #3854d8
                // (sampled from the icon's outer-right bar).
                // "Stage" is 71pt so it spans the same width as
                // the tagline below, matching the lockup
                // proportions. The old "S logo + T · A · G · E"
                // construction (StageWordmarkText, 40pt medium,
                // stageBlue) is retired on the splash only —
                // StageWordmarkText itself is untouched and still
                // used by the auth screen and the widget.
                Text("Stage")
                    .font(.custom("Montserrat-Bold", size: 71))
                    .foregroundStyle(splashLockupBlue)
            }
            // Build 74 (owner, Nov 25, 2026 — DECIDED): the tagline
            // is "Spend Track And Give Easily" — NO periods,
            // and the FIRST LETTER of each word is BOLD so the bold
            // initials spell STAGE. Owner, Nov 26, 2026: "Spend
            // Track And Give Easily" replaces "Spending Tracking
            // And Giving Easily" (build 74) — same 15pt base, same
            // uniform color; only the initials are heavy. The
            // tagline sits BELOW the one-line lockup, 6pt under
            // it (the VStack spacing — was 12pt, and the tagline
            // floated too far below STAGE). Owner, Nov 26, 2026
            // (lockup #2): the tagline is Poppins — SemiBold
            // initials, Regular rest — in the lockup blue #3854d8,
            // matching the "Stage" wordmark above it.
            (
                Text("S").font(.custom("Poppins-SemiBold", size: 15))
                + Text("pend ").font(.custom("Poppins-Regular", size: 15))
                + Text("T").font(.custom("Poppins-SemiBold", size: 15))
                + Text("rack ").font(.custom("Poppins-Regular", size: 15))
                + Text("A").font(.custom("Poppins-SemiBold", size: 15))
                + Text("nd ").font(.custom("Poppins-Regular", size: 15))
                + Text("G").font(.custom("Poppins-SemiBold", size: 15))
                + Text("ive ").font(.custom("Poppins-Regular", size: 15))
                + Text("E").font(.custom("Poppins-SemiBold", size: 15))
                + Text("asily").font(.custom("Poppins-Regular", size: 15))
            )
                .foregroundStyle(splashLockupBlue)
            // Build 65 (owner, Nov 23, 2026): NO skeleton bars
            // here — the three grey bars read as stray boxes / a
            // bug on the splash. The splash is logo + tagline
            // only; the skeletons belong on the Home screen
            // itself (its card-shaped skeletons), not here.
            // (Build 64, F-35, had put hero- + fund-card-shaped
            // SkeletonBlocks here; they are removed, not moved.)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DesignTokens.background)
    }
}

// MARK: - Branded loader

/// Branded loading indicator (owner, Nov 14, 2026): the real app
/// logo. Build 64 (F-35): the spinning ring is GONE — the loading
/// rule forbids spinners, and the ring was one. The logo is static
/// now; the only motion is the skeleton shimmer behind it (a
/// circular SkeletonBlock the size of the logo + ring, the same
/// shimmer language every loading state already uses), so the mark
/// reads as a skeleton of the content that follows rather than a
/// spinner. Where a shimmer skeleton already stands in for the
/// content, keep the skeleton and do NOT stack this on top of it.
/// The sync button's rotating arrow is a different thing (the sync
/// affordance the owner approved) and is untouched.
public struct BrandedLoader: View {
    /// Logo size; the skeleton halo sits 6pt outside it on every side.
    public let size: CGFloat

    public init(size: CGFloat = 56) {
        self.size = size
    }

    public var body: some View {
        ZStack {
            SkeletonBlock(width: size + 12, height: size + 12, cornerRadius: (size + 12) / 2)
            Image("AppLogo")
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(Circle())
        }
        .accessibilityLabel("Loading")
    }
}

// MARK: - Swipe-back gesture (build 68, item 18)
//
// The edge-swipe-back gesture stopped navigating back: only the
// back button worked. Hiding the navigation bar (the Transactions
// stack and the Settings cover both use `.toolbar(.hidden, for:
// .navigationBar)` with their own chevron back buttons) turns the
// navigation controller's interactive pop gesture off, so a
// left-edge swipe does nothing. This re-enables it: a tiny hosted
// view controller that finds its navigation controller and forces
// the gesture recogniser back on whenever its view appears or
// lays out (SwiftUI re-disables it when a new screen is pushed,
// so a one-time call is not enough).
//
// Build 124 (owner, Nov 29, 2026 — FOURTH report of a dead edge
// swipe): forcing the enabled flag alone was NOT enough, and it
// actively broke the build-111 fallback — the fallback stands
// down whenever the flag is on, so with the flag forced on and
// the system gesture never beginning (its delegate refuses while
// the bar is hidden), NO gesture popped. So the enabler now also
// installs a forwarding delegate (`PopGestureDelegate`) that
// permits the gesture to begin whenever there is a page to pop
// — the only override; every other delegate answer is forwarded
// to the original delegate, so scroll-view simultaneity and the
// interactive transition behave exactly as before. The delegate
// is stored as an associated object on the navigation controller
// (the gesture holds its delegate weakly), and the install is
// idempotent: if SwiftUI swaps the delegate back, the next
// appear/layout re-wraps the new one. Attach with
// `.enableSwipeBack()` inside any NavigationStack content (the
// Transactions tab + its subpages, the Settings cover). No
// behaviour changes besides the gesture: the back buttons keep
// working exactly as before.
public struct SwipeBackEnabler: UIViewControllerRepresentable {
    public init() {}

    public func makeUIViewController(context: Context) -> UIViewController {
        SwipeBackViewController()
    }

    public func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    private final class SwipeBackViewController: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            enablePopGesture()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            enablePopGesture()
        }

        private func enablePopGesture() {
            guard let navigationController,
                  let gesture = navigationController.interactivePopGestureRecognizer else { return }
            gesture.isEnabled = true
            // Already ours (the associated object may have been
            // lost while the gesture still holds it) — re-store
            // it and stop; never wrap our own delegate.
            if let current = gesture.delegate as? PopGestureDelegate {
                objc_setAssociatedObject(navigationController, &popGestureDelegateKey, current, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                return
            }
            // Wrap whatever delegate is there now (SwiftUI / the
            // navigation controller itself) so its other answers
            // keep working; only `gestureRecognizerShouldBegin`
            // is overridden, and only to drop the hidden-nav-bar
            // refusal — the stack-depth and mid-transition guards
            // are replicated inside the delegate.
            let delegate = PopGestureDelegate(nav: navigationController, original: gesture.delegate)
            objc_setAssociatedObject(navigationController, &popGestureDelegateKey, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            gesture.delegate = delegate
        }
    }
}

/// The delegate behind `.enableSwipeBack()` (build 124): the one
/// override is `gestureRecognizerShouldBegin`, which permits the
/// interactive pop whenever there is a page to pop and no
/// transition is in flight — the navigation controller's own
/// delegate refuses while the bar is hidden, which is what killed
/// the swipe. Every other delegate method is forwarded to the
/// original delegate, so the gesture's arbitration with scroll
/// views and other recognisers is unchanged.
private final class PopGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    private weak var nav: UINavigationController?
    private weak var original: UIGestureRecognizerDelegate?

    init(nav: UINavigationController, original: UIGestureRecognizerDelegate?) {
        self.nav = nav
        self.original = original
        super.init()
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let nav, nav.viewControllers.count > 1 else { return false }
        // Never start a pop mid-transition (a push/pop already in
        // flight) — the system's own delegate refuses there too.
        if nav.transitionCoordinator != nil { return false }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        original?.gestureRecognizer?(gestureRecognizer, shouldRecognizeSimultaneouslyWith: otherGestureRecognizer) ?? false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        original?.gestureRecognizer?(gestureRecognizer, shouldRequireFailureOf: otherGestureRecognizer) ?? false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        original?.gestureRecognizer?(gestureRecognizer, shouldBeRequiredToFailBy: otherGestureRecognizer) ?? false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        original?.gestureRecognizer?(gestureRecognizer, shouldReceive: touch) ?? true
    }
}

/// Associated-object key holding the installed `PopGestureDelegate`
/// on its navigation controller (the gesture holds its delegate
/// weakly, so something must retain it for the life of the stack).
private var popGestureDelegateKey: UInt8 = 0

/// A touch that starts inside a control which itself consumes a
/// horizontal drag keeps the touch — the edge swipe must not steal
/// a drag the user meant for the control (a slider thumb parked
/// at 0% sits at the left edge; a text field's cursor/selection
/// is a drag too). A plain button does NOT consume a drag — a
/// swipe starting on it is not a tap — so it no longer blocks
/// the edge swipe. The old any-UIControl refusal blocked swipes
/// starting on the full-width button rows that fill most sheets
/// (build 124). Used by both edge-swipe enablers below.
private func edgeSwipeBlockedByControl(in view: UIView, at point: CGPoint) -> Bool {
    guard let hit = view.hitTest(point, with: nil) else { return false }
    var current: UIView? = hit
    while let view = current {
        if view is UISlider || view is UISwitch || view is UITextField || view is UITextView { return true }
        current = view.superview
    }
    return false
}

public extension View {
    /// Restore the left-edge swipe-back gesture inside a
    /// NavigationStack whose bar is hidden (build 68, item 18).
    func enableSwipeBack() -> some View {
        background(SwipeBackEnabler())
    }

    /// Swipe-right-to-dismiss for a presented sheet or full-screen
    /// cover (build 70, item 2). Attach to the content root of a
    /// sheet or cover; `SheetHeader` applies it itself, so every
    /// sheet/cover that uses a SheetHeader gets it for free.
    /// When `onBack` is given (a multi-step sheet whose header
    /// back chevron returns to a previous step), the swipe calls
    /// it instead of dismissing — swipe-right behaves exactly
    /// like the back button.
    func sheetSwipeBack(onBack: (() -> Void)? = nil) -> some View {
        background(SheetSwipeBackEnabler(onBack: onBack))
    }

    /// Explicit left-edge swipe-right-to-POP for a pushed page
    /// (build 111 — owner, Nov 27, 2026: the edge swipe did
    /// nothing on the Household & Members subpage even though the
    /// scaffold attaches `.enableSwipeBack()`). The system
    /// interactive pop gesture is the owner of this swipe when it
    /// works; this is only the fallback for when SwiftUI has
    /// turned it off (hidden nav bar) and the enabler's
    /// re-enable has not stuck. It never double-pops: the
    /// handler fires only when the system gesture is currently
    /// disabled — when it is enabled, the system gesture owns
    /// the swipe and this one stands down (and a pop that already
    /// happened leaves nothing to pop). No `require(toFail:)`
    /// here on purpose: a disabled recogniser never transitions
    /// to failed, so a failure requirement on the system gesture
    /// would wait forever in exactly the broken case this
    /// covers. The delegate refuses when there is nothing to pop
    /// (stack root, or no nav controller at all — a cover root,
    /// where the cover's own `.sheetSwipeBack()` owns the edge)
    /// and when the touch lands inside a UIControl, mirroring
    /// `SheetSwipeBackEnabler`. A short drag does not pop: the
    /// swipe must travel 60pt right before release, the same
    /// "a real swipe" bar as the interactive pop's commit.
    func popSwipeBack() -> some View {
        background(PopSwipeBackEnabler())
    }

    /// Left-edge swipe-right-to-go-back for a custom subpage
    /// (owner, Nov 30, 2026 — Abi: swipe-back does nothing on
    /// Review). These pages are NOT real navigation-stack pages:
    /// they are custom subpages inside the app shell with the
    /// system navigation bar hidden, so the system's swipe-back
    /// has nothing to drive, and the `.popSwipeBack()` UIKit
    /// fallback is unreliable here (its own comments say the
    /// system gesture "did nothing") — and a swipe started over
    /// the ScrollView gets swallowed by the list's drag. This
    /// modifier does not rely on either: a simultaneous drag on
    /// the page root that pops when the drag starts within 24pt
    /// of the left edge and travels 60pt right, mostly
    /// horizontally. Simultaneous, not high-priority, on purpose:
    /// a high-priority drag would claim every touch and break
    /// vertical scrolling; this one runs ALONGSIDE the
    /// ScrollView's drag (which cannot scroll horizontally in a
    /// vertical list anyway) and only acts on a rightward edge
    /// swipe. A tap is never a swipe (minimumDistance 10), a
    /// vertical scroll from the edge never pops (the horizontal
    /// bar), and a drag started mid-page never pops (the edge
    /// bar). Fires once the threshold is crossed, like the
    /// system gesture's commit — the page goes back every time.
    func edgeSwipeBack(onPop: @escaping () -> Void) -> some View {
        modifier(EdgeSwipeBackModifier(onPop: onPop))
    }
}

/// The modifier behind `.edgeSwipeBack()` (owner, Nov 30, 2026;
/// see the modifier comment for why it is a simultaneous drag
/// and not the system gesture or a high-priority one).
private struct EdgeSwipeBackModifier: ViewModifier {
    let onPop: () -> Void
    /// Fired already for this drag — the page pops once per
    /// swipe, and the guard resets when the drag ends.
    @State private var didPop = false

    /// The left-edge zone (the system's edge zone is ~20pt; 24pt
    /// gives a little slack for a finger starting just inside).
    private static let edgeZone: CGFloat = 24
    /// The "a real swipe" bar — the same 60pt the
    /// `.popSwipeBack()` fallback required before release.
    private static let commitDistance: CGFloat = 60
    /// Mostly horizontal: a vertical scroll from the edge must
    /// never pop.
    private static let maxVerticalDrift: CGFloat = 100

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { value in
                        guard !didPop else { return }
                        guard value.startLocation.x <= Self.edgeZone else { return }
                        guard value.translation.width >= Self.commitDistance else { return }
                        guard abs(value.translation.height) < Self.maxVerticalDrift else { return }
                        didPop = true
                        onPop()
                    }
                    .onEnded { _ in
                        didPop = false
                    }
            )
    }
}

// MARK: - Swipe-right-to-dismiss for sheets and full-screen covers

/// Explicit swipe-right-to-pop for a pushed page — the fallback
/// behind `.popSwipeBack()` (build 111, owner Nov 27, 2026; see
/// the modifier comment for why it exists and why it does not
/// use `require(toFail:)`). A plain `UIScreenEdgePanGestureRecognizer`
/// on the navigation controller's view: it only fires for touches
/// that START at the screen's left edge, so a slider or other
/// horizontal control in the middle of the page is never stolen,
/// and the delegate additionally refuses a touch inside a
/// UIControl (a slider thumb parked at 0% sits at the left edge).
public struct PopSwipeBackEnabler: UIViewControllerRepresentable {
    public init() {}

    public func makeUIViewController(context: Context) -> UIViewController {
        PopSwipeBackViewController()
    }

    public func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    private final class PopSwipeBackViewController: UIViewController, UIGestureRecognizerDelegate {
        private var edgePan: UIScreenEdgePanGestureRecognizer?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            attachEdgePan()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            attachEdgePan()
        }

        private func attachEdgePan() {
            guard edgePan == nil else { return }
            guard let nav = navigationController else { return }
            let pan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
            pan.edges = .left
            pan.delegate = self
            // Do not cancel touches to the page underneath: this
            // recogniser only ever acts on an edge swipe, and the
            // page's own controls keep their touches.
            pan.cancelsTouchesInView = false
            nav.view.addGestureRecognizer(pan)
            edgePan = pan
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let nav = navigationController, nav.viewControllers.count > 1 else { return false }
            // A drag-consuming control under the touch keeps it —
            // a plain button does not block the edge swipe
            // (build 124; see `edgeSwipeBlockedByControl`).
            if let pan = gestureRecognizer as? UIScreenEdgePanGestureRecognizer {
                let point = pan.location(in: nav.view)
                if edgeSwipeBlockedByControl(in: nav.view, at: point) { return false }
            }
            return true
        }

        @objc private func handleEdgePan(_ gesture: UIScreenEdgePanGestureRecognizer) {
            guard gesture.state == .ended else { return }
            guard let nav = navigationController, nav.viewControllers.count > 1 else { return }
            // The system interactive pop gesture owns the swipe
            // while a pop transition is actually in flight — stand
            // down then and never double-pop. But do NOT stand
            // down merely because the system gesture is *enabled*:
            // `.enableSwipeBack()` forces that flag on, and with
            // the nav bar hidden the system gesture never begins
            // despite being enabled — standing down on the flag
            // left NO gesture popping (owner, Nov 29, 2026, build
            // 124 — the fourth report of a dead edge swipe). The
            // transition coordinator is the true signal: non-nil
            // only while a pop is actually happening. A pop that
            // already happened leaves count at 1 and the guard
            // above stops this one.
            if nav.transitionCoordinator != nil { return }
            // A real swipe, not a tap-and-wobble at the edge.
            guard gesture.translation(in: nav.view).x > 60 else { return }
            nav.popViewController(animated: true)
        }
    }
}

/// Swipe-right-to-dismiss for a presented sheet or full-screen
/// cover (build 70, item 2 — owner, Nov 24, 2026): EVERY popup
/// and page-within-a-page must have a back button (top left) AND
/// a working swipe-right-to-go-back. Sheets dismiss by swiping
/// down natively, but full-screen covers have NO dismiss gesture
/// at all — the only way out was a Cancel button. This adds a
/// left-edge swipe-right that dismisses the presented view
/// controller, mirroring the navigation pop gesture. When `onBack`
/// is given (a multi-step sheet whose header back chevron returns
/// to a previous step), the swipe calls it instead of dismissing
/// — swipe-right behaves exactly like the back button.
///
/// A UIScreenEdgePanGestureRecognizer only fires for touches that
/// START at the screen's left edge, so a slider or other
/// horizontal control in the middle of the sheet is never stolen.
/// The delegate additionally refuses to begin when:
///   - a subpage is pushed inside the sheet/cover (the embedded
///     navigation controller has more than one view controller) —
///     the navigation pop gesture owns the edge swipe there, and
///     this dismiss must not fire under it; or
///   - the touch lands inside a UIControl (a slider thumb parked
///     at 0% sits at the left edge) — the control keeps the touch.
/// Attach with `.sheetSwipeBack()` on the content root of a sheet
/// or cover. No behaviour changes besides the gesture: the back
/// and close buttons keep working exactly as before.
public struct SheetSwipeBackEnabler: UIViewControllerRepresentable {
    /// Called instead of dismissing when set (a multi-step
    /// sheet's back step). Updated as the sheet's flow changes.
    public let onBack: (() -> Void)?

    public init(onBack: (() -> Void)? = nil) {
        self.onBack = onBack
    }

    public func makeUIViewController(context: Context) -> UIViewController {
        let controller = SheetSwipeBackViewController()
        controller.onBack = onBack
        return controller
    }

    public func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        // The back step changes as the sheet's flow changes (the
        // Actions sheet's header goes X → chevron when a sub-flow
        // opens) — keep the hosted controller's copy current.
        if let controller = uiViewController as? SheetSwipeBackViewController {
            controller.onBack = onBack
        }
    }

    private final class SheetSwipeBackViewController: UIViewController, UIGestureRecognizerDelegate {
        var onBack: (() -> Void)?
        private var edgePan: UIScreenEdgePanGestureRecognizer?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            attachEdgePan()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            attachEdgePan()
        }

        private func attachEdgePan() {
            guard edgePan == nil else { return }
            guard let target = presentedViewController() else { return }
            let pan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
            pan.edges = .left
            pan.delegate = self
            target.view.addGestureRecognizer(pan)
            edgePan = pan
        }

        /// The presented view controller hosting this sheet/cover:
        /// this hosted VC is a child of the sheet's hosting
        /// controller, which is the presented VC (its
        /// presentingViewController is set). Walk up until the
        /// presented one is found; nil when this view is not
        /// inside a presented sheet/cover (then nothing attaches).
        private func presentedViewController() -> UIViewController? {
            var current: UIViewController? = parent
            while let vc = current {
                if vc.presentingViewController != nil { return vc }
                current = vc.parent
            }
            return nil
        }

        /// The navigation controller embedded in this sheet/cover
        /// (if any) — a NavigationStack embeds one as a child of
        /// the hosting controller.
        private func embeddedNavigationController(in root: UIViewController) -> UINavigationController? {
            for child in root.children {
                if let nav = child as? UINavigationController { return nav }
                if let found = embeddedNavigationController(in: child) { return found }
            }
            return nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIScreenEdgePanGestureRecognizer,
                  let target = presentedViewController() else { return false }
            // A pushed subpage owns the edge swipe: the navigation
            // controller's interactive pop gesture pops it. This
            // dismiss only fires on the sheet/cover's root page.
            if let nav = embeddedNavigationController(in: target), nav.viewControllers.count > 1 {
                return false
            }
            // A drag-consuming control under the touch keeps it —
            // a plain button does not block the edge swipe
            // (build 124; see `edgeSwipeBlockedByControl`).
            let point = pan.location(in: target.view)
            if edgeSwipeBlockedByControl(in: target.view, at: point) { return false }
            return true
        }

        @objc private func handleEdgePan(_ gesture: UIScreenEdgePanGestureRecognizer) {
            guard gesture.state == .ended else { return }
            // A real swipe, not a tap-and-wobble at the edge
            // (build 124 — same 60pt bar as the pop fallback, so
            // a stray touch on a form sheet cannot dismiss it).
            guard let target = presentedViewController(),
                  gesture.translation(in: target.view).x > 60 else { return }
            // A back step, when the sheet has one (a sub-flow) —
            // otherwise dismiss the sheet/cover.
            if let onBack {
                onBack()
            } else {
                target.dismiss(animated: true)
            }
        }
    }
}

// MARK: - Expand / collapse animation

// Expand/collapse is INSTANT — no animation at all (owner
// decision, Nov 15, 2026 — build 34). The shared ExpandAnimation
// (0.25s easeInOut, .move transition) is deleted: the no-fade
// height-only version from build 32 was still ugly, because the
// problem was the motion itself — the row growing and the list
// below it jumping — not the fade. Tap a row or card and it just
// opens or closes immediately: no motion, no fade, no slide, no
// spring. Do NOT reintroduce an expand/collapse animation.
// (Sheets keep the system presentation animation; sync spinners,
// loader rings, and toasts keep theirs — those are not
// expand/collapse.)

// MARK: - Toast

/// Transient popup notification (owner, Nov 20, 2026 — build 50):
/// a nicer-looking popup, NOT a blocking modal and NOT a centered
/// box (centered toasts were "horrendous"). A status icon leads —
/// green check for success, red X for error, blue info for info —
/// then the message, with an X in the top corner to close early.
/// Success is the Posted badge treatment (light green #dcfce7 /
/// dark green #166534), errors are soft red, info is brand blue.
/// Auto-dismiss 4s (ToastStyle.autoDismissSeconds); tap dismisses
/// sooner — the overlay's tap-anywhere background also dismisses
/// it. A compact pill, ONE LINE ONLY (owner, Dec 1, 2026 — the
/// old full-width banner wrapped to 2–3 lines and read too wide
/// and too thick): the pill hugs its message, truncating what
/// does not fit, with slimmer vertical padding and side margins
/// so it never runs edge-to-edge. The longest copies are trimmed
/// to fit one line where possible; the rest truncate.
public struct ToastBanner: View {
    public let toast: Toast
    public let onDismiss: () -> Void
    /// Reports the visible pill's frame in global coordinates
    /// (owner, Dec 14, 2026 — back buttons dead while a toast
    /// was up). The banner's LAYOUT frame spans the full width
    /// (the maxWidth frame + side padding below), and the toast
    /// window used that whole strip as its hit area, so the
    /// transparent ends of the strip swallowed taps meant for
    /// the back/X button underneath. Only the pill itself may
    /// take touches; everything else passes through.
    public let onPillFrame: ((CGRect) -> Void)?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    public init(
        toast: Toast,
        onDismiss: @escaping () -> Void,
        onPillFrame: ((CGRect) -> Void)? = nil
    ) {
        self.toast = toast
        self.onDismiss = onDismiss
        self.onPillFrame = onPillFrame
    }

    /// Whether a touch at `point` (window coordinates) belongs
    /// to the toast: only inside the visible pill. A zero pill
    /// frame (not yet laid out, or toast gone) takes nothing.
    public static func pillContains(_ point: CGPoint, pillFrame: CGRect) -> Bool {
        !pillFrame.isEmpty && pillFrame.contains(point)
    }
    /// Banner background + text by kind, straight from the
    /// `ToastStyle` spec — the ONE source of truth, so the banner
    /// can never drift from it again (build 33: the banner had its
    /// own success colour, solid #22c55e with white text, while the
    /// spec said the Posted badge treatment #dcfce7 / #166534).
    /// Dark theme (owner, Nov 29, 2026): the adaptive Color API,
    /// not the hex strings — the hexes are the light values only.
    private var bannerBackground: Color {
        ToastStyle.background(for: toast.kind)
    }
    private var bannerText: Color {
        ToastStyle.text(for: toast.kind)
    }
    /// The leading status icon: a green check for success, a red X
    /// for error, a blue info mark for info (owner, Nov 20, 2026).
    private var iconName: String {
        switch toast.kind {
        case .success: return "checkmark.circle.fill"
        case .error: return "xmark.circle.fill"
        case .info: return "info.circle.fill"
        }
    }
    public var body: some View {
        HStack(alignment: toast.kind == .error ? .top : .center, spacing: 10) {
            Image(systemName: iconName)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(bannerText)
                .accessibilityHidden(true)
            // Success/info: one line only (owner, Dec 1, 2026).
            // Errors wrap to the FULL message (owner, Dec 31,
            // 2026 — a sync error truncated with an ellipsis
            // could not be read at all). Never truncate an error.
            Text(toast.message)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(bannerText)
                .lineLimit(toast.kind == .error ? nil : 1)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: toast.kind == .error ? .infinity : nil, alignment: .leading)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(bannerText.opacity(0.7))
                    // Owner, Nov 30, 2026 (whole-app audit): the
                    // banner's own X gets the same 44×44 hit area
                    // as every other glyph button — the 12pt glyph
                    // + 6pt padding was a ~24pt tap target. The
                    // glyph itself is unchanged.
                    .hitArea44()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 14)
        .background(bannerBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(
                    toast.kind == .error ? DesignTokens.errorBorder : Color.clear,
                    lineWidth: 1
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 20))
        // Hit shape is the pill, never the full-width layout
        // frame below (owner, Dec 14, 2026): in the Funds /
        // Settings overlays the transparent ends of the strip
        // otherwise sit over the header's back/X button and
        // swallow its taps for the toast's whole 4 seconds.
        .contentShape(RoundedRectangle(cornerRadius: 20))
        // Tap the pill itself to dismiss (owner, Dec 15, 2026 —
        // page froze after toasts): dismissal lives on the pill
        // only. The old tap-anywhere simultaneous DragGesture
        // (minimumDistance 0) sat on every page competing with
        // scrolls and taps for the toast's whole life.
        .onTapGesture { onDismiss() }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
            onPillFrame?(frame)
        }
        .shadow(color: Color.black.opacity(0.15), radius: 8, x: 0, y: 4)
        // Sized to its content (up to the 600pt iPad column),
        // never a thin strip and never edge-to-edge: the side
        // margins keep the pill off the screen edges.
        .frame(maxWidth: horizontalSizeClass == .regular ? 600 : .infinity)
        .padding(.horizontal, 16)
    }
}

/// The toast's own window (owner, Dec 2, 2026 — the toast rendered
/// BEHIND an open sheet: the shell-root overlay lived in the
/// presenting view's hierarchy, and a sheet or full-screen cover
/// presents above it, so a confirmation fired from inside a sheet
/// — the Tzedaka "Recorded a $50.00 donation." — sat dimmed behind
/// the sheet. The whack-a-mole fix — an overlay attached inside
/// every sheet and cover — is gone: the toast now renders in its
/// own UIWindow above every window the app owns, so it is always on
/// top of sheets, covers, popups and alerts. The window never takes
/// touches: it passes them through everywhere except on the banner
/// itself, so the page underneath stays fully usable while a toast
/// is up (the build 127 freeze fix stands — no full-screen tap
/// catcher). Dismissal is the banner's X, a tap anywhere on the
/// page (the overlay's simultaneous gesture, still attached where
/// the toast is driven), or the 4s auto-dismiss.
@MainActor
public final class ToastWindowPresenter {
    public static let shared = ToastWindowPresenter()

    /// A window above every window the app owns (sheets and covers
    /// present inside the main window, below `.alert`).
    private final class ToastWindow: UIWindow {
        /// The visible pill's frame in window coordinates,
        /// reported by the banner itself — NOT its full-width
        /// layout frame (owner, Dec 14, 2026: the layout strip
        /// spans the screen at header height, so its transparent
        /// ends covered the back/X button and ate its taps).
        /// Touches inside the pill hit the banner; touches
        /// outside it pass through to the app's window below.
        var bannerFrame: CGRect = .zero
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard !isHidden, ToastBanner.pillContains(point, pillFrame: bannerFrame) else { return nil }
            return super.hitTest(point, with: event)
        }
    }

    private var window: ToastWindow?
    private var hostingController: UIHostingController<ToastWindowRootView>?
    private var currentId: UUID?
    private var dismissHandler: (() -> Void)?
    /// Backstop for the modifier's own auto-dismiss: if the view
    /// driving the toast unmounts before the 4 seconds are up, the
    /// window still comes down on its own instead of lingering.
    private var dismissTask: Task<Void, Never>?

    private init() {}

    /// Show a toast in the window, replacing any toast already
    /// showing. The same toast driven twice (the shell root and a
    /// sheet both forward the same `appState.toast`) renders once.
    public func show(_ toast: Toast, onDismiss: @escaping () -> Void) {
        dismissHandler = onDismiss
        guard currentId != toast.id else { return }
        currentId = toast.id
        ensureWindow()
        // The toast window sits outside the SwiftUI root, so the
        // root's preferredColorScheme never reaches it: without
        // this, an app set to Dark on a Light system rendered
        // light-theme toasts (owner, Dec 14, 2026 — white pill
        // over a dark sheet). Applied on every show so an
        // Appearance change takes effect on the next toast.
        window?.overrideUserInterfaceStyle = AppearanceStore.current.uiStyle
        // A new toast starts with no hit area until its pill
        // reports its frame — the previous toast's pill rect
        // must never block the page in the meantime.
        window?.bannerFrame = .zero
        hostingController?.rootView = ToastWindowRootView(
            toast: toast,
            onDismiss: { [weak self] in self?.requestDismiss() },
            onBannerFrame: { [weak self] frame in self?.window?.bannerFrame = frame }
        )
        window?.isHidden = false
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ToastStyle.autoDismissSeconds(kind: toast.kind, message: toast.message)))
            guard !Task.isCancelled else { return }
            self?.requestDismiss()
        }
    }

    /// Hide the window, but only for the toast that is showing — a
    /// stale hide (an earlier toast's auto-dismiss firing after a
    /// newer toast replaced it) must not take the newer toast down.
    public func hide(id: UUID?) {
        guard let id, id == currentId else { return }
        currentId = nil
        dismissHandler = nil
        dismissTask?.cancel()
        dismissTask = nil
        window?.bannerFrame = .zero
        window?.isHidden = true
    }

    private func requestDismiss() {
        dismissHandler?()
    }

    private func ensureWindow() {
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        let window = ToastWindow(windowScene: scene)
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)
        window.backgroundColor = .clear
        let hosting = UIHostingController(rootView: ToastWindowRootView(
            toast: Toast(message: "", kind: .info),
            onDismiss: {},
            onBannerFrame: { _ in }
        ))
        hosting.view.backgroundColor = .clear
        window.rootViewController = hosting
        hostingController = hosting
        self.window = window
    }
}

/// The window's content: the shared banner pinned to the top, over
/// a clear full-screen layer that never takes touches (the window's
/// hitTest passes them through outside the banner).
private struct ToastWindowRootView: View {
    let toast: Toast
    let onDismiss: () -> Void
    let onBannerFrame: (CGRect) -> Void

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                Color.clear
                    .allowsHitTesting(false)
                // The pill reports its own frame; the banner's
                // layout frame spans the full width and must
                // never become the window's hit area (Dec 14,
                // 2026 — dead back buttons under a toast).
                ToastBanner(toast: toast, onDismiss: onDismiss, onPillFrame: onBannerFrame)
                    .padding(.top, proxy.safeAreaInsets.top + 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Drives the current toast at the TOP of any screen, with the
/// 4-second auto-dismiss (ToastStyle.autoDismissSeconds — the one
/// shared value, CLONE_SPEC §2.3). (Owner, Nov 20, 2026 — build 50:
/// the centered popup was "horrendous"; the toast is a top popup
/// now, placed where it looks best — never forced to the bottom,
/// never centered.) A tap anywhere else on the page dismisses it
/// sooner. The toast itself is a small popup, never a modal — it
/// never blocks the page, it just sits on top of it for 4 seconds.
/// (Owner, Nov 30, 2026 — the old full-screen clear tap-catcher
/// DID block the page: it sat on top of everything and swallowed
/// every touch, taps AND scrolls, for the toast's whole 4 seconds,
/// so the screen froze after every resolve. The dismiss tap is
/// now a simultaneous gesture on the content instead — it fires
/// alongside the page's own gestures, so buttons still fire and
/// the page still scrolls underneath the toast.)
/// (Owner, Dec 2, 2026 — the toast rendered BEHIND an open sheet:
/// this modifier used to draw the banner as an overlay in the
/// presenting view's hierarchy, and a sheet or cover presents above
/// it. The banner now renders in its own window
/// (`ToastWindowPresenter`), above every sheet, cover, popup and
/// alert; this modifier only drives it — the gesture and the
/// auto-dismiss below — and draws nothing itself.)
public struct ToastOverlayModifier: ViewModifier {
    @Binding public var toast: Toast?
    public var enabled: Bool
    public init(toast: Binding<Toast?>, enabled: Bool = true) {
        self._toast = toast
        self.enabled = enabled
    }
    public func body(content: Content) -> some View {
        content
            .onAppear {
                if enabled, let toast {
                    ToastWindowPresenter.shared.show(toast) { self.toast = nil }
                }
            }
            .onChange(of: toast) { oldValue, newValue in
                guard enabled else { return }
                if let newValue {
                    ToastWindowPresenter.shared.show(newValue) { toast = nil }
                } else {
                    ToastWindowPresenter.shared.hide(id: oldValue?.id)
                }
            }
            .task(id: toast?.id) {
                guard enabled, let toast else { return }
                try? await Task.sleep(for: .seconds(ToastStyle.autoDismissSeconds(kind: toast.kind, message: toast.message)))
                if self.toast?.id == toast.id { self.toast = nil }
            }
    }
}

public extension View {
    func toastOverlay(_ toast: Binding<Toast?>, enabled: Bool = true) -> some View {
        modifier(ToastOverlayModifier(toast: toast, enabled: enabled))
    }

    /// Main tab content width (build 36, owner Nov 16, 2026 — iPad):
    /// on iPad (regular size class) the tabs read as a centered
    /// 900pt column — clearly wider than the 600pt sheet columns
    /// used elsewhere on iPad, and never stretched edge-to-edge on
    /// a wide screen. On iPhone (compact) the content stays
    /// full-width, unchanged.
    func mainContentWidth(horizontalSizeClass: UserInterfaceSizeClass?) -> some View {
        frame(maxWidth: horizontalSizeClass == .regular ? 900 : .infinity)
    }

    /// Popup/sheet content width (owner, Dec 17, 2026 — popup
    /// audit). The old pin, `frame(width: horizontalSizeClass ==
    /// .regular ? 600 : nil)`, never fired inside a presented
    /// sheet: an iPad sheet is COMPACT width even though the
    /// presenting page is regular (builds 171–172, the
    /// money-move strip), so a `.presentationSizing(.fitted)`
    /// sheet measured the content's narrow ideal width — a
    /// ScrollView's ideal width is near zero — and rendered a
    /// skinny column with the text wrapping vertically (the
    /// Connections section). This frame needs no size class:
    /// a fitted sheet measuring the ideal size gets `width`,
    /// a detent/cover proposing less (390pt iPhone, ~540pt
    /// iPad sheet) is filled exactly, and a wider proposal
    /// (iPad full-screen cover) caps at `width`, centred.
    func popupSheetWidth(_ width: CGFloat = 600) -> some View {
        frame(idealWidth: width, maxWidth: width)
    }
}

/// One pending money confirm, identified by its amount, so a
/// confirm alert/dialog presents from the ITEM itself
/// (`.alert(presenting:)` / `appConfirmDialog(item:)`) instead
/// of a boolean flag set in the same tap as the amount — the
/// boolean form can capture the old nil amount and present a
/// blank or $0 confirm (the Dec 16, 2026 blank-popup class).
public struct PendingCentsConfirm: Identifiable, Equatable {
    public let cents: Int
    public var id: Int { cents }
    public init(cents: Int) { self.cents = cents }
}

// MARK: - Choice dialog
//
// App-styled choice dialog (owner, Nov 24, 2026 — build 74):
// system alerts render both buttons blue (`.default` + `.cancel`
// are the same blue), so every two-button confirmation uses this
// instead: a centred white card over a dim background, presented
// as a full-screen cover with a clear background (so it works
// from any view, like `.alert`), with the primary action solid
// blue (or soft-red for a destructive action) and the secondary
// grey — never two buttons in the same colour. A single-button
// dialog (secondaryTitle nil) renders one full-width primary.
// Informational confirmations are the top toast, not this dialog.
// The card sits in a ScrollView so a dialog with a field (the
// override-reason field) still clears the keyboard. Taps outside
// the card do nothing — a choice dialog needs a button, like the
// system alert it replaces.

/// One choice dialog: title + message + primary / secondary
/// buttons, rendered as a centred white card.
public struct AppConfirmDialog: View {
    public enum Tone { case primary, destructive }

    public struct Config {
        public var title: String
        public var message: String
        public var primaryTitle: String
        public var tone: Tone
        /// Nil renders a single full-width primary button.
        public var secondaryTitle: String?
        public var onPrimary: () -> Void
        public var onSecondary: (() -> Void)?
        /// Optional extra content between the message and the
        /// buttons (e.g. a reason field) — nil for a plain confirm.
        public var extra: AnyView?

        public init(title: String, message: String, primaryTitle: String, tone: Tone = .primary, secondaryTitle: String? = "Cancel", onPrimary: @escaping () -> Void, onSecondary: (() -> Void)? = nil, extra: AnyView? = nil) {
            self.title = title
            self.message = message
            self.primaryTitle = primaryTitle
            self.tone = tone
            self.secondaryTitle = secondaryTitle
            self.onPrimary = onPrimary
            self.onSecondary = onSecondary
            self.extra = extra
        }
    }

    let config: Config
    let onDismiss: () -> Void

    public init(config: Config, onDismiss: @escaping () -> Void) {
        self.config = config
        self.onDismiss = onDismiss
    }

    public var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .center) {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                ScrollView {
                    VStack {
                        Spacer(minLength: 0)
                        card
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: geometry.size.height)
                }
            }
        }
        .presentationBackground(.clear)
        // Build 75 (audit — back+swipe gap): swipe-right
        // dismisses the dialog, matching the Cancel button.
        // No back button is added: the Cancel button is the
        // dialog's dismiss control, and an X would duplicate
        // it on a small card — see BUILD75-AUDIT.md.
        .sheetSwipeBack()
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(TitleCase.apply(to: config.title))
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(DesignTokens.ink)
            Text(config.message)
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.ink)
            if let extra = config.extra {
                extra
            }
            // Build 164 (owner, Dec 14, 2026): dialog buttons
            // one line only, same size, distinct colours —
            // labels scale down instead of wrapping.
            HStack(spacing: 12) {
                Button {
                    config.onPrimary()
                    onDismiss()
                } label: {
                    Text(TitleCase.apply(to: config.primaryTitle))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .buttonStyle(AppConfirmPrimaryButtonStyle(tone: config.tone))
                if let secondaryTitle = config.secondaryTitle {
                    Button {
                        config.onSecondary?()
                        onDismiss()
                    } label: {
                        Text(TitleCase.apply(to: secondaryTitle))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .buttonStyle(TertiaryButtonStyle())
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
        .fundCardShadow()
        .padding(.horizontal, 20)
        .frame(maxWidth: 480)
    }
}

/// The dialog's primary button: solid brand blue, or the soft-red
/// delete treatment (the FundsDangerButton colours — soft-red bg
/// #fef2f2, red text #dc2626) for a destructive action. Same
/// size/shape as PrimaryButtonStyle.
private struct AppConfirmPrimaryButtonStyle: ButtonStyle {
    let tone: AppConfirmDialog.Tone
    func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(tone == .destructive ? DesignTokens.errorText : .white)
            .padding(.vertical, 13)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity)
            // Dark theme (owner, Nov 29, 2026): the non-destructive
            // button carries white text, so it takes the fixed
            // primary fill — white on the lightened dark-mode
            // primary would fail contrast.
            .background(tone == .destructive ? DesignTokens.errorBackground : DesignTokens.primaryFill)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

public extension View {
    /// Present the app-styled choice dialog (see AppConfirmDialog).
    func appConfirmDialog(isPresented: Binding<Bool>, title: String, message: String, primaryTitle: String, tone: AppConfirmDialog.Tone = .primary, secondaryTitle: String? = "Cancel", extra: AnyView? = nil, onPrimary: @escaping () -> Void, onSecondary: (() -> Void)? = nil) -> some View {
        fullScreenCover(isPresented: isPresented) {
            AppConfirmDialog(
                config: AppConfirmDialog.Config(title: title, message: message, primaryTitle: primaryTitle, tone: tone, secondaryTitle: secondaryTitle, onPrimary: onPrimary, onSecondary: onSecondary, extra: extra),
                onDismiss: { isPresented.wrappedValue = false }
            )
        }
    }

    /// Item-driven variant — mirrors `.alert(item:)`: while the
    /// item is non-nil the dialog shows, built from that item.
    /// Dismissal clears the item ONLY if it is still the item the
    /// dialog opened for — a primary action that advances the
    /// state machine (e.g. delete step one → step two, by setting
    /// a new alert value) must not have its next step wiped by
    /// the dismiss that follows it.
    func appConfirmDialog<Item: Identifiable>(item: Binding<Item?>, config: @escaping (Item) -> AppConfirmDialog.Config) -> some View {
        fullScreenCover(item: item) { value in
            AppConfirmDialog(
                config: config(value),
                onDismiss: { if item.wrappedValue?.id == value.id { item.wrappedValue = nil } }
            )
        }
    }
}

// MARK: - Cards

/// Standard white card: radius 12, hairline shadow (styles.css:388;
/// build 64, P-3 — one radius system: cards 12pt everywhere).
public struct Card<Content: View>: View {
    public let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public var body: some View {
        content
            .padding(16)
            .background(DesignTokens.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: Color(red: 16 / 255, green: 24 / 255, blue: 40 / 255, opacity: 0.05),
                    radius: 2, x: 0, y: 1)
    }
}

// MARK: - Fund cards (build 41)
//
// Fund-card lift (owner, Nov 16, 2026 — build 41: "These need to
// be much bigger and look like cards.. a small shadow below each
// card.."). ONE shared value so the Home hero + stat cards and the
// Funds page's FundsExpandableCard all lift identically — the
// shadow is the card look, not a per-screen tweak. Small and soft
// (10% black, 8pt blur, 4pt down): clearly visible against the
// page, never heavy. The older hairline shadow above (5%, radius
// 2, y 1) is invisible against the page — that is why the build-33
// outer wrapper was dropped — so fund cards do NOT reuse it.
// Applied to the clipped card container, AFTER the clip, so the
// shadow follows the card's rounded corners.
public extension View {
    func fundCardShadow() -> some View {
        shadow(color: Color.black.opacity(0.10), radius: 8, x: 0, y: 4)
    }
}


// MARK: - Loading skeletons + empty placeholders
//
// ONE loading language (owner direction, Nov 12 2026 — umbrella for
// audit items H-P2-5, F-P2-13, H-P1-4, S-P1-2): every loading state
// is a shimmer skeleton shaped like the loaded content (same rows,
// same sizes, so no layout jump), never a spinner mixed in, never a
// "Loading…" text line, never a "—" dash while loading. A failed
// load is a third, distinct state — a short plain error line +
// retry (ErrorBox + Try Again), never a skeleton, never a bare
// dash, never a false empty state. An empty / no-value face is a
// muted placeholder in the value's own size and position (a static
// grey block, or the words "Not set" in muted regular type where
// the value is genuinely unset) — never a bare bold "—" in amount
// type, never a sentence in amount type.

// MARK: - Stat-card themes (owner direction, Nov 12 2026;
// the coloured-outline design (Charity green / Extra Fund
// amber / Debt muted red / Spending blue, 2px on a white card)
// was SUPERSEDED Nov 16, 2026 (owner choice, Mockup C): the
// outlines did not fit the branding and the thin lines read
// cheap/childish. Each fund is now a SECTION with a COLOURED
// BANNER — the banner holds the icon, name and amount in white,
// and the detail below it sits on plain white, with no outline
// or border anywhere. The Home + Funds cards share ONE theme
// each (same banner colour, icon, amount size on both screens).
// While loading the banner is a muted grey block with grey
// skeleton faces — no colour until the numbers arrive.

/// The shared banner identity of a fund section.
public enum StatCardTheme {
    case charity
    case fund
    /// Carried Debt (build 29): black ink banner.
    case debt
    /// Spending (build 30): the weekly budget fund — the base
    /// allowance lives here. DEEP blue banner #1d4ed8 with WHITE
    /// text since build 46 (owner, Nov 18, 2026 — the light blue
    /// #60a5fa banner from build 43 was "a new/medium blue, not
    /// the dark blue from the branding": the header goes back to
    /// the brand dark blue — DesignTokens.deep, the Income colour
    /// and the build-39 Spending banner — with white text on it,
    /// as Mockup C originally had it. White on #1d4ed8 reads
    /// ~5.9:1. Deep — not primary #2f6bff — so Spending stays the
    /// darkest fund header on both the Home hero and the Funds
    /// page).
    case spending

    /// Banner colour of the fund section — the 3-BUTTON SCHEME
    /// (owner, Nov 16, 2026 — build 41: "The 3 card header bars
    /// should be the same color as the 3 buttons schem we have").
    /// The three visible fund headers use the three button
    /// colours, one system — as build 41 set them, except Spending
    /// (build 46, owner Nov 18, 2026: the build-43 light blue
    /// #60a5fa was the wrong blue, so Spending leaves it for DEEP
    /// blue #1d4ed8, the Income colour; Charity stays PALE #bfdbfe,
    /// Extra Fund TERTIARY grey #e5e7eb). Carried Debt keeps black
    /// ink #0f172a (the owner said three bars — the debt card is
    /// not one of them).
    /// History: build 38 corrected the Mockup C assignment, build
    /// 39 refined it ("Coloring still doesn't look great") to
    /// Spending deep blue #1d4ed8, Charity MID blue #3b82f6, Extra
    /// Fund MUTED grey #6b7280 with white text on all four — the
    /// owner then said the Savings grey was "way too dark.. not our
    /// brand" and asked for the button scheme instead, so build 41
    /// replaces those three banner colours. Build 43 lightened
    /// Spending to #60a5fa for black header text; build 46 returns
    /// it to deep #1d4ed8 with white text. The green (#16a34a) /
    /// amber (#d97706) / muted-red (#991b1b) outlines are gone from
    /// the fund cards.
    /// Build 48 (owner, Nov 19, 2026 — "the Savings card on Home
    /// is still grey"): Savings leaves the tertiary grey for its
    /// own colour, the fund amber #b45309 (`fundDeep` — the Extra
    /// Fund's historical deep colour, kept in DesignTokens and
    /// pinned by a smoke test). Grey is not a fund colour; the
    /// Savings header is now amber on Home AND on the Funds page
    /// (both read this one theme), with white text on it (~5:1).
    /// SUPERSEDED build 56 (owner, Nov 22, 2026): the brown/rust
    /// is NOT in the branding — Savings goes back to the brand
    /// grey, MUTED #6b7280, on Home AND on the Funds page (both
    /// read this one theme), with white text on it (~4.8:1).
    /// The brown #b45309 (`fundDeep`) stays in DesignTokens as a
    /// FUTURE candidate for the Spending fund colour — the owner
    /// likes it for Spending — but is NOT applied anywhere now;
    /// Spending stays deep blue #1d4ed8.
    /// SUPERSEDED build 57 (owner, Nov 22, 2026 — "This grey
    /// isn't bad but it's not the one from our branding"): the
    /// muted #6b7280 is secondary-text grey, NOT the brand grey.
    /// The brand grey is the TERTIARY grey #e5e7eb — the third
    /// button colour in the build-41 3-button scheme the fund
    /// headers follow (primary blue / pale / tertiary grey). So
    /// Savings is back to tertiary #e5e7eb, with INK text on it
    /// (white is unreadable on a light banner — same as the pale
    /// Charity banner). The muted #6b7280 stays as the Savings
    /// glyph and number — the readable grey on white — and the
    /// brown #b45309 stays a future Spending candidate.
    public var banner: Color {
        switch self {
        case .charity: return DesignTokens.pale
        case .fund: return DesignTokens.tertiary
        case .debt: return DesignTokens.ink
        // Dark theme (owner, Nov 29, 2026): the banner is a FILL
        // with white text, so it takes the fixed deep fill — white
        // on the lightened dark-mode `deep` would fail contrast.
        case .spending: return DesignTokens.deepFill
        }
    }

    /// Text colour on the banner — per theme now (owner, Nov 16,
    /// 2026 — build 41, updated build 43, updated build 46, updated
    /// build 48, updated build 56, updated build 57): WHITE on the
    /// dark banners (Debt ink, Spending deep #1d4ed8 — white on deep
    /// reads ~5.9:1), INK on the light banners — Charity pale
    /// #bfdbfe (white text is unreadable on it, ~1.6:1; ink reads
    /// ~12:1) and Savings tertiary #e5e7eb (build 57 — white on the
    /// light brand grey is unreadable; ink, like the tertiary
    /// button's own ink text). The title and amount are large bold
    /// text. (Build 39 had white on all four — the build-39 banners
    /// were all dark enough for it; the build-41 light banners are
    /// not. Build 48 moved Savings off the light tertiary grey onto
    /// amber, so it takes white text too; build 56 moves it back to
    /// the brand grey, keeping white text; build 57 corrects the
    /// grey to tertiary #e5e7eb, which takes INK text.)
    public var onBanner: Color {
        switch self {
        case .charity, .fund: return DesignTokens.ink
        // Dark theme (owner, Nov 29, 2026): the Debt banner is
        // `ink`, which is white in Dark Mode — so its text takes
        // `background` (white in Light Mode, black in Dark Mode),
        // the inverse of ink, and stays readable on the banner in
        // both modes. Spending keeps white on the fixed deep fill.
        case .debt: return DesignTokens.background
        case .spending: return .white
        }
    }

    /// Icon colour on the WHITE disc in the header. The icon
    /// cannot be the banner colour on the light banners — pale
    /// #bfdbfe on white is invisible — so each fund keeps a
    /// readable glyph: Spending PRIMARY #2f6bff (the strong brand
    /// blue — it still reads on the white disc; the banner is deep
    /// #1d4ed8 again since build 46, and the primary glyph reads
    /// on white against it), Charity MID blue #3b82f6 (its
    /// build-39 banner — the charity blue identity, 3.7:1 on
    /// white), Extra Fund MUTED grey #6b7280 — ~4.8:1 on white
    /// (build 57: the banner is the tertiary grey #e5e7eb, which
    /// would be invisible on the white disc, so the glyph keeps
    /// the readable muted grey; the build-48 amber #b45309 is kept
    /// as a future Spending candidate, not applied), Debt ink.
    public var glyph: Color {
        switch self {
        case .charity: return DesignTokens.mid
        case .fund: return DesignTokens.muted
        case .debt: return DesignTokens.ink
        case .spending: return DesignTokens.primary
        }
    }

    // NOTE (owner, Nov 14, 2026 — "too much colors", and Nov 16,
    // 2026 — banners): there is deliberately NO deep amount/icon
    // colour on this theme any more. The old `deep` property
    // (charity #15803d, fund #b45309) coloured the amount and
    // icon; the banner now carries the colour instead, and the
    // amount/icon/chevron inside it are white. The hex tokens stay
    // in DesignTokens (the widget still uses charityDeep; a smoke
    // test pins fundDeepHex).

    /// The card's number colour on the white card BODY (build 46 —
    /// the simpler Home, owner Nov 18, 2026: "number colour =
    /// header colour"). The number is the same colour family as
    /// the header, at a depth that reads well on white: Spending
    /// the brand dark blue #1d4ed8 (its banner, 5.9:1 on white),
    /// Tzedaka the primary blue #2f6bff (4.4:1), Savings the
    /// muted grey #6b7280 — ~4.8:1 (build 57: the banner is the
    /// tertiary grey #e5e7eb, which would be invisible on white,
    /// so the number keeps the readable muted grey; the build-48
    /// amber #b45309 is kept as a future Spending candidate, not
    /// applied), Overspent (Past) ink #0f172a.
    /// The CLASSIC Home keeps its all-ink numbers — this colour
    /// applies in the simple layout AND on the Funds page body
    /// (build 50: the Funds amount moved off the banner into the
    /// white body, so it takes this colour there). An over-budget
    /// Spending amount is
    /// NOT this colour: it stays `heroOverBudget` red #991b1b, so
    /// the over-budget signal is never lost.
    public var number: Color {
        switch self {
        case .charity: return DesignTokens.primary
        case .fund: return DesignTokens.muted
        case .debt: return DesignTokens.ink
        case .spending: return DesignTokens.deep
        }
    }

    /// SF Symbol for the card. There is no piggy-bank symbol, so
    /// Extra Fund uses a banknote; Charity uses a giving glyph.
    /// NOTE (build 17): the owner asked for a giving hand, but
    /// NEITHER "handshake.fill" NOR the unfilled "handshake"
    /// resolves — UIImage(systemName:) returned nil for both on
    /// iOS 18.5 (runs 43356758932 and 43365940363), while
    /// "banknote.fill" on the adjacent line resolved fine both
    /// times, so the handshake glyph is simply not available as a
    /// system symbol here. The fallback is a gift box
    /// ("gift.fill"), which reads as giving. Do not re-try
    /// "handshake" in either form.
    public var iconName: String {
        switch self {
        case .charity: return "gift.fill"
        case .fund: return "banknote.fill"
        case .debt: return "minus.circle.fill"
        case .spending: return "dollarsign.circle.fill"
        }
    }
}

/// Notice-banner slot (owner, Dec 16, 2026 — banners arrived
/// after the page loaded and bumped everything below them down,
/// "ugly/unprofessional"): Home's tail banners (unlinked refund,
/// money-move, late-charge, over-cap, surplus, Gmail) and the
/// Transactions Needs Review banner all depend on best-effort
/// fetches that deliberately do NOT gate the page reveal (speed,
/// Dec 15, 2026), so each one used to insert itself above
/// already-visible content when its fetch landed.
///
/// The slot fixes the layout, not the timing — nothing waits:
/// while the banner state for this load is still unknown, the
/// slot reserves the height the banner stack had when it last
/// settled (persisted per household, `BannerSlotCache`), drawn
/// as a banner-shaped skeleton. When the state settles, the real
/// banner swaps into the same height (no movement), or the slot
/// collapses in one short animation. A household known to have
/// no banner reserves nothing, so the common no-banner page is
/// byte-identical to before; a genuinely new banner then
/// animates in smoothly instead of bumping. Only a first-ever
/// load (no cached decision) reserves the standard one-banner
/// height, and only until that first settle records the truth.
public enum BannerSlot {

    /// What the slot draws right now.
    public enum Content: Equatable {
        /// No slot at all — no height, no stack spacing.
        case none
        /// Banner-shaped skeleton at exactly this height.
        case reserved(height: CGFloat)
        /// The real banner(s), at their natural height.
        case banner
    }

    /// One Home notice banner: 12pt padding top/bottom, a 14pt
    /// semibold title line, 4pt gap, and the 13pt detail wrapping
    /// to two lines (24 + 17 + 4 + 32 ≈ 77). The first-load
    /// reserve only; the settled height is measured and cached.
    public static let homeStandardHeight: CGFloat = 78

    /// The Transactions Needs Review banner: 12pt padding
    /// top/bottom, a 15pt bold title line, 1pt gap, one 13pt
    /// subtitle line (24 + 18 + 1 + 16 = 59). The first-load
    /// reserve only; the settled height is measured and cached.
    public static let transactionsStandardHeight: CGFloat = 59

    /// The slot decision. `isSettled` — the banner state for
    /// this load is known (Home's tail groups have all landed,
    /// or Review has loaded once). `cachedHeight` — the last
    /// settled height: nil = never recorded, 0 = settled with
    /// no banner, > 0 = settled with a banner stack that tall.
    public static func content(
        isSettled: Bool,
        hasBanner: Bool,
        cachedHeight: CGFloat?,
        standardHeight: CGFloat
    ) -> Content {
        if isSettled {
            return hasBanner ? .banner : .none
        }
        guard let cachedHeight else {
            return .reserved(height: standardHeight)
        }
        return cachedHeight > 0 ? .reserved(height: cachedHeight) : .none
    }

    /// A persisted height is trusted only inside a sane range:
    /// a corrupt or stale value must never reserve a screenful
    /// of skeleton. nil stays nil (unknown), 0 stays 0 (known
    /// no banner) — the two must never collapse into each other.
    public static func sanitized(_ raw: Double?) -> CGFloat? {
        guard let raw, raw.isFinite, raw >= 0 else { return nil }
        return CGFloat(min(raw, 480))
    }
}

/// Home event-fund slot (owner video, Dec 16, 2026 — Home
/// still jumped ~16pt about a second after launch): while the
/// active-fund fetch was in flight with a last-known count of
/// ZERO, the slot rendered an empty VStack. An empty stack is
/// still a real child of Home's 16pt-spaced column, so it
/// claimed one spacing slot; when the fetch settled with no
/// funds the slot became EmptyView, the spacing collapsed, and
/// Past Weeks + Recent Transactions jumped up 16pt. The slot
/// must be NOTHING — no stack, no spacing — whenever there is
/// nothing to draw, loading or settled.
public enum HomeEventFundSlot {
    public enum Content: Equatable {
        case none
        case skeleton(count: Int)
        case cards
    }
    public static func content(visibleCount: Int, loaded: Bool, lastKnownCount: Int) -> Content {
        if visibleCount > 0 { return .cards }
        if !loaded && lastKnownCount > 0 { return .skeleton(count: lastKnownCount) }
        return .none
    }
}

/// The last settled banner-slot height, persisted per household
/// in UserDefaults (like Home's last-known fund count): the
/// next cold load reserves exactly the space the banner stack
/// took last time, so the swap to the real banner moves
/// nothing. Absent key = unknown; stored 0 = known no banner.
public enum BannerSlotCache {
    public static func load(key: String) -> CGFloat? {
        guard UserDefaults.standard.object(forKey: key) != nil else { return nil }
        return BannerSlot.sanitized(UserDefaults.standard.double(forKey: key))
    }

    public static func save(key: String, height: CGFloat) {
        guard let sanitized = BannerSlot.sanitized(Double(height)) else { return }
        UserDefaults.standard.set(Double(sanitized), forKey: key)
    }
}

/// Reports the real banner stack's laid-out height so the
/// settled height can be cached for the next load's reserve
/// (see `BannerSlot`). Default 0 = no banner in the slot.
public struct BannerSlotHeightKey: PreferenceKey {
    public static var defaultValue: CGFloat = 0
    public static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The reserved slot while banner state loads: a banner-shaped
/// skeleton (info fill, title + detail bars) at EXACTLY the
/// reserved height, so the content below sits where it will sit
/// when the real banner swaps in. Not tappable — it is loading
/// language, and it leaves the moment the state settles.
public struct BannerSlotSkeleton: View {
    public let height: CGFloat

    public init(height: CGFloat) {
        self.height = height
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SkeletonTextBar(fraction: 0.55, height: 14)
            SkeletonTextBar(fraction: 0.85, height: 12)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
        .background(DesignTokens.infoBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(DesignTokens.primary.opacity(0.35), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityHidden(true)
    }
}

/// One shimmer skeleton block: a muted grey rounded rectangle with
/// a soft white sweep travelling across it. Size it to the loaded
/// content it stands in for (same width/height), so the card holds
/// its size while loading. `animated: false` renders the same block
/// static — the muted placeholder used for a failed or empty value
/// face, which must NOT shimmer (a failed load is not a loading
/// state).
public struct SkeletonBlock: View {
    public let width: CGFloat?
    public let height: CGFloat
    public let cornerRadius: CGFloat
    public let animated: Bool
    @State private var sweep: CGFloat = -1.2

    public init(width: CGFloat? = nil, height: CGFloat, cornerRadius: CGFloat = 6, animated: Bool = true) {
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
        self.animated = animated
    }

    public var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(DesignTokens.skeleton)
            .frame(width: width, height: height)
            .overlay {
                if animated {
                    GeometryReader { geometry in
                        LinearGradient(
                            colors: [.white.opacity(0), .white.opacity(0.75), .white.opacity(0)],
                            startPoint: .leading, endPoint: .trailing
                        )
                        .frame(width: geometry.size.width * 0.55)
                        .offset(x: sweep * geometry.size.width * 1.55)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                }
            }
            .onAppear {
                guard animated else { return }
                withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) {
                    sweep = 1.2
                }
            }
            .accessibilityHidden(true)
    }
}

/// Skeleton rows that fill the visible page (owner, Nov 26, 2026 —
/// skeletons must fill the whole visible page, never a few rows
/// floating in empty space). `rowHeight` is one loaded row's full
/// height in points (content + vertical padding + divider);
/// `above` is the height of the page content above the list
/// (title, headers, explainer, card chrome). The count is computed
/// from the screen height so it fills on every device — a fixed
/// representative count (2 member rows, 3 expense rows) left the
/// page looking empty. Rounded up so the last row reaches the
/// bottom of the screen; the skeleton→content swap may still
/// change height when the real content is shorter — that one-time
/// swap is accepted, the loading state itself must not look empty.
public enum SkeletonFill {
    public static func rows(rowHeight: CGFloat, above: CGFloat) -> Int {
        let visible = UIScreen.main.bounds.height - above
        return max(3, Int(ceil(visible / rowHeight)))
    }
}

/// One skeleton text bar sized as a FRACTION of its container's
/// width (owner, Dec 14, 2026 — Review skeletons looked "small
/// and thin", clustered at the left with the right side empty:
/// the bars were fixed 150–240pt widths, which fill an iPhone
/// card but only a quarter of an iPad one). A bar standing in
/// for a line of loaded text that spans its card must scale
/// with the card, so its width is a fraction of the available
/// width, never a fixed point width. Use inside a VStack (or a
/// column that itself takes the available width); the bar takes
/// the full proposed width and draws `fraction` of it, leading
/// aligned. Fixed-width `SkeletonBlock` stays right for blocks
/// that mirror a fixed-size loaded element (icon, amount,
/// button, count).
public struct SkeletonTextBar: View {
    public let fraction: CGFloat
    public let height: CGFloat
    public let cornerRadius: CGFloat
    public let animated: Bool

    public init(fraction: CGFloat, height: CGFloat, cornerRadius: CGFloat = 6, animated: Bool = true) {
        self.fraction = fraction
        self.height = height
        self.cornerRadius = cornerRadius
        self.animated = animated
    }

    public var body: some View {
        GeometryReader { geometry in
            SkeletonBlock(
                width: geometry.size.width * min(max(fraction, 0), 1),
                height: height,
                cornerRadius: cornerRadius,
                animated: animated
            )
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Shimmer skeleton of one transaction row (40pt icon + two text
/// lines + amount), matching the loaded Home Recent row shape:
/// 40pt icon + 2pt top/bottom padding = 44pt tall, so a skeleton
/// row and a loaded row occupy exactly the same height (owner,
/// Nov 26, 2026 — Home is NOT scrollable; the skeleton and the
/// loaded list must match exactly). Used for the Recent
/// Transactions loading state on Home and the Transactions list
/// loading state (there it sits inside 14pt padding, so the
/// shorter row only makes the skeleton card a little shorter
/// while loading — the list scrolls and the loaded rows replace
/// it).
public struct TransactionRowSkeleton: View {
    public init() {}
    public var body: some View {
        HStack(spacing: 12) {
            SkeletonBlock(width: 40, height: 40, cornerRadius: 20)
            // Fractional widths (owner, Dec 14, 2026): the two
            // text lines scale with the row's width instead of
            // sitting as fixed 150/100pt stubs on a wide screen.
            VStack(alignment: .leading, spacing: 6) {
                SkeletonTextBar(fraction: 0.62, height: 14)
                SkeletonTextBar(fraction: 0.42, height: 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SkeletonBlock(width: 64, height: 16)
        }
        .padding(.vertical, 2)
        .accessibilityHidden(true)
    }
}


// MARK: - Transaction icons / state label
//
// `TransactionIconView` + `StatePill` live in
// Transactions/TransactionIconView.swift (integration, Nov 9, 2026):
// that copy has the size parameter + `TransactionIconLookup` icon
// maps, so the simpler SharedViews copies were deleted. `StatePill`
// is plain grey text (owner, Nov 17, 2026 — build 42, badge
// Version A: no pills, no tint); `SourcePill` was deleted in
// build 42 (the source shows only in the expanded row detail).
// Call sites use `TransactionIconView(merchant:institutionName:)`
// or `StatePill(_ transaction:)`.
