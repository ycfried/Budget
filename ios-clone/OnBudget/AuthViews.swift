// STAGE — AuthViews.swift
//
// Auth screens (CLONE_SPEC §4, live.html:45-74, live.js:2397-2620).
// Top bar: app logo + "T · A · G · E" wordmark (the S logo is
// the S of STAGE), no card heading, no subtitle. Footer under the card on both auth screens:
// "Guided spending, saving, and giving — shared in one place." / "Bank and email
// are read-only — nothing is ever moved or changed." / "Privacy ·
// Terms" links.
//
// Sign-in: Email + Password (eye toggle inside the field), button
// row Sign In (primary) + Create Account (tertiary), Remember me
// checkbox, then a full-width quiet "Forgot Password?" link.
// Failures stay in the inline soft-red box under the buttons — never
// a toast — in plain language: wrong credentials read "Username or
// password is incorrect." (the server cannot say which field is
// wrong, by design) and no raw status code is ever shown.
// Biometric unlock (owner, Nov 11, 2026): for a returning user who
// opted in, the prompt fires automatically once when the screen
// appears, plus a small Face ID / Touch ID icon in the password row
// as the manual trigger; the old big grey button is gone. Sign-in
// stays email/password. Password AutoFill: the email field is the
// username field (.username) so iOS offers to save the login and to
// fill it in on return.
// Create-account: validates Email + Password ONLY, then moves to
// the separate "Choose Your Name" panel (values survive), which
// collects First Name + Last Name as separate fields (build 43,
// owner, Nov 17, 2026) and stores the derived "First L." display
// name as auth metadata `full_name`. Household name is REQUIRED at
// sign-up (owner, Nov 4): no default fallback,
// no "optional" copy. Back sits top-left on every screen, never
// next to the primary button.
// Forgot password: uses the filled Email, else a sheet with the
// 3-step message; the native app passes its own allow-listed deep
// link as redirectTo (AppDeepLinks.resetPassword). Generic wording
// either way — never reveals whether an account exists.
// The reset page itself is the web reset.html flow; the native app
// only handles the deep link + new-password save (ResetPasswordView).
//
// Clone basis: live web v66.

import SwiftUI
import OnBudgetKit

// MARK: - Shared auth chrome

public struct AuthBrandHeader: View {
    public init() {}
    public var body: some View {
        HStack(spacing: 4) {
            // The real logo (Assets.xcassets/AppLogo — the same
            // circular picture the web app uses), not the "S"
            // placeholder ring the clone shipped with (owner, Nov 11,
            // 2026).
            // Build 74 (owner, Nov 25, 2026 — DECIDED, FINAL
            // proportions, ~00:59): the S mark KEEPS its previous
            // size, 72pt — the owner does not want the S shrunk
            // (the 48pt version was wrong). The letters are 40pt
            // medium — sized up from 32pt light so they read as
            // one word with the 72pt mark (the 40pt letters match
            // the S glyph's height inside the circle). Mark +
            // letters, 4pt gap, read as STAGE. Fits the narrowest
            // iPhone (SE 320pt, 20pt page padding → 280pt: the
            // lockup is ~270pt) with room to spare.
            Image("AppLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 72, height: 72)
            // Owner, Nov 26, 2026 (new 5-bar icon): the logo is a
            // rounded SQUARE now, not a circle — no circle clip,
            // so the outer bars are not cropped (same reason as
            // the splash; the AppLogo asset is shared).
            // The S logo IS the S of STAGE (owner, Nov 18, 2026 —
            // build 47): the logo + "T · A · G · E", never the logo
            // next to the full word "STAGE" (no second S).
            // Build 74 (owner, Nov 25, 2026 — DECIDED, FINAL
            // proportions, ~00:59): STAGE on ONE LINE — the mark
            // (72pt, its previous size — NOT shrunk) + letters
            // (40pt medium, sized up from 32pt light) tight
            // together (4pt gap), reading left to right as a
            // single word; the stacked version is wrong. Uniform
            // stageBlue #0288dd.
            // (StageWordmarkText itself lives in OnBudgetKit, so
            // the size/weight is set here, at this call site.)
            StageWordmarkText(font: .system(size: 40, weight: .medium))
        }
        // Centered as a unit (owner, Nov 11, 2026): the header was
        // left-aligned, which read as shifted-left on a wide screen.
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

public struct AuthFooter: View {
    public init() {}
    public var body: some View {
        VStack(spacing: 4) {
            Text("Guided spending, saving, and giving — shared in one place.")
            Text("Bank and email are read-only — nothing is ever moved or changed.")
            // Privacy / Terms look like links now (owner, Nov 12,
            // 2026): brand blue + underlined, like "Forgot
            // Password?" — the grey text did not read as tappable.
            HStack(spacing: 4) {
                Link("Privacy", destination: URL(string: "https://getstag.us/privacy")!)
                    .foregroundStyle(DesignTokens.primary)
                    .underline()
                Text("·")
                Link("Terms", destination: URL(string: "https://getstag.us/terms")!)
                    .foregroundStyle(DesignTokens.primary)
                    .underline()
            }
            .padding(.top, 8)
        }
        .font(.system(size: 13))
        .foregroundStyle(DesignTokens.muted)
        .multilineTextAlignment(.center)
        // Full width so the centered text actually centers on the
        // screen (owner, Nov 11, 2026): the footer was only as wide
        // as its longest line and sat left-aligned.
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Clear button for text fields

/// iOS-standard clear button (owner, Dec 1, 2026): a small × in a
/// grey circle at the trailing end INSIDE the field, visible only
/// when the field is non-empty — one tap erases the whole field, so
/// the user never has to hold backspace. It is an overlay, so it
/// never takes layout space: the field's size and the text position
/// never shift when it appears or disappears. Callers reserve the
/// trailing space permanently (36pt trailing padding instead of
/// 14pt), so typed text never runs underneath the ×. Password
/// fields do NOT get one — the eye (show/hide) toggle already lives
/// at the trailing end and a second control would crowd it.
private struct ClearButtonModifier: ViewModifier {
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
                            .font(.system(size: 18))
                            .foregroundStyle(.secondary)
                    }
                    // 44pt hit area (audit A-P2-8): the 18pt glyph
                    // stays, the tappable frame is 44pt tall.
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
                    .buttonStyle(.plain)
                    .accessibilityLabel(label)
                }
            }
    }
}

private extension View {
    func clearButton(text: Binding<String>, label: String) -> some View {
        modifier(ClearButtonModifier(text: text, label: label))
    }
}

// MARK: - Sign-in / create-account

public struct AuthView: View {
    @ObservedObject var appState: AppViewModel

