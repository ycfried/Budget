// STAGE — Settings: Account & Household card (live web v66, §10.5).
//
// Members list, invite code inline, Delete Account (two-step).
//
// Wiring (exact API calls):
// - Members: RPC `list_household_members()` — no full email, only
//   `email_prefix` as the name fallback. Display-name resolution:
//   stored display_name -> own auth-metadata name (re-read from the
//   server on every load, build 43) -> email_prefix ->
//   "Household member" (never the bare word "Member"). Real display
//   names render in the short "First L." form (build 43, Nov 17,
//   2026); the email-prefix and "Household member" fallbacks are
//   shown as-is, never shortened.
//   BUILD 43 ROOT CAUSE (item 9): the stored `display_name` is a
//   snapshot copied from auth metadata ONLY when the member row is
//   created (create/join RPCs, signup-display-name.sql) — nothing
//   ever updates it, and Save Name writes auth metadata
//   (`full_name`) only. The RPC returns that stale snapshot, and
//   the client can only fall back to auth metadata for its OWN row
//   (RLS hides other members' metadata), so another member's rename
//   falls through to the email prefix on this device — that is why
//   the wife still showed as "chayasf1" here. The client fix covers
//   the own row + refresh-on-rename; another member's rename needs
//   a SERVER change (sync `household_members.display_name` when the
//   metadata name changes, or have the RPC read auth metadata live).
// - Remove: RPC `remove_household_member(p_user_id:)` after one
//   confirm. Server re-checks: OWNER-ONLY (roles decision, Nov 11,
//   2026 — the PR #57 "never the last admin" guard is gone: only the
//   owner removes members, and the owner is always admin-capable),
//   own household only, never yourself. The owner sees Remove on
//   every OTHER member's row; never on their own row; admins and
//   members see no Remove.
// - Roles: Owner (the household creator, `households.owner_id`),
//   Admin (co-admin), Member. Owner or admin can promote a member to
//   admin; only the owner can change an admin back to member; the
//   owner's role never changes. RPC `set_household_member_role`.
//   Each role shows its label as plain muted-grey text, no pill
//   (build 43, Nov 17, 2026); what each role can do lives behind
//   the ⓘ next to the "Members" heading.
// - Invite code: `PostgrestClient.inviteCode(householdId:)` (the
//   `households.invite_code` column — NEVER the household UUID).
//   OWNER-ONLY: only the owner fetches or sees it (Nov 11, 2026).
//   Build 43 (Nov 17, 2026): the invite-code section sits ABOVE
//   the Household / Members section now, not below it.
//   A failed read shows an error line, never "No invite code is set
//   up" (owner report, Nov 11: the app said that while PJM2HG
//   existed).
//   Copy writes the clipboard and flips to "Copied" for 2s; Share
//   uses the native share sheet with
//   "Join my household on STAGE with invite code CODE".
// - Rename: RPC `rename_household(p_household_id, p_name)`
//   (`supabase/rename-household.sql`, Nov 27, 2026) — OWNER-ONLY
//   (the server checks `households.owner_id = auth.uid()`, the
//   same owner check this screen uses client-side for the invite
//   code). The owner-only pencil next to "Household: <name>"
//   opens an inline editor (field pre-filled + Save / Cancel);
//   a blank name fails inline, names cap at 80 characters (the
//   creation cap). On success the screen re-reads the name from
//   the server and toasts "Household renamed.", and AppState is
//   told via `.householdNameDidChange` so the shell top bar
//   updates without a restart. Non-owners never see the pencil.
// - Delete Account: two-step confirm, then
//   `EdgeFunctionsClient.deleteAccount()` (no household id — the
//   function derives it from the caller). On failure the server
//   restores the membership first; the alert says so in plain
//   language and never names the server step (audit S-P1-3).
//   On success: push-token unregister best-effort, then
//   `SupabaseClient.signOut()` (clears the session), then
//   `context.onAccountDeleted("Your account was deleted.")`.
//
// Join rate limit (5 failed attempts/hour, N13): the join form itself
// lives on the Household screen (Auth agent). A refused join surfaces
// `OnBudgetError.rateLimited` whose `userMessage` is the server text
// verbatim ("too many failed join attempts, try again later") —
// Settings never rewrites it.

import SwiftUI
import UIKit
import OnBudgetKit

/// Build 43 (owner, Nov 17, 2026 — item 10): member names show as
/// first name + last initial + "." (e.g. "Shuki Friedman" ->
/// "Shuki F."). Display formatting ONLY — the stored display name is
/// never changed. A single name part shows as-is (never fabricate
/// an initial); an already-short "Shuki F." stays "Shuki F.".
/// Shared with the sign-up name step (AuthViews.swift), which
/// derives the stored display name the same way.
func shortMemberName(_ fullName: String) -> String {
    let trimmed = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = trimmed.split(separator: " ").map(String.init)
    guard parts.count >= 2, let first = parts.first, let last = parts.last, let initial = last.first else {
        return trimmed
    }
    return "\(first) \(initial.uppercased())."
}

