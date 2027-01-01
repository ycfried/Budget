// STAGE — Settings shared UI (Settings workstream, live web v66).
//
// Shared context, toast, button styles, cards, and the bank-logo view
// used by every Settings / Past Weeks / Activity / CSV screen.
// Shared button styles (Primary/Tertiary/Pale), BackButton, ErrorBox
// and ToastBanner are NOT redefined here — they live in the shared
// SharedViews.swift (Auth/Home); QuietButtonStyle lives in
// Transactions/OnBudgetButtons.swift. Money formatting uses the kit
// type qualified as OnBudgetKit.MoneyFormat: the app target already
// has two unqualified MoneyFormat types (Formatting.swift and
// Funds/OnBudgetKit.MoneyFormat.swift) — a pre-existing duplicate the coordinator
// still needs to resolve (see report).

import SwiftUI
import UIKit
import OnBudgetKit

// MARK: - Context

/// Everything a Settings-family screen needs, handed in by the app
/// coordinator (Auth/Home own the session + household loading).
/// Views never fetch the session themselves and never touch the real
/// household unless the coordinator passes it in.
struct SettingsContext {
    let client: SupabaseClient
    let householdId: UUID
    let isAdmin: Bool
    /// Owner = the household creator (`households.owner_id`). The
    /// owner keeps role `.admin`; this flag is what gates
    /// owner-only UI (invite code, Remove member, demote).
    let isOwner: Bool
    let currentUserId: UUID?
    let displayName: String?
    let email: String?
    let householdName: String?

    /// Called after a successful sign-out (Profile menu / Settings).
    var onSignOut: () -> Void
    /// Called after a successful account deletion, with the message
    /// the auth screen should show ("Your account was deleted.").
    var onAccountDeleted: (String) -> Void
    /// Called when a Past Week is tapped: the Transactions agent
    /// opens Transactions filtered to that Sun–Sat week.
    var onShowWeekTransactions: (String) -> Void
    /// Best-effort push-token unregister (APNS_DESIGN §3: fire-and-
    /// forget on sign-out / account deletion). Nil = no token store
    /// wired yet; deletion still proceeds.
    var unregisterPushToken: (() async -> Void)?
    /// Called after a Settings mutation that can change week math
    /// succeeds (a merchant-rule save that re-applies a kind —
    /// owner, Dec 2, 2026: "It should recompute whenever a change
    /// happens, no?"). The shell wires it to
    /// `AppViewModel.requestWeekRecompute()`; nil where no
    /// recompute is wired (previews).
    var onWeekMathChanged: (() -> Void)?

    init(
        client: SupabaseClient,
        householdId: UUID,
        isAdmin: Bool,
        isOwner: Bool = false,
        currentUserId: UUID? = nil,
        displayName: String? = nil,
        email: String? = nil,
        householdName: String? = nil,
        onSignOut: @escaping () -> Void = {},
        onAccountDeleted: @escaping (String) -> Void = { _ in },
        onShowWeekTransactions: @escaping (String) -> Void = { _ in },
        unregisterPushToken: (() async -> Void)? = nil,
        onWeekMathChanged: (() -> Void)? = nil
    ) {
        self.client = client
        self.householdId = householdId
        self.isAdmin = isAdmin
        self.isOwner = isOwner
        self.currentUserId = currentUserId
        self.displayName = displayName
        self.email = email
        self.householdName = householdName
        self.onSignOut = onSignOut
        self.onAccountDeleted = onAccountDeleted
        self.onShowWeekTransactions = onShowWeekTransactions
        self.unregisterPushToken = unregisterPushToken
        self.onWeekMathChanged = onWeekMathChanged
    }
}

// MARK: - Delete Account (shared two-step flow)

