// STAGE — Settings: Profile card (live web v66, §10.1).
//
// Display name + email; Save Name + Save Email BOTH primary blue;
// Change Password grey tertiary. Sign-out. Delete Account lives in
// the Account & Household card (MembersSettingsView) per the web,
// where it sits under the members list.
//
// Wiring (exact API calls):
// - Save Name: `SupabaseClient.updateDisplayName(_:)` — auth metadata
//   only (`full_name`), no SQL, no new column.
// - Save Email: `SupabaseClient.updateEmail(_:)` — the sign-in email
//   does NOT change until the new address is confirmed.
// - Change Password: `SupabaseClient.changePassword(_:)` (min 8 chars,
//   checked before the call).
// - Sign Out: `SupabaseClient.signOut()` then `context.onSignOut()`.
// - Delete Account: see MembersSettingsView (two-step confirm,
//   `EdgeFunctionsClient.deleteAccount()`, push-token unregister
//   best-effort, then sign-out + "Your account was deleted.").

import SwiftUI
import OnBudgetKit

@MainActor
final class ProfileSettingsViewModel: ObservableObject {
    @Published var name: String
    @Published var email: String
    /// The new address awaiting confirmation after a successful
    /// Save Email. The sign-in email does NOT change until the new
    /// address is confirmed, so the field keeps showing the pending
    /// address with a persistent "Confirmation pending" note under
    /// it — the user must never mistake it for the current one
    /// (audit S-P2-5). Clears on the next open (fresh view model).
    @Published var pendingEmailConfirmation: String?
    /// The new address awaiting the user's IN-APP confirmation
    /// (build 48, owner Nov 19, 2026 — "you should NOT be able to
    /// change your email typing in the Profile without confirming").
    /// Save Email validates the typed address and sets this; the
    /// alert shows it back and only "Send Confirmation" calls
    /// `confirmSaveEmail()`, which sends the Supabase confirmation
    /// to the new address. A mistype never goes straight through.
    @Published var emailConfirm: String?
    @Published var isSavingName = false
    @Published var isSavingEmail = false
    @Published var isSigningOut = false
    @Published var showChangePassword = false
    @Published var newPassword = ""
    @Published var showNewPassword = false
    @Published var passwordAlert: PasswordAlert?

    /// Persistent inline save error (audit CF-1, Nov 12 2026):
    /// a name/email save failure used to be toast-only, so the
    /// message vanished after 4s before the user could act on it.
    /// The toast still fires; this box ALSO stays on the Profile
    /// card until the next save attempt or a tap dismisses it.
    @Published var saveError: String?

    /// Face ID unlock (native v1, opt-in): shown only when the
    /// device can evaluate biometrics. Hidden entirely on devices
    /// without enrolled biometrics — including the simulator, so the
    /// UI tests' Sign Out button never moves.
    @Published var faceIDAvailable = false
    @Published var faceIDEnabled = false

    /// "Unlock with Face ID" / "Unlock with Touch ID", from the
    /// enrolled biometry kind.
    var faceIDLabel: String { "Unlock with \(faceIDBiometryName)" }
    /// "Face ID" / "Touch ID", for the explainer line.
    var faceIDBiometryName: String {
        biometricUnlock.biometryKind == .touchID ? "Touch ID" : "Face ID"
    }

    enum PasswordAlert: Identifiable {
        case tooShort
        case changed
        case failed

        var id: String {
            switch self {
            case .tooShort: return "tooShort"
            case .changed: return "changed"
            case .failed: return "failed"
            }
        }
    }

    private let context: SettingsContext
    private let toast: ToastState
    private let biometricUnlock: BiometricUnlock

    init(context: SettingsContext, toast: ToastState, biometricUnlock: BiometricUnlock = BiometricUnlock()) {
        self.context = context
        self.toast = toast
        self.biometricUnlock = biometricUnlock
        self.name = context.displayName ?? ""
        self.email = context.email ?? ""
        refreshFaceIDState()
    }