    /// Sign-in vs create-account mode (owner, Nov 29, 2026 — the
    /// two side-by-side buttons under the password field confused
    /// people into tapping the wrong one). One segmented pill at
    /// the TOP of the form switches the mode; one primary button
    /// below the form follows it, so the wrong action cannot be
    /// tapped.
    private enum AuthMode: Hashable {
        case signIn
        case createAccount
    }

    @State private var authMode: AuthMode = .signIn
    @State private var email = ""
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var showPassword = false
    @State private var showConfirmPassword = false
    @State private var message: String?
    @State private var messageIsError = false
    @State private var busy: String? // label of the running action
    @State private var showNameStep = false
    @State private var showForgotSheet = false
    // Remember me (owner, Nov 11, 2026): ON by default — today's
    // behaviour (the session persists across launches). OFF signs in
    // into memory only, so closing the app signs the user out.
    @State private var rememberMe = true
    // Auto-prompt guard: the biometric prompt fires at most once per
    // appearance of this screen.
    @State private var didAutoPromptBiometrics = false

    public init(appState: AppViewModel) {
        self.appState = appState
        // Remember me (owner, Nov 12, 2026): the sign-in screen
        // opens with the saved email already filled in, so the
        // first frame never shows an empty Email field. Setting it
        // here (rather than in onAppear) also means no programmatic
        // change fires the email onChange that clears the message —
        // a boot-time offline notice set in onAppear survives.
        _email = State(initialValue: RememberedEmail().load() ?? "")
    }