/// The Delete Account state machine, shared by Profile (build
/// 163, Dec 14, 2026 — Apple rejected 1.0 build 134 under
/// Guideline 5.1.1(v) saying no account-deletion option exists;
/// it lived only at the bottom of Household & Members, where the
/// reviewer never found it) and Household & Members (kept, so
/// both obvious homes work). One enum + one handler, so the two
/// entries can never drift apart.
enum DeleteAccountStep: Identifiable, Equatable {
    case confirmDelete
    case confirmEverything
    case failed

    var id: String {
        switch self {
        case .confirmDelete: return "confirmDelete"
        case .confirmEverything: return "confirmEverything"
        case .failed: return "deleteFailed"
        }
    }
}

/// The one Delete Account handler: two confirms (the dialog
/// configs below), then `EdgeFunctionsClient.deleteAccount()`
/// (no household id — the function derives it from the caller).
/// On failure the server restores the membership first; the
/// alert says so in plain language and never names the server
/// step (audit S-P1-3). On success: push-token unregister
/// best-effort, then `SupabaseClient.signOut()` (clears the
/// session), then `context.onAccountDeleted`.
enum AccountDeletion {
    /// The dialog for each step. `onStepOne` advances confirm →
    /// confirm-everything; `onStepTwo` runs the deletion.
    static func dialogConfig(
        step: DeleteAccountStep,
        hasHousehold: Bool = true,
        onStepOne: @escaping () -> Void,
        onStepTwo: @escaping () -> Void
    ) -> AppConfirmDialog.Config {
        switch step {
        case .confirmDelete:
            return AppConfirmDialog.Config(
                title: "Delete Account",
                message: hasHousehold
                    ? "Delete your account and remove yourself from this household? If you are the last member, the household is deleted too. This cannot be undone."
                    : "Delete your account? You have not created or joined a household yet. This cannot be undone.",
                primaryTitle: "Delete Account",
                tone: .destructive,
                onPrimary: onStepOne
            )
        case .confirmEverything:
            return AppConfirmDialog.Config(
                title: "Delete Everything?",
                message: hasHousehold
                    ? "This permanently deletes your account and, if you are the last member, the whole household. Are you sure?"
                    : "This permanently deletes your account. Are you sure?",
                primaryTitle: "Delete Everything",
                tone: .destructive,
                onPrimary: onStepTwo
            )
        case .failed:
            return AppConfirmDialog.Config(
                title: "Could Not Delete Account",
                message: "Could not delete your account. Nothing was deleted — try again.",
                primaryTitle: "Close",
                secondaryTitle: nil,
                onPrimary: {}
            )
        }
    }

    /// Run the deletion. Returns true only when the account is
    /// deleted and the signed-out handoff has fired; false leaves
    /// the user signed in with nothing deleted.
    @MainActor
    static func perform(context: SettingsContext) async -> Bool {
        await perform(
            client: context.client,
            unregisterPushToken: context.unregisterPushToken,
            onAccountDeleted: context.onAccountDeleted)
    }

    /// Household-less form (Dec 30, 2026): a signed-up account
    /// that never created/joined a household is pending, not
    /// stranded — the same server deletion runs with no
    /// household context (the function derives membership from
    /// the caller; zero memberships deletes just the auth user).
    @MainActor
    static func perform(
        client: SupabaseClient,
        unregisterPushToken: (() async -> Void)? = nil,
        onAccountDeleted: @escaping (String) -> Void
    ) async -> Bool {
        do {
            let result = try await client.functions.deleteAccount()
            guard result.deleted else { return false }
            if let unregisterPushToken {
                await unregisterPushToken()
            }
            await client.signOut()
            onAccountDeleted("Your account was deleted.")
            return true
        } catch {
            return false
        }
    }
}

// MARK: - Errors