/// Build 43 (owner, Nov 17, 2026 — item 9): posted when the
/// signed-in user saves a new display name in Profile
/// (ProfileSettingsViewModel), so the Members list re-reads the name
/// instead of showing a stale row until the next cold load.
extension Notification.Name {
    static let displayNameDidChange = Notification.Name("OnBudget.displayNameDidChange")
    /// Posted when the owner renames the household
    /// (MembersSettingsViewModel.saveRename) — the object is the new
    /// name (String). AppState observes it so the shell top bar
    /// (and everywhere else that reads the shared household name)
    /// updates without a restart.
    static let householdNameDidChange = Notification.Name("OnBudget.householdNameDidChange")
}

@MainActor
final class MembersSettingsViewModel: ObservableObject {
    @Published var members: [MemberListRow] = []
    @Published var ownerId: UUID?
    @Published var inviteCode: String?
    @Published var inviteCodeLoadFailed = false
    /// True once the invite-code fetch has resolved (success or
    /// failure). Until then the section shows a spinner — never the
    /// "No invite code is set up" line for an unknown state (audit
    /// S-P1-1: the line flashed on every load while the fetch was
    /// still in flight).
    @Published var inviteCodeLoaded = false
    @Published var householdName: String?
    /// Rename (owner, Nov 27, 2026): the inline editor state. The
    /// pencil next to the household name opens it (owner-only); the
    /// draft is pre-filled with the current name. `renameError` is
    /// the inline failure line under the field — a failed save
    /// never clears the draft, so the typed name survives a retry.
    @Published var isRenamingHousehold = false
    @Published var renameDraft = ""
    @Published var renameError: String?
    /// A save in flight. A duplicate tap is ignored instead of
    /// disabling the button (owner rule: no greyed-out buttons —
    /// only buttons that work).
    @Published var isSavingRename = false
    @Published var loadError: String?
    /// True after a failed load until a load succeeds. The members
    /// section shows the error + Retry while this is set — never a
    /// false "No members yet." (audit S-P1-2: the dismissable error
    /// box used to clear the failure into the empty state).
    @Published var loadFailed = false
    @Published var isLoading = false
    /// Loading-state gate (Nov 26, 2026 — Funds-page pattern): true
    /// once the FIRST load has resolved (success or failure). The
    /// card shows skeletons shaped like its content until then, so
    /// the invite-code chip, the household line and the member rows
    /// never pop in one by one and push the Delete Account section
    /// down. Reloads (role change, remove, rename) keep the stale
    /// rows on screen — this flag stays true, so nothing flashes.
    @Published var hasLoaded = false
    /// The ONE alert this screen can show. SwiftUI only honours a
    /// single `.alert` modifier on a view, so the six separate alerts
    /// this screen used to stack (remove confirm/failed, role
    /// confirm/failed, delete steps/failed) collapsed into one: the
    /// Remove / Make Admin confirms never appeared (owner report,
    /// Nov 15, 2026 — tapping did nothing). Build 30 folds them all
    /// into this single enum state, driven by one `.alert(item:)`.
    @Published var alert: MembersAlert?
    @Published var copiedCode = false
    @Published var showShareSheet = false
    /// Build 43 (owner, Nov 17, 2026 — item 9): the signed-in
    /// user's auth-metadata name, re-read from the server on every
    /// load (see load()) — fresher than the `context.displayName`
    /// snapshot taken when Settings was built.
    @Published var ownMetadataName: String?

    /// The single alert state for the Members screen (build 30).
    /// One `.alert(item:)` in the view switches over the case.
    enum MembersAlert: Identifiable {
        case removeMember(MemberListRow)
        case removeFailed
        case changeRole(RoleChangeRequest)
        case roleChangeFailed
        case delete(DeleteAccountStep)

        var id: String {
            switch self {
            case .removeMember(let member): return "remove-\(member.userId.uuidString)"
            case .removeFailed: return "removeFailed"
            case .changeRole(let request): return "role-\(request.id)"
            case .roleChangeFailed: return "roleChangeFailed"
            case .delete(let step): return "delete-\(step.id)"
            }
        }
    }

    /// A pending promote/demote, captured for the confirm alert.
    struct RoleChangeRequest: Identifiable {
        let member: MemberListRow
        let toRole: HouseholdRole
        var id: String { "\(member.userId.uuidString)-\(toRole.rawValue)" }
    }

    private let context: SettingsContext
    private let toast: ToastState

