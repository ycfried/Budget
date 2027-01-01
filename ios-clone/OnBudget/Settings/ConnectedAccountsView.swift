// STAGE — Settings: Bank Connection card (live web v66, §10.2).
//
// One row per account (bank favicon + brand monogram fallback, name
// bold, "Bank · plain type · ••mask", admin-only nickname + own
// Disconnect). Auto-sync toggle, Sync Transactions, Connect New
// Account via Plaid Link.
//
// Wiring (exact API calls):
// - Reads: `PostgrestClient.plaidItems(householdId:)` (public view),
//   `plaidAccounts(itemIds:)` (disconnected_at rows are NOT rendered),
//   `accountNicknames(householdId:)` (soft-fails: nicknames just
//   don't show), `autoSyncEnabled(householdId:)` (server truth;
//   a failed read leaves the switch off).
// - Nickname: RPC `set_account_nickname(p_household_id,
//   p_plaid_item_id, p_plaid_account_id, p_card_suffix, p_nickname)`
//   (nil clears).
// - Per-account disconnect: Edge Function `plaid-account-disconnect`
//   (app-level `disconnected_at`; sync skips disconnected accounts;
//   last-active disconnect also removes the Plaid item —
//   `item_disconnected` in the response). Whole-item disconnect
//   (items with no accounts at all): `plaid-disconnect`.
// - Sync: `EdgeFunctionsClient.plaidSyncAllowingPartialFailure(_:)`
//   (502 partial failure keeps counts + failed institutions; the
//   toast names them). One sync at a time — a repeat tap is ignored.
// - Auto-sync toggle: `plaid-webhook-register` (enabled true/false;
//   empty-string webhook clears it server-side). A partial failure
//   stores NOTHING — the switch stays where it was.
// - Connect: `plaid-link` -> link token, then Plaid Link, then
//   `plaid-exchange` (public token + institution name).
//
// TELLER (test, Jan 1, 2027): an alternative connection kind
// below the Plaid list, in the same card. "Connect with Teller
// (test)" (pale — distinct from Plaid's solid primaryFill
// Connect) fetches `teller-connect-config`, presents Teller's
// hosted Connect UI (`TellerConnectView`), then
// `teller-exchange`. Enrollments list from
// `teller_enrollments_public` (institution, status, last
// synced) with Sync now (`teller-sync`), Disconnect (confirm
// dialog, `teller-disconnect`), and Reconnect for disconnected
// enrollments (Connect update mode with the enrollment id).
// A 503 from the server is the plain not-set-up state, never a
// crash or a raw error. See docs/TELLER_INTEGRATION.md.
//
// PLAID LINK INTEGRATION POINT: the official Plaid iOS SDK
// (LinkKit 7.x) IS linked in this build — see
// `OnBudget/Settings/PlaidLinkKitLauncher.swift` (the real
// `PlaidLinkLauncher`, session-based API) and
// `ios-clone/docs/PLAID_INTEGRATION.md`. The app coordinator
// (`AppShellView`) passes the real launcher into `SettingsView`;
// `PlaidLinkNotLinkedLauncher` below remains only as the default
// for previews / call sites that have no SDK session. The Connect
// button NEVER fakes a connected state: without a successful Link
// session it shows an honest error toast (or nothing on cancel).

import SwiftUI
import OnBudgetKit

// MARK: - Plaid Link integration point

/// The result of a Plaid Link session.
enum PlaidLinkOutcome {
    /// The user approved a bank; `publicToken` goes to
    /// `plaid-exchange`, `institutionName` is Plaid's institution.
    case success(publicToken: String, institutionName: String?)
    /// Link closed with an error (or the user cancelled with a
    /// message). `nil` message = plain user cancel: show nothing.
    case exited(errorMessage: String?)
}

/// Presents Plaid Link for a link token and reports the outcome.
/// The real implementation uses the official Plaid iOS SDK
/// (LinkKit) — see `ios-clone/docs/PLAID_INTEGRATION.md`.
protocol PlaidLinkLauncher {
    func present(linkToken: String) async throws -> PlaidLinkOutcome
}

enum PlaidLinkError: Error, LocalizedError {
    /// The LinkKit package is not linked in this build yet.
    case sdkNotLinked
    /// Link was asked to open but there is no view controller to
    /// present it from.
    case presentationUnavailable
    /// Link never called back — neither success nor exit — within
    /// the launcher's timeout (audit A-P32, Dec 3, 2026: a hung
    /// session stranded Connect on "Connecting…" with no way out).
    case timedOut

    var errorDescription: String? {
        switch self {
        case .sdkNotLinked:
            return "The bank connection is not set up in this build yet. Try again later."
        case .presentationUnavailable:
            return "Could not open the bank connection — there is no screen to present it from."
        case .timedOut:
            return "The bank connection timed out. Try again."
        }
    }
}

/// Placeholder launcher: throws `PlaidLinkError.sdkNotLinked`.
/// The Connect flow surfaces that message honestly and never claims
/// a bank was connected.
struct PlaidLinkNotLinkedLauncher: PlaidLinkLauncher {
    func present(linkToken: String) async throws -> PlaidLinkOutcome {
        throw PlaidLinkError.sdkNotLinked
    }
}

// MARK: - View model

/// One rendered row: an account on an item, or a whole item with no
/// accounts (which keeps the old whole-item Disconnect).
struct ConnectedAccountRow: Identifiable {
    let id: String
    let item: PlaidItemPublic
    let account: PlaidAccount?
    let nickname: String?
    let syncFailed: Bool

    var displayName: String {
        if let account {
            return nickname ?? account.name ?? "Account"
        }
        return item.institutionName ?? "Bank"
    }