/// The exact text a Settings screen should show for a backend failure.
/// The kit's `userMessage` returns the server's text verbatim for
/// server/transport errors — that is how a raw database error
/// ("column households.household_id does not exist", owner report
/// Nov 11, 2026) reached the user. This layer passes through only the
/// specific refusal cases whose messages are already plain language
/// (admin-only, week-locked, rate-limited, validation, …) and maps
/// everything else — raw server strings, decode failures, transport
/// text, non-kit errors — to a generic plain message. The raw text
/// stays on the error for logging; it never reaches the screen.
func settingsErrorMessage(_ error: Error) -> String {
    guard let budgetError = error as? OnBudgetError else {
        return "Could not complete that. Try again."
    }
    switch budgetError {
    case .networkOffline, .timedOut, .sessionExpired,
         .forbidden, .adminOnly, .weekLocked, .insufficientFund,
         .cannotRestore, .heldRefundAlreadyResolved, .rateLimited,
         .notFound, .validationFailed, .invalidCredentials:
        return budgetError.userMessage
    case .networkError, .serverError, .decodingError, .unknown, .closedWeek:
        return "Could not complete that. Try again."
    }
}

// MARK: - Toast

/// Bottom-only toast state. Info renders brand blue, success GREEN
/// (owner rule, Nov 11 2026 — native only), errors soft red.
/// Auto-dismisses after 4s (spec §2.3); tap dismisses sooner. One
/// toast at a time — a new toast replaces the old one.
///
/// NOTE (rebase, Nov 9): the button styles, BackButton, ErrorBox
/// and ToastBanner this file used to define now live in the shared
/// `SharedViews.swift` (Auth/Home) / `Transactions/OnBudgetButtons.swift`
/// — this file keeps only Settings-only helpers plus the ToastState
/// object the Settings cards share. The banner itself is the shared
/// `ToastBanner(toast:onDismiss:)` from SharedViews.
@MainActor
final class ToastState: ObservableObject {
    @Published var current: Toast?
    private var dismissTask: Task<Void, Never>?

    func show(_ message: String, kind: ToastStyle.Kind = .info) {
        dismissTask?.cancel()
        current = Toast(message: message, kind: kind)
        dismissTask = Task {
            try? await Task.sleep(for: .seconds(ToastStyle.autoDismissSeconds(kind: kind, message: message)))
            guard !Task.isCancelled else { return }
            current = nil
        }
    }

    func showError(_ message: String) { show(message, kind: .error) }
    func dismiss() {
        dismissTask?.cancel()
        current = nil
    }
}

extension View {
    /// Top popup toast (owner, Nov 20, 2026 — build 50: the
    /// centered popup was "horrendous"; the toast sits at the top
    /// now, placed where it looks best). Uses the shared
    /// `ToastBanner` (SharedViews) so there is one banner.
    /// Overloads the shared `toastOverlay(Binding<Toast?>)` —
    /// this one takes the shared Settings `ToastState` instead.
    /// A tap anywhere else dismisses it sooner — via the
    /// simultaneous gesture in `SettingsToastOverlay`, NOT a
    /// full-screen tap-catcher: the old clear background sat on
    /// top of everything and swallowed every touch (taps AND
    /// scrolls) for the toast's whole 4 seconds, so the screen
    /// froze while a toast was up (owner, Nov 30, 2026).
    ///
    /// Plain `.overlay` on the screen itself — NOT a wrapping
    /// ZStack. A ZStack sizes to its content, and a ScrollView
    /// inside one can size the stack to the scroll content
    /// rather than the screen, which floated the banner mid-screen
    /// (owner report, Nov 11 2026). An overlay is positioned
    /// inside the screen's own bounds, so the popup is always
    /// placed on the screen.
    func toastOverlay(_ toastState: ToastState) -> some View {
        modifier(SettingsToastOverlay(toastState: toastState))
    }
}

