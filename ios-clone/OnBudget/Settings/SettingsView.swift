// STAGE — Settings popup (live web v66, §10).
//
// Build 74 (owner, Nov 24, 2026): Settings is a hub, not one long
// dense page. Owner, Nov 29, 2026: the ENTIRE Settings page is a
// POPUP (a compact fitted sheet sized to its content), not a full
// page — the full page left the hub card filling only the top
// third with empty black space below. The hub is a short list —
// Profile, Household & Members, Connections, Notifications, App,
// Appearance — and tapping a row drills into that section INSIDE
// the popup (the content switches, a back chevron returns to the
// hub). No NavigationStack (a stack reports an unbounded ideal
// height and the fitted sheet renders tall and mostly empty, the
// Nov 14 rule); the open section is a @Binding owned by the shell,
// so the tour can drive it to `.connections` for its Connect
// steps. Daily flows (Home / Transactions / Funds) stay flat;
// Settings is a rarely-visited hub, where a short scannable list
// beats one long page. The section views themselves are unchanged
// — this file only assembles them, owns the shared toast state,
// and renders the popup.
//
// Entry: profile menu → Settings. Hub header is an X (closes the
// popup); a section header is a back chevron (returns to the hub)
// + swipe-right-to-go-back (SheetHeader supplies both).
//
// Subpage map (build 74):
// - Profile — ProfileSettingsView (name, email, password,
//   Face ID / Touch ID unlock, Sign Out, Delete Account).
// - Household & Members — MembersSettingsView (household name,
//   invite code, members, roles, Delete Account).
// - Connections — ConnectedAccountsView (Bank Connection via
//   Plaid) + EmailAlertsView (Gmail connection).
// - Notifications — NotificationsSettingsView (All Notifications
//   + categories).
// - App — ReplayTutorialSettingsCard + PrivacyTermsSettingsCard.
// - Appearance — Light / Dark / System (build 120 dark theme).
//
// The shared toast overlay rides on the popup, so a confirmation
// fired in a section still shows. The shell's separate
// appState.toast attachment is a different binding — do not merge
// them.
//
// (The Budget card moved to the Funds page's Spending fund, build
// 30 — ALL fund settings live there now. Merchant Names is NOT
// here anymore (owner, Nov 15, 2026 — build 34): it moved to the
// Transactions page ("Merchants" chip). Build 43 (owner, Nov 17,
// 2026): Privacy · Terms is its OWN card below the last card, not
// a bare link at the bottom of the Account & Household card —
// on the App subpage it sits below the Replay Tutorial card.)

import SwiftUI
import OnBudgetKit

/// One Settings hub row / subpage. The hub lists these in order;
/// each opens its section inside the popup.
/// The Settings hub's subpages (Nov 26, 2026 — internal, not
/// private: the shell drives the popup's selected section to
/// `.connections` for the tour's Connect steps).
enum SettingsSubpage: Hashable, CaseIterable {
    case profile
    case household
    case connections
    case notifications
    case app
    /// Appearance (owner, Nov 29, 2026): Light / Dark / System,
    /// the dark theme shipped in build 120 and users need a way
    /// to pick it. A hub row like the others — it drills into a
    /// small picker section inside the popup.
    case appearance

    /// Title Case — the hub row label and the subpage title.
    var title: String {
        switch self {
        case .profile: "Profile"
        case .household: "Household & Members"
        case .connections: "Connections"
        case .notifications: "Notifications"
        case .app: "App"
        case .appearance: "Appearance"
        }
    }

    /// One plain line saying what lives behind the row.
    var subtitle: String {
        switch self {
        // Build 163 (Apple 5.1.1(v) rejection): the subtitle names
        // Delete Account, so the hub itself tells the reviewer
        // where account deletion lives.
        case .profile: "Name, email, password, delete account"
        case .household: "Household name, invite code, members"
        case .connections: "Bank and Gmail"
        case .notifications: "Which alerts you get"
        case .app: "Walkthrough, privacy, and terms"
        case .appearance: "Light, dark, or system"
        }
    }

    var accessibilityID: String {
        switch self {
        case .profile: "profile"
        case .household: "household"
        case .connections: "connections"
        case .notifications: "notifications"
        case .app: "app"
        case .appearance: "appearance"
        }
    }

    /// Owner, Nov 27, 2026 (item 6b — the hub "needs more color
    /// and life"): one small coloured icon per row, the Activity
    /// page's pattern (the icon alone carries the colour; titles
    /// stay ink). App palette only — Profile primary blue,
    /// Household deep blue, Connections charity green,
    /// Notifications fund amber, App mid blue, Appearance muted
    /// grey (the half-dark circle reads as light/dark).
    var hubIconName: String {
        switch self {
        case .profile: "person"
        case .household: "person.2"
        case .connections: "link"
        case .notifications: "bell"
        case .app: "info.circle"
        case .appearance: "circle.lefthalf.filled"
        }
    }