    init(context: SettingsContext, toast: ToastState) {
        self.context = context
        self.toast = toast
        self.householdName = context.householdName
    }

    var isAdmin: Bool { context.isAdmin }
    var isOwner: Bool { context.isOwner }

    /// The role to SHOW for a member: Owner when the member's id is
    /// the household's owner id, else the stored role. The server
    /// never returns 'owner' as a role value.
    func displayRole(for member: MemberListRow) -> HouseholdRole {
        if let ownerId, member.userId == ownerId { return .owner }
        return member.role
    }

    /// The promote/demote action available on another member's row, if
    /// any: a member can be made Admin (by the owner or an admin); an
    /// admin (other than the owner) can be changed back to Member, but
    /// ONLY by the owner. Nil for your own row and for the owner.
    func roleAction(for member: MemberListRow) -> (label: String, toRole: HouseholdRole)? {
        guard !isOwnRow(member), displayRole(for: member) != .owner else { return nil }
        if member.role == .member, isAdmin {
            return ("Make Admin", .admin)
        }
        if member.role == .admin, isOwner {
            return ("Make Member", .member)
        }
        return nil
    }

    /// Build 43 (owner, Nov 17, 2026 — items 9–10): the name shown
    /// for a member. Resolution, in order: the stored `display_name`
    /// the `list_household_members()` RPC returns; the signed-in
    /// user's own auth-metadata name (re-read on load, so a Profile
    /// rename shows without a cold restart) — own row only; then
    /// the email prefix; then "Household member". A real display
    /// name renders in the short "First L." form; the email prefix
    /// and the "Household member" fallback are NOT shortened
    /// ("Household member" must never render as "Household m.").
    /// The stored name itself is never changed here — formatting
    /// only. See the file header for why another member's rename
    /// can still fall through to the email prefix (server gap).
    func displayName(for member: MemberListRow) -> String {
        if let stored = member.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !stored.isEmpty {
            return shortMemberName(stored)
        }
        if isOwnRow(member) {
            let meta = (ownMetadataName ?? context.displayName)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let meta, !meta.isEmpty { return shortMemberName(meta) }
        }
        if let prefix = member.emailPrefix?.trimmingCharacters(in: .whitespacesAndNewlines), !prefix.isEmpty {
            return prefix
        }
        return "Household member"
    }

    func isOwnRow(_ member: MemberListRow) -> Bool {
        member.userId == context.currentUserId
    }

    /// Warm-TTL stamp (speed, Dec 15, 2026): hoisted with
    /// the Household section — see ConnectedAccountsViewModel.
    /// The appearance paths (.task + .onAppear, which used to
    /// double-fire this load) go through `loadIfStale`; a
    /// Profile rename (.displayNameDidChange), Retry, and
    /// every mutation still force `load()`.
    private(set) var lastLoadedAt: Date?

    func loadIfStale(maxAge: TimeInterval = 30) async {
        if hasLoaded, let lastLoadedAt,
           Date().timeIntervalSince(lastLoadedAt) < maxAge {
            return
        }
        await load()
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        // Speed (Dec 15, 2026): all five reads start together.
        // Members/owner/name already fetched in parallel, but
        // the auth-metadata name and the invite code then
        // awaited IN SERIES behind them — two more round trips
        // before the card could reveal. Neither depends on the
        // members result, so both start now; every result is
        // collected into locals and assigned in ONE
        // synchronous block at the end (one render per load,
        // not one per published write). Failure semantics are
        // unchanged, per read, as noted below.
        async let membersTask = context.client.rpcs.listHouseholdMembers()
        async let ownerTask = context.client.postgrest.householdOwnerId(householdId: context.householdId)
        async let nameTask = context.client.postgrest.householdName(householdId: context.householdId)
        // Build 43 (owner, Nov 17, 2026 — item 9): re-read the
        // signed-in user's auth-metadata name on every load, so a
        // Profile rename shows in the Members list without a cold
        // restart. Best-effort — a failure keeps the `context`
        // snapshot and never fails the members load.
        async let userLoad = try? await context.client.getUser()
        // The invite code is owner-only (owner decision, Nov 11,
        // 2026): only the owner fetches it. A failed read is
        // tracked separately — it must NOT fall through to the
        // "No invite code is set up" line (owner report, Nov 11:
        // the app said that while PJM2HG existed). The fetch runs
        // even when the members fetch failed, so a members error
        // never leaves the invite section showing a false "not set
        // up" line either (audit S-P1-1).
        let inviteTask = Task<Result<String?, Error>?, Never> { [context] in
            guard context.isOwner else { return nil }
            do {
                return .success(try await context.client.postgrest.inviteCode(householdId: context.householdId))
            } catch {
                return .failure(error)
            }
        }
        var newMembers: [MemberListRow]?
        var newOwnerId: UUID??
        var newHouseholdName: String?
        var loadFailure: Error?
        do {
            newMembers = try await membersTask
            // Fail soft: if the owner column is not there yet (the
            // roles migration has not been applied), the list still
            // loads — owner-only controls simply stay hidden until
            // the next load after the migration lands.
            newOwnerId = try? await ownerTask
            newHouseholdName = try await nameTask
        } catch {
            loadFailure = error
        }
        let user = await userLoad
        let invite = await inviteTask.value
        // One synchronous assignment block. A name-fetch
        // failure still lands the members/owner that already
        // resolved, exactly as the sequential version did.
        if let newMembers { members = newMembers }
        if let newOwnerId { ownerId = newOwnerId }
        if let loadFailure {
            loadError = settingsErrorMessage(loadFailure)
            loadFailed = true
        } else {
            householdName = newHouseholdName ?? householdName
            loadError = nil
            loadFailed = false
            lastLoadedAt = Date()
        }
        if let user {
            ownMetadataName = user.displayName
        }
        // Loading-state (Nov 26, 2026): `inviteCodeLoaded` is NOT
        // reset here. The card is gated on `hasLoaded`, so the
        // section only renders once this fetch has resolved; on a
        // reload the stale code stays visible instead of flashing
        // back to a loader and back to the chip. A success after
        // a failure clears the failure flag, so a reload that
        // recovers shows the code, not the stale error box.
        switch invite {
        case .success(let code)?:
            inviteCode = code
            inviteCodeLoadFailed = false
        case .failure?:
            inviteCode = nil
            inviteCodeLoadFailed = true
        case nil:
            inviteCode = nil
        }
        inviteCodeLoaded = true
        hasLoaded = true
    }