/// The Settings toast overlay as a modifier (it needs @State for
/// the press-time toast id — see the note on `toastIdAtPress`).
struct SettingsToastOverlay: ViewModifier {
    @ObservedObject var toastState: ToastState

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let toast = toastState.current {
                    GeometryReader { proxy in
                        ZStack(alignment: .top) {
                            // Greedy full-screen layer (owner, Nov
                            // 30, 2026 — the toast rendered
                            // MID-PAGE, build 128): it forces the
                            // overlay to fill the parent's whole
                            // frame, so the banner pins to the
                            // screen top. It is NOT a tap catcher —
                            // allowsHitTesting(false) — the build
                            // 127 freeze fix stands: taps pass
                            // straight through to the page, and
                            // tap-elsewhere-dismiss stays on the
                            // simultaneous gesture above. The
                            // alignment: .top above is the second
                            // guard — even a banner-sized overlay
                            // sits at the parent's top edge, never
                            // centred.
                            Color.clear
                                .allowsHitTesting(false)
                            // Scale entrance (audit X-P2-9, Nov 12 2026): the
                            // toast used to fade in too (`.combined(with:
                            // .opacity)`), the app's only opacity fade. Toasts
                            // are not expand/collapse cards, so this is a
                            // consistency change, not a rule-violation fix — the
                            // 0.2s animation below is unchanged.
                            ToastBanner(toast: toast) { toastState.dismiss() }
                                .padding(.top, proxy.safeAreaInsets.top + 8)
                                .transition(.scale)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .animation(.easeInOut(duration: 0.2), value: toastState.current?.id)
    }
}

// MARK: - Buttons
//
// Primary / Tertiary / Pale button styles, BackButton, ErrorBox and
// ToastBanner live in the shared `SharedViews.swift` (Auth/Home) —
// `QuietButtonStyle` in `Transactions/OnBudgetButtons.swift`. This
// file defines only the Settings-only button styles below, so the
// app target has exactly one of each shared definition.

/// Danger: soft-red treatment — bg #fef2f2, text #dc2626.
/// Never a solid red button.
struct DangerButtonStyle: ButtonStyle {
    func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(DesignTokens.errorText)
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
            .background(DesignTokens.errorBackground)
            .cornerRadius(14)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
    }
}

/// Small danger button (member Remove, per-account Disconnect).
struct SmallDangerButtonStyle: ButtonStyle {
    func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        configuration.label
            .font(.subheadline)
            .fontWeight(.semibold)
            .foregroundStyle(DesignTokens.errorText)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(DesignTokens.errorBackground)
            .cornerRadius(10)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
    }
}

// MARK: - Cards, fields, messages

/// White card, radius 20, light shadow (styles.css:388) plus a
/// hairline light-grey border (owner, Nov 15, 2026 — build 33:
/// without it the sections ran together on the white page and it
/// was not clear where one section ended and the next began).
struct SettingsCard<Content: View>: View {
    /// The card title, in Title Case. Nil renders no title —
    /// build 69 (owner, Nov 24, 2026): the Privacy · Terms card
    /// had BOTH a "Privacy · Terms" title AND a "Privacy · Terms"
    /// link row below it, so the title is dropped there and the
    /// link row is the one entry. Every other card passes its title.
    let title: String?
    /// Owner, Nov 27, 2026 (item 6a — the Settings hub's top and
    /// bottom rows were taller than the middle ones): the card's
    /// own 16pt vertical padding stacked on the rows' 12pt, so the
    /// first/last rows got 28pt at the card edge and the middle rows
    /// 12pt. A caller whose rows carry their own vertical padding
    /// passes 0, so the rows' padding alone sets the spacing and
    /// every row is the same height. Default 16 — every other
    /// caller is unchanged.
    let verticalPadding: CGFloat
    @ViewBuilder let content: Content

    init(title: String? = nil, verticalPadding: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.title = title
        self.verticalPadding = verticalPadding
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Text(TitleCase.apply(to: title))
                    .font(.title3)
                    .fontWeight(.bold)
                    .foregroundStyle(DesignTokens.ink)
            }
            content
        }
        .padding(.horizontal, 16)
        .padding(.vertical, verticalPadding)
        // Dec 17, 2026: a Settings card always fills its
        // container width. Without this, a fitted sheet could
        // size to the card's narrowest ideal width and the
        // text ran narrow and vertical (Connections).
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.surface)
        .cornerRadius(20)
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
    }
}