    // MARK: - Face ID unlock

    /// Re-read the toggle state from the Keychain (the source of
    /// truth) and whether biometrics can evaluate. Non-prompting.
    func refreshFaceIDState() {
        faceIDAvailable = biometricUnlock.canEvaluate
        faceIDEnabled = biometricUnlock.isEnabled
    }

    /// Toggle handler. Turning ON evaluates Face ID once, then
    /// moves the live session into the biometric Keychain store;
    /// turning OFF deletes the Keychain item and swaps the client
    /// back to the UserDefaults store (no prompt needed to turn it
    /// off). A failed or cancelled opt-in leaves the toggle off.
    func setFaceID(_ enabled: Bool) async {
        if enabled {
            do {
                try await biometricUnlock.enable(client: context.client)
                toast.show("\(faceIDBiometryName) unlock is on. You can unlock with \(faceIDBiometryName) instead of typing your password.", kind: .success)
            } catch let error as BiometricUnlockError {
                if error == .cancelled {
                    // Silent: the user backed out of the prompt.
                } else {
                    // Audit A-P2-2: the message names the device's
                    // actual biometry kind.
                    toast.showError(error.userMessage(for: biometricUnlock.biometryKind))
                }
            } catch {
                toast.showError("Could not turn on \(faceIDBiometryName) unlock. Try again.")
            }
        } else {
            // Silent when nothing was enabled: flipping the toggle
            // back off after a failed opt-in re-fires this handler,
            // and it must not overwrite the real error toast with an
            // "is off" message.
            guard biometricUnlock.isEnabled else {
                refreshFaceIDState()
                return
            }
            biometricUnlock.disable(client: context.client)
            toast.show("\(faceIDBiometryName) unlock is off. Your saved unlock was removed.", kind: .success)
        }
        refreshFaceIDState()
    }

    // MARK: - Save Name

    func saveName() async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            toast.showError("Enter a name to save.")
            return
        }
        guard !isSavingName else { return }
        saveError = nil
        isSavingName = true
        defer { isSavingName = false }
        do {
            _ = try await context.client.updateDisplayName(trimmed)
            // Build 43 (owner, Nov 17, 2026 — item 9): the Members
            // list reads `household_members.display_name`, a snapshot
            // that nothing updates after member creation — so push
            // the new name into the caller's member rows too
            // (`sync_my_display_name`, display-name-sync.sql).
            // Best-effort: until that SQL is applied live the RPC
            // does not exist and this throws — swallowed, never fails
            // the save.
            do {
                try await context.client.rpcs.syncMyDisplayName(trimmed)
            } catch {
                // No-op: the stale snapshot is fixed by the SQL
                // backfill / the next save after it lands.
            }
            name = trimmed
            // Build 43 (owner, Nov 17, 2026 — item 9): the Members
            // list lives on this same screen, so a saved name must
            // reach it now — not on the next cold load. The auth
            // metadata write above is the only name store the
            // client can touch; the Members list re-reads it on
            // this notification (see MembersSettingsView).
            NotificationCenter.default.post(name: .displayNameDidChange, object: nil)
            toast.show("Name saved — it now shows in your profile.", kind: .success)
        } catch {
            saveError = "Could not save your name. Try again."
            toast.showError("Could not save your name. Try again.")
        }
    }

    // MARK: - Save Email

    /// Save Email, step 1 (build 48, owner Nov 19, 2026): validate
    /// the typed address, then ASK — set `emailConfirm` so the
    /// view shows the confirmation dialog with the address read
    /// back. Nothing is sent until the user taps Send Confirmation
    /// in that dialog. A mistype is caught here, by the user, not
    /// by a bounced confirmation.
    func requestSaveEmail() {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard OnBudgetKit.MoneyFormat.isValidEmail(trimmed) else {
            toast.showError("Enter a valid email address.")
            return
        }
        if let current = context.email, trimmed == current {
            toast.show("That is already your sign-in email.")
            return
        }
        emailConfirm = trimmed
    }

    /// Save Email, step 2 — the dialog's Send Confirmation button.
    /// Sends the Supabase email-change confirmation to the
    /// confirmed address (`updateEmail` = GoTrue `PUT /auth/v1/user`
    /// with the new email; the sign-in email does NOT change until
    /// the new address is confirmed). The pending note under the
    /// field then says so until the user confirms from their inbox.
    func confirmSaveEmail() async {
        guard let trimmed = emailConfirm else { return }
        guard !isSavingEmail else { return }
        saveError = nil
        isSavingEmail = true
        defer { isSavingEmail = false }
        do {
            _ = try await context.client.updateEmail(trimmed)
            emailConfirm = nil
            pendingEmailConfirmation = trimmed
            toast.show("Confirmation sent to \(trimmed) — your sign-in email stays as it is until you confirm it.", kind: .success)
        } catch {
            saveError = "Could not change your email. Try again."
            toast.showError("Could not change your email. Try again.")
        }
    }

    // MARK: - Change Password

    func submitNewPassword() async {
        guard newPassword.count >= 8 else {
            passwordAlert = .tooShort
            return
        }
        do {
            try await context.client.changePassword(newPassword)
            newPassword = ""
            showChangePassword = false
            passwordAlert = .changed
        } catch {
            passwordAlert = .failed
        }
    }

    // MARK: - Sign Out

    func signOut() async {
        guard !isSigningOut else { return }
        isSigningOut = true
        // Best-effort push-token unregister (APNS_DESIGN §3): a
        // failure here must never block signing out.
        if let unregister = context.unregisterPushToken {
            await unregister()
        }
        await context.client.signOut()
        isSigningOut = false
        context.onSignOut()
    }
}