    public var body: some View {
        // Vertical layout (owner, Dec 1, 2026 — the old centred
        // layout floated the content mid-screen with a big empty
        // area above the logo and another below Privacy · Terms):
        // the logo sits near the top with modest padding, the form
        // right under it, and the tagline + Privacy · Terms pinned
        // at the bottom — ONE spacer between the form and the
        // footer takes all the leftover space, never two spacers
        // splitting it top and bottom. The content takes at least
        // the full screen height, so a short screen still centres
        // nothing and a tall screen still scrolls normally.
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    AuthBrandHeader()
                        .padding(.top, 8)
                    if showNameStep {
                        nameStep
                    } else {
                        signInPanel
                    }
                    Spacer(minLength: 24)
                    AuthFooter()
                        .padding(.top, 8)
                }
                .padding(20)
                // Pinned back button (owner, Nov 30, 2026 — Abi
                // reported some screens hide the back button):
                // the name step's back button was the first row
                // inside this ScrollView, so with the keyboard up
                // the form could scroll it off-screen. It now
                // sits in the safeAreaInset above and never
                // scrolls. The inset is 56pt tall (44pt button +
                // 12pt top padding), so the content's minimum
                // height shrinks by the same 56 while the name
                // step shows — otherwise the page would scroll by
                // the header's height even when the form fits.
                // Build 129: the inset is 64pt tall now (4pt top
                // padding + the 60pt back-button hit area), so the
                // content shrinks by 64.
                .frame(minHeight: showNameStep ? geometry.size.height - 64 : geometry.size.height)
            }
            .safeAreaInset(edge: .top) {
                if showNameStep {
                    // Pinned page header (owner, Nov 30, 2026 —
                    // whole-app audit): the shared PinnedPageHeader
                    // above the ScrollView — never as its first row.
                    // 12/4 padding keeps the chevron exactly where
                    // the old 20/12 inset put it (12 + 30 = 42,
                    // 4 + 30 = 34).
                    PinnedPageHeader(horizontalPadding: 12, topPadding: 4) {
                        showNameStep = false
                        message = nil
                    }
                }
            }
            .background(DesignTokens.background)
        }
        // Build 43 (owner, Nov 17, 2026 — item 17): full-screen
        // cover, not a detent sheet — popups are always full size.
        .fullScreenCover(isPresented: $showForgotSheet) {
            ForgotPasswordSheet(email: email)
                // iPad width (owner, Nov 12, 2026): same treatment
                // as the Weekly Budget sheet — 600pt width in the
                // regular size class, in a full-screen cover.
                // Build 64 (C-5, follow-up) pattern, like
                // AddTransactionView: the overlay inside the cover —
                // the rate-limit countdown toast fires through
                // AppViewModel.showToast, which the root popup
                // cannot show from underneath this cover.
                .toastOverlay($appState.toast)
        }
        .onAppear {
            // Sign-out lands here fresh: password and message
            // cleared, sign-in panel (never stranded on the name
            // step). The email is NOT cleared here — it was already
            // pre-filled from Remember me in init (owner, Nov 12,
            // 2026), and setting it again in onAppear would fire
            // the email onChange and wipe the offline notice below.
            if appState.phase == .auth && !showNameStep {
                password = ""
                message = nil
            }
            // A boot-time offline notice (audit F-P1-2) shows once,
            // in the same box as any other sign-in message.
            if let notice = appState.authNotice {
                message = notice
                messageIsError = true
                appState.authNotice = nil
            }
            // Offer Face ID unlock when a protected session exists
            // and biometrics can evaluate.
            appState.refreshBiometricUnlockAvailability()
            // Smarter unlock (owner, Nov 11, 2026): prompt
            // automatically for a returning user who opted in. Safe
            // after an explicit sign-out — sign-out deletes the
            // protected session, so there is nothing to prompt for.
            // Never fires in the UI tests (they never opt in).
            if appState.biometricUnlockAvailable && !didAutoPromptBiometrics {
                didAutoPromptBiometrics = true
                Task { await unlockWithBiometrics() }
            }
        }
    }

    /// "Unlock with Face ID" / "Unlock with Touch ID", from the
    /// enrolled biometry kind.
    private var biometricUnlockLabel: String {
        appState.biometricUnlock.label
    }

    private var signInPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            // The mode switch (owner, Nov 29, 2026): a segmented
            // pill at the TOP of the form, above Email — "Sign In"
            // | "Create Account". The selected segment is solid
            // blue, so the mode is obvious at a glance; switching
            // clears any message from the other mode.
            SegmentedPill(selection: $authMode, options: [
                (.signIn, "Sign In"),
                (.createAccount, "Create Account"),
            ])
            .onChange(of: authMode) { _, _ in
                message = nil
                confirmPassword = ""
            }
            .accessibilityIdentifier("auth.mode")

            FieldLabel("Email", required: true, weight: .bold)
            TextField("Email", text: $email)
                // Dark Mode (owner's father, Nov 26, 2026): the
                // field background is hardcoded white, so the typed
                // text must be explicit ink — the system default is
                // white in Dark Mode and invisible on white.
                .foregroundColor(DesignTokens.ink)
                // Password AutoFill (owner, Nov 11, 2026): the email
                // field is the username field, so iOS offers to save
                // the login to the passwords app on sign-in and offers
                // to fill it in on return. The email keyboard stays.
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("auth.email")
                // Build 68 (item 7/13): exactly 48pt tall with 14pt
                // horizontal padding — the SAME height as the
                // Password field below (the Password row used to
                // render taller, because its 44pt eye/biometric
                // buttons stretched its padding). The trailing
                // padding is 36pt, not 14pt: it permanently reserves
                // room for the clear × (owner, Dec 1, 2026), so
                // typed text never runs underneath it and never
                // shifts when the × appears or disappears.
                .padding(.leading, 14)
                .padding(.trailing, 36)
                .frame(height: 48, alignment: .leading)
                .background(DesignTokens.fieldBackground)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(DesignTokens.border, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .clearButton(text: $email, label: "Clear email")

            FieldLabel("Password", required: true, weight: .bold)
            HStack(spacing: 12) {
                Group {
                    if showPassword {
                        TextField("Password", text: $password)
                            .accessibilityIdentifier("auth.password")
                    } else {
                        SecureField("Password", text: $password)
                            .accessibilityIdentifier("auth.password")
                    }
                }
                // Dark Mode (owner's father, Nov 26, 2026): the
                // field background is hardcoded white, so the typed
                // text must be explicit ink — the system default is
                // white in Dark Mode and invisible on white.
                .foregroundColor(DesignTokens.ink)
                .textContentType(.password)
                // Eye icon, not "Show"/"Hide" text (owner, Nov 12,
                // 2026). The 12pt spacing keeps it clear of the
                // biometric icon next to it. 44pt hit area (audit
                // A-P2-8): the icon stays 18pt, the tappable frame
                // is 44pt.
                Button { showPassword.toggle() } label: {
                    Image(systemName: showPassword ? "eye.slash" : "eye")
                        .font(.system(size: 18))
                        .foregroundStyle(DesignTokens.primary)
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .accessibilityLabel(showPassword ? "Hide Password" : "Show Password")
                // Biometric unlock as a small icon in the password
                // row (owner, Nov 11, 2026) — the manual trigger,
                // next to the field it unlocks. Shown only when a
                // protected session exists; the icon follows the
                // hardware (Face ID / Touch ID). Sign In mode only
                // — unlocking is a sign-in action, not a create one.
                if authMode == .signIn, appState.biometricUnlockAvailable {
                    Button {
                        Task { await unlockWithBiometrics() }
                    } label: {
                        Image(systemName: appState.biometricUnlock.biometryKind == .touchID ? "touchid" : "faceid")
                            .font(.system(size: 20))
                            .foregroundStyle(DesignTokens.primary)
                    }
                    // 44pt hit area (audit A-P2-8): the icon stays
                    // 20pt, the tappable frame is 44pt.
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel(biometricUnlockLabel)
                    .disabled(busy != nil)
                }
            }
            // Build 68 (item 7/13): exactly 48pt tall — the same
            // height as the Email field above. The 44pt eye /
            // biometric buttons fit inside 48pt; the old .padding(12)
            // around them made this row ~68pt tall.
            .padding(.horizontal, 14)
            .frame(height: 48, alignment: .leading)
            .background(DesignTokens.fieldBackground)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(DesignTokens.border, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 12))

            // Confirm Password (owner, Dec 1, 2026): the field is
            // in the layout ONLY in Create Account mode. The Nov 30
            // always-in-layout version (opacity 0 in Sign In mode)
            // left a dead ~90pt gap between the Password field and
            // the Sign In button. Now the button sits directly
            // under Password in Sign In mode, and in Create Account
            // mode the field appears and pushes the button down —
            // the logo, toggle, Email and Password never move
            // (top stays anchored, only the bottom extends).
            // The two fields must match (validated in
            // createAccountTapped via AuthValidation).
            if authMode == .createAccount {
                VStack(alignment: .leading, spacing: 12) {
                    FieldLabel("Confirm Password", required: true, weight: .bold)
                    HStack(spacing: 12) {
                        Group {
                            if showConfirmPassword {
                                TextField("Confirm Password", text: $confirmPassword)
                                    .accessibilityIdentifier("auth.confirmPassword")
                            } else {
                                SecureField("Confirm Password", text: $confirmPassword)
                                    .accessibilityIdentifier("auth.confirmPassword")
                            }
                        }
                        .foregroundColor(DesignTokens.ink)
                        .textContentType(.newPassword)
                        Button { showConfirmPassword.toggle() } label: {
                            Image(systemName: showConfirmPassword ? "eye.slash" : "eye")
                                .font(.system(size: 18))
                                .foregroundStyle(DesignTokens.primary)
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .accessibilityLabel(showConfirmPassword ? "Hide Confirm Password" : "Show Confirm Password")
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 48, alignment: .leading)
                    .background(DesignTokens.fieldBackground)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(DesignTokens.border, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }

            if let message {
                if messageIsError { DismissableErrorBox(message) { self.message = nil } } else { InfoBox(message) }
            }

            // ONE primary button (owner, Nov 29, 2026): its label
            // follows the mode — "Sign In" in sign-in mode,
            // "Create Account" in create mode — so the wrong
            // action cannot be tapped. The old side-by-side pair
            // (blue Sign In + dark Create Account) is gone.
            Button(authMode == .signIn ? (busy == "signIn" ? "Signing in…" : "Sign In") : "Create Account") {
                if authMode == .signIn {
                    Task { await signIn() }
                } else {
                    createAccountTapped()
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier(authMode == .signIn ? "auth.signIn" : "auth.createAccount")
            .disabled(busy != nil)

            // Sign In mode only: Remember me and Forgot Password
            // belong to signing in, never to creating an account.
            if authMode == .signIn {
            // Remember me (owner, Nov 12, 2026): the row shows
            // ALWAYS — the Nov 12 hide-when-biometrics-on rule is
            // reversed. The owner was at the sign-in screen with
            // biometrics available and still faced an empty Email
            // field, so the hidden row did not help him. Ticked
            // (the default) keeps the session across launches AND
            // saves the email locally so the sign-in screen
            // pre-fills it; unticked signs in into memory only, so
            // closing the app signs the user out, and clears any
            // saved email immediately. The checkbox is ONE rounded
            // square (the app's squarish style), the whole row is
            // the tap target.
            Button {
                rememberMe.toggle()
            } label: {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6)
                            // Dark theme (owner, Nov 29, 2026): the
                            // white checkmark sits on the checked
                            // fill, so it takes the fixed primary
                            // fill — white on the lightened
                            // dark-mode primary would fail contrast.
                            // The unchecked box is the card surface.
                            .fill(rememberMe ? DesignTokens.primaryFill : DesignTokens.surface)
                            .frame(width: 22, height: 22)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(
                                        rememberMe ? DesignTokens.primaryFill : Color(hex: "#9ca3af"),
                                        lineWidth: 1.5
                                    )
                            )
                        if rememberMe {
                            Image(systemName: "checkmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    Text("Remember me")
                        .font(.system(size: 15))
                        .foregroundStyle(DesignTokens.ink)
                }
                // Whole-row tap target (owner, Nov 15, 2026 app-wide
                // pass): the row toggles anywhere across its width,
                // not just on the checkbox and the words.
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("auth.rememberMe")
            .padding(.top, 4)
            // Toggling writes the remembered email right away:
            // unticking clears it immediately (not just "stop
            // saving"), re-ticking saves whatever is typed so a
            // later sign-out still pre-fills. The sign-in itself
            // saves again on success (see signIn()).
            .onChange(of: rememberMe) { _, ticked in
                if ticked {
                    if !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        RememberedEmail().save(email)
                    }
                } else {
                    RememberedEmail().clear()
                }
            }

            // Forgot password (owner, Nov 12, 2026): always opens
            // the dedicated screen — it never sends the email
            // straight from here. The sheet has the email field and
            // the Reset Password button; the email goes out only
            // when the user presses it.
            Button("Forgot Password?") {
                showForgotSheet = true
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(DesignTokens.primary)
            .underline()
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
            } // Sign In mode only (Remember me + Forgot Password).

            // The big "Unlock with Touch ID" button is gone (owner,
            // Nov 11, 2026): biometric unlock is now the auto-prompt
            // on open plus the icon in the password row above.
        }
        // A failed sign-in message leaves when the user starts
        // fixing the fields (owner rule, Nov 11 2026 — error
        // messages must not stay for good).
        .onChange(of: email) { message = nil }
        .onChange(of: password) { message = nil }
        .onChange(of: confirmPassword) { message = nil }
    }

    private var nameStep: some View {
        NameStepView(
            email: email,
            password: password,
            onCreated: {
                // Account created and signed in: remember the email
                // exactly as a password sign-in would (owner, Nov 12,
                // 2026) — the next sign-in screen pre-fills it.
                // Email confirmation is OFF (owner, Nov 24, 2026),
                // so sign-up signs in directly and this always
                // runs at creation.
                if rememberMe {
                    RememberedEmail().save(email)
                } else {
                    RememberedEmail().clear()
                }
                Task { await appState.boot() }
            }
        )
    }

    // MARK: Actions

    /// Face ID unlock: on success boot into the app; on cancel stay
    /// silent on the password screen; on failure show the message in
    /// the inline error box (the password screen is the fallback).
    private func unlockWithBiometrics() async {
        busy = "faceID"
        message = nil
        switch await appState.unlockWithBiometrics() {
        case .unlocked:
            busy = nil
            await appState.boot()
        case .cancelled:
            busy = nil
        case .failed(let text):
            message = text
            messageIsError = true
            busy = nil
        }
    }

    private func signIn() async {
        if let error = AuthValidation.signInError(email: email, password: password) {
            message = error
            messageIsError = true
            return
        }
        busy = "signIn"
        message = nil
        // Remember me: pick the session store BEFORE signing in, so
        // the session lands in the right place. Unticked signs in
        // into memory only (InMemorySessionStore) — closing the app
        // signs the user out. When biometric unlock is on, the
        // protected Keychain session already keeps the user signed
        // in — never swap that store away.
        if !appState.biometricUnlockAvailable {
            appState.client.replaceSessionStore(
                rememberMe ? KeychainSessionStore() : InMemorySessionStore())
        }
        do {
            _ = try await appState.client.signIn(
                email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password)
            // Remember me (owner, Nov 12, 2026): a successful
            // sign-in remembers the email for the next sign-in
            // screen when ticked — even with biometrics on, where
            // the session store is left alone above. Unticked
            // clears any saved email (the toggle already cleared
            // it; this covers a sign-in that never toggled).
            if rememberMe {
                RememberedEmail().save(email)
            } else {
                RememberedEmail().clear()
            }
            // No "Signed in." message: boot() changes phase
            // immediately, so it was never rendered (audit F-P2-13).
            busy = nil
            await appState.boot()
        } catch let error as OnBudgetError {
            if case .invalidCredentials = error {
                // Per-field wording (owner, Nov 11, 2026): the check
                // says which field was wrong. If the check itself
                // fails, keep the generic message — never guess.
                let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
                let exists = try? await appState.client.functions.checkEmailExists(email: trimmed)
                message = SignInErrorMessage.invalidCredentials(emailExists: exists)
            } else {
                // Audit A-P2-7: show the sanitised displayMessage,
                // never raw transport text. Audit A-P2-9: an
                // unconfirmed email names the next step — GoTrue
                // answers "Email not confirmed" with no guidance.
                // There is no in-app resend (verified: no resend
                // path exists in the native code), so the step is
                // to check the inbox for the confirmation link.
                let text = error.displayMessage
                if text.lowercased().contains("not confirmed") {
                    message = "Email not confirmed. Check your inbox for the confirmation link, then sign in again."
                } else {
                    message = text
                }
            }
            messageIsError = true
            busy = nil
        } catch {
            // A non-OnBudgetError here cannot be a credential failure
            // (those arrive as OnBudgetError via fromAuthResponse) —
            // never blame the password for a transport surprise.
            message = "Could not sign in. Try again."
            messageIsError = true
            busy = nil
        }
    }

    private func createAccountTapped() {
        if let error = AuthValidation.createAccountError(email: email, password: password) {
            message = error
            messageIsError = true
            return
        }
        // Create mode has a Confirm Password field (owner, Nov 29,
        // 2026): the two must match before the name step. Reuses
        // the reset-password check — same 8-character rule and the
        // same "do not match" message.
        if let error = AuthValidation.newPasswordError(password: password, confirm: confirmPassword) {
            message = error
            messageIsError = true
            return
        }
        message = nil
        showNameStep = true
    }
}

// MARK: - Create-account name step

/// "Choose Your Name" (live.js:2440-2530). The name is stored as
/// auth metadata `full_name` at sign-up time, never as a separate
/// call. Build 43 (owner, Nov 17, 2026 — item 11): first + last name
/// are collected as SEPARATE fields, and the stored display name is
/// the derived short form — first name + last initial + "."
/// (e.g. "Shuki" + "Friedman" -> "Shuki F."), via the shared
/// `shortMemberName` helper, so the Members list can show the
/// "First L." form (item 10) without ever storing a full last name
/// as the display name. Same `signUp` call as before — only the
/// derived string changes. Email confirmation is OFF (owner,
/// Nov 24, 2026), so sign-up signs in directly — there is no
/// "check your email" step (build 75 removed the dead
/// confirmation branch and its stale ON comments).
public struct NameStepView: View {
    let email: String
    let password: String
    let onCreated: () -> Void

    @EnvironmentObject private var appState: AppViewModel
    @State private var firstName = ""
    @State private var lastName = ""
    @State private var message: String?
    @State private var busy = false

    public init(email: String, password: String, onCreated: @escaping () -> Void) {
        self.email = email
        self.password = password
        self.onCreated = onCreated
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // The back button lives in the auth screen's pinned
            // safeAreaInset above this form (owner, Nov 30, 2026
            // — it scrolled off-screen with the keyboard up when
            // it was the first row here).
            Text("Choose Your Name")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
                FieldLabel("First Name", required: true, weight: .bold)
                TextField("First Name", text: $firstName)
                    // Dark Mode (owner's father, Nov 26, 2026):
                    // the field background is hardcoded white, so
                    // the typed text must be explicit ink — the
                    // system default is white in Dark Mode and
                    // invisible on white.
                    .foregroundColor(DesignTokens.ink)
                    .textContentType(.givenName)
                    .textInputAutocapitalization(.words)
                    .accessibilityIdentifier("auth.firstName")
                    // Trailing padding is 36pt, not 14pt: it
                    // permanently reserves room for the clear ×
                    // (owner, Dec 1, 2026), so typed text never
                    // runs underneath it and never shifts when the
                    // × appears or disappears.
                    .padding(.leading, 14)
                    .padding(.trailing, 36)
                    .padding(.vertical, 14)
                    .background(DesignTokens.fieldBackground)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(DesignTokens.border, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .clearButton(text: $firstName, label: "Clear first name")
                    .onChange(of: firstName) { message = nil }
                FieldLabel("Last Name", required: true, weight: .bold)
                TextField("Last Name", text: $lastName)
                    // Dark Mode (owner's father, Nov 26, 2026):
                    // the field background is hardcoded white, so
                    // the typed text must be explicit ink — the
                    // system default is white in Dark Mode and
                    // invisible on white.
                    .foregroundColor(DesignTokens.ink)
                    .textContentType(.familyName)
                    .textInputAutocapitalization(.words)
                    .accessibilityIdentifier("auth.lastName")
                    // Trailing padding is 36pt, not 14pt: it
                    // permanently reserves room for the clear ×
                    // (owner, Dec 1, 2026), so typed text never
                    // runs underneath it and never shifts when the
                    // × appears or disappears.
                    .padding(.leading, 14)
                    .padding(.trailing, 36)
                    .padding(.vertical, 14)
                    .background(DesignTokens.fieldBackground)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(DesignTokens.border, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .clearButton(text: $lastName, label: "Clear last name")
                    .onChange(of: lastName) { message = nil }
                if let message { DismissableErrorBox(message) { self.message = nil } }
                Button(busy ? "Creating Account…" : "Create Account") { Task { await createAccount() } }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("auth.createAccountConfirm")
                    .disabled(busy)
        }
    }

    /// Build 43 (owner, Nov 17, 2026 — item 11): both name fields
    /// are required, 40 characters max each — the derived "First L."
    /// display name then stays far under the server's 80-char cap.
    /// Kept here, not in AuthValidation: Formatting.swift is outside
    /// this build's files.
    private func nameFieldsError(first: String, last: String) -> String? {
        if first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter your first name."
        }
        if last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter your last name."
        }
        if first.count > 40 || last.count > 40 {
            return "First and last names must be 40 characters or fewer."
        }
        return nil
    }

    private func createAccount() async {
        let first = firstName.trimmingCharacters(in: .whitespacesAndNewlines)
        let last = lastName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let error = nameFieldsError(first: first, last: last) {
            message = error
            return
        }
        busy = true
        message = nil
        do {
            let outcome = try await appState.client.signUp(
                email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                // Build 43 (owner, Nov 17, 2026 — items 10–11): the
                // stored display name is the derived "First L."
                // form ("Shuki" + "Friedman" -> "Shuki F."). Same
                // signUp call and same `full_name` metadata key as
                // before — only the derived string changes.
                fullName: shortMemberName("\(first) \(last)"),
                redirectTo: AppDeepLinks.emailConfirmed)
            busy = false
            switch outcome {
            case .signedIn:
                onCreated()
            case .needsConfirmation:
                // Email confirmation is OFF (owner, Nov 24, 2026),
                // so the server auto-confirms and this case is
                // unreachable in practice — but the client API
                // still defines it, so it stays explicit rather
                // than a default. If it ever fired, the user is
                // not signed in, so stay on this step with the
                // next step in the inline message box (the old
                // persistent "Check Your Email" screen is gone —
                // build 75 removed it as dead code).
                message = "Check your email to confirm it, then sign in."
            }
        } catch let error as OnBudgetError {
            // The server's already-registered error surfaces HERE, at
            // the name step — the earliest point it can be known (the
            // sign-in card's Create Account button makes no server
            // call, same as the web; there is no email-existence
            // check to call). Name the problem and point at sign-in
            // (owner, Nov 11, 2026); other failures stay generic.
            if error.userMessage.lowercased().contains("already registered") {
                message = "An account already exists for this email. Sign in instead."
            } else {
                message = "Could not create the account. Try again."
            }
            busy = false
        } catch {
            message = "Could not create the account. Try again."
            busy = false
        }
    }
}

// MARK: - Forgot password sheet

/// Dedicated forgot-password screen (owner, Nov 12, 2026): Email
/// input + "Send Reset Link". The email goes out ONLY when the user
/// presses the button — tapping "Forgot Password?" on sign-in never
/// sends anything by itself. After sending, the sheet stays open on
/// a confirmation state ("Check Your Email") with Done + Send Again,
/// instead of dismissing into a toast (live.js:2399-2410: 3-step
/// message, generic wording either way).
public struct ForgotPasswordSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: AppViewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var email: String
    @State private var message: String?
    @State private var busy = false
    /// Set on a successful send: the sheet swaps the form for the
    /// confirmation state and stays open until the user taps Done.
    @State private var sent = false
    @State private var sentEmail = ""
    /// Live rate-limit countdown (owner, Dec 1, 2026): GoTrue
    /// answers a too-soon resend with 429 "For security purposes,
    /// you can only request this after N seconds" — the number is
    /// the server's own remaining time. While a countdown is
    /// running, the sheet shows the app's one-line top toast
    /// ticking down each second and clears it when the cooldown
    /// ends; the static red box is never used for this case.
    @State private var cooldownRemaining: Int?
    @State private var countdownTask: Task<Void, Never>?

    public init(email: String) {
        self._email = State(initialValue: email)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Build 75 (B10): the standard SheetHeader — X top
            // left, Title Case title centred — instead of the
            // custom Done/Cancel text button + title row. The
            // swipe-right-to-dismiss comes from SheetHeader too
            // (the explicit .sheetSwipeBack() below is gone).
            SheetHeader(title: "Forgot Password?", onClose: { dismiss() })
            if sent {
                Text("Check Your Email")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
                InfoBox("If an account exists for \(sentEmail), a password-reset link was sent to it.")
                Text("Check your inbox (and spam folder) for the link. The link opens the STAGE app, where you choose a new password. If the link has expired, send a fresh one from here.")
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.ink)
                // Audit A-P2-10: the error box sits above the
                // buttons, like everywhere else — not below them.
                if let message { DismissableErrorBox(message) { self.message = nil } }
                HStack(spacing: 12) {
                    Button("Done") { dismiss() }
                        .buttonStyle(PrimaryButtonStyle())
                    Button(busy ? "Sending…" : "Send Again") { Task { await send() } }
                        .buttonStyle(TertiaryButtonStyle())
                        .disabled(busy)
                }
            } else {
                // Steps as a proper list (owner, Nov 12, 2026):
                // the run-on "Step 1: ... Step 2: ... Step 3: ..."
                // paragraph was hard to scan. One step per line,
                // short; the expired-link note sits below, quiet.
                VStack(alignment: .leading, spacing: 8) {
                    forgotStep(number: 1, text: "Enter the email for your account.")
                    forgotStep(number: 2, text: "Check your inbox for the reset link.")
                    forgotStep(number: 3, text: "Choose a new password on that page, then return here to sign in.")
                }
                Text("If the link has expired, send a fresh one from here.")
                    .font(.system(size: 13))
                    .foregroundStyle(DesignTokens.muted)
                FieldLabel("Email", required: true, weight: .bold)
                TextField("Email", text: $email)
                    // Dark Mode (owner's father, Nov 26, 2026):
                    // the field background is hardcoded white, so
                    // the typed text must be explicit ink — the
                    // system default is white in Dark Mode and
                    // invisible on white.
                    .foregroundColor(DesignTokens.ink)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("auth.forgotEmail")
                    .onChange(of: email) { message = nil }
                    // Audit, Dec 1, 2026: the clear ×, like the
                    // sign-in email field — the trailing 36pt is
                    // permanently reserved for it, so typed text
                    // never runs underneath it.
                    .padding(.leading, 14)
                    .padding(.trailing, 36)
                    .padding(.vertical, 14)
                    .background(DesignTokens.fieldBackground)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(DesignTokens.border, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .fieldClearButton(text: $email, label: "Clear email")
                if let message { DismissableErrorBox(message) { self.message = nil } }
                HStack(spacing: 12) {
                    Button(busy ? "Sending…" : "Send Reset Link") { Task { await send() } }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(busy)
                }
            }
            // Build 43 (owner, Nov 17, 2026 — item 18): the
            // trailing Spacer top-anchors the content in the
            // full-screen cover — without it the short form
            // centres itself vertically in the full screen.
            Spacer()
        }
        .padding(20)
        // iPad width (owner, Nov 12, 2026): with detents at the
        // presentation site, the sheet opens at a compact medium
        // height — so a fixed 600pt width here actually widens
        // the sheet on iPad (regular size class) instead of the
        // system ~540pt form sheet. On iPhone (compact) no width
        // is fixed and the sheet stays full-width. The trailing
        // Spacer is gone: it stretched the middle empty against
        // the tall form sheet.
        .frame(width: horizontalSizeClass == .regular ? 600 : nil)
        // Dismissing mid-countdown stops the ticking task and
        // clears the countdown toast, so it never lingers over
        // the sign-in screen after the sheet is gone.
        .onDisappear {
            stopCountdown()
            clearCountdownToastIfOurs()
        }
    }

    /// One step row: bold "Step N:" + short text. Used by the
    /// steps list (owner, Nov 12, 2026).
    private func forgotStep(number: Int, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("Step \(number):")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(DesignTokens.ink)
            Text(text)
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.ink)
        }
    }

    private func send() async {
        // A countdown already running: just re-show the toast with
        // the current remaining time — re-hitting the server while
        // it is still rate-limiting us buys nothing. The button
        // stays tappable throughout (no greyed-out buttons).
        if let remaining = cooldownRemaining {
            appState.showToast("You can resend in \(remaining)s", kind: .info)
            return
        }
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AuthValidation.isValidEmail(trimmed) else {
            message = "Enter a valid email address."
            return
        }
        busy = true
        message = nil
        do {
            try await appState.client.requestPasswordReset(
                email: trimmed, redirectTo: AppDeepLinks.resetPassword)
            busy = false
            sent = true
            sentEmail = trimmed
        } catch let error as OnBudgetError {
            busy = false
            // Rate-limited: the frozen red box is gone for this
            // case — the live countdown toast carries it instead
            // (owner, Dec 1, 2026). Every other error keeps the
            // inline box, with the sanitised displayMessage, never
            // raw transport text (audit A-P2-7).
            if case .rateLimited(let serverMessage) = error {
                startCooldown(from: serverMessage)
            } else {
                message = error.displayMessage
            }
        } catch {
            message = "Could not send the reset link. Try again."
            busy = false
        }
    }

    /// Parse the server's remaining seconds out of GoTrue's message
    /// ("…you can only request this after N seconds"). The number is
    /// the server's own remaining time, so the countdown shows the
    /// real wait — not a hardcoded guess. Fallback 3s: the number
    /// the owner actually saw, and a safe over-estimate of the
    /// project's 2s `rate_limit_email_sent` (verified via the
    /// Supabase Management API, Dec 1, 2026).
    private static func rateLimitSeconds(from message: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"after (\d+) seconds?"#),
              let match = regex.firstMatch(
                in: message,
                range: NSRange(message.startIndex..., in: message)),
              let digitRange = Range(match.range(at: 1), in: message) else {
            return nil
        }
        return Int(message[digitRange])
    }

    /// Start the live countdown toast from the server's message.
    private func startCooldown(from serverMessage: String) {
        startCooldown(seconds: Self.rateLimitSeconds(from: serverMessage) ?? 3)
    }

    /// Show the one-line top toast ticking down each second, and
    /// clear it on its own when the cooldown ends. Each tick posts
    /// a fresh toast (a new id restarts the 4s auto-dismiss), so the
    /// banner never vanishes mid-countdown; the banner has no entry
    /// animation, so the text just updates in place.
    private func startCooldown(seconds: Int) {
        stopCountdown()
        let total = max(seconds, 1)
        cooldownRemaining = total
        appState.showToast("You can resend in \(total)s", kind: .info)
        countdownTask = Task {
            while let remaining = cooldownRemaining, remaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                let next = remaining - 1
                cooldownRemaining = next
                if next > 0 {
                    appState.showToast("You can resend in \(next)s", kind: .info)
                } else {
                    // Cooldown over: the toast clears itself.
                    clearCountdownToastIfOurs()
                    cooldownRemaining = nil
                }
            }
        }
    }

    private func stopCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        cooldownRemaining = nil
    }

    /// Clear the countdown toast — but only if it is still the one
    /// showing. Another action may have replaced it meanwhile.
    private func clearCountdownToastIfOurs() {
        if appState.toast?.message.hasPrefix("You can resend in") == true {
            appState.toast = nil
        }
    }
}