/// Muted small line (secondary labels, #6b7280).
struct MutedLine: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(DesignTokens.muted)
    }
}

// MARK: - History date filter (shared by Past Weeks + Activity)

/// ONE History date filter (audit X-P2-10, Nov 12 2026): Past Weeks
/// and Activity used to carry separate ~60-line copies of this card,
/// including the same today-as-default bug in both. Both screens
/// now render this one component, bound to their view model's
/// drafts and the shared `HistoryFilterState`.
///
/// Redesign (owner, Nov 12 2026): the same one-button + one-calendar
/// range picker as the Transactions redesign (build 15) — one button
/// shows the range ("Choose Dates" with no filter set, never today's
/// date — audit X-P1-1), one calendar picks a start date then an end
/// date. The calendar is the shared `DateRangeCalendarView`; picking
/// only changes the DRAFT — nothing applies until Apply. Cancel
/// restores the drafts to the applied filter; Reset Filters (a
/// full-width outline button below Apply, Nov 26, 2026 — the small
/// plain link did not read as tappable) clears the filters.
/// `onResetAll` clears every filter on the page (Activity: date +
/// type); when nil (Past Weeks) Reset clears the date filter only.
struct HistoryDateFilterCard: View {
    @Binding var draftFrom: String
    @Binding var draftTo: String
    let filter: HistoryFilterState
    let onApply: () -> Void
    let onClear: () -> Void
    var onResetAll: (() -> Void)? = nil
    /// Live-apply (General Activity only, owner Nov 14, 2026):
    /// no Apply/Cancel — the range applies the moment both dates
    /// are picked, and Reset Filters clears it. The Transactions
    /// Filters sheet and Past Weeks keep Apply/Cancel (a
    /// multi-field batch there, not a single tap).
    var liveApply: Bool = false

    @State private var showingCalendar = false
    @State private var calendarSelection: WhenSelection = .allTime
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// True once the calendar actually picked something (Done, a
    /// quick pick, or Clear). Backing out without picking leaves
    /// the drafts untouched — in particular a one-sided draft the
    /// range calendar cannot represent is never clobbered.
    @State private var calendarChose = false

    /// "Choose Dates" with no filter set, else the range
    /// ("Nov 8 – Nov 14", "Nov 8", "From Nov 8" / "To Nov 14").
    private var rangeLabel: String {
        TransactionFormatting.dateRangeChipLabel(from: draftFrom, to: draftTo) ?? "Choose Dates"
    }