    var metaLine: String {
        guard let account else { return "" }
        let plainType = account.plainType
        return [
            item.institutionName ?? "Bank",
            plainType,
            account.mask.map { "••\($0)" } ?? "",
        ].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var connectedLine: String {
        "Connected \(OnBudgetKit.MoneyFormat.fmtLong(String(item.createdAt.prefix(10))))"
    }
}

@MainActor
final class ConnectedAccountsViewModel: ObservableObject {
    @Published var rows: [ConnectedAccountRow] = []
    @Published var syncLine = "Not synced yet."
    @Published var syncStale = false
    @Published var loadError: String?
    /// True after a failed load until a load succeeds. The card
    /// shows the error + Retry while this is set — never a false
    /// "None." (audit S-P1-2).
    @Published var loadFailed = false
    @Published var isLoading = false
    /// Loading-state gate (Nov 26, 2026 — Funds-page pattern): true
    /// once the FIRST load has resolved (success or failure). The
    /// card shows skeletons shaped like its content until then.
    /// Before this the card rendered immediately with the
    /// auto-sync toggle defaulting OFF, the sync line reading
    /// "Not synced yet.", and the rows popping in below — the
    /// toggle flipped, the line changed, and the Email Alerts card
    /// underneath slid down as the rows landed. Reloads keep the
    /// stale rows on screen; this flag stays true.
    @Published var hasLoaded = false
    @Published var isSyncing = false
    @Published var autoSyncOn = false
    /// True when the server value could not be read: the toggle keeps
    /// its previous value, is disabled, and shows a note — it must
    /// never silently show OFF while syncs are running (owner report,
    /// Nov 11, 2026: toggle OFF, last synced 6:00 PM).
    @Published var autoSyncUnknown = false
    @Published var isTogglingAutoSync = false
    @Published var nicknameTarget: ConnectedAccountRow?
    @Published var nicknameText = ""
    /// The ONE alert this screen can show (build 30): the four
    /// `.alert` modifiers this screen used to stack (Already
    /// Connected, Disconnect confirm/failed, Nickname failed)
    /// collapsed into one — SwiftUI only honours a single `.alert`
    /// on a view, so only one ever fired (same bug as the Members
    /// screen, Nov 15, 2026).
    @Published var alert: ConnectedAccountsAlert?

    /// The single alert state for the Connected Accounts screen
    /// (build 30). One `.alert(item:)` in the view switches over
    /// the case.
    enum ConnectedAccountsAlert: Identifiable {
        case alreadyConnected([String])
        case disconnect(ConnectedAccountRow)
        case disconnectFailed
        case nicknameFailed
        case tellerDisconnect(TellerEnrollmentPublic)
        case tellerDisconnectFailed

        var id: String {
            switch self {
            case .alreadyConnected(let lines): return "already-\(lines.joined(separator: "|"))"
            case .disconnect(let row): return "disconnect-\(row.id)"
            case .disconnectFailed: return "disconnectFailed"
            case .nicknameFailed: return "nicknameFailed"
            case .tellerDisconnect(let row): return "tellerDisconnect-\(row.enrollmentId)"
            case .tellerDisconnectFailed: return "tellerDisconnectFailed"
            }
        }
    }
    @Published var isConnecting = false
    /// Plaid historical backfill (owner, Nov 29, 2026): the
    /// preset choice shown before a new bank connection starts.
    /// "Since the Start of This Year" is first and the default.
    /// Tapping a preset starts Link with that preset's days —
    /// one tap, no date to pick.
    @Published var showingHistoryChoice = false
    @Published var historyPreset: HistoryRangePreset = .default

    // MARK: - Teller state (test alternative to Plaid)

    /// Rows from `teller_enrollments_public`, newest first.
    @Published var tellerRows: [TellerEnrollmentPublic] = []
    /// True once the first Teller load resolves (success or
    /// failure) — the section shows a skeleton until then, never
    /// a false "None.".
    @Published var tellerHasLoaded = false
    /// The server says Teller is not set up yet (503 from
    /// teller-connect-config, or the public view does not exist
    /// yet). Plain state, shown as one muted line; the Connect
    /// button stays enabled so a later server setup just works.
    @Published var tellerNotConfigured = false
    /// A Teller list load failed for another reason (offline…).
    /// Stale rows keep rendering underneath.
    @Published var tellerLoadFailed = false
    /// Config fetch or exchange in flight (the Connect cover
    /// itself is `tellerSession`).
    @Published var isConnectingTeller = false
    @Published var isSyncingTeller = false
    /// The Connect session being presented, if any.
    @Published var tellerSession: TellerConnectSession?
    private var tellerLoadInFlight = false
    private var lastTellerLoadedAt: Date?

    private let context: SettingsContext
    private let toast: ToastState
    private let plaidLauncher: PlaidLinkLauncher

    init(context: SettingsContext, toast: ToastState, plaidLauncher: PlaidLinkLauncher = PlaidLinkNotLinkedLauncher()) {
        self.context = context
        self.toast = toast
        self.plaidLauncher = plaidLauncher
    }

    var isAdmin: Bool { context.isAdmin }

    // MARK: - Load

    /// When the last successful load landed (speed, Dec 15,
    /// 2026): the section view model is hoisted to the shell
    /// now, so revisiting Connections inside the warm TTL
    /// shows the loaded rows at once instead of skeleton +
    /// refetch. Mutations and Retry call `load()` directly
    /// and always refetch; only the appearance path is gated.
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
        // Speed (Dec 15, 2026): nicknames and the auto-sync
        // flag do not depend on the items/accounts chain, so
        // they fetch IN PARALLEL with it instead of after it —
        // the load is items→accounts, not four round trips in
        // series. Results are still only applied on the
        // success path below, exactly as before: a failed
        // items/accounts read changes nothing on screen.
        async let nicknamesLoad = try? await context.client.postgrest.accountNicknames(householdId: context.householdId)
        async let autoSyncLoad = try? await context.client.postgrest.autoSyncEnabled(householdId: context.householdId)
        do {
            let items = try await context.client.postgrest.plaidItems(householdId: context.householdId)
            let itemIds = items.map { $0.plaidItemId }
            let accounts = try await context.client.postgrest.plaidAccounts(itemIds: itemIds)
            // Nicknames fail soft: the list still renders without them.
            let nicknames = await nicknamesLoad ?? []
            // Auto-sync is server truth. A failed read keeps the
            // previous value and disables the toggle with a note —
            // it never silently shows OFF. Held in locals and
            // assigned with the rows below, in one synchronous
            // block, so the card renders once per load instead
            // of once per published write.
            let autoSyncValue = await autoSyncLoad
            let nicknameByAccount: [String: String] = Dictionary(
                nicknames.compactMap { nick in
                    guard let name = nick.nickname else { return nil }
                    return ("\(nick.plaidItemId)|\(nick.plaidAccountId)", name)
                },
                uniquingKeysWith: { first, _ in first }
            )
            let syncTimes = items.compactMap { $0.lastSyncAt }.sorted()
            let householdLastSync = syncTimes.last
            let newSyncLine = householdLastSync.map {
                "Last synced \(OnBudgetKit.MoneyFormat.fmtDateTime($0))"
            } ?? "Not synced yet."
            let activeSyncTimes = items.filter { $0.status != "disconnected" }.compactMap { $0.lastSyncAt }.sorted()
            let newSyncStale: Bool
            if let stalest = activeSyncTimes.first,
               let stalestDate = ISO8601DateFormatter().date(from: stalest) {
                newSyncStale = Date().timeIntervalSince(stalestDate) > 180 * 60
            } else {
                newSyncStale = false
            }
            var built: [ConnectedAccountRow] = []
            for item in items where item.isActive {
                let itemAccounts = accounts.filter { $0.plaidItemId == item.plaidItemId && !$0.isDisconnected }
                if itemAccounts.isEmpty {
                    // Only items with NO accounts at all get a
                    // whole-item row (and its whole-item Disconnect).
                    let hasAnyAccount = accounts.contains { $0.plaidItemId == item.plaidItemId }
                    if !hasAnyAccount {
                        built.append(ConnectedAccountRow(
                            id: "item:\(item.plaidItemId)", item: item, account: nil,
                            nickname: nil, syncFailed: false
                        ))
                    }
                    continue
                }
                for account in itemAccounts {
                    let syncFailed = item.lastSyncAt != nil && householdLastSync != nil
                        && item.lastSyncAt! < householdLastSync!
                    built.append(ConnectedAccountRow(
                        id: "account:\(item.plaidItemId)|\(account.plaidAccountId)",
                        item: item, account: account,
                        nickname: nicknameByAccount["\(item.plaidItemId)|\(account.plaidAccountId)"],
                        syncFailed: syncFailed
                    ))
                }
            }
            // One synchronous assignment block (speed,
            // Dec 15, 2026): every published write for this
            // load lands together, one render pass.
            if let autoSyncValue {
                autoSyncOn = autoSyncValue
                autoSyncUnknown = false
            } else {
                autoSyncUnknown = true
            }
            syncLine = newSyncLine
            syncStale = newSyncStale
            rows = built
            loadError = nil
            loadFailed = false
            lastLoadedAt = Date()
        } catch {
            loadError = "Could not load bank accounts."
            loadFailed = true
        }
        hasLoaded = true
    }