struct ProfileSettingsView: View {
    @StateObject private var viewModel: ProfileSettingsViewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Keyboard focus for the Name / Email fields — the keyboard
    /// toolbar's Done button is the way out (owner, Nov 13, 2026).
    @FocusState private var nameFocused: Bool
    @FocusState private var emailFocused: Bool
    /// Build 43 (owner, Nov 17, 2026 — item 14): the Face ID
    /// explainer lives behind the ⓘ, not as an inline line under
    /// the toggle. Same ⓘ + alert pattern as the fund descriptions
    /// in FundsShared.swift.
    @State private var showingFaceIDInfo = false

    /// Build 74: when this card IS the Profile subpage, the page
    /// title already says "Profile" — the card title would repeat
    /// it (standing rule: never repeat a word the heading already
    /// says). Default false keeps the title everywhere else.
    private let hideCardTitle: Bool

    init(context: SettingsContext, toast: ToastState, hideCardTitle: Bool = false) {
        self.hideCardTitle = hideCardTitle
        _viewModel = StateObject(wrappedValue: ProfileSettingsViewModel(context: context, toast: toast))
    }

    var body: some View {
        SettingsCard(title: hideCardTitle ? nil : "Profile") {
            // Persistent save failure (audit CF-1): unlike the
            // toast, this box stays until the next save attempt
            // or a tap dismisses it.
            if let saveError = viewModel.saveError {
                ErrorBox(saveError)
                    .onTapGesture { viewModel.saveError = nil }
            }
            LabeledField(label: "Name", text: $viewModel.name, placeholder: "Your name", autocapitalization: .words, focused: $nameFocused)
            // Build 74 replan (owner, Nov 24, 2026 — "Does this
            // need to be rethought?"): the two full-width primary
            // slabs were heavy and repetitive. The saves stay
            // primary blue (Nov 4 intent) but are compact buttons
            // tucked right under their field — the action below
            // the thing it acts on, not a slab per field.
            HStack {
                Spacer()
                Button(viewModel.isSavingName ? "Saving…" : "Save Name") {
                    Task { await viewModel.saveName() }
                }
                .buttonStyle(SmallPrimaryButtonStyle())
                .disabled(viewModel.isSavingName)
            }

            LabeledField(label: "Email", text: $viewModel.email, placeholder: "you@example.com", keyboardType: .emailAddress, autocapitalization: .never, focused: $emailFocused)
            HStack {
                Spacer()
                Button(viewModel.isSavingEmail ? "Saving…" : "Save Email") {
                    // Build 48: Save Email only ASKS (validates + shows
                    // the confirmation dialog); the send happens from
                    // the dialog's Send Confirmation button.
                    viewModel.requestSaveEmail()
                }
                .buttonStyle(SmallPrimaryButtonStyle())
                .disabled(viewModel.isSavingEmail)
            }
            if let pending = viewModel.pendingEmailConfirmation {
                Text("Confirmation pending — check your inbox to confirm \(pending). Your sign-in email stays as it is until then.")
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.muted)
            }

            Text("Password")
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(DesignTokens.ink)
                .padding(.top, 4)
            // Build 74 replan: same compact right-aligned
            // treatment as the saves above — one small action per
            // field, instead of a third full-width slab. Grey
            // tertiary, as the Nov 4 decision intends.
            HStack {
                Spacer()
                Button("Change Password") {
                    viewModel.showChangePassword = true
                }
                .buttonStyle(SmallTertiaryButtonStyle())
            }

            // Face ID unlock (native v1, opt-in, default off): hidden
            // entirely when the device cannot evaluate biometrics
            // (no Face ID/Touch ID enrolled, including the simulator),
            // so the Sign Out button below never moves for the UI
            // tests. Toggling on evaluates Face ID once, then stores
            // the session behind biometrics; toggling off deletes it.
            if viewModel.faceIDAvailable {
                HStack(spacing: 6) {
                    Toggle(viewModel.faceIDLabel, isOn: $viewModel.faceIDEnabled)
                        .accessibilityIdentifier("settings.faceIDToggle")
                        .onChange(of: viewModel.faceIDEnabled) { _, newValue in
                            Task { await viewModel.setFaceID(newValue) }
                        }
                    Button { showingFaceIDInfo = true } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 16, weight: .semibold))
                            // Build 68 (item 28): info icons are brand
                            // primary blue #2f6bff everywhere — never
                            // black/grey.
                            .foregroundStyle(DesignTokens.primary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("About \(viewModel.faceIDLabel)")
                }
                .alert(viewModel.faceIDLabel, isPresented: $showingFaceIDInfo) {
                    Button("OK") {}
                } message: {
                    Text("Unlock STAGE with \(viewModel.faceIDBiometryName) instead of typing your password.")
                }
            }