    var body: some View {
        SettingsCard(title: "Filter by Date") {
            Button { openCalendar() } label: {
                HStack {
                    Image(systemName: "calendar")
                    Text(rangeLabel)
                        .font(.system(size: 15))
                        .foregroundStyle(DesignTokens.ink)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                }
                // Build 68 (item 7/13): 48pt tall, 14pt horizontal /
                // 12pt vertical padding, 12pt radius — matches the
                // text fields it sits beside.
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .background(DesignTokens.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(DesignTokens.border, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12))
                // Whole-area tap target (owner, Nov 15, 2026
                // app-wide pass): the padded box responds across
                // its full frame, not just on the label and icon.
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose dates, \(rangeLabel)")

            // Live-apply pages (General Activity) have no
            // Apply/Cancel: the range applies when the calendar
            // commits it, and Reset Filters below clears it.
            // Build 74 (B9): the Cancel button is gone — the
            // top-left Back button + swipe-right dismiss without
            // applying, so Cancel was a third redundant way out
            // (same removal as Filters, Export, Add, Actions,
            // Merchant Names, Nickname, Approve, Top Up, Adjust
            // Budget — build 70, item 5).
            if !liveApply {
                Button("Apply") { onApply() }
                    .buttonStyle(PrimaryButtonStyle())
            }

            // Nov 26, 2026 (owner — Past Weeks "Reset Filters"
            // was plain centered muted text and did not read as a
            // button): a full-width tertiary OUTLINE button, the
            // same treatment as the Transactions Filters sheet's
            // Reset — distinct from the solid-blue Apply above it,
            // so no two adjacent buttons share a colour. Shared
            // with General Activity (live-apply, no Apply there):
            // the outline Reset reads as a button there too.
            Button("Reset Filters") { (onResetAll ?? onClear)() }
                .buttonStyle(OutlineButtonStyle())

            if !filter.periodLine.isEmpty {
                MutedLine(text: filter.periodLine)
            }
            if !filter.countLine.isEmpty {
                MutedLine(text: filter.countLine)
            }
        }
        // Build 43 (owner, Nov 17, 2026 — item 17): full-screen
        // cover, not a detent sheet — popups are always full size.
        // The calendar is a ScrollView in a NavigationStack, so it
        // fills the full screen and starts at the top; Back / Done
        // dismiss it, and onDismiss still commits the pick.
        .fullScreenCover(isPresented: $showingCalendar, onDismiss: commitCalendarSelection) {
            NavigationStack {
                DateRangeCalendarView(selection: calendarBinding)
                    // Nov 27, 2026 (owner — Trash ⓘ clipped on
                    // iPad): this cover shared the Trash fault — a
                    // fixed 600pt frame on the NavigationStack
                    // itself, which squeezes the nav bar on iPad
                    // (this calendar's own Back button was already
                    // truncating to "←…" for the same reason) and
                    // left a thin 600pt column on iPad mini. The
                    // stack is now full-width and only the content
                    // is capped, at the standard 900pt tab width
                    // like the Transactions tab, so the trailing
                    // Clear sits inside the safe area.
                    .mainContentWidth(horizontalSizeClass: horizontalSizeClass)
            }
            // Build 70, item 2 (owner, Nov 24, 2026): swipe-right
            // dismisses the cover, matching the calendar's own
            // top-left Back button. (The calendar cover has no
            // SheetHeader, so the gesture does not come from
            // there.) The calendar is the stack root, not a push,
            // so no enableSwipeBack is needed here.
            .sheetSwipeBack()
        }
    }

    /// The calendar binding: any set counts as a pick, so Back
    /// without picking commits nothing.
    private var calendarBinding: Binding<WhenSelection> {
        Binding(
            get: { calendarSelection },
            set: { calendarSelection = $0; calendarChose = true }
        )
    }

    private func openCalendar() {
        calendarChose = false
        if draftFrom.isEmpty, draftTo.isEmpty {
            calendarSelection = .allTime
        } else if !draftFrom.isEmpty, !draftTo.isEmpty {
            calendarSelection = .custom(from: draftFrom, to: draftTo)
        } else {
            // A one-sided draft has no range form: open unfiltered
            // so the calendar starts blank rather than inventing a
            // range; Back leaves the draft as it was.
            calendarSelection = .allTime
        }
        showingCalendar = true
    }

    /// Commit the calendar's pick into the drafts (still
    /// unapplied until Apply — unless this card live-applies, in
    /// which case the range applies right here). Quick picks become
    /// concrete bounds.
    private func commitCalendarSelection() {
        guard calendarChose else { return }
        switch calendarSelection {
        case .allTime:
            draftFrom = ""
            draftTo = ""
        case .thisWeek:
            let bounds = TransactionFormatting.currentWeekBounds()
            draftFrom = bounds.start
            draftTo = bounds.end
        case .thisMonth:
            let bounds = TransactionFormatting.currentMonthBounds()
            draftFrom = bounds.start
            draftTo = bounds.end
        case .custom(let from, let to):
            draftFrom = from
            draftTo = to
        }
        if liveApply {
            onApply()
        }
    }

}

/// Shared clear-× for text fields (audit, Dec 1, 2026): a small × in a
/// grey circle at the trailing end INSIDE the field, visible only when
/// the field is non-empty — one tap erases the whole field. It is an
/// overlay, so it never takes layout space; callers reserve the
/// trailing space permanently (fieldClearTextTrailingPadding),
/// so typed text never runs underneath the ×. Password fields do NOT
/// get one — the eye (show/hide) toggle already lives at the trailing
/// end. Same behaviour as AuthViews' private ClearButtonModifier, but
/// shared so Profile, household and nickname fields get it too.
struct FieldClearButtonModifier: ViewModifier {
    @Binding var text: String
    var label: String

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .trailing) {
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: DesignTokens.fieldTrailingIconGlyphSize))
                            .foregroundStyle(.secondary)
                    }
                    .frame(
                        width: DesignTokens.fieldTrailingIconButtonSize,
                        height: DesignTokens.fieldTrailingIconButtonSize
                    )
                    .contentShape(Rectangle())
                    .buttonStyle(.plain)
                    // Same inset as the password eye (owner,
                    // Dec 14, 2026): the glyph sits inside the
                    // field padding, not on the field's edge.
                    .padding(.trailing, DesignTokens.fieldHorizontalPadding)
                    .accessibilityLabel(label)
                }
            }
    }
}