    // MARK: - Change role (promote / demote)

    func confirmRoleChange(_ member: MemberListRow, to role: HouseholdRole) {
        alert = .changeRole(RoleChangeRequest(member: member, toRole: role))
    }

    /// The request arrives as a parameter, captured by the alert's
    /// button — the same `.alert(item:)` pitfall as removeConfirmed
    /// (the binding is nilled when the alert dismisses, before an
    /// unstructured Task runs).
    func roleChangeConfirmed(_ request: RoleChangeRequest) async {
        alert = nil
        let label = displayName(for: request.member)
        do {
            try await context.client.rpcs.setHouseholdMemberRole(pUserId: request.member.userId, pRole: request.toRole)
            toast.show(request.toRole == .admin
                       ? "\(label) is now an admin."
                       : "\(label) is now a regular member.", kind: .success)
            await load()
        } catch {
            alert = .roleChangeFailed
        }
    }

    // MARK: - Remove member

    func confirmRemove(_ member: MemberListRow) {
        alert = .removeMember(member)
    }

    /// The member arrives as a parameter, captured by the alert's
    /// button: `.alert(item:)` nils the `memberToRemove` binding
    /// when the alert dismisses, which happens BEFORE an unstructured
    /// `Task` runs — so re-reading the binding here always found nil
    /// and the removal silently never happened (owner report, Nov 11,
    /// 2026: Remove on "Jack friedman" did nothing). The same pitfall
    /// is fixed the same way in confirmSave / disconnectConfirmed.
    func removeConfirmed(_ member: MemberListRow) async {
        alert = nil
        let label = displayName(for: member)
        do {
            try await context.client.rpcs.removeHouseholdMember(pUserId: member.userId)
            // Member-left notification (Nov 16, 2026): the server
            // notifies the remaining members. Best-effort — the
            // removal already succeeded, so a failure here is silent.
            do {
                _ = try await context.client.functions.pushNotify(payload: [
                    "type": "member_left",
                    "household_id": context.householdId.uuidString,
                    "user_id": member.userId.uuidString,
                    "name": label,
                ])
            } catch {
                // Silent: the removal already succeeded.
            }
            toast.show("\(label) was removed from the household.", kind: .success)
            await load()
        } catch {
            alert = .removeFailed
        }
    }

    // MARK: - Rename household (owner-only, Nov 27, 2026)

    /// Open the inline editor, pre-filled with the current name.
    /// Owner-only: the pencil that calls this is hidden for
    /// everyone else, and the server re-checks ownership.
    func startRename() {
        renameDraft = householdName ?? ""
        renameError = nil
        isRenamingHousehold = true
    }

    func cancelRename() {
        isRenamingHousehold = false
        renameError = nil
    }