// MARK: - Reset-password completion (deep link)

/// Native completion of the reset flow (reset.html, verified
/// Nov 9, 2026): heading "Choose a New Password", the "Step 3 of
/// the reset…" intro, "Password requirements: at least 8 characters.
/// Both fields must match.", New Password + Confirm New Password
/// each with an eye-icon toggle (audit A-P2-4), "Save New Password" (full-width
/// primary), Back top-left. Messages are the reset page's exact texts.
public struct ResetPasswordView: View {
    @EnvironmentObject private var appState: AppViewModel
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var showNew = false
    @State private var showConfirm = false
    @State private var message: String?
    @State private var messageIsError = false
    @State private var busy = false
    @State private var exchanging = true

    public init() {}

    public var body: some View {
        // Same vertical balance as the sign-in screen (owner, Nov 11,
        // 2026): centered when the content fits, scrolling when tall.
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Spacer(minLength: 0)
                    AuthBrandHeader()
                    Text("Choose a New Password")
                        .font(.system(size: 22, weight: .bold))
                    Text("Step 3 of the reset: you asked for a link, checked your inbox, and opened it here. Now choose a new password, then return to sign-in with it. If this link has expired, go back to sign-in and use Forgot password? again for a fresh link.")
                        .font(.system(size: 15))
                        .foregroundStyle(DesignTokens.muted)
                    Text("Password requirements: at least 8 characters. Both fields must match.")
                        .font(.system(size: 15))
                        .foregroundStyle(DesignTokens.muted)
                    if exchanging {
                        // Nov 26, 2026 (loading audit): while the
                        // link is being checked the page showed a
                        // short centred loader where the form
                        // belongs, so the footer jumped down when
                        // the two fields + Save button arrived.
                        // The loading state is now skeleton blocks
                        // shaped exactly like that form (label +
                        // 48pt field, twice, then the Save button),
                        // so the page holds its height until the
                        // form renders — no spinner, no text.
                        VStack(alignment: .leading, spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                SkeletonBlock(width: 110, height: 17, cornerRadius: 6)
                                SkeletonBlock(width: nil, height: 48, cornerRadius: 12)
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                SkeletonBlock(width: 150, height: 17, cornerRadius: 6)
                                SkeletonBlock(width: nil, height: 48, cornerRadius: 12)
                            }
                            SkeletonBlock(width: nil, height: 45, cornerRadius: 10)
                                .padding(.top, 4)
                        }
                        .accessibilityLabel("Loading")
                    } else {
                        passwordField(label: "New Password", text: $newPassword, showing: $showNew)
                            .onChange(of: newPassword) { message = nil }
                        passwordField(label: "Confirm New Password", text: $confirmPassword, showing: $showConfirm)
                            .onChange(of: confirmPassword) { message = nil }
                        if let message {
                            // Inline success is GREEN (owner decision,
                            // Nov 12, 2026): "Password saved…" renders
                            // in a SuccessBox, not the blue InfoBox.
                            if messageIsError { DismissableErrorBox(message) { self.message = nil } } else { SuccessBox(message) }
                        }
                        Button(busy ? "Saving…" : "Save New Password") { Task { await save() } }
                            .buttonStyle(PrimaryButtonStyle())
                            .disabled(busy)
                        .padding(.top, 4)
                    }
                    AuthFooter()
                        .padding(.top, 8)
                    Spacer(minLength: 0)
                }
                .padding(20)
                // Build 129: the pinned header above takes 68pt
                // (8pt top padding + the 60pt back-button hit
                // area), so the content centres in the remaining
                // height — otherwise the page would scroll by the
                // header's height even when the form fits.
                .frame(minHeight: geometry.size.height - 68)
            }
            // Pinned page header (owner, Nov 30, 2026 — whole-app
            // audit): the BackButton was the first row INSIDE the
            // ScrollView's VStack — with the keyboard up (two
            // password fields) it scrolled off-screen, the same
            // defect as the auth name step. The shared
            // PinnedPageHeader sits above the ScrollView and never
            // scrolls. And it is NEVER disabled: a greyed-out back
            // button breaks the no-greyed-out-buttons rule — while
            // the save is busy the tap is simply ignored.
            .safeAreaInset(edge: .top) {
                PinnedPageHeader {
                    guard !busy else { return }
                    appState.pendingResetCode = nil
                    appState.resetLinkError = nil
                    // Audit A-P1-1: re-validate the stored
                    // session instead of forcing `.auth` — a
                    // signed-in user who opened a stale link
                    // goes back into the app; only a dead
                    // session lands on Auth. (The post-save
                    // path still returns to sign-in: the
                    // password just changed.)
                    Task { await appState.boot() }
                }
            }
            .background(DesignTokens.background)
        }
        .task {
            // Exchange the code (or adopt the fragment session);
            // a bad code shows the reset page's exact message.
            if let error = appState.resetLinkError {
                message = error
                messageIsError = true
                exchanging = false
                return
            }
            let ok = await appState.exchangeResetCode()
            if !ok {
                message = appState.resetLinkError
                    ?? "This reset link could not be used. Request a new one from the sign-in screen."
                messageIsError = true
            }
            exchanging = false
        }
    }

    private func passwordField(label: String, text: Binding<String>, showing: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 14, weight: .bold))
            HStack {
                Group {
                    if showing.wrappedValue {
                        TextField(label, text: text)
                    } else {
                        SecureField(label, text: text)
                    }
                }
                // Dark Mode (owner's father, Nov 26, 2026): the
                // field background is hardcoded white, so the typed
                // text must be explicit ink — the system default is
                // white in Dark Mode and invisible on white.
                .foregroundColor(DesignTokens.ink)
                .textContentType(.newPassword)
                // Eye icon, not "Show"/"Hide" text (audit A-P2-4):
                // the reset fields match the sign-in field. 44pt hit
                // area (audit A-P2-8); the icon stays 18pt.
                Button { showing.wrappedValue.toggle() } label: {
                    Image(systemName: showing.wrappedValue ? "eye.slash" : "eye")
                        .font(.system(size: 18))
                        .foregroundStyle(DesignTokens.primary)
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .accessibilityLabel(showing.wrappedValue ? "Hide Password" : "Show Password")
            }
            // Build 68 (item 7/13): exactly 48pt tall, 14pt
            // horizontal padding — matches the sign-in fields.
            .padding(.horizontal, 14)
            .frame(height: 48, alignment: .leading)
            .background(DesignTokens.fieldBackground)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(DesignTokens.border, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    private func save() async {
        if let error = AuthValidation.newPasswordError(password: newPassword, confirm: confirmPassword) {
            message = error
            messageIsError = true
            return
        }
        busy = true
        do {
            try await appState.client.changePassword(newPassword)
            appState.pendingResetCode = nil
            // Speed (Dec 1, 2026): the save used to sit on this
            // screen for 2s after saving so the confirmation
            // message could be read, then navigated — a dead wait
            // after a tap. It now navigates at once and the
            // confirmation rides as a top toast on the sign-in
            // screen (the toast overlay renders in the .auth
            // phase — ContentView enables it whenever the phase
            // is not .app). Busy stays on until the phase change
            // (audit F-P2-2): clearing it earlier left Save
            // tappable again mid-save. The view unmounts on the
            // phase change.
            appState.showToast("Password saved. You can now sign in with it.", kind: .success)
            appState.phase = .auth
            busy = false
        } catch {
            message = "Could not save the new password. The link may have expired — request a new one from the sign-in screen."
            messageIsError = true
            busy = false
        }
    }
}

// MARK: - Session expired

/// "Your sign-in expired" + Sign In Again (live.js tx-list auth
/// failure; OnBudgetError.sessionExpired).
public struct SessionExpiredView: View {
    @ObservedObject var appState: AppViewModel
    public init(appState: AppViewModel) { self.appState = appState }
    public var body: some View {
        // Vertical balance (audit A-P2-11): the old Spacer()s sat
        // inside a ScrollView with no height to share, so they
        // collapsed and the content top-packed. Same GeometryReader
        // + minHeight pattern as the sign-in screen: a short screen
        // centers the content, a tall one still scrolls (audit
        // F-P2-6), and large Dynamic Type is not clipped.
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 16) {
                    Spacer(minLength: 0)
                    AuthBrandHeader()
                    Spacer()
                    Text("Your Sign-In Expired")
                        .font(.system(size: 22, weight: .bold))
                    Text("Sign in again to see your household.")
                        .font(.system(size: 15))
                        .foregroundStyle(DesignTokens.muted)
                    Button("Sign In Again") { appState.signInAgain() }
                        .buttonStyle(PrimaryButtonStyle())
                        .frame(maxWidth: 320)
                    Spacer()
                    AuthFooter()
                    Spacer(minLength: 0)
                }
                .padding(20)
                .frame(minHeight: geometry.size.height)
            }
            .background(DesignTokens.background)
        }
    }
}