extension View {
    func fieldClearButton(text: Binding<String>, label: String) -> some View {
        modifier(FieldClearButtonModifier(text: text, label: label))
    }
}

/// A labelled field, sized to what it can hold — money inputs are
/// capped, not full-width (owner card-sizing rule).
struct LabeledField: View {
    let label: String
    @Binding var text: String
    var placeholder: String = ""
    var maxWidth: CGFloat? = nil
    var isSecure: Bool = false
    var keyboardType: UIKeyboardType = .default
    var autocapitalization: TextInputAutocapitalization = .sentences
    /// Optional focus binding, so a screen can offer a keyboard
    /// Done button (Profile). When nil the field is unfocused-only.
    /// Must be a FocusState binding: .focused() takes
    /// FocusState<Bool>.Binding, not a plain Binding<Bool>.
    var focused: FocusState<Bool>.Binding? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(TitleCase.apply(to: label))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(DesignTokens.ink)
            field
        }
    }

    @ViewBuilder
    private var field: some View {
        // Owner, Nov 13, 2026: the fields looked thin and small
        // next to the Save buttons below them. Same height and
        // weight as the buttons (48pt, white, 1pt border,
        // radius 10) — the .roundedBorder system style is gone.
        let base = Group {
            if isSecure {
                SecureField(placeholder, text: $text)
            } else {
                TextField(placeholder, text: $text)
                    .keyboardType(keyboardType)
                    .textInputAutocapitalization(autocapitalization)
            }
        }
        // Dark theme (owner, Nov 29, 2026): the typed text must
        // use .foregroundColor, not .foregroundStyle —
        // foregroundStyle does not reliably reach UITextField's
        // textColor, so in Dark Mode the typed text fell back to
        // the system label colour (white) on the field background
        // and was invisible. The field background and the
        // foreground are set together (fieldBackground + ink) so
        // they always adapt as a pair.
        .foregroundColor(DesignTokens.ink)
        .font(.system(size: 17))
        // Build 68 (item 7/13): 14pt leading padding, reserved trailing
        // padding (permanently reserved for the clear ×, audit Dec 1,
        // 2026 — typed text never runs underneath it and never shifts
        // when the × appears or disappears), 12pt radius, 48pt
        // minimum height — the shared field standard.
        .padding(.leading, 14)
        .padding(.trailing, isSecure ? DesignTokens.fieldHorizontalPadding : DesignTokens.fieldClearTextTrailingPadding)
        .frame(maxWidth: maxWidth, minHeight: 48, alignment: .leading)
        .background(DesignTokens.fieldBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
        // Audit, Dec 1, 2026: the clear × on plain-text fields
        // (name / email / household name). Secure fields keep no
        // clear button — a masked value must not be one tap from
        // gone with no way to check it first.
        if isSecure {
            if let focused {
                base.focused(focused)
            } else {
                base
            }
        } else if let focused {
            base.fieldClearButton(text: $text, label: "Clear \(label)").focused(focused)
        } else {
            base.fieldClearButton(text: $text, label: "Clear \(label)")
        }
    }
}