    /// Save the draft via the `rename_household` RPC
    /// (`supabase/rename-household.sql`). The name is stored
    /// exactly as typed (trimmed, no Title Case forcing). A blank
    /// name fails inline (the same "Enter a household name."
    /// check as creation); an unchanged name just closes, with no
    /// server call. On success the screen re-reads the name from
    /// the server (`load()`), so the new name showing after the
    /// save is the persisted value, not the typed echo — and the
    /// shell is told too, so its top bar updates without a
    /// restart. A failure keeps the draft and shows a plain
    /// message under the field.
    func saveRename() async {
        guard !isSavingRename else { return }
        if let error = AuthValidation.householdNameError(renameDraft) {
            renameError = error
            return
        }
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == householdName?.trimmingCharacters(in: .whitespacesAndNewlines) {
            isRenamingHousehold = false
            renameError = nil
            return
        }
        isSavingRename = true
        defer { isSavingRename = false }
        do {
            let saved = try await context.client.rpcs.renameHousehold(pHouseholdId: context.householdId, pName: trimmed)
            householdName = saved
            isRenamingHousehold = false
            renameError = nil
            toast.show("Household renamed.", kind: .success)
            NotificationCenter.default.post(name: .householdNameDidChange, object: saved)
            await load()
        } catch {
            renameError = settingsErrorMessage(error)
        }
    }

    // MARK: - Invite code

    func copyInviteCode() {
        guard let code = inviteCode else { return }
        UIPasteboard.general.string = code
        copiedCode = true
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            copiedCode = false
        }
    }

    var shareText: String {
        guard let code = inviteCode else { return "" }
        return "Join my household on STAGE with invite code \(code)"
    }

    // MARK: - Delete Account (two-step)

    func startDelete() {
        alert = .delete(.confirmDelete)
    }

    func confirmDeleteStepOne() {
        alert = .delete(.confirmEverything)
    }

    func confirmDeleteStepTwo() async {
        alert = nil
        // The one shared handler (SettingsShared.swift) — Profile
        // runs the exact same code (build 163). On failure the
        // server restores the membership first; nothing was
        // deleted and the user stays signed in.
        let deleted = await AccountDeletion.perform(context: context)
        if !deleted {
            alert = .delete(.failed)
        }
    }
}

/// Member-row action buttons (owner, Nov 15, 2026): "Make Admin"
/// and "Remove" share ONE size/format — same font, padding and
/// corner radius — and differ ONLY in colour (grey vs red). The old
/// pair mixed TertiaryButtonStyle (large, maxWidth .infinity, so it
/// grabbed the row and squeezed Remove off the right edge) with
/// SmallDangerButtonStyle (smaller, 1pt larger font), and the two
/// did not match. Both tones are content-sized and fixedSize in the
/// row, so neither compresses nor clips.
private struct MemberActionButtonStyle: ButtonStyle {
    enum Tone { case grey, red }
    let tone: Tone
    func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(tone == .red ? DesignTokens.errorText : DesignTokens.ink)
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .background(tone == .red ? DesignTokens.errorBackground : DesignTokens.tertiary)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

struct MembersSettingsView: View {
    /// Hoisted to the shell (speed, Dec 15, 2026) — see
    /// SettingsSectionStore. Observed, not owned, here.
    @ObservedObject private var viewModel: MembersSettingsViewModel
    /// Build 43 (owner, Nov 17, 2026 — item 14): the two ⓘ alerts
    /// on this card. They live on inner stacks, not the card root —
    /// the card root already carries the single `.alert(item:)`
    /// for remove / role / delete.
    @State private var showingRolesInfo = false
    @State private var showingDeleteInfo = false

    /// Build 74: when this card IS the Household & Members
    /// subpage, the page title already says it — the card title
    /// ("Account & Household") would repeat it (standing rule:
    /// never repeat a word the heading already says). Default
    /// false keeps the title everywhere else.
    private let hideCardTitle: Bool

    init(viewModel: MembersSettingsViewModel, hideCardTitle: Bool = false) {
        self.hideCardTitle = hideCardTitle
        self.viewModel = viewModel
    }

