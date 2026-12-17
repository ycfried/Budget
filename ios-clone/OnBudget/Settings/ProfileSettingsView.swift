// STAGE — Settings: Profile card (live web v66, §10.1).
//
// Display name + email; Save Name + Save Email BOTH primary blue;
// Change Password grey tertiary. Sign Out, then Delete Account
// directly under it (build 163, Dec 14, 2026 — Apple rejected
// 1.0 build 134 under Guideline 5.1.1(v): the reviewer never
// found Delete Account at the bottom of Household & Members,
// so it now sits unmissable in Profile too; the Household &
// Members copy stays, both running the one shared handler in
// SettingsShared.swift).
//
// Wiring (exact API calls):
// - Save Name: `SupabaseClient.updateDisplayName(_:)` — auth metadata
//   only (`full_name`), no SQL, no new column.
// - Save Email: `SupabaseClient.updateEmail(_:)` — the sign-in email
//   does NOT change until the new address is confirmed.
// - Change Password: `SupabaseClient.changePassword(_:)` (min 8 chars,
//   checked before the call).
// - Sign Out: `SupabaseClient.signOut()` then `context.onSignOut()`.
// - Delete Account: the shared two-step confirm +
//   `AccountDeletion.perform` (SettingsShared.swift) —
//   `EdgeFunctionsClient.deleteAccount()`, push-token unregister
//   best-effort, then sign-out + "Your account was deleted.".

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
    /// Delete Account (build 163): the shared two-step state
    /// machine — nil shows no dialog. Same steps, same handler
    /// as Household & Members (`AccountDeletion`).
    @Published var deleteStep: DeleteAccountStep?
    @Published var isDeletingAccount = false
    /// Change Password, inline (owner, Nov 29, 2026 — the old
    /// "Password" label + grey button + full-screen sheet "looks
    /// off"): the row shows masked dots like a field, and tapping
    /// Change Password expands the three fields (Current, New,
    /// Confirm) + Save INSIDE the Profile popup — no separate page,
    /// no nested popup. Errors stay inline in the soft-red box.
    @Published var showChangePasswordFields = false
    @Published var currentPassword = ""
    @Published var newPassword = ""
    @Published var confirmPassword = ""
    @Published var showCurrentPassword = false
    @Published var showNewPassword = false
    @Published var showConfirmPassword = false
    @Published var passwordError: String?
    @Published var isChangingPassword = false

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
                toast.show("\(faceIDBiometryName) unlock is on.", kind: .success)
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
            // Audit, Dec 1, 2026: saving the unchanged address
            // does nothing — a no-op action shows a RED toast,
            // never green/blue, never silence (standing rule).
            toast.showError("That is already your sign-in email.")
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
    func confirmSaveEmail(_ address: String? = nil) async {
        // The dialog captures the address synchronously on tap
        // (B8): dismissal clears `emailConfirm`, so reading it
        // here after an await could lose the confirmed address.
        guard let trimmed = address ?? emailConfirm else { return }
        guard !isSavingEmail else { return }
        saveError = nil
        isSavingEmail = true
        defer { isSavingEmail = false }
        do {
            _ = try await context.client.updateEmail(trimmed)
            emailConfirm = nil
            pendingEmailConfirmation = trimmed
            toast.show("Confirmation sent to \(trimmed).", kind: .success)
        } catch {
            saveError = "Could not change your email. Try again."
            toast.showError("Could not change your email. Try again.")
        }
    }

    // MARK: - Change Password

    /// Show / hide the inline change fields. Collapsing clears
    /// them, so a half-typed password never lingers.
    func toggleChangePasswordFields() {
        showChangePasswordFields.toggle()
        if !showChangePasswordFields {
            clearPasswordFields()
        }
    }

    private func clearPasswordFields() {
        currentPassword = ""
        newPassword = ""
        confirmPassword = ""
        passwordError = nil
    }

    /// Change the password inline (owner, Nov 29, 2026): the
    /// current password must be correct — verified by signing in
    /// with the sign-in email + current password (the existing
    /// signIn path; a fresh session for the same user lands in the
    /// same store, so Remember-me / Face ID state is untouched) —
    /// then the new password (at least 8 characters, matching its
    /// confirmation) is saved via changePassword. Errors stay
    /// inline in the soft-red box; success is a toast and the
    /// fields collapse.
    func submitPasswordChange() async {
        guard !isChangingPassword else { return }
        let current = currentPassword
        guard !current.isEmpty else {
            passwordError = "Enter your current password."
            return
        }
        if let error = AuthValidation.newPasswordError(password: newPassword, confirm: confirmPassword) {
            passwordError = error
            return
        }
        // The sign-in email is the account being verified — the
        // edited Email field above is not, until it is saved and
        // confirmed. Falls back to the field when the context has
        // no email (never in practice: Profile always has one).
        let signInEmail = context.email ?? email
        guard !signInEmail.isEmpty else {
            passwordError = "Could not change your password. Try again."
            return
        }
        passwordError = nil
        isChangingPassword = true
        defer { isChangingPassword = false }
        do {
            _ = try await context.client.signIn(email: signInEmail, password: current)
        } catch {
            passwordError = "Your current password is incorrect."
            return
        }
        do {
            try await context.client.changePassword(newPassword)
            clearPasswordFields()
            showChangePasswordFields = false
            toast.show("Password changed.", kind: .success)
        } catch {
            passwordError = "Could not change your password. Try again."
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

    // MARK: - Delete Account (two-step, shared handler)

    func startDelete() {
        deleteStep = .confirmDelete
    }

    func confirmDeleteStepOne() {
        deleteStep = .confirmEverything
    }

    func confirmDeleteStepTwo() async {
        guard !isDeletingAccount else { return }
        deleteStep = nil
        isDeletingAccount = true
        let deleted = await AccountDeletion.perform(context: context)
        isDeletingAccount = false
        if !deleted {
            deleteStep = .failed
        }
    }
}

struct ProfileSettingsView: View {
    @StateObject private var viewModel: ProfileSettingsViewModel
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

    /// The inline row action (build 164): fixed 132pt wide,
    /// 48pt tall like its field, one line, same size for
    /// Name, Email and Password rows.
    private func profileRowButton(title: String, isPrimary: Bool, isDisabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(isPrimary ? Color.white : DesignTokens.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: 132, height: 48)
                .background(isPrimary ? DesignTokens.primaryFill : DesignTokens.tertiary)
                .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.6 : 1)
    }

    /// The pending email-change confirmation as an
    /// Identifiable item for `appConfirmDialog(item:)` (B8).
    private struct EmailConfirmation: Identifiable {
        let address: String
        var id: String { address }
    }

    private var emailConfirmationBinding: Binding<EmailConfirmation?> {
        Binding(
            get: { viewModel.emailConfirm.map { EmailConfirmation(address: $0) } },
            set: { if $0 == nil { viewModel.emailConfirm = nil } }
        )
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
            // Build 164 (owner, Dec 14, 2026): Save sits inline
            // on the field's row — field flexible, Save fixed
            // width, same 48pt height, one line — never a small
            // button floating under the field.
            HStack(alignment: .bottom, spacing: 10) {
                LabeledField(label: "Name", text: $viewModel.name, placeholder: "Your name", autocapitalization: .words, focused: $nameFocused)
                    .frame(maxWidth: .infinity)
                profileRowButton(
                    title: viewModel.isSavingName ? "Saving…" : "Save Name",
                    isPrimary: true,
                    isDisabled: viewModel.isSavingName
                ) {
                    Task { await viewModel.saveName() }
                }
            }

            HStack(alignment: .bottom, spacing: 10) {
                LabeledField(label: "Email", text: $viewModel.email, placeholder: "you@example.com", keyboardType: .emailAddress, autocapitalization: .never, focused: $emailFocused)
                    .frame(maxWidth: .infinity)
                profileRowButton(
                    title: viewModel.isSavingEmail ? "Saving…" : "Save Email",
                    isPrimary: true,
                    isDisabled: viewModel.isSavingEmail
                ) {
                    // Build 48: Save Email only ASKS (validates + shows
                    // the confirmation dialog); the send happens from
                    // the dialog's Send Confirmation button.
                    viewModel.requestSaveEmail()
                }
            }
            if let pending = viewModel.pendingEmailConfirmation {
                Text("Confirmation pending — check your inbox to confirm \(pending). Your sign-in email stays as it is until then.")
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.muted)
            }

            // Password (owner, Nov 29, 2026 — the old label + grey
            // button "looks off"): the row reads like Name and
            // Email — a field showing masked dots — with one small
            // action below it. Tapping Change Password expands the
            // three fields INLINE inside the Profile popup (no
            // separate page, no nested popup); tapping again (or
            // Cancel) collapses them.
            HStack(alignment: .bottom, spacing: 10) {
              VStack(alignment: .leading, spacing: 4) {
                Text("Password")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(DesignTokens.ink)
                Text("••••••••")
                    .font(.system(size: 17))
                    .foregroundColor(DesignTokens.ink)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .background(DesignTokens.fieldBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(DesignTokens.border, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel("Password, hidden")
              }
              .frame(maxWidth: .infinity)
              profileRowButton(
                  title: viewModel.showChangePasswordFields ? "Cancel" : "Change Password",
                  isPrimary: false,
                  isDisabled: false
              ) {
                  viewModel.toggleChangePasswordFields()
              }
              .accessibilityIdentifier("settings.changePassword")
            }
            .padding(.top, 4)
            if viewModel.showChangePasswordFields {
                VStack(alignment: .leading, spacing: 12) {
                    if let passwordError = viewModel.passwordError {
                        ErrorBox(passwordError)
                            .onTapGesture { viewModel.passwordError = nil }
                    }
                    ProfilePasswordField(label: "Current Password", text: $viewModel.currentPassword, showPassword: $viewModel.showCurrentPassword)
                        .onChange(of: viewModel.currentPassword) { viewModel.passwordError = nil }
                    ProfilePasswordField(label: "New Password", text: $viewModel.newPassword, showPassword: $viewModel.showNewPassword)
                        .onChange(of: viewModel.newPassword) { viewModel.passwordError = nil }
                    ProfilePasswordField(label: "Confirm New Password", text: $viewModel.confirmPassword, showPassword: $viewModel.showConfirmPassword)
                        .onChange(of: viewModel.confirmPassword) { viewModel.passwordError = nil }
                    Button(viewModel.isChangingPassword ? "Saving…" : "Save New Password") {
                        Task { await viewModel.submitPasswordChange() }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(viewModel.isChangingPassword)
                    .accessibilityIdentifier("settings.saveNewPassword")
                }
                .padding(.top, 4)
            }

            // Face ID unlock (native v1, opt-in, default off): hidden
            // entirely when the device cannot evaluate biometrics
            // (no Face ID/Touch ID enrolled, including the simulator),
            // so the Sign Out button below never moves for the UI
            // tests. Toggling on evaluates Face ID once, then stores
            // the session behind biometrics; toggling off deletes it.
            if viewModel.faceIDAvailable {
                // B7 (audit, Dec 14, 2026): info icon BEFORE
                // the label, like every other label + info
                // pairing — it used to trail the toggle.
                HStack(spacing: 6) {
                    Button { showingFaceIDInfo = true } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 16, weight: .semibold))
                            // Build 68 (item 28): info icons are brand
                            // primary blue #2f6bff everywhere — never
                            // black/grey.
                            .foregroundStyle(DesignTokens.primary)
                            .hitArea44()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("About \(viewModel.faceIDLabel)")
                    Text(viewModel.faceIDLabel)
                        .font(.system(size: 17))
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 8)
                    Toggle("", isOn: $viewModel.faceIDEnabled)
                        .labelsHidden()
                        .accessibilityLabel(viewModel.faceIDLabel)
                        .accessibilityIdentifier("settings.faceIDToggle")
                        .onChange(of: viewModel.faceIDEnabled) { _, newValue in
                            Task { await viewModel.setFaceID(newValue) }
                        }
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
            // Walkthrough anchor (Dec 17, 2026): Sign Out +
            // Delete Account together — the Profile step.
            VStack(alignment: .leading, spacing: 12) {
            FundsDangerButton("Sign Out", isBusy: viewModel.isSigningOut) {
                Task { await viewModel.signOut() }
            }
            .accessibilityIdentifier("settings.signOut")
            .padding(.top, 4)

            // Delete Account (build 163, Dec 14, 2026 — Apple
            // Guideline 5.1.1(v) rejection): directly under Sign
            // Out, full width, solid red with white text so it
            // cannot be missed and reads differently from the
            // soft-red Sign Out above it. Same two-confirm flow
            // and handler as Household & Members.
            Button {
                viewModel.startDelete()
            } label: {
                Text(viewModel.isDeletingAccount ? "Deleting…" : "Delete Account")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .padding(.horizontal, 18)
                    // Fixed #dc2626 fill in both modes (the
                    // primaryFill pattern): errorText lightens to
                    // #fca5a5 in Dark Mode, where white text on it
                    // would fail contrast.
                    .background(Color(hex: DesignTokens.errorTextHex))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isDeletingAccount)
            .opacity(viewModel.isDeletingAccount ? 0.6 : 1)
            .accessibilityIdentifier("settings.deleteAccount")
            }
            .tourAnchor(.profileCard, tour: nil)
            .id(TourAnchor.profileCard)
        }
        // The shared two-step Delete Account dialog.
        .appConfirmDialog(item: $viewModel.deleteStep) { step in
            AccountDeletion.dialogConfig(
                step: step,
                onStepOne: { viewModel.confirmDeleteStepOne() },
                onStepTwo: { Task { await viewModel.confirmDeleteStepTwo() } }
            )
        }
        // Email change confirmation (build 48, owner Nov 19, 2026):
        // the typed address is read back before anything is sent —
        // "Send Confirmation" sends the Supabase confirmation to
        // that address; Cancel sends nothing. The sign-in email
        // stays as it is until the new address is confirmed.
        // B8 (audit, Dec 14, 2026): the app dialog, not a
        // system alert — Send Confirmation solid blue, Cancel
        // grey tertiary, two different colours, one line each.
        // Item-driven, so the address is captured in the item
        // and dismissal clearing `emailConfirm` can neither
        // blank the message nor lose the confirmed address.
        .appConfirmDialog(item: emailConfirmationBinding) { confirmation in
            AppConfirmDialog.Config(
                title: "Change Your Email?",
                message: "We'll send a confirmation to \(confirmation.address). Your sign-in email stays as it is until you confirm it.",
                primaryTitle: "Send Confirmation",
                secondaryTitle: "Cancel",
                onPrimary: {
                    Task { await viewModel.confirmSaveEmail(confirmation.address) }
                }
            )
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
}

/// One password field for the inline change form: label + a 48pt
/// secure field (the shared field standard) with an eye toggle,
/// so a typed password can be checked. Mirrors the sign-in
/// password row.
private struct ProfilePasswordField: View {
    let label: String
    @Binding var text: String
    @Binding var showPassword: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(TitleCase.apply(to: label))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(DesignTokens.ink)
            HStack(spacing: 12) {
                Group {
                    if showPassword {
                        TextField(label, text: $text)
                    } else {
                        SecureField(label, text: $text)
                    }
                }
                .foregroundColor(DesignTokens.ink)
                .textContentType(.password)
                Button { showPassword.toggle() } label: {
                    Image(systemName: showPassword ? "eye.slash" : "eye")
                        .font(.system(size: DesignTokens.fieldTrailingIconGlyphSize))
                        .foregroundStyle(DesignTokens.primary)
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .accessibilityLabel(showPassword ? "Hide \(label)" : "Show \(label)")
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48, alignment: .leading)
            .background(DesignTokens.fieldBackground)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(DesignTokens.border, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
}