            // Owner, Nov 24, 2026 — "sign out should always be
            // red": the standard destructive red (soft-red bg,
            // #dc2626 text — the same treatment as Delete/Remove
            // everywhere), not the blue outline it used to be.
            FundsDangerButton("Sign Out", isBusy: viewModel.isSigningOut) {
                Task { await viewModel.signOut() }
            }
            .accessibilityIdentifier("settings.signOut")
            .padding(.top, 4)
        }
        // Build 43 (owner, Nov 17, 2026 — item 17): full-screen
        // cover, not a detent sheet — popups are always full size.
        .fullScreenCover(isPresented: $viewModel.showChangePassword) {
            changePasswordSheet
                // iPad width (owner, Nov 12, 2026): same treatment
                // as the Weekly Budget sheet — 600pt width in the
                // regular size class, in a full-screen cover.
        }
        .alert(item: $viewModel.passwordAlert) { alert in
            switch alert {
            case .tooShort:
                return Alert(
                    title: Text("Password too short"),
                    message: Text("Enter a password of at least 8 characters."),
                    dismissButton: .default(Text("Close"))
                )
            case .changed:
                return Alert(
                    title: Text("Password changed"),
                    message: Text("Your password is updated."),
                    dismissButton: .default(Text("Close"))
                )
            case .failed:
                return Alert(
                    title: Text("Could Not Change Password"),
                    message: Text("Could not change your password. Try again."),
                    dismissButton: .default(Text("Close"))
                )
            }
        }
        // Email change confirmation (build 48, owner Nov 19, 2026):
        // the typed address is read back before anything is sent —
        // "Send Confirmation" sends the Supabase confirmation to
        // that address; Cancel sends nothing. The sign-in email
        // stays as it is until the new address is confirmed.
        .alert(
            "Change Your Email?",
            isPresented: Binding(
                get: { viewModel.emailConfirm != nil },
                set: { if !$0 { viewModel.emailConfirm = nil } }
            ),
            presenting: viewModel.emailConfirm
        ) { _ in
            Button("Send Confirmation") {
                Task { await viewModel.confirmSaveEmail() }
            }
            Button("Cancel", role: .cancel) {
                viewModel.emailConfirm = nil
            }
        } message: { address in
            Text("We'll send a confirmation to \(address). Your sign-in email stays as it is until you confirm it.")
        }
        .toolbar {
            // Keyboard Done (owner, Nov 13, 2026): no other way
            // to dismiss the keyboard from the Name / Email fields.
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    nameFocused = false
                    emailFocused = false
                }
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(DesignTokens.primary)
            }
        }
    }

    private var changePasswordSheet: some View {
        // No NavigationStack root (owner, Nov 14, 2026 — same
        // sheet-sizing rule as the Actions sheet): a NavigationStack
        // reports an unbounded ideal height, so the fitted sheet
        // rendered tall and mostly empty. Plain VStack + SheetHeader
        // keeps the content at the top of the full-screen popup.
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: "Change Password", onClose: {
                viewModel.newPassword = ""
                viewModel.showChangePassword = false
            })
            Text("Enter a new password for this account. Password requirement: at least 8 characters.")
                .font(.subheadline)
                .foregroundStyle(DesignTokens.muted)
            HStack {
                Group {
                    if viewModel.showNewPassword {
                        TextField("New password", text: $viewModel.newPassword)
                    } else {
                        SecureField("New password", text: $viewModel.newPassword)
                    }
                }
                // Dark Mode (owner's father, Nov 26, 2026): the
                // field background is hardcoded white, so the typed
                // text must be explicit ink — the system default is
                // white in Dark Mode and invisible on white.
                .foregroundColor(DesignTokens.ink)
                Button(viewModel.showNewPassword ? "Hide" : "Show") {
                    viewModel.showNewPassword.toggle()
                }
                .buttonStyle(QuietButtonStyle())
            }
            // Build 68 (item 7/13): the password field is 48pt, 14pt
            // horizontal padding, 12pt radius — the old
            // .roundedBorder style was shorter than the other fields.
            .padding(.horizontal, 14)
            .frame(minHeight: 48, alignment: .leading)
            .background(DesignTokens.fieldBackground)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(DesignTokens.border, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            // Build 70, item 5 (owner, Nov 24, 2026): the Cancel
            // button is gone — the SheetHeader X + swipe-right
            // dismiss without saving, so Cancel was a third
            // redundant way out.
            Button("Change Password") {
                Task { await viewModel.submitNewPassword() }
            }
            .buttonStyle(PrimaryButtonStyle())
            // Build 43 (owner, Nov 17, 2026 — item 18): the
            // trailing Spacer top-anchors the content in the
            // full-screen cover — without it the short form
            // centres itself vertically in the full screen.
            Spacer()
        }
        .padding()
        // iPad width (owner, Nov 12, 2026): 600pt in the regular
        // size class, full-width on iPhone — same treatment as the
        // Weekly Budget sheet.
        .frame(width: horizontalSizeClass == .regular ? 600 : nil)
    }
}