    var body: some View {
        SettingsCard(title: hideCardTitle ? nil : "Account & Household") {
            // Loading-state gate (Nov 26, 2026 — Funds-page
            // pattern): the whole card shows skeletons shaped like
            // its content until the first load resolves. Before
            // this the card rendered its headings + Delete Account
            // section immediately and the invite-code chip and the
            // member rows popped in underneath, pushing everything
            // below them down after first paint.
            if !viewModel.hasLoaded {
                membersLoadingSkeleton
            } else {
            // Build 43 (owner, Nov 17, 2026 — item 15): the invite
            // code sits ABOVE the Household / Members section now,
            // not below it.
            if viewModel.isOwner {
                inviteCodeSection
                    // Walkthrough anchor (Dec 17, 2026): the
                    // invite code + Copy + Share.
                    .tourAnchor(.householdInvite, tour: nil)
                    .id(TourAnchor.householdInvite)
            }

            if viewModel.isRenamingHousehold {
                householdRenameEditor
            } else if let name = viewModel.householdName, !name.isEmpty {
                HStack(spacing: 6) {
                    Text("Household: \(name)")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                    // Rename (owner, Nov 27, 2026): the screen
                    // showed the name as plain text with no edit
                    // affordance. Owner-only pencil, the same
                    // 28pt blue ⓘ-button treatment as the info
                    // buttons on this card — hidden for admins
                    // and members, and the server re-checks
                    // ownership on save.
                    if viewModel.isOwner {
                        Button { viewModel.startRename() } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(DesignTokens.primary)
                                .hitArea44()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Rename household")
                    }
                }
            }

            // Build 43 (owner, Nov 17, 2026 — item 14): the role
            // explanations live behind the ⓘ now, not as inline
            // paragraphs under the list. Same ⓘ + alert pattern as
            // the fund descriptions in FundsShared.swift.
            // Walkthrough anchor (Dec 17, 2026): Members
            // heading + rows (roles, Make Admin, Remove).
            VStack(alignment: .leading, spacing: 12) {
            InfoFirstLabel(glyphSize: 16,
                           action: { showingRolesInfo = true },
                           accessibilityLabel: "About Member Roles") {
                Text("Members")
                    .font(.headline)
            }
            .padding(.top, 4)
            .alert("Roles", isPresented: $showingRolesInfo) {
                Button("OK") {}
            } message: {
                Text("Owner — Started the household — the only one who can remove members or see the invite code.\nAdmin — Full access except removing members.\nMember — Regular member.")
            }
            // A reload failure shows above the list even when stale
            // rows are already on screen — never a silent stale list.
            // The error + Retry stay until a load succeeds; the
            // empty "No members yet." line only shows when the load
            // actually returned empty (audit S-P1-2).
            if viewModel.loadFailed {
                ErrorBox(viewModel.loadError ?? "Could not load members.")
                Button("Retry") {
                    Task { await viewModel.load() }
                }
                .buttonStyle(TertiaryButtonStyle())
            }
            if viewModel.isLoading && viewModel.members.isEmpty {
                // Reload with an empty list (first load is gated
                // above): row skeletons, not the branded loader —
                // the loader is not shaped like the rows and the
                // Delete section below would jump when they land.
                // Two representative rows, mirroring the loaded
                // page (owner, Nov 30, 2026 — item 3), not a
                // page-filling list.
                ForEach(0..<skeletonMemberRowCount, id: \.self) { _ in
                    memberRowSkeleton
                }
            } else if !viewModel.members.isEmpty {
                ForEach(viewModel.members) { member in
                    memberRow(member)
                }
            } else if !viewModel.loadFailed {
                MutedLine(text: "No members yet.")
            }
            }
            .tourAnchor(.householdMembers, tour: nil)
            .id(TourAnchor.householdMembers)

            deleteAccountSection
            }
        }
        .task { await viewModel.loadIfStale() }
        // Build 43 (owner, Nov 17, 2026 — item 9): re-read the list
        // whenever Settings appears, and whenever the signed-in user
        // saves a new name in Profile on this same screen — otherwise
        // the rename only shows after a cold restart. Appearance
        // goes through the warm TTL (speed, Dec 15, 2026 — the
        // .task + .onAppear pair used to fire two loads, and a
        // warm revisit refetched everything); the rename
        // notification below still forces a fresh load.
        .onAppear { Task { await viewModel.loadIfStale() } }
        .onReceive(NotificationCenter.default.publisher(for: .displayNameDidChange)) { _ in
            Task { await viewModel.load() }
        }
        // ONE dialog for the whole screen (build 30): SwiftUI only
        // honours a single `.alert` modifier on a view, so the six
        // this screen used to stack meant only one ever fired — the
        // Remove / Make Admin confirms never appeared. Every case
        // below is one branch of `viewModel.alert`. (Build 74: the
        // app-styled choice dialog — the system alert rendered
        // both buttons blue.)
        .appConfirmDialog(item: $viewModel.alert) { alert in
            switch alert {
            case .removeMember(let member):
                let label = viewModel.displayName(for: member)
                return AppConfirmDialog.Config(
                    title: "Remove Member",
                    message: "Remove \(label) from the household? They will lose access to the household's data.",
                    primaryTitle: "Remove",
                    tone: .destructive,
                    onPrimary: { Task { await viewModel.removeConfirmed(member) } }
                )
            case .removeFailed:
                return AppConfirmDialog.Config(
                    title: "Could Not Remove Member",
                    message: "Could not remove this member. Try again.",
                    primaryTitle: "Close",
                    secondaryTitle: nil,
                    onPrimary: {}
                )
            case .changeRole(let request):
                let label = viewModel.displayName(for: request.member)
                let role = request.toRole
                return AppConfirmDialog.Config(
                    title: role == .admin ? "Make Admin" : "Make Member",
                    message: role == .admin
                        ? "Make \(label) an admin? \(HouseholdRole.admin.capabilityNote)"
                        : "Change \(label) to a regular member? \(HouseholdRole.member.capabilityNote)",
                    primaryTitle: role == .admin ? "Make Admin" : "Make Member",
                    onPrimary: { Task { await viewModel.roleChangeConfirmed(request) } }
                )
            case .roleChangeFailed:
                return AppConfirmDialog.Config(
                    title: "Could Not Change Role",
                    message: "Could not change this member's role. Try again.",
                    primaryTitle: "Close",
                    secondaryTitle: nil,
                    onPrimary: {}
                )
            case .delete(let step):
                // The shared two-step dialog (SettingsShared.swift)
                // — identical wording from Profile and here.
                return AccountDeletion.dialogConfig(
                    step: step,
                    onStepOne: { viewModel.confirmDeleteStepOne() },
                    onStepTwo: { Task { await viewModel.confirmDeleteStepTwo() } }
                )
            }
        }
        .sheet(isPresented: $viewModel.showShareSheet) {
            ShareSheet(text: viewModel.shareText)
        }
    }