    var hubIconColor: Color {
        switch self {
        case .profile: DesignTokens.primary
        case .household: DesignTokens.deep
        case .connections: DesignTokens.charity
        case .notifications: DesignTokens.fund
        case .app: DesignTokens.mid
        case .appearance: DesignTokens.muted
        }
    }
}

/// The fetch-heavy Settings section view models, hoisted to
/// the shell (speed, Dec 15, 2026). They used to be
/// @StateObject inside each section view, so drilling back to
/// the hub — or closing and reopening the popup — destroyed
/// them: every revisit paid skeleton + the full fetch chain
/// again for data loaded seconds earlier. The shell owns this
/// store for the session; each section view model loads once,
/// then serves revisits warm inside its TTL
/// (`loadIfStale`), while mutations and Retry always refetch.
///
/// Profile is deliberately NOT hoisted: it fetches nothing,
/// and its fresh-view-model semantics are load-bearing (the
/// pending-email-confirmation note clears on next open, the
/// password fields must not survive the popup).
///
/// Identity: the store is keyed by household + user + role.
/// A different household, user, or role rebuilds every
/// section view model from the fresh context — warm data can
/// never cross households or leak across sign-out/sign-in.
/// The context's closures route to the shell/app state, so a
/// warm view model's captured context stays valid for the
/// same identity; display snapshots inside it (household
/// name, own name) refresh on every load.
@MainActor
final class SettingsSectionStore: ObservableObject {
    /// The popup's shared toast, hoisted with the sections so
    /// a warm view model's toast is the one on screen.
    let toast = ToastState()

    private var identityKey: String?
    private var connected: ConnectedAccountsViewModel?
    private var email: EmailAlertsViewModel?
    private var members: MembersSettingsViewModel?
    private var notifications: NotificationsSettingsViewModel?

    private func prepare(context: SettingsContext) {
        let key = "\(context.householdId.uuidString)|\(context.currentUserId?.uuidString ?? "")|\(context.isAdmin)|\(context.isOwner)"
        guard key != identityKey else { return }
        identityKey = key
        connected = nil
        email = nil
        members = nil
        notifications = nil
    }

    func connectedViewModel(context: SettingsContext, plaidLauncher: PlaidLinkLauncher) -> ConnectedAccountsViewModel {
        prepare(context: context)
        if let connected { return connected }
        let viewModel = ConnectedAccountsViewModel(context: context, toast: toast, plaidLauncher: plaidLauncher)
        connected = viewModel
        return viewModel
    }

    func emailViewModel(context: SettingsContext) -> EmailAlertsViewModel {
        prepare(context: context)
        if let email { return email }
        let viewModel = EmailAlertsViewModel(context: context, toast: toast)
        email = viewModel
        return viewModel
    }

    func membersViewModel(context: SettingsContext) -> MembersSettingsViewModel {
        prepare(context: context)
        if let members { return members }
        let viewModel = MembersSettingsViewModel(context: context, toast: toast)
        members = viewModel
        return viewModel
    }

    func notificationsViewModel(context: SettingsContext) -> NotificationsSettingsViewModel {
        prepare(context: context)
        if let notifications { return notifications }
        let viewModel = NotificationsSettingsViewModel(context: context, toast: toast)
        notifications = viewModel
        return viewModel
    }
}

struct SettingsView: View {
    let context: SettingsContext
    /// The shared app state (build 48 — the Replay Tutorial card
    /// below reads `appState.tourAutoShow` and starts the tour via
    /// `appState.tour`, so replaying lands on Home first).
    let appState: AppViewModel
    let onBack: () -> Void
    let plaidLauncher: PlaidLinkLauncher
    /// The open section, owned by the shell (owner, Nov 29, 2026
    /// — the ENTIRE Settings page is a popup, not a full page):
    /// nil is the hub; a value drills into that section INSIDE
    /// the popup, with a back button to the hub — no full page,
    /// no nested popup. The shell drives it for the tour (the
    /// Connect steps open `.connections`) and resets it when the
    /// popup closes.
    @Binding var selectedSection: SettingsSubpage?

    /// Hoisted section view models + shared toast (speed,
    /// Dec 15, 2026) — owned by the shell, so they survive
    /// section switches and popup close/reopen.
    let sections: SettingsSectionStore

    private var toast: ToastState { sections.toast }