    // MARK: - Connect Account

    func connectTapped() async {
        guard isAdmin, !isConnecting else { return }
        // Already Connected? guard (fails OPEN — a failed read never
        // blocks a first or legitimate connection).
        do {
            let activeItems = try await context.client.postgrest.activePlaidItems(householdId: context.householdId)
            if !activeItems.isEmpty {
                let accounts = try await context.client.postgrest.plaidAccounts(itemIds: activeItems.map { $0.plaidItemId })
                let lines = activeItems.map { item in
                    let parts = accounts
                        .filter { $0.plaidItemId == item.plaidItemId }
                        .map { "\($0.name ?? "Account")\($0.mask.map { " ••\($0)" } ?? "")" }
                    return "\(item.institutionName ?? "Bank") — \(parts.isEmpty ? "no accounts listed yet" : parts.joined(separator: ", "))"
                }
                alert = .alreadyConnected(lines)
                return
            }
        } catch {
            // Fail open: proceed to Link.
        }
        // Plaid historical backfill (owner, Nov 29, 2026): ask how
        // far back to pull BEFORE Link starts — the history window
        // is set at first connection, so the choice has to come
        // first. One tap on a preset starts the connection.
        showingHistoryChoice = true
    }

    func connectAnywayConfirmed() async {
        alert = nil
        showingHistoryChoice = true
    }

    /// A history preset was tapped: close the choice sheet and
    /// start Link with that preset's days.
    func chooseHistoryPreset(_ preset: HistoryRangePreset) async {
        historyPreset = preset
        showingHistoryChoice = false
        await startLink(preset: preset)
    }