    /// Loading skeletons shaped like the loaded card (Nov 26,
    /// 2026): invite-code note lines + chip row (owner only),
    /// household line, Members heading, member rows, Delete
    /// Account heading + button — so the card holds its shape
    /// until the first load resolves and nothing below a row moves
    /// when the rows land. Owner, Nov 30, 2026 (item 3): the
    /// member rows mirror the loaded page — TWO representative
    /// rows (owner + one member), not a page-filling list. The
    /// old count filled the visible page (~15 rows) while the
    /// loaded page has 2 members, so the skeleton read as a long
    /// generic list. A household with more members grows the card
    /// once the real list lands — that one-time swap is accepted.
    private var skeletonMemberRowCount: Int {
        2
    }

    private var membersLoadingSkeleton: some View {
        VStack(alignment: .leading, spacing: 12) {
            if viewModel.isOwner {
                SkeletonTextBar(fraction: 0.84, height: 16)
                SkeletonTextBar(fraction: 0.7, height: 16)
                HStack(spacing: 8) {
                    SkeletonBlock(width: 120, height: 44, cornerRadius: 10)
                    SkeletonBlock(width: 64, height: 44, cornerRadius: 10)
                    SkeletonBlock(width: 64, height: 44, cornerRadius: 10)
                }
            }
            SkeletonTextBar(fraction: 0.56, height: 18)
            SkeletonTextBar(fraction: 0.34, height: 20)
            ForEach(0..<skeletonMemberRowCount, id: \.self) { _ in
                memberRowSkeleton
            }
            SkeletonTextBar(fraction: 0.44, height: 20)
            HStack {
                Spacer()
                SkeletonBlock(width: 190, height: 48, cornerRadius: 14)
                Spacer()
            }
        }
    }

    /// One member-row skeleton: name + role lines and the row
    /// action button, matching the loaded row's shape.
    private var memberRowSkeleton: some View {
        HStack(spacing: 8) {
            SkeletonTextBar(fraction: 0.44, height: 18)
            SkeletonBlock(width: 56, height: 16)
            Spacer()
            SkeletonBlock(width: 88, height: 36, cornerRadius: 10)
        }
    }

    /// The inline rename editor (owner, Nov 27, 2026): the field
    /// pre-filled with the current name, Save + Cancel below it.
    /// Save is solid blue, Cancel the tertiary outline — two
    /// adjacent buttons never share a colour (standing rule).
    /// A duplicate Save tap while one is in flight is ignored,
    /// never a greyed-out button.
    private var householdRenameEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledField(label: "Household Name", text: $viewModel.renameDraft)
                .onChange(of: viewModel.renameDraft) { _, newValue in
                    // Same 80-character cap as creation
                    // (HouseholdViews / create_household).
                    if newValue.count > 80 { viewModel.renameDraft = String(newValue.prefix(80)) }
                }
            if let error = viewModel.renameError {
                ErrorBox(error)
            }
            HStack(spacing: 12) {
                Button("Save") {
                    Task { await viewModel.saveRename() }
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityLabel("Save household name")
                Button("Cancel") {
                    viewModel.cancelRename()
                }
                .buttonStyle(TertiaryButtonStyle())
            }
        }
    }