    init(
        context: SettingsContext,
        appState: AppViewModel,
        sections: SettingsSectionStore,
        onBack: @escaping () -> Void = {},
        plaidLauncher: PlaidLinkLauncher = PlaidLinkNotLinkedLauncher(),
        selectedSection: Binding<SettingsSubpage?> = .constant(nil)
    ) {
        self.context = context
        self.appState = appState
        self.sections = sections
        self.onBack = onBack
        self.plaidLauncher = plaidLauncher
        self._selectedSection = selectedSection
    }

    /// The app version + build, read from the bundle at runtime —
    /// never hardcoded. The upload workflow sets the build number
    /// to the TestFlight build, so the footer reads the real one.
    private var versionFooter: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? "STAGE \(version)" : "STAGE \(version) • Build \(build)"
    }

    var body: some View {
        // Owner, Nov 29, 2026 — Settings is a POPUP (a compact
        // fitted sheet sized to its content), not a full page: the
        // full page left the hub card filling only the top third
        // with empty black space below. A plain VStack root (no
        // NavigationStack — a stack reports an unbounded ideal
        // height and the fitted sheet renders tall and mostly
        // empty, the Nov 14 rule). The hub is a plain VStack; a
        // section is the same header + a ScrollView, so a long
        // section scrolls inside the popup instead of growing it.
        // SheetHeader supplies the X (hub) or back chevron
        // (section) top-left + swipe-right-to-go-back.
        VStack(alignment: .leading, spacing: 16) {
            if let section = selectedSection {
                SheetHeader(title: section.title, onClose: onBack) {
                    selectedSection = nil
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            settingsSection(section)
                        }
                        // Dec 17, 2026 (Connections sheet narrow
                        // vertical text): the section content
                        // fills the sheet width — cards never
                        // shrink to their narrowest line.
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .padding(.bottom)
                    }
                    .onChange(of: appState.tour.stepIndex) { _, _ in
                        scrollTourSheetAnchorIntoViewAfterSettle(proxy, tour: appState.tour, sheet: .settings)
                    }
                }
            } else {
                SheetHeader(title: "Settings", onClose: onBack)
                SettingsCard(verticalPadding: 0) {
                    VStack(spacing: 0) {
                        ForEach(Array(SettingsSubpage.allCases.enumerated()), id: \.element) { index, page in
                            SettingsHubRow(page: page) {
                                selectedSection = page
                            }
                            if index < SettingsSubpage.allCases.count - 1 {
                                Divider()
                            }
                        }
                    }
                }
                // Real info, not filler: the version + build the
                // popup is running, in muted text.
                Text(versionFooter)
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.muted)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .padding()
        // Popup width (owner, Dec 17, 2026 — popup audit): the
        // fitted sheet had NO width pin, so it measured the
        // content's ideal width — a section's ScrollView reports
        // a near-zero ideal width, and the Connections section
        // rendered as a narrow column with the text wrapping
        // vertically. Up to 600pt, filling narrower proposals;
        // the hub keeps its fitted height.
        .popupSheetWidth()
        .toastOverlay(toast) // Top popup toast (owner, Nov 20, 2026 — build 50).
    }

    @ViewBuilder
    private func settingsSection(_ page: SettingsSubpage) -> some View {
        switch page {
        case .profile:
            // The Profile spotlight anchor sits on the Sign
            // Out / Delete Account buttons inside the card
            // (Dec 17, 2026) — the whole card was too tall
            // for the tooltip to sit beside.
            ProfileSettingsView(context: context, toast: toast, hideCardTitle: true)
        case .household:
            MembersSettingsView(viewModel: sections.membersViewModel(context: context), hideCardTitle: true)
        case .connections:
            // The Connections spotlight anchors sit on the
            // Connect/Sync and Connect/Check Now button rows
            // inside the cards (Dec 17, 2026) — whole-card
            // anchors left the tooltip covering the sheet or
            // clipped at its bottom edge.
            ConnectedAccountsView(viewModel: sections.connectedViewModel(context: context, plaidLauncher: plaidLauncher))
            EmailAlertsView(viewModel: sections.emailViewModel(context: context))
        case .notifications:
            NotificationsSettingsView(viewModel: sections.notificationsViewModel(context: context), hideCardTitle: true)
        case .app:
            ReplayTutorialSettingsCard(appState: appState, onBack: onBack)
                // Walkthrough anchor (Dec 17, 2026): the App
                // Walkthrough card.
                .tourAnchor(.helpCard, tour: appState.tour)
                .id(TourAnchor.helpCard)
            PrivacyTermsSettingsCard()
        case .appearance:
            AppearanceSettingsSection()
        }
    }
}