    private func startLink(preset: HistoryRangePreset) async {
        guard !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false }
        toast.show("Getting a secure bank connection…")
        let linkToken: PlaidLinkToken
        do {
            linkToken = try await context.client.functions.plaidLink(
                householdId: context.householdId,
                daysRequested: preset.daysRequested()
            )
        } catch {
            toast.showError("Could not start the bank connection: \(settingsErrorMessage(error)).")
            return
        }
        let outcome: PlaidLinkOutcome
        do {
            outcome = try await plaidLauncher.present(linkToken: linkToken.linkToken)
        } catch let error as PlaidLinkError where error == .timedOut {
            // Audit A-P32 (Dec 3, 2026): the timeout needs its own
            // words — settingsErrorMessage maps every non-kit error
            // to the generic "Could not complete that", which
            // would not tell the user the connection hung.
            toast.showError("The bank connection timed out. Try again.")
            return
        } catch {
            toast.showError(settingsErrorMessage(error))
            return
        }
        switch outcome {
        case .success(let publicToken, let institutionName):
            toast.show("Bank approved — finishing the secure connection…")
            do {
                let exchanged = try await context.client.functions.plaidExchange(
                    householdId: context.householdId,
                    publicToken: publicToken,
                    institutionName: institutionName
                )
                if exchanged.connected {
                    // Build 50 (owner, Nov 20, 2026): a new bank
                    // connection enables automatic sync (Plaid
                    // webhooks) right away — the owner decided
                    // webhooks are worth it (Nov 17), and the
                    // webhook used to need a manual toggle flip in
                    // Settings. Best-effort: a failed register
                    // never fails the connection itself, and the
                    // toggle stays available in Settings. The
                    // toast only claims auto-sync is on when the
                    // register actually succeeded.
                    var autoSyncEnabled = false
                    do {
                        let result = try await context.client.functions.plaidWebhookRegister(
                            householdId: context.householdId, enabled: true)
                        autoSyncEnabled = !result.results.isEmpty && result.results.allSatisfy(\.ok)
                    } catch {
                        autoSyncEnabled = false
                    }
                    if autoSyncEnabled {
                        toast.show("Connected. Automatic sync is on.", kind: .success)
                    } else {
                        toast.show("Connected. Tap \"Sync\" to pull transactions.", kind: .success)
                    }
                    // The exchange may have imported history:
                    // drop the shared whole-history cache
                    // (speed, Dec 15, 2026).
                    TransactionHistoryCache.shared.invalidate()
                    await load()
                } else if exchanged.duplicate {
                    toast.show("This bank is already connected.")
                } else {
                    toast.showError("Connection could not be finished: unknown error")
                }
            } catch {
                toast.showError("Connection could not be finished: \(settingsErrorMessage(error))")
            }
        case .exited(let message):
            // The SDK's exit text is internal wording — never shown.
            // Nil message = the user cancelled: show nothing.
            if message != nil {
                toast.showError("The bank connection didn't finish. Try again.")
            }
        }
    }

    // MARK: - Sync Transactions

    func syncTapped() async {
        guard isAdmin, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        toast.show("Syncing bank transactions…")
        do {
            let outcome = try await context.client.functions.plaidSyncAllowingPartialFailure(householdId: context.householdId, forceRefresh: true)
            let (text, isError): (String, Bool)
            switch outcome {
            case .success(let result):
                (text, isError) = BankSyncToast.text(
                    error: nil, added: result.added, updated: result.updated,
                    skipped: result.skipped, items: result.items,
                    duplicateRemoved: result.duplicateRemoved ?? [],
                    stale: result.stale, minutesSincePreviousSync: result.minutesSincePreviousSync,
                    skippedByReason: result.skippedByReason, failedInstitutions: []
                )
            case .partial(let partial):
                (text, isError) = BankSyncToast.text(
                    error: nil, added: partial.result.added, updated: partial.result.updated,
                    skipped: partial.result.skipped, items: partial.result.items,
                    duplicateRemoved: partial.result.duplicateRemoved ?? [],
                    stale: partial.result.stale, minutesSincePreviousSync: partial.result.minutesSincePreviousSync,
                    skippedByReason: partial.result.skippedByReason,
                    failedInstitutions: partial.failedInstitutions
                )
            }
            toast.show(text, kind: isError ? .error : .success)
            // Spinner off before the reload (Dec 31, 2026):
            // the sync itself has settled.
            isSyncing = false
            // Bank rows may have landed: drop the shared
            // whole-history cache (speed, Dec 15, 2026).
            TransactionHistoryCache.shared.invalidate()
            await load()
        } catch let error as OnBudgetError {
            // Specific half/cause (Dec 31, 2026): a bank timeout
            // names the bank/server, never the user's connection.
            toast.showError(BankSyncFailureMessage.text(for: error))
        } catch {
            toast.showError("Bank sync failed — the server did not answer. Try again in a minute.")
        }
    }

    // MARK: - Automatic Sync

    /// Toggles automatic sync. The success message is shown ONLY
    /// after a fresh server read confirms the new flag value — never
    /// on the write's optimistic return. The owner's build showed a
    /// success banner and then the switch fell back to OFF, because
    /// the post-write reload re-read a broken flag value; a banner
    /// must never claim success the server has not confirmed.
    func setAutoSync(target: Bool) async {
        guard isAdmin, !isTogglingAutoSync else { return }
        isTogglingAutoSync = true
        defer { isTogglingAutoSync = false }
        toast.show(target ? "Enabling automatic sync…" : "Turning off automatic sync…")
        do {
            let result = try await context.client.functions.plaidWebhookRegister(
                householdId: context.householdId, enabled: target
            )
            guard !result.results.isEmpty else {
                toast.showError("No bank connection yet — connect a bank account first.")
                return
            }
            let failed = result.results.filter { !$0.ok }
            if !failed.isEmpty {
                let first = failed[0]
                let name = first.institution ?? "A bank connection"
                let more = failed.count > 1 ? " (+\(failed.count - 1) more)" : ""
                // Plain language only — the server's per-item error
                // text never reaches the user (audit S-P1-3).
                toast.showError("Automatic sync could not be \(target ? "turned on" : "turned off") — \(name) failed\(more). Nothing was changed; the switch stays \(target ? "off" : "on").")
                return
            }
            // Confirm against the server before claiming anything:
            // load() re-reads households.auto_sync_enabled, so after
            // it autoSyncOn IS the server value (or autoSyncUnknown
            // when the read failed, with the old value kept).
            await load()
            if autoSyncUnknown {
                toast.showError("Automatic sync could not be confirmed — the switch was not changed. Check your connection and try again.")
                return
            }
            if autoSyncOn == target {
                toast.show(target
                    ? "Automatic sync on. New transactions will be pulled in on your next refresh."
                    : "Automatic sync off.", kind: .success)
            } else {
                toast.showError("Automatic sync could not be \(target ? "turned on" : "turned off") — the switch stays \(target ? "off" : "on"). Try again.")
            }
        } catch {
            toast.showError("Could not \(target ? "enable" : "turn off") automatic sync: \(settingsErrorMessage(error))")
        }
    }

    // MARK: - Nickname

    func editNickname(_ row: ConnectedAccountRow) {
        nicknameTarget = row
        nicknameText = row.nickname ?? ""
    }

    func saveNickname() async {
        guard let row = nicknameTarget, let account = row.account else { return }
        let trimmed = nicknameText.trimmingCharacters(in: .whitespacesAndNewlines)
        let nickname = trimmed.isEmpty ? nil : String(trimmed.prefix(40))
        do {
            try await context.client.rpcs.setAccountNickname(
                pHouseholdId: context.householdId,
                pPlaidItemId: row.item.plaidItemId,
                pPlaidAccountId: account.plaidAccountId,
                pCardSuffix: account.mask,
                pNickname: nickname
            )
            nicknameTarget = nil
            await load()
        } catch {
            alert = .nicknameFailed
        }
    }

    // MARK: - Disconnect

    func confirmDisconnect(_ row: ConnectedAccountRow) {
        alert = .disconnect(row)
    }

    /// The row arrives as a parameter, captured by the alert's
    /// button: `.alert(item:)` nils the `alert` binding when the
    /// alert dismisses, which happens BEFORE an unstructured `Task`
    /// runs — so re-reading the binding here always found nil and
    /// the disconnect silently never happened (same pitfall as
    /// removeConfirmed, Nov 11, 2026).
    func disconnectConfirmed(_ row: ConnectedAccountRow) async {
        alert = nil
        do {
            if let account = row.account {
                let result = try await context.client.functions.plaidAccountDisconnect(
                    householdId: context.householdId,
                    plaidItemId: row.item.plaidItemId,
                    plaidAccountId: account.plaidAccountId
                )
                guard result.disconnected else {
                    alert = .disconnectFailed
                    return
                }
            } else {
                let result = try await context.client.functions.plaidDisconnect(
                    householdId: context.householdId,
                    plaidItemId: row.item.plaidItemId
                )
                guard result.disconnected else {
                    alert = .disconnectFailed
                    return
                }
            }
            await load()
        } catch {
            alert = .disconnectFailed
        }
    }

    // MARK: - Teller (test alternative to Plaid)

    /// Plain words for a Teller failure. A 503 anywhere in the
    /// Teller functions is the not-set-up state; everything else
    /// goes through the shared settings mapping (never raw
    /// server text).
    private func tellerErrorMessage(_ error: Error) -> String {
        if error is TellerNotConfiguredError {
            return "Teller is not set up yet. Try again later."
        }
        if let budgetError = error as? OnBudgetError,
           case .serverError(let status, _) = budgetError, status == 503 {
            return "Teller is not set up yet. Try again later."
        }
        return settingsErrorMessage(error)
    }

    private func noteTellerError(_ error: Error) {
        if error is TellerNotConfiguredError {
            tellerNotConfigured = true
        } else if let budgetError = error as? OnBudgetError,
                  case .serverError(let status, _) = budgetError, status == 503 {
            tellerNotConfigured = true
        }
    }

    func loadTellerIfStale(maxAge: TimeInterval = 30) async {
        if tellerHasLoaded, let lastTellerLoadedAt,
           Date().timeIntervalSince(lastTellerLoadedAt) < maxAge {
            return
        }
        await loadTeller()
    }

    /// Load the enrollment list independently of the Plaid load:
    /// a missing view / unconfigured server must never break the
    /// Plaid card above it, and a Plaid failure must not hide
    /// Teller rows.
    func loadTeller() async {
        guard !tellerLoadInFlight else { return }
        tellerLoadInFlight = true
        defer { tellerLoadInFlight = false }
        do {
            tellerRows = try await context.client.postgrest.tellerEnrollments(
                householdId: context.householdId
            )
            tellerNotConfigured = false
            tellerLoadFailed = false
            lastTellerLoadedAt = Date()
        } catch {
            // The public view not existing yet (server workstream
            // still landing) is the not-set-up state, not an
            // error the user can act on.
            if let budgetError = error as? OnBudgetError,
               case .notFound = budgetError {
                tellerNotConfigured = true
                tellerLoadFailed = false
            } else if let budgetError = error as? OnBudgetError,
                      case .serverError(let status, _) = budgetError, status == 404 {
                tellerNotConfigured = true
                tellerLoadFailed = false
            } else {
                tellerLoadFailed = true
            }
        }
        tellerHasLoaded = true
    }

    /// "Connect with Teller (test)", or Reconnect on a
    /// disconnected row (`reconnecting` carries its enrollment
    /// id into Connect update mode). Either way a FRESH config
    /// (new server nonce) is fetched first.
    func connectTellerTapped(reconnecting enrollment: TellerEnrollmentPublic? = nil) async {
        guard isAdmin, !isConnectingTeller, tellerSession == nil else { return }
        isConnectingTeller = true
        defer { isConnectingTeller = false }
        toast.show("Getting a secure bank connection…")
        do {
            let config = try await context.client.functions.tellerConnectConfig(
                householdId: context.householdId
            )
            tellerNotConfigured = false
            tellerSession = TellerConnectSession(
                config: config, enrollmentId: enrollment?.enrollmentId
            )
        } catch {
            noteTellerError(error)
            toast.showError(tellerErrorMessage(error))
        }
    }

    /// Terminal outcome from the Connect cover. The session is
    /// captured by the cover's closure (the item binding nils on
    /// dismissal, same pitfall as disconnect above), and its
    /// nonce is what the exchange verifies signatures against.
    func tellerConnectOutcome(_ outcome: TellerConnectOutcome, session: TellerConnectSession) async {
        tellerSession = nil
        switch outcome {
        case .ready:
            return
        case .exited:
            // Plain user cancel: show nothing.
            return
        case .failed:
            toast.showError("The bank connection didn't finish. Try again.")
        case .success(let authorization):
            guard !isConnectingTeller else { return }
            isConnectingTeller = true
            defer { isConnectingTeller = false }
            toast.show("Bank approved — finishing the secure connection…")
            do {
                let exchanged = try await context.client.functions.tellerExchange(
                    householdId: context.householdId,
                    authorization: authorization,
                    nonce: session.config.nonce
                )
                if exchanged.connected {
                    toast.show(
                        session.isReconnect
                            ? "Reconnected. Tap \"Sync now\" to pull transactions."
                            : "Connected. Tap \"Sync now\" to pull transactions.",
                        kind: .success
                    )
                    TransactionHistoryCache.shared.invalidate()
                    await loadTeller()
                    await load()
                } else if exchanged.duplicate {
                    toast.show("This bank is already connected.")
                    await loadTeller()
                } else {
                    toast.showError("Connection could not be finished. Try again.")
                }
            } catch {
                noteTellerError(error)
                toast.showError("Connection could not be finished: \(tellerErrorMessage(error))")
            }
        }
    }

    func tellerConnectTimedOut() {
        tellerSession = nil
        toast.showError("The bank connection timed out. Try again.")
    }

    func syncTellerTapped() async {
        guard isAdmin, !isSyncingTeller else { return }
        isSyncingTeller = true
        defer { isSyncingTeller = false }
        toast.show("Syncing bank transactions…")
        do {
            let result = try await context.client.functions.tellerSync(
                householdId: context.householdId
            )
            tellerNotConfigured = false
            toast.show(result.plainSummary, kind: .success)
            TransactionHistoryCache.shared.invalidate()
            await loadTeller()
            await load()
        } catch {
            noteTellerError(error)
            toast.showError("Sync failed: \(tellerErrorMessage(error))")
        }
    }

    func confirmTellerDisconnect(_ row: TellerEnrollmentPublic) {
        alert = .tellerDisconnect(row)
    }

    /// Row captured by the dialog's button, like Plaid disconnect.
    func tellerDisconnectConfirmed(_ row: TellerEnrollmentPublic) async {
        alert = nil
        do {
            let result = try await context.client.functions.tellerDisconnect(
                householdId: context.householdId,
                enrollmentId: row.enrollmentId
            )
            guard result.disconnected else {
                alert = .tellerDisconnectFailed
                return
            }
            await loadTeller()
        } catch {
            noteTellerError(error)
            alert = .tellerDisconnectFailed
        }
    }
}