    private func memberRow(_ member: MemberListRow) -> some View {
        // Owner, Nov 30, 2026 (item 2): name, role and "(you)"
        // all on ONE row, no wrapping — the role sits on the
        // same row as the name, and "(you)" comes AFTER the role
        // ("Chaya S. Admin (you)"), not between the name and the
        // role.
        HStack(spacing: 8) {
            Text(viewModel.displayName(for: member))
                .font(.subheadline)
                .fontWeight(.semibold)
                .lineLimit(1)
            // Build 43 (owner, Nov 17, 2026 — item 12): the role
            // shows as plain muted-grey text, no pill — the pills
            // made the rows look unequal. Plain grey #6b7280, no
            // background, no tint.
            Text(viewModel.displayRole(for: member).label)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(DesignTokens.muted)
                .lineLimit(1)
            if viewModel.isOwnRow(member) {
                Text("(you)")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(DesignTokens.muted)
                    .lineLimit(1)
            }
            Spacer()
            if let action = viewModel.roleAction(for: member) {
                Button(action.label) {
                    viewModel.confirmRoleChange(member, to: action.toRole)
                }
                .buttonStyle(MemberActionButtonStyle(tone: .grey))
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("\(action.label) \(viewModel.displayName(for: member))")
            }
            if viewModel.isOwner && !viewModel.isOwnRow(member) {
                Button("Remove") {
                    viewModel.confirmRemove(member)
                }
                .buttonStyle(MemberActionButtonStyle(tone: .red))
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Remove \(viewModel.displayName(for: member)) from the household")
            }
        }
    }

    @ViewBuilder
    private var inviteCodeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Build 43 (owner, Nov 17, 2026 — items 14–15): the
            // owner-only note stays with the code as a short
            // one-liner; the long role paragraphs moved behind ⓘ.
            Text("Only the owner can share the invite code.")
                .font(.subheadline)
                .foregroundStyle(DesignTokens.muted)
            Text("Members join with this invite code.")
                .font(.subheadline)
                .foregroundStyle(DesignTokens.muted)
            if !viewModel.inviteCodeLoaded {
                // Unreachable while the card is gated on
                // `hasLoaded` (the gate flips only after this
                // fetch resolves) and kept as the shape for any
                // future reload path: the chip row skeleton, not
                // the branded loader.
                HStack(spacing: 8) {
                    SkeletonBlock(width: 120, height: 44, cornerRadius: 10)
                    SkeletonBlock(width: 64, height: 44, cornerRadius: 10)
                    SkeletonBlock(width: 64, height: 44, cornerRadius: 10)
                }
            } else if viewModel.inviteCodeLoadFailed {
                ErrorBox("Could not load the invite code. Try again.")
            } else if let code = viewModel.inviteCode, !code.isEmpty {
                // Compact chip (owner, Nov 15, 2026): the code used
                // to take a whole full-width line of its own. Now
                // the code, Copy and Share sit on one row; the
                // buttons are content-sized (fixedSize) so they do
                // not stretch across the row.
                HStack(spacing: 8) {
                    Text(code)
                        .font(.system(.headline, design: .monospaced))
                        .fontWeight(.semibold)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 12)
                        .background(DesignTokens.infoBackground)
                        .cornerRadius(10)
                    Button(viewModel.copiedCode ? "Copied" : "Copy") {
                        viewModel.copyInviteCode()
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .fixedSize(horizontal: true, vertical: false)
                    Button("Share") {
                        viewModel.showShareSheet = true
                    }
                    .buttonStyle(TertiaryButtonStyle())
                    .fixedSize(horizontal: true, vertical: false)
                    Spacer()
                }
            } else {
                MutedLine(text: "No invite code is set up for this household yet.")
            }
        }
        .padding(.top, 4)
    }

    private var deleteAccountSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Build 43 (owner, Nov 17, 2026 — item 14): the Delete
            // Account explanation lives behind the ⓘ, not as an
            // inline paragraph. Same ⓘ + alert pattern as the fund
            // descriptions in FundsShared.swift.
            InfoFirstLabel(glyphSize: 16,
                           action: { showingDeleteInfo = true },
                           accessibilityLabel: "About Delete Account") {
                Text("Delete Account")
                    .font(.headline)
            }
            .padding(.top, 8)
            .alert("Delete Account", isPresented: $showingDeleteInfo) {
                Button("OK") {}
            } message: {
                Text("Deleting removes you from this household. If you are the last member, the household is deleted too. This cannot be undone.")
            }
            // Centred with room around it (owner, Nov 15, 2026) —
            // it sat left-aligned and tight against the text above.
            Button("Delete Account") {
                viewModel.startDelete()
            }
            .buttonStyle(DangerButtonStyle())
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 10)
            // Build 43 (owner, Nov 17, 2026 — item 13): Privacy ·
            // Terms moved out of this card into their own card at
            // the bottom of Settings (SettingsView).
        }
    }
}