/// One hub row: title + one plain subtitle line + chevron.
/// 48pt+ tap target, whole row tappable, squarish (no pill).
/// A Button, not a NavigationLink — the popup has no
/// NavigationStack; tapping drills into the section inside the
/// popup (see SettingsView.selectedSection).
private struct SettingsHubRow: View {
    let page: SettingsSubpage
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                // Owner, Nov 27, 2026 (item 6b): a small coloured
                // icon — 15pt semibold in a 24pt frame, the
                // Activity page's pattern — so the hub reads with
                // colour, not just black text on white.
                Image(systemName: page.hubIconName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(page.hubIconColor)
                    .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(page.title)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    Text(page.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.muted)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DesignTokens.muted)
            }
            .padding(.vertical, 12)
            .frame(minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.hub.\(page.accessibilityID)")
    }
}

/// Appearance (owner, Nov 29, 2026): Light / Dark / System, the
/// dark theme shipped in build 120. The choice persists
/// (UserDefaults, via @AppStorage on the shared key) and applies
/// immediately at the app root. A segmented pill — the same one
/// as the sign-in mode switch — so the choice is obvious at a
/// glance.
private struct AppearanceSettingsSection: View {
    @AppStorage(AppearanceStore.key) private var appearanceRaw: String = AppAppearance.system.rawValue

    var body: some View {
        SettingsCard(title: "Appearance") {
            SegmentedPill(selection: Binding<AppAppearance>(
                get: { AppAppearance(rawValue: appearanceRaw) ?? .system },
                set: { appearanceRaw = $0.rawValue }
            ), options: AppAppearance.allCases.map { ($0, $0.label) })
            .accessibilityIdentifier("settings.appearance")
            Text("System follows your device. Light and Dark override it for STAGE only.")
                .font(.system(size: 14))
                .foregroundStyle(DesignTokens.muted)
        }
    }
}

/// Build 48 (owner, Nov 19, 2026): re-play the first-run
/// walkthrough from Settings ("Replay Tutorial" — renamed from
/// "Take the Tour" in build 54, the owner's words; "Take the Tour"
/// reads as first-time, "Replay Tutorial" reads as on-demand).
/// Owner Nov 28, 2026: the tutorial is now the narrated video
/// (the v4 walkthrough), not the interactive tour — the button
/// below plays the video, with Skip / Done. Dismisses Settings,
/// lands on Home, and shows the video after a short delay so
/// the cover is gone first. The interactive tour's "Show on
/// first open" toggle lived in this card (build 54); it is
/// gone — the interactive tour no longer auto-shows (default
/// OFF since build 113), and the video auto-shows only once
/// for new sign-ups, with no toggle. Build 64 (F-40): the Home
/// Layout (Simple / Classic) switch that used to sit above
/// this card is gone — Simple is the Home, no decision to make
/// (the per-device `homeLayout` default is `.simple`; the stored
/// value stays respected for anyone who had picked Classic,
/// they just cannot switch anymore).
private struct ReplayTutorialSettingsCard: View {
    @ObservedObject var appState: AppViewModel
    let onBack: () -> Void

    var body: some View {
        SettingsCard(title: "App Walkthrough") {
            Text("A guided walkthrough of the whole app — Home, Transactions, Funds, Review, Tzedaka, and Settings. It runs in a demo household with sample numbers, so your account is untouched. About five minutes, skip any time.")
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.muted)
            Button("Start Walkthrough") {
                onBack()
                appState.selectedTab = .home
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    appState.replayTutorial()
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("settings.replayTutorial")
            // Owner, Dec 18, 2026: a real off switch. The video
            // option is removed for now (it needs updating) — no
            // Watch Video button, no video auto-show.
            Toggle("Show Walkthrough Automatically", isOn: $appState.tourAutoShow)
                .font(.system(size: 15, weight: .semibold))
                .accessibilityIdentifier("settings.tourAutoShow")
            Text(appState.tourAutoShow
                ? "On: the walkthrough shows once when you first open the app. Turn it off and it never shows on its own."
                : "Off: the walkthrough never shows on its own. Start Walkthrough above still works any time.")
                .font(.system(size: 14))
                .foregroundStyle(DesignTokens.muted)
        }
    }
}

/// Build 43 (owner, Nov 17, 2026 — item 13): Privacy · Terms on
/// their OWN card, below the last Settings card — not a bare link at
/// the bottom of the Account & Household card. Same destinations as
/// the auth footer and the old location.
private struct PrivacyTermsSettingsCard: View {
    var body: some View {
        // Build 69 (owner, Nov 24, 2026): "Privacy · Terms"
        // appeared twice — a heading AND the link row below it.
        // The card has no title now; the link row is the one entry.
        SettingsCard {
            HStack(spacing: 4) {
                Link("Privacy", destination: URL(string: "https://getstag.us/privacy")!)
                Text("·")
                Link("Terms", destination: URL(string: "https://getstag.us/terms")!)
            }
            .font(.subheadline)
            .foregroundStyle(DesignTokens.mid)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}