// MARK: - View

struct ConnectedAccountsView: View {
    /// Hoisted to the shell (speed, Dec 15, 2026) — see
    /// SettingsSectionStore. Observed, not owned, here.
    @ObservedObject private var viewModel: ConnectedAccountsViewModel
    /// Build 68 (item 14): the nickname explainer behind the ⓘ.
    @State private var showingNicknameInfo = false

    init(viewModel: ConnectedAccountsViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        SettingsCard(title: "Bank Connection") {
            // Loading-state gate (Nov 26, 2026 — Funds-page
            // pattern): skeletons shaped like the card until the
            // first load resolves, so the toggle never flashes the
            // wrong OFF, the sync line never flashes "Not synced
            // yet.", and the rows never push the card below down.
            if !viewModel.hasLoaded {
                connectedLoadingSkeleton
            } else {
            if viewModel.isAdmin {
                // Owner, Nov 30, 2026 (item 5): both buttons fit
                // on ONE row on iPhone, single-line — the labels
                // are short ("Connect" / "Sync") because they sit
                // inside the labelled "Bank Connection" section,
                // so the short names are clear in context. The
                // styles already give each button half the row
                // (maxWidth .infinity); lineLimit(1) guarantees
                // neither wraps. Colours unchanged.
                HStack(spacing: 12) {
                    Button(viewModel.isConnecting ? "Connecting…" : "Connect") {
                        Task { await viewModel.connectTapped() }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .lineLimit(1)
                    .accessibilityIdentifier("bank.connect")
                    .disabled(viewModel.isConnecting)
                    Button(viewModel.isSyncing ? "Syncing…" : "Sync") {
                        Task { await viewModel.syncTapped() }
                    }
                    .buttonStyle(TertiaryButtonStyle())
                    .lineLimit(1)
                    .accessibilityIdentifier("bank.sync")
                    .disabled(viewModel.isSyncing)
                    // Walkthrough anchor (Dec 17, 2026): the
                    // Syncing step points at this button.
                    .tourAnchor(.bankSyncButton, tour: nil)
                    .id(TourAnchor.bankSyncButton)
                }
                // Walkthrough anchor (Dec 17, 2026): Connect +
                // Sync together — the Connect step's spotlight.
                .tourAnchor(.bankConnection, tour: nil)
                .id(TourAnchor.bankConnection)

                Toggle(isOn: Binding(
                    get: { viewModel.autoSyncOn },
                    set: { newValue in Task { await viewModel.setAutoSync(target: newValue) } }
                )) {
                    Text("Automatic Sync")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                }
                .tint(DesignTokens.primary)
                .disabled(viewModel.isTogglingAutoSync || viewModel.autoSyncUnknown)
                if viewModel.autoSyncUnknown {
                    Text("Could not check automatic sync.")
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.muted)
                }
            }

            Text(viewModel.syncLine)
                .font(.subheadline)
                .foregroundStyle(DesignTokens.muted)
            if viewModel.syncStale {
                Text("Bank sync is stale — the last sync was over 3 hours ago.")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(DesignTokens.errorText)
            }

            Text("Connected Accounts")
                .font(.headline)
                .padding(.top, 4)
            // A failed load shows the error + Retry and stays there
            // until a load succeeds — never a false "None." (audit
            // S-P1-2). Stale rows still render underneath the error.
            if viewModel.loadFailed {
                ErrorBox(viewModel.loadError ?? "Could not load bank accounts.")
                Button("Retry") {
                    Task { await viewModel.load() }
                }
                .buttonStyle(TertiaryButtonStyle())
            }
            if viewModel.isLoading && viewModel.rows.isEmpty {
                // Reload with an empty list (first load is gated
                // above): account-row skeletons, not the branded
                // loader — the loader is not shaped like the rows.
                // Two representative rows, mirroring the loaded
                // page (owner, Nov 30, 2026 — item 4), not a
                // page-filling list.
                ForEach(0..<accountSkeletonRowCount, id: \.self) { _ in
                    accountRowSkeleton
                }
            } else if !viewModel.rows.isEmpty {
                ForEach(viewModel.rows) { row in
                    accountRow(row)
                }
            } else if !viewModel.loadFailed {
                MutedLine(text: "None.")
            }

            tellerSection
            }
        }
        .task {
            // Plaid and Teller loads are independent: neither
            // waits on (or fails with) the other.
            async let plaidLoad: Void = viewModel.loadIfStale()
            async let tellerLoad: Void = viewModel.loadTellerIfStale()
            _ = await (plaidLoad, tellerLoad)
        }
        // ONE dialog for the whole screen (build 30 — same stacked
        // `.alert` collapse as the Members screen: only one of the
        // four stacked modifiers ever fired; build 74: the
        // app-styled choice dialog, one modifier, one switch).
        .appConfirmDialog(item: $viewModel.alert) { alert in
            switch alert {
            case .alreadyConnected(let lines):
                return AppConfirmDialog.Config(
                    title: "Already Connected?",
                    message: "You already have \(lines.count == 1 ? "this bank connection" : "these bank connections"):\n\(lines.joined(separator: "\n"))\n\nConnecting the same account again will create a duplicate. You do not need to reconnect an account that is already syncing — only continue if you are connecting a different account.",
                    primaryTitle: "Connect Anyway",
                    onPrimary: { Task { await viewModel.connectAnywayConfirmed() } }
                )
            case .disconnect(let row):
                if row.account != nil {
                    let label = "\(row.displayName)\(row.account?.mask.map { " ••\($0)" } ?? "")"
                    return AppConfirmDialog.Config(
                        title: "Disconnect Account",
                        message: "Disconnect \(label)? This stops syncing this account only. Other accounts on the same bank connection keep syncing. Past transactions stay in the list. To sync this account again later, reconnect the bank from the Bank Connection card.",
                        primaryTitle: "Disconnect",
                        tone: .destructive,
                        onPrimary: { Task { await viewModel.disconnectConfirmed(row) } }
                    )
                }
                return AppConfirmDialog.Config(
                    title: "Disconnect Bank",
                    message: "Disconnect \(row.item.institutionName ?? "this bank")? The app will stop syncing this connection. Past transactions stay in the list.",
                    primaryTitle: "Disconnect",
                    tone: .destructive,
                    onPrimary: { Task { await viewModel.disconnectConfirmed(row) } }
                )
            case .disconnectFailed:
                return AppConfirmDialog.Config(
                    title: "Could Not Disconnect",
                    message: "Could not disconnect this account. Try again.",
                    primaryTitle: "Close",
                    secondaryTitle: nil,
                    onPrimary: {}
                )
            case .nicknameFailed:
                return AppConfirmDialog.Config(
                    title: "Could Not Save Nickname",
                    message: "Could not save this nickname. Try again.",
                    primaryTitle: "Close",
                    secondaryTitle: nil,
                    onPrimary: {}
                )
            case .tellerDisconnect(let row):
                // Two options, different colours (standing popup
                // rule): Disconnect is the destructive soft-red
                // primary, Cancel the grey secondary.
                return AppConfirmDialog.Config(
                    title: "Disconnect Bank",
                    message: "Disconnect \(row.displayName) from Teller? The app will stop syncing this connection. Past transactions stay in the list.",
                    primaryTitle: "Disconnect",
                    tone: .destructive,
                    onPrimary: { Task { await viewModel.tellerDisconnectConfirmed(row) } }
                )
            case .tellerDisconnectFailed:
                return AppConfirmDialog.Config(
                    title: "Could Not Disconnect",
                    message: "Could not disconnect this bank. Try again.",
                    primaryTitle: "Close",
                    secondaryTitle: nil,
                    onPrimary: {}
                )
            }
        }
        // Teller Connect: full-screen cover, never a fitted sheet
        // (standing popup rule). The session is captured by the
        // outcome closure — dismissal nils the item binding.
        .fullScreenCover(item: $viewModel.tellerSession) { session in
            TellerConnectView(
                session: session,
                onOutcome: { outcome in
                    Task { await viewModel.tellerConnectOutcome(outcome, session: session) }
                },
                onTimeout: { viewModel.tellerConnectTimedOut() }
            )
        }
        // Build 43 (owner, Nov 17, 2026 — item 17): full-screen
        // cover, not a detent sheet — popups are always full size.
        // Plaid historical backfill (owner, Nov 29, 2026): a
        // fitted sheet, not a full-screen cover — four one-tap
        // presets and nothing else. Tapping a preset starts the
        // bank connection with that preset's history. The X closes
        // without connecting.
        .sheet(isPresented: $viewModel.showingHistoryChoice) {
            historyChoiceSheet
                // Build 164 audit: four presets size to content.
                .presentationSizing(.fitted)
        }
        .fullScreenCover(item: $viewModel.nicknameTarget) { row in
            nicknameSheet(for: row)
                // iPad width (owner, Nov 12, 2026): same treatment
                // as the Weekly Budget sheet — 600pt width in the
                // regular size class, in a full-screen cover.
        }
    }