/// Role pill: "Admin" / "Member".
struct RolePill: View {
    let role: HouseholdRole

    var body: some View {
        Text(role.label)
            .font(.caption)
            .fontWeight(.semibold)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(DesignTokens.infoBackground)
            .foregroundStyle(DesignTokens.ink)
            .cornerRadius(6)
    }
}

// MARK: - Bank logo

/// Bank favicon (Google favicon service, sz=128) with a
/// brand-coloured monogram fallback. Never Clearbit (dead Nov 4,
/// 2026). Unmapped banks fall back to a slate monogram tile. A loaded
/// logo FILLS the whole tile edge-to-edge — the same fill rule as
/// TransactionIconView (owner, Nov 12, 2026): aspect-fill + clip,
/// cropping overflow, never stretched, no inner padding between the
/// image and the tile edge; the 1pt border and corner radius stay.
/// (Nov 11, 2026: logos looked weird as a white box on a coloured
/// tile / stretched edge-to-edge — that was the old scaledToFit +
/// 14% padding; fill-by-cropping is not stretching.) Small sources
/// upscale with high interpolation.
struct BankLogoView: View {
    let institutionName: String?
    var size: CGFloat = 40

    /// Speed (Dec 15, 2026): bank logos load through the
    /// shared FaviconImageLoader — in-memory + disk + Storage
    /// layers, deduped, retried — exactly like merchant rows.
    /// The bare AsyncImage here re-fetched over the network on
    /// every Settings open, never retried a failure, and its
    /// URL spelled the favicon parameters in the other order
    /// (BankBranding.faviconURL), so it could not even share
    /// the disk cache with the bank rows that already had the
    /// logo. The canonical TransactionIconLookup URL + domain
    /// key make one cache entry serve both. A failed load
    /// never publishes, so the monogram stays — the same
    /// fallback as AsyncImage's failure phase — and a later
    /// appearance retries through `.task(id:)`.
    @ObservedObject private var faviconLoader = FaviconImageLoader.shared

    var body: some View {
        let domain = BankBranding.domain(for: institutionName)
        let url = domain.flatMap { TransactionIconLookup.faviconURL(forDomain: $0) }
        let loaded = url.flatMap { faviconLoader.image(for: $0) }
        return Group {
            if let url, let loaded {
                Image(uiImage: loaded)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipped()
                    .background(DesignTokens.surface)
            } else if let url {
                monogram
                    .task(id: url) { faviconLoader.load(url, domain: domain) }
            } else {
                monogram
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
    }

    private var monogram: some View {
        Text(BankBranding.initial(for: institutionName))
            .font(.headline)
            .fontWeight(.bold)
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(hex: BankBranding.brandHex(for: institutionName)))
            .cornerRadius(8)
    }
}

// MARK: - Share sheet

/// Native iOS share sheet (UIActivityViewController).
struct ShareSheet: UIViewControllerRepresentable {
    let text: String

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// File variant of the share sheet (build 45 — transaction export):
/// shares a generated file URL so the user can save, AirDrop, email,
/// or print it. Nothing is auto-emailed or auto-saved — the sheet
/// is the choice. iPad popover: a UIActivityViewController presented
/// without a source view crashes on iPad, so the popover is anchored
/// to the centre of the key window's root view (no bar button owns
/// this sheet — it comes from a full-screen popup).
struct FileShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            let keyWindow = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)
            if let rootView = keyWindow?.rootViewController?.view {
                popover.sourceView = rootView
                popover.sourceRect = CGRect(
                    x: rootView.bounds.midX, y: rootView.bounds.midY, width: 0, height: 0
                )
                popover.permittedArrowDirections = []
            }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