    // MARK: - Teller section (test alternative to Plaid)

    /// Below the Plaid list, same card. Colours: Connect is pale
    /// (distinct from Plaid's solid primaryFill Connect above)
    /// and Sync now is grey tertiary — adjacent buttons never
    /// share a colour.
    private var tellerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
                .padding(.top, 4)
            Text("Teller (Test)")
                .font(.headline)
            MutedLine(text: "Another way to connect a bank.")
            if viewModel.isAdmin {
                HStack(spacing: 12) {
                    Button(viewModel.isConnectingTeller ? "Connecting…" : "Connect with Teller (test)") {
                        Task { await viewModel.connectTellerTapped() }
                    }
                    .buttonStyle(PaleButtonStyle())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier("bank.teller.connect")
                    .disabled(viewModel.isConnectingTeller || viewModel.tellerSession != nil)
                    Button(viewModel.isSyncingTeller ? "Syncing…" : "Sync now") {
                        Task { await viewModel.syncTellerTapped() }
                    }
                    .buttonStyle(TertiaryButtonStyle())
                    .lineLimit(1)
                    .accessibilityIdentifier("bank.teller.sync")
                    .disabled(viewModel.isSyncingTeller)
                }
            }
            if viewModel.tellerNotConfigured {
                MutedLine(text: "Teller is not set up yet.")
            }
            if !viewModel.tellerHasLoaded {
                SkeletonTextBar(fraction: 0.62, height: 18)
            } else if viewModel.tellerLoadFailed && viewModel.tellerRows.isEmpty {
                ErrorBox("Could not load Teller connections.")
                Button("Retry") {
                    Task { await viewModel.loadTeller() }
                }
                .buttonStyle(TertiaryButtonStyle())
            } else if !viewModel.tellerRows.isEmpty {
                ForEach(viewModel.tellerRows) { row in
                    tellerRow(row)
                }
            } else if !viewModel.tellerNotConfigured {
                MutedLine(text: "None.")
            }
        }
    }

    private func tellerRow(_ row: TellerEnrollmentPublic) -> some View {
        HStack(alignment: .top, spacing: 12) {
            BankLogoView(institutionName: row.institutionName)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.displayName)
                    .font(.subheadline)
                    .fontWeight(.bold)
                    .lineLimit(1)
                Text("\(row.plainStatus) · Teller")
                    .font(.subheadline)
                    .fontWeight(row.needsReconnect ? .semibold : .regular)
                    .foregroundStyle(row.needsReconnect ? DesignTokens.errorText : DesignTokens.muted)
                    .lineLimit(1)
                Text(row.lastSyncAt.map {
                    "Last synced \(OnBudgetKit.MoneyFormat.fmtDateTime($0))"
                } ?? "Not synced yet.")
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.muted)
                    .lineLimit(1)
            }
            Spacer()
            if viewModel.isAdmin {
                // Reconnect (soft blue) over Disconnect (soft
                // red): adjacent, never the same colour.
                VStack(alignment: .trailing, spacing: 8) {
                    if row.needsReconnect {
                        Button("Reconnect") {
                            Task { await viewModel.connectTellerTapped(reconnecting: row) }
                        }
                        .buttonStyle(SmallSoftButtonStyle())
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityLabel("Reconnect \(row.displayName)")
                        .disabled(viewModel.isConnectingTeller || viewModel.tellerSession != nil)
                    }
                    Button("Disconnect") {
                        viewModel.confirmTellerDisconnect(row)
                    }
                    .buttonStyle(SmallDangerButtonStyle())
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("Disconnect \(row.displayName) from Teller")
                }
            }
        }
    }

    /// Loading skeletons shaped like the loaded card (Nov 26,
    /// 2026): Connect/Sync buttons + auto-sync toggle row (admin
    /// only — `isAdmin` comes from the sync context, so the shape
    /// is known before the load), sync line, "Connected Accounts"
    /// heading, account rows. Owner, Nov 30, 2026 (item 4): the
    /// account rows mirror the loaded page — TWO representative
    /// rows, not a page-filling list. The old count filled the
    /// visible page (~8 rows) while the loaded page has 2
    /// accounts. A household with more accounts grows the card
    /// once the real list lands — that one-time swap is accepted.
    private var accountSkeletonRowCount: Int {
        2
    }

    private var connectedLoadingSkeleton: some View {
        VStack(alignment: .leading, spacing: 12) {
            if viewModel.isAdmin {
                HStack(spacing: 12) {
                    SkeletonBlock(width: nil, height: 48, cornerRadius: 10)
                    SkeletonBlock(width: nil, height: 48, cornerRadius: 10)
                }
                SkeletonTextBar(fraction: 0.64, height: 32)
            }
            SkeletonTextBar(fraction: 0.62, height: 18)
            SkeletonTextBar(fraction: 0.52, height: 20)
            ForEach(0..<accountSkeletonRowCount, id: \.self) { _ in
                accountRowSkeleton
            }
        }
    }

    /// One account-row skeleton: bank logo tile + three text lines
    /// + Disconnect button, matching the loaded row's shape.
    private var accountRowSkeleton: some View {
        HStack(alignment: .top, spacing: 12) {
            SkeletonBlock(width: 40, height: 40, cornerRadius: 8)
            VStack(alignment: .leading, spacing: 6) {
                SkeletonTextBar(fraction: 0.6, height: 16)
                SkeletonTextBar(fraction: 0.78, height: 14)
                SkeletonTextBar(fraction: 0.48, height: 14)
            }
            Spacer()
            // Owner, Dec 1, 2026: the one-line Disconnect is
            // ~100pt wide ("Disconnect", subheadline semibold +
            // 12pt padding each side) — the old 92pt block was
            // narrower than the real button.
            SkeletonBlock(width: 100, height: 32, cornerRadius: 10)
        }
    }

    private func accountRow(_ row: ConnectedAccountRow) -> some View {
        HStack(alignment: .top, spacing: 12) {
            BankLogoView(institutionName: row.item.institutionName)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.displayName)
                    .font(.subheadline)
                    .fontWeight(.bold)
                    .lineLimit(1)
                if !row.metaLine.isEmpty {
                    Text(row.metaLine)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.muted)
                        .lineLimit(1)
                } else if row.account == nil {
                    MutedLine(text: "Account details unavailable.")
                }
                Text(row.connectedLine)
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.muted)
                    .lineLimit(1)
                if row.syncFailed {
                    Text("Sync failed")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(DesignTokens.errorText)
                        .lineLimit(1)
                }
                if viewModel.isAdmin, row.account != nil {
                    Button(row.nickname == nil ? "Add Nickname" : "Edit Nickname") {
                        viewModel.editNickname(row)
                    }
                    .buttonStyle(QuietButtonStyle())
                }
            }
            Spacer()
            if viewModel.isAdmin {
                Button("Disconnect") {
                    viewModel.confirmDisconnect(row)
                }
                .buttonStyle(SmallDangerButtonStyle())
                // Owner, Dec 1, 2026: one line, never wrapped —
                // the label squeezed to "Discon- / nect" on
                // iPhone. lineLimit(1) stops the wrap and
                // fixedSize keeps the button at its content
                // width, so the squeeze lands on the text
                // column (which truncates) instead of the label.
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Disconnect \(row.displayName)")
            }
        }
    }

    /// Plaid historical backfill (owner, Nov 29, 2026): four
    /// one-tap presets, "Since the Start of This Year" first and
    /// the default (marked Recommended). Tapping a row starts the
    /// bank connection with that preset's history — there is no
    /// separate confirm step. New transactions keep coming in
    /// after this; the choice only sets how much history comes in
    /// now. The window is set at first connection, and the bank
    /// itself caps it — asking for more just returns what the
    /// bank gives.
    private var historyChoiceSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: "How Far Back?", onClose: { viewModel.showingHistoryChoice = false })
            Text("Pull in past transactions from this bank, so the whole year is in one place. New transactions keep coming in after this.")
                .font(.subheadline)
                .foregroundStyle(DesignTokens.muted)
            ForEach(HistoryRangePreset.allCases) { preset in
                Button {
                    Task { await viewModel.chooseHistoryPreset(preset) }
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.title)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundStyle(DesignTokens.ink)
                            Text(preset.subtitle)
                                .font(.subheadline)
                                .foregroundStyle(DesignTokens.muted)
                        }
                        Spacer()
                        if preset == .default {
                            Text("Recommended")
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundStyle(DesignTokens.primary)
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DesignTokens.muted)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("bank.history.\(preset.rawValue)")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 20)
        .popupSheetWidth()
    }

    private func nicknameSheet(for row: ConnectedAccountRow) -> some View {
        // No NavigationStack root (owner, Nov 14, 2026 — same
        // sheet-sizing rule as the Actions sheet): a NavigationStack
        // reports an unbounded ideal height, so the fitted sheet
        // rendered tall and mostly empty. Plain VStack + SheetHeader
        // keeps the content at the top of the full-screen popup.
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: "Nickname", onClose: { viewModel.nicknameTarget = nil })
            // Build 68 (item 14): the long nickname explainer lives
            // behind a blue ⓘ — only a short line stays visible.
            InfoFirstLabel(glyphSize: 16,
                           action: { showingNicknameInfo = true },
                           accessibilityLabel: "About Nicknames") {
                Text("A short name for this account.")
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.muted)
            }
            .alert("Nickname", isPresented: $showingNicknameInfo) {
                Button("OK") {}
            } message: {
                Text("Give this account a short name (up to 40 characters). Leave it blank to remove the nickname. The nickname is only a label — it never changes bank links, matching, or week math.")
            }
            TextField("Nickname", text: $viewModel.nicknameText)
                // Light-grey filled field, no hard border (owner,
                // Nov 15, 2026): the .roundedBorder white box with
                // its thin grey border read stark against the soft
                // popup. Same treatment as the Search field
                // ("Search transactions", owner Nov 12, 2026):
                // systemGray6 fill, comfortably rounded, no border.
                // Build 68 (item 7/13): 48pt+ tall, 14pt horizontal
                // / 14pt vertical padding, 12pt radius.
                .font(.system(size: 17))
                .padding(.leading, 14)
                .padding(.trailing, DesignTokens.fieldClearTextTrailingPadding)
                .padding(.vertical, 14)
                .background(Color(.systemGray6))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                // Audit, Dec 1, 2026: the clear ×, like the
                // name fields — the trailing padding is permanently
                // reserved for it.
                .fieldClearButton(text: $viewModel.nicknameText, label: "Clear nickname")
            // Build 70, item 5 (owner, Nov 24, 2026): the Cancel
            // button is gone — the SheetHeader X + swipe-right
            // dismiss without saving, so Cancel was a third
            // redundant way out.
            Button("Save") {
                Task { await viewModel.saveNickname() }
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
        .popupSheetWidth()
    }
}
