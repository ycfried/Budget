import PhotosUI
import SwiftUI
import UIKit
import OnBudgetKit

// MARK: - Unified merchant editor (owner, Nov 30, 2026; rethought
// Dec 1, 2026 — one short fitted sheet)
//
// One sheet, everything: name, match, counts-as, icon, payment
// method, included spellings. The same editor opens from a
// transaction (Actions sheet → "Edit Merchant"), from the
// Merchants page (tap a row), and — via the same view model —
// from Review. One way to rename, same result everywhere
// (naming rule point 6).
//
// The layout, in order (owner, Dec 1, 2026):
//  * Header: icon + name + "From the bank: …" — compact,
//    content unchanged.
//  * "Show as", with a ⓘ that reveals the naming-rule paragraph
//    on tap. The paragraph never shows inline any more.
//  * Matches, right after the name: two compact radio rows in
//    ONE small card, one short example line each. The "Applies
//    to" scope picker is its own section at the bottom, just
//    above Save — it is rarely used and must not sit in the
//    middle of the sheet (owner, Dec 1, 2026).
//  * "Counts as": one row with the picker only — no repeated row
//    label (the section header is the label).
//  * Icon: one row — current icon, "Choose" (a picker of the
//    icons the app already knows) and "Upload" side by side, with
//    real breathing room between the icon row and the buttons.
//  * Payment method: NEVER auto-shown. One tappable row ("This is
//    a payment to a person ›"); tapping drops the Zelle / PayPal /
//    Venmo / Cash App chips down inline, with "Not a P2P payment"
//    to clear. If a method is already set, the row shows it and
//    tapping opens the chips. No auto-show guess — the old
//    `isPersonLike` inference called "INTEREST DEPOSIT" a person.
//  * Save pinned at the bottom; the sheet sizes to its content —
//    no empty space, no long scroll for the common case. Delete
//    stays at the bottom, under Save.
//
// The naming rule, enforced here:
//  * One merchant, one rule, keyed on the bank name — re-renaming
//    edits the same rule, never spawns a second one. The save
//    finds the backing rule (match by pattern AND by display
//    name — the row wears the display name once renamed) and
//    updates it in place.
//  * A rename applies everywhere at once — the RPCs re-apply to
//    old rows, and new rows pick the rule up at ingestion.
//  * The bank name never disappears — "From the bank: …" under
//    the display name.
//  * Matching is exact on the bank name by default; extra
//    spellings are listed in the open "Included spellings".
//  * Renaming changes only the name — never counts-as, payment
//    method, or icon (each is saved from its own field, and the
//    update passes the current values of the untouched ones).
//  * A save that changes nothing answers with a RED toast
//    ("Nothing changed") instead of pretending it worked — and a
//    rename that renames 0 rows answers with a RED toast
//    ("Nothing matched") and keeps the form open. Never a green
//    success toast, never silence (owner, Nov 30, 2026).
//
// Icons (owner, Dec 1, 2026 — merchant icons): the icon is
// part of the rule (`merchant_rules.icon_domain`) — picked,
// uploaded, or pasted as a website — so it applies to the rows
// the rule covers, inside its scope, and survives a rename.
// The per-device pick still applies at once for the display;
// the curated map, the server-curated list and the internet
// lookup fill in merchants with no taught icon. User-supplied
// URLs stay on that household's rule only — never promoted
// into the global curated list.

/// One account/card the "Applies to" picker can scope a rule
/// to. Scope itself is stored by card suffix
/// (`merchant_rules.scope_suffixes`), so accounts sharing a
/// suffix collapse into one row.
struct MerchantScopeAccount: Identifiable, Equatable {
    let suffix: String
    let label: String
    let institutionName: String?
    var id: String { suffix }

    /// Every connected account (owner, Dec 14, 2026 — the
    /// picker used to list only accounts already carrying this
    /// merchant, and hid entirely when that was one account, so
    /// a rule could not be scoped to a specific card at all).
    /// Merchant/scoped/transaction suffixes with no connected
    /// account still appear, so an existing scope can always be
    /// seen and un-picked.
    static func build(
        items: [PlaidItemPublic],
        accounts: [PlaidAccount],
        nicknames: [AccountNickname],
        extraSuffixes: [String]
    ) -> [MerchantScopeAccount] {
        let institutionByItem = Dictionary(
            items.map { ($0.plaidItemId, $0.institutionName) },
            uniquingKeysWith: { first, _ in first }
        )
        let nicknameByAccount = Dictionary(
            nicknames.compactMap { row -> (String, String)? in
                guard let nickname = row.nickname?.trimmingCharacters(in: .whitespaces),
                      !nickname.isEmpty else { return nil }
                return (row.plaidAccountId, nickname)
            },
            uniquingKeysWith: { first, _ in first }
        )
        var bySuffix: [String: MerchantScopeAccount] = [:]
        for account in accounts where !account.isDisconnected {
            guard let mask = account.mask?.trimmingCharacters(in: .whitespaces),
                  !mask.isEmpty else { continue }
            let institution = institutionByItem[account.plaidItemId] ?? nil
            let label = nicknameByAccount[account.plaidAccountId]
                ?? account.name?.trimmingCharacters(in: .whitespaces)
                ?? institution
                ?? "Card"
            if bySuffix[mask] == nil {
                bySuffix[mask] = MerchantScopeAccount(
                    suffix: mask,
                    label: label.isEmpty ? "Card" : label,
                    institutionName: institution
                )
            }
        }
        for suffix in extraSuffixes {
            let clean = suffix.trimmingCharacters(in: .whitespaces)
            guard !clean.isEmpty, bySuffix[clean] == nil else { continue }
            bySuffix[clean] = MerchantScopeAccount(suffix: clean, label: "Card", institutionName: nil)
        }
        return bySuffix.values.sorted {
            ($0.label.lowercased(), $0.suffix) < ($1.label.lowercased(), $1.suffix)
        }
    }
}

@MainActor
final class MerchantEditorViewModel: ObservableObject {
    @Published var isLoading = true
    @Published var loadError: String?
    @Published var entry: MerchantEntry?
    @Published var allMerchants: [String] = []
    @Published var iconStateVersion = 0

    /// Form state.
    @Published var displayName = ""
    @Published var matchType = "exact"
    @Published var matchWords = ""
    @Published var fixedKind: String?
    /// The frequency an expense rule stamps on future matching
    /// rows (owner, Dec 1, 2026 — Counts-as + expense ordering):
    /// picked once, when "Counts as" is Expense, and saved with
    /// the rule via the 9-arg RPCs. Nil when the kind is not
    /// Expense (or no frequency has been picked yet — Save
    /// refuses an expense rule without one).
    @Published var expenseFrequency: ExpenseFrequency?
    @Published var selectedMethod: P2PMethodChoice?
    /// Whether the Payment Method chips are dropped down. NEVER
    /// auto-shown (owner, Dec 1, 2026): the row below is the only
    /// way in — tapping it opens the chips, tapping a chip picks
    /// the method and closes them again. The old auto-show guess
    /// (`isPersonLike`) is gone — it called "INTEREST DEPOSIT" a
    /// person.
    @Published var p2pExpanded = false
    /// Whether the ⓘ next to "Show as" has revealed the
    /// naming-rule paragraph.
    @Published var showNamingRule = false
    /// Whether the Choose-icon picker sheet is open.
    @Published var showingIconChooser = false
    /// The rule's scope: nil means all accounts; a non-null array
    /// scopes it to those card suffixes (owner, Dec 1, 2026 —
    /// rule-scope contract: `merchant_rules.scope_suffixes`).
    @Published var scopeSuffixes: [String]?
    /// The icon domain saved with the rule (`merchant_rules.
    /// icon_domain`, owner, Dec 1, 2026 — merchant icons): a real
    /// domain (picked from Choose, or pasted as a website) or a
    /// Storage slug (an uploaded icon). Nil when no icon is
    /// taught. The icon is part of the rule — it applies to the
    /// rows the rule covers, inside its scope, and it survives a
    /// rename (the old per-device pick, keyed by the bank name,
    /// stopped matching once the row wore the new display name —
    /// the INTEREST DEPOSIT → MONTHLY INTEREST case, Dec 1,
    /// 2026). Saved with the rule on Save; the per-device pick
    /// still applies at once for the display until then.
    @Published var iconDomain: String?
    /// The merchant's website, as typed in the editor's Website
    /// field — the domain the icon comes from. A picked icon
    /// fills it with its domain; an upload clears it (a Storage
    /// slug is not a website). Empty when no icon is set.
    @Published var website = ""
    /// Every connected account/card — what the "Applies to"
    /// picker offers (owner, Dec 14, 2026: scoping to a
    /// specific card must always be possible, even when this
    /// merchant has only ever appeared on one card).
    /// Best-effort: a failed read falls back to the merchant's
    /// own suffixes, never blocks the editor.
    @Published var availableAccounts: [MerchantScopeAccount] = []
    @Published var formError: String?
    @Published var isSaving = false
    /// Toasts that must be seen while the editor is open render
    /// inside the sheet itself (owner, Dec 1, 2026 — the shell
    /// toast sits underneath a presented sheet, so an error fired
    /// while the editor is open renders behind the sheet's
    /// dimming and cannot be seen; the Filters sheet solved the
    /// same thing with an in-sheet overlay). Success toasts that
    /// land after the sheet tears down ("Saved.", "Rule
    /// removed.") keep the injected shell path.
    @Published var toast: Toast?
    @Published var showRemoveConfirm = false

    /// Icon upload state.
    @Published var showingIconPicker = false
    @Published var iconPickerItem: PhotosPickerItem?
    @Published var isUploadingIcon = false

    private let client: SupabaseClient
    private let householdId: UUID
    private let fromTransaction: Bool
    /// The transaction id the rename path needs (nil when the
    /// editor opens from the Merchants page). A rename with no
    /// transaction is refused, never run with a made-up id.
    private let transactionId: UUID?
    /// The transaction's card suffix (nil when the editor opens
    /// from the Merchants page): two entries can share a bank
    /// name (same display name, different accounts), so the row's
    /// own account decides which scoped entry governs it.
    private let transactionCardSuffix: String?
    /// The rule id the Merchants list row stands for (nil when
    /// the editor opens from a transaction): two entries can
    /// share a bank name, so the list opens the one whose rule
    /// this row is.
    private let targetRuleId: UUID?
    private let showToast: (String, ToastStyle.Kind) -> Void
    private let onSaved: () -> Void
    private let onRemoved: () -> Void
    /// Called after a save that changed a row's kind (see init).
    private let onWeekMathChanged: (() -> Void)?

    /// The loaded state, for the no-change check (a save that
    /// changes nothing is a red toast, not a success).
    private var loadedDisplay = ""
    private var loadedMatch = "exact"
    private var loadedWords = ""
    private var loadedKind: String?
    private var loadedFrequency: ExpenseFrequency?
    private var loadedMethod: String?
    private var loadedScope: [String]?
    private var loadedIconDomain: String?

    /// Whether the form differs from the loaded state — i.e.
    /// closing now would discard something Save would actually
    /// write (owner, Dec 8, 2026 — the KAHANS rename: the
    /// editor closed on X / swipe-down with "KAHANS" typed and
    /// the edit vanished silently, no warning, no toast). The
    /// comparisons mirror save()'s no-change checks, so the
    /// guard prompts exactly when there is something to lose:
    /// a retype of the same name (any case, extra spaces) is
    /// not dirty, and a frequency picked while the kind is not
    /// Expense is not dirty either (Save stores nil there).
    var isDirty: Bool {
        let display = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if MerchantDisplayName.key(display) != MerchantDisplayName.key(loadedDisplay) { return true }
        if matchType != loadedMatch { return true }
        if matchType == "includes",
           MerchantDisplayName.key(matchWords.trimmingCharacters(in: .whitespacesAndNewlines)) != MerchantDisplayName.key(loadedWords) { return true }
        if fixedKind != loadedKind { return true }
        let effectiveFrequency = fixedKind == "expense" ? expenseFrequency : nil
        if effectiveFrequency != loadedFrequency { return true }
        if selectedMethod?.ruleValue != loadedMethod { return true }
        if (scopeSuffixes ?? []).sorted() != (loadedScope ?? []).sorted() { return true }
        if effectiveIconDomain != loadedIconDomain { return true }
        return false
    }

    /// The id of the rule this editor session's rename just
    /// taught (owner, Dec 2, 2026 — the Elba/Zelle save: the
    /// rename changes the row's name, so a later load() in the
    /// same session can miss the rule and a second save would
    /// rename again and spawn a backwards second rule. A save
    /// that already has this id updates that rule instead of
    /// renaming — never a second rule for the same merchant).
    private var createdRuleId: UUID?

    /// The bank name this editor is for (the row's merchant, or
    /// the list entry's bank name).
    let bankName: String

    init(
        client: SupabaseClient,
        householdId: UUID,
        bankName: String,
        transaction: Transaction?,
        fromTransaction: Bool,
        targetRuleId: UUID? = nil,
        showToast: @escaping (String, ToastStyle.Kind) -> Void,
        onSaved: @escaping () -> Void,
        onRemoved: @escaping () -> Void,
        /// Called after a save that changed a row's kind (the
        /// "Counts as" kind differs from the loaded one — owner,
        /// Dec 2, 2026: "It should recompute whenever a change
        /// happens, no?"). The owning view wires it to its view
        /// model's `onWeekMathChanged`; display-only saves
        /// (rename, icon, method, scope) never call it.
        onWeekMathChanged: (() -> Void)? = nil
    ) {
        self.client = client
        self.householdId = householdId
        self.bankName = bankName
        self.transactionId = transaction?.id
        self.transactionCardSuffix = transaction?.cardSuffix
        self.targetRuleId = targetRuleId
        self.fromTransaction = fromTransaction
        self.showToast = showToast
        self.onSaved = onSaved
        self.onRemoved = onRemoved
        self.onWeekMathChanged = onWeekMathChanged
    }

    var entryHasRule: Bool { entry?.hasRule == true }

    /// The "From the bank" line: the original bank name when the
    /// rule remembers one, else the name rows wear.
    var fromBankLine: String { trueBankName }

    /// The TRUE bank name the rule was taught from — the name a
    /// pattern must match against, never the display name rows
    /// wear after a rename (owner, Dec 2, 2026 — the editor saga
    /// root cause: `bankName` is the row's CURRENT merchant
    /// string, i.e. the DISPLAY name once a rule renamed it, so
    /// the includes check `squash(bankName).contains(squash(words))`
    /// could never pass for a renamed row — the words hold the
    /// true bank name and the display name never contains it. The
    /// same wrong name fed the save pattern for exact rules, which
    /// is how the duplicate exact "TRANSFER TO SAVINGS" rule got
    /// created. The header's "From the bank" line already used
    /// this source.)
    var trueBankName: String { entry?.originalBankName ?? bankName }

    /// The card suffix the icon preview resolves with: the
    /// row's own account when opened from a transaction, else
    /// the first account of the rule's scope (nil = all
    /// accounts). A scoped rule's icon applies only to rows on
    /// a picked account, so resolving without the suffix shows
    /// the wrong icon — the unscoped rule's, or the curated
    /// one (audit, Dec 1, 2026: no call site passed a suffix
    /// except the Transactions list row).
    var iconCardSuffix: String? { transactionCardSuffix ?? scopeSuffixes?.first }

    /// The icon row's label: the brand logo when a P2P method is
    /// set, the resolved domain when a favicon/custom icon
    /// exists, "No icon yet" otherwise.
    var iconLabel: String {
        if let method = selectedMethod ?? entry?.p2pMethod.flatMap({ P2PMethodChoice(rawValue: $0) }),
           method != .notP2P {
            return "\(method.label) logo"
        }
        if let domain = TransactionIconLookup.merchantDomain(for: bankName, cardSuffix: iconCardSuffix) {
            return domain
        }
        return "No icon yet"
    }

    var hasIcon: Bool {
        entry?.hasIcon == true
            || (selectedMethod != nil && selectedMethod != .notP2P)
            || TransactionIconLookup.merchantDomain(for: bankName, cardSuffix: iconCardSuffix) != nil
    }

    /// Whether there is a removable icon: a custom upload, a
    /// picked icon, or a favicon (a domain resolves). A brand tile
    /// from the payment method is NOT removable here — it leaves
    /// with the method (tap "Not a P2P payment"), so Remove only
    /// shows when a domain icon exists.
    var hasRemovableIcon: Bool {
        TransactionIconLookup.merchantDomain(for: bankName, cardSuffix: iconCardSuffix) != nil
    }

    /// The Matches example (mockup): the exact card matches the
    /// bank name and does not match the same name with a store
    /// number; the includes card also matches that variant. Built
    /// from the TRUE bank name — the pattern matches bank names,
    /// not the display name rows wear after a rename (same
    /// wrong-name bug as the validation, owner, Dec 2, 2026).
    var exactDoesNotMatch: String {
        trueBankName.contains("#") ? "\(trueBankName) ONLINE" : "\(trueBankName) #1042"
    }

    /// The effect line under Save (mockup): what the settings do
    /// going forward.
    var effectLine: String {
        let name = TransactionFormatting.displayMerchant(displayName.isEmpty ? bankName : displayName)
        if let method = selectedMethod, method != .notP2P {
            return "Future payments from \(name) will be tagged \(method.label)."
        }
        return "Future payments from \(name) will use this name and icon."
    }

    /// Toggle one account in the scope: picking a suffix scopes
    /// the rule to it (leaving "All accounts"); unpicking the last
    /// one returns to all accounts — an empty scope would match
    /// nothing, so it is never saved.
    func toggleScope(_ suffix: String) {
        var current = scopeSuffixes ?? []
        if let index = current.firstIndex(of: suffix) {
            current.remove(at: index)
        } else {
            current.append(suffix)
        }
        scopeSuffixes = current.isEmpty ? nil : current.sorted()
    }

    /// Whether the "Applies to" section renders. Regression
    /// pin (owner, Dec 14, 2026): it must show whenever any
    /// account exists — even one — or a scope is already set.
    /// The old gate (`availableSuffixes.count > 1`) hid it for
    /// single-account merchants and scoping became impossible.
    var showsScopeSection: Bool {
        !availableAccounts.isEmpty || scopeSuffixes != nil
    }

    /// The scope value every save path sends as
    /// `p_scope_suffixes`: the picked suffixes, or nil for
    /// all accounts (which clears a stored scope server-side).
    var scopeSaveValue: [String]? { scopeSuffixes }

    /// Whether a re-read rule's stored scope differs from the
    /// scope this save sent — the verify step's scope check,
    /// factored out so tests pin it (scoped save must persist
    /// exactly those suffixes; all-accounts must persist nil).
    static func scopeMismatch(saved: [String]?, sent: [String]?) -> Bool {
        (saved ?? []).sorted() != (sent ?? []).sorted()
    }

    /// Whether a load has started (blank-editor fix, Dec 1,
    /// 2026 — adopted from audit/merchants 38109ab): the
    /// Actions sheet prefetches this view model on open, so
    /// the editor's own `.task` must not start a SECOND load
    /// while the prefetch is still in flight — two concurrent
    /// loads reset the form twice and can flash the skeleton
    /// over content. `isLoading` cannot gate it (it starts
    /// true), so this flag does. Retries call `load()`
    /// directly and are unaffected.
    private(set) var loadStarted = false

    /// How long a load may run before the editor gives up
    /// waiting and shows the error state with Try Again
    /// instead of an eternal skeleton (blank-editor fix,
    /// Dec 1, 2026).
    private static let loadTimeoutNanoseconds: UInt64 = 10_000_000_000

    func load() async {
        loadStarted = true
        isLoading = true
        // A load that has not finished in ~10s surfaces the
        // error state with Try Again instead of an eternal
        // skeleton. The timeout task is owned by THIS load
        // call (a local, cancelled in the defer) so a retry's
        // timeout is never cancelled by an earlier load
        // finishing. The load itself keeps running: if it
        // lands later it clears this error and shows the form;
        // if it fails, its own error replaces it.
        let timeoutTask = Task {
            try? await Task.sleep(nanoseconds: Self.loadTimeoutNanoseconds)
            guard !Task.isCancelled else { return }
            if isLoading, entry == nil, loadError == nil {
                loadError = "Couldn't load this merchant. Check your connection and try again."
                isLoading = false
            }
        }
        defer {
            timeoutTask.cancel()
            isLoading = false
        }
        do {
            async let rulesLoad = client.postgrest.merchantRules(householdId: householdId)
            async let aliasesLoad = client.postgrest.merchantAliases(householdId: householdId)
            async let merchantsLoad = client.postgrest.distinctMerchants(householdId: householdId)
            let rules = try await rulesLoad
            let aliases = try await aliasesLoad
            allMerchants = (try? await merchantsLoad) ?? []
            // The icon resolver reads the rules synchronously (the
            // rule's icon survives a rename — owner, Dec 1, 2026,
            // merchant icons), so hand them over as soon as they
            // land.
            TransactionIconLookup.setRuleIconRules(rules)
            let entries = MerchantEntries.build(merchants: allMerchants, rules: rules, aliases: aliases)
            // The entry for this bank name: the one whose bank
            // name or display name matches it (the row wears the
            // display name once renamed, so match by display too).
            // Two entries can share a bank name (same display
            // name, different accounts — owner, Dec 1, 2026), so
            // the match is disambiguated: from the list, by the
            // row's rule id; from a transaction, by the row's own
            // card suffix (the scoped entry covering it wins, else
            // the all-accounts one).
            let directMatches = entries.filter {
                MerchantDisplayName.key($0.bankName) == MerchantDisplayName.key(bankName)
                    || MerchantDisplayName.key($0.displayName) == MerchantDisplayName.key(bankName)
            }
            // Alias tier (owner, Dec 2, 2026 — audit follow-up):
            // a merged bank row keeps the BANK spelling (COMCAST)
            // while its rule was taught from the EMAIL spelling
            // (COMCAST XFINITY → XFINITY), so no entry matches
            // the row's own spelling directly. When the direct
            // matches hold no rule, try the alias counterpart
            // spelling(s) — the entry they find is the one to
            // edit, never a new rule. Direct matches always win;
            // a ruled alias match beats the row's own "No rule
            // yet" entry, mirroring
            // MerchantDisplayName.matchingRule.
            let matches: [MerchantEntry]
            if directMatches.contains(where: { $0.hasRule }) {
                matches = directMatches
            } else {
                let counterpartKeys = Set(
                    MerchantDisplayName.counterpartSpellings(for: bankName, aliases: aliases)
                        .map(MerchantDisplayName.key)
                )
                let aliasMatches = entries.filter {
                    counterpartKeys.contains(MerchantDisplayName.key($0.bankName))
                        || counterpartKeys.contains(MerchantDisplayName.key($0.displayName))
                }
                matches = aliasMatches.contains(where: { $0.hasRule }) ? aliasMatches : directMatches
            }
            if let targetRuleId {
                entry = matches.first { $0.backingRule?.id == targetRuleId } ?? matches.first
            } else if let suffix = transactionCardSuffix {
                entry = matches.first { $0.scopeSuffixes?.contains(suffix) == true }
                    ?? matches.first { $0.scopeSuffixes == nil }
                    ?? matches.first
            } else {
                entry = matches.first
            }
            entry = entry ?? MerchantEntry(
                displayName: bankName,
                bankName: bankName,
                originalBankName: bankName,
                rules: [],
                aliases: []
            )
            resetFormFromEntry()
            // The scope picker lists every connected account
            // (owner, Dec 14, 2026 — listing only accounts that
            // already carry this charge, and hiding the picker
            // for a single-account merchant, made scoping to a
            // specific card impossible). Best-effort reads: any
            // failure falls back to the merchant's own suffixes,
            // and the entry's scope is always offered so a
            // scoped rule can be un-scoped.
            let names = [bankName, entry?.displayName ?? bankName]
            async let merchantSuffixesLoad = client.postgrest.cardSuffixesForMerchant(householdId: householdId, merchantNames: names)
            async let itemsLoad = client.postgrest.plaidItems(householdId: householdId)
            async let nicknamesLoad = client.postgrest.accountNicknames(householdId: householdId)
            let merchantSuffixes = (try? await merchantSuffixesLoad) ?? []
            let items = (try? await itemsLoad) ?? []
            let nicknames = (try? await nicknamesLoad) ?? []
            let accounts = (try? await client.postgrest.plaidAccounts(itemIds: items.map(\.plaidItemId))) ?? []
            var extras = merchantSuffixes + (entry?.scopeSuffixes ?? [])
            if let transactionCardSuffix { extras.append(transactionCardSuffix) }
            availableAccounts = MerchantScopeAccount.build(
                items: items,
                accounts: accounts,
                nicknames: nicknames,
                extraSuffixes: extras
            )
            loadError = nil
        } catch {
            loadError = OnBudgetError.displayMessage(for: error)
        }
    }

    /// Reset the form from the loaded entry (on open, and after a
    /// mutation, so the form always shows the saved state).
    /// Internal, not private: the unsaved-guard tests establish a
    /// loaded snapshot through it (owner, Dec 8, 2026).
    func resetFormFromEntry() {
        guard let entry else { return }
        displayName = entry.displayName
        matchType = entry.matchType
        matchWords = entry.matchWords
        fixedKind = entry.fixedKind
        expenseFrequency = entry.backingRule?.expenseFrequency
        selectedMethod = entry.p2pMethod.flatMap { P2PMethodChoice(rawValue: $0) }
        scopeSuffixes = entry.scopeSuffixes
        iconDomain = entry.iconDomain
        // The Website field shows the icon's domain when it is a
        // real domain; an upload's Storage slug is not a website,
        // so the field stays empty for it.
        website = (entry.iconDomain?.contains(".") == true) ? (entry.iconDomain ?? "") : ""
        p2pExpanded = false
        loadedDisplay = entry.displayName
        loadedMatch = entry.matchType
        loadedWords = entry.matchWords
        loadedKind = entry.fixedKind
        loadedFrequency = entry.backingRule?.expenseFrequency
        loadedMethod = entry.p2pMethod
        loadedScope = entry.scopeSuffixes
        loadedIconDomain = entry.iconDomain
        formError = nil
    }

    func noteIconStateChanged() { iconStateVersion += 1 }

    // MARK: - Website icon (owner, Dec 1, 2026 — merchant icons)

    /// Normalize a pasted website into a bare domain
    /// ("https://www.example.com/path" → "example.com"). Nil
    /// when the text has no usable host — the save refuses it
    /// with a red toast instead of saving a useless domain.
    private func domainFromWebsite(_ text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty else { return nil }
        if !value.contains("://") { value = "https://" + value }
        guard let url = URL(string: value), let host = url.host, !host.isEmpty else { return nil }
        var bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        // A trailing dot ("example.com.") is a valid FQDN root,
        // but the saved domain must be the bare form — a dotted
        // domain would never match the curated map or a later
        // typed address (audit, Dec 1, 2026).
        if bare.hasSuffix(".") { bare = String(bare.dropLast()) }
        guard bare.contains(".") else { return nil }
        return bare
    }

    /// The icon domain this save carries: the Website field wins
    /// when it names a site; otherwise the picked/uploaded icon
    /// (a Storage slug survives as-is — it is not a website).
    /// Nil when no icon is set — nil clears the rule's icon,
    /// like nil clears the method and the scope.
    private var effectiveIconDomain: String? {
        if let domain = domainFromWebsite(website) { return domain }
        if let icon = iconDomain, !icon.contains(".") { return icon }
        return nil
    }

    /// Whether the site actually has a usable favicon. Tries, in
    /// order: the standard root locations (`/favicon.ico`,
    /// `/apple-touch-icon.png`, `/favicon.png`, `/favicon.svg`),
    /// the homepage's declared icon links and `og:image` /
    /// `msapplication-TileImage` meta (WordPress site icons live
    /// at declared `wp-content/uploads/…-32x32.png` /
    /// `-180x180.png` paths, not the root), then Google's
    /// favicon service (the display path renders from s2, so a
    /// domain s2 can serve must pass the gate — Market Maven,
    /// Dec 8, 2026). Bare and `www.` hosts are both tried: the
    /// saved domain is bare, but some sites only answer on www.
    ///
    /// Owner, Dec 14, 2026 (rabbitaubsshul.org refused): the old
    /// check returned false the moment the homepage fetch failed
    /// — no User-Agent on that request, strict UTF-8 decoding,
    /// bare host only — and never reached the s2 fallback, so a
    /// site with a real icon was refused. Every stage now falls
    /// through to the next; only "nothing anywhere" refuses.
    /// A candidate counts only when it answers 2xx with a real
    /// image body (decodable, at least 16×16, or SVG) — an HTML
    /// error page or a 1×1 pixel is not an icon. The session is
    /// injectable so tests stub the network.
    static func websiteHasFavicon(_ domain: String, session: URLSession = .shared) async -> Bool {
        func fetch(_ url: URL) async -> (data: Data, http: HTTPURLResponse)? {
            var request = URLRequest(url: url, timeoutInterval: 6)
            request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else { return nil }
            return (data, http)
        }
        func isUsableIcon(data: Data, http: HTTPURLResponse) -> Bool {
            guard !data.isEmpty else { return false }
            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if contentType.contains("text/html") { return false }
            if contentType.contains("svg") { return true }
            if let image = UIImage(data: data) {
                return image.size.width >= 16 && image.size.height >= 16
            }
            // SVG bodies served without an SVG content type.
            if let text = String(data: data.prefix(512), encoding: .utf8),
               text.lowercased().contains("<svg") { return true }
            return false
        }
        func iconOK(_ url: URL) async -> Bool {
            guard let (data, http) = await fetch(url) else { return false }
            return isUsableIcon(data: data, http: http)
        }

        let hosts = [domain, "www.\(domain)"]
        // 1. Standard root locations.
        for host in hosts {
            for path in ["/favicon.ico", "/apple-touch-icon.png",
                         "/apple-touch-icon-precomposed.png",
                         "/favicon.png", "/favicon.svg"] {
                if let url = URL(string: "https://\(host)\(path)"), await iconOK(url) {
                    return true
                }
            }
        }
        // 2. Homepage-declared icons (WordPress site icon,
        // apple-touch-icon link, og:image, TileImage).
        for host in hosts {
            guard let pageURL = URL(string: "https://\(host)/"),
                  let (data, _) = await fetch(pageURL) else { continue }
            // Lossy decode: a page with a few non-UTF-8 bytes
            // must not hide its icon links.
            let html = String(decoding: data, as: UTF8.self)
            for target in Self.declaredIconURLs(inHTML: html, pageURL: pageURL) {
                if await iconOK(target) { return true }
            }
        }
        // 3. Google favicon service — always reached, even when
        // the site itself blocks or fails direct fetching.
        return await googleFaviconExists(for: domain, session: session)
    }

    /// Icon URLs a homepage declares: `<link rel="…icon…">`
    /// (either attribute order, quoted or unquoted, href case
    /// preserved — upload paths are case-sensitive) plus
    /// `og:image` and `msapplication-TileImage` meta content.
    /// Relative hrefs resolve against the page URL, so a
    /// redirect to www keeps working.
    nonisolated static func declaredIconURLs(inHTML html: String, pageURL: URL) -> [URL] {
        func attribute(_ name: String, in tag: String) -> String? {
            let lower = tag.lowercased()
            guard let range = lower.range(of: "\(name)=") else { return nil }
            let rest = tag[range.upperBound...]
            if let quote = rest.first, quote == "\"" || quote == "'" {
                let start = rest.index(after: rest.startIndex)
                guard let end = rest[start...].firstIndex(of: quote) else { return nil }
                return String(rest[start..<end])
            }
            let value = rest.prefix { !$0.isWhitespace && $0 != ">" }
            return value.isEmpty ? nil : String(value)
        }
        func resolve(_ href: String) -> URL? {
            let cleaned = href.replacingOccurrences(of: "&amp;", with: "&")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, !cleaned.hasPrefix("data:") else { return nil }
            return URL(string: cleaned, relativeTo: pageURL)?.absoluteURL
        }
        var urls: [URL] = []
        let lower = html.lowercased()
        // Indices into `lower` are not valid in `html` when
        // lowercasing changes character counts — convert by
        // character distance.
        func originalTag(from start: String.Index, to end: String.Index) -> String {
            let startOffset = lower.distance(from: lower.startIndex, to: start)
            let endOffset = lower.distance(from: lower.startIndex, to: end)
            let originalStart = html.index(html.startIndex, offsetBy: startOffset, limitedBy: html.endIndex) ?? html.endIndex
            let originalEnd = html.index(html.startIndex, offsetBy: endOffset, limitedBy: html.endIndex) ?? html.endIndex
            guard originalStart <= originalEnd, originalEnd < html.endIndex else { return "" }
            return String(html[originalStart...originalEnd])
        }
        var from = lower.startIndex
        while let start = lower.range(of: "<link", range: from..<lower.endIndex)?.lowerBound,
              let end = lower[start...].firstIndex(of: ">") {
            let tag = originalTag(from: start, to: end)
            from = lower.index(after: end)
            guard let rel = attribute("rel", in: tag),
                  rel.lowercased().contains("icon"),
                  let href = attribute("href", in: tag),
                  let url = resolve(href) else { continue }
            urls.append(url)
        }
        from = lower.startIndex
        while let start = lower.range(of: "<meta", range: from..<lower.endIndex)?.lowerBound,
              let end = lower[start...].firstIndex(of: ">") {
            let tag = originalTag(from: start, to: end)
            from = lower.index(after: end)
            let marker = (attribute("property", in: tag) ?? attribute("name", in: tag) ?? "").lowercased()
            guard marker == "og:image" || marker == "msapplication-tileimage",
                  let content = attribute("content", in: tag),
                  let url = resolve(content) else { continue }
            urls.append(url)
        }
        return urls
    }

    /// Google favicon-service check: only a 2xx response
    /// carrying a decodable image counts (build 53, audit C1:
    /// s2 answers a 404 WITH a decodable 16×16 globe PNG for
    /// a nonexistent domain, so the status decides — a 404
    /// globe body must not pass). The session is injectable
    /// so tests can stub s2 without the network.
    static func googleFaviconExists(for domain: String, session: URLSession = .shared) async -> Bool {
        guard let url = TransactionIconLookup.faviconURL(forDomain: domain),
              let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let image = UIImage(data: data),
              image.size.width >= 16, image.size.height >= 16 else { return false }
        return true
    }

    /// The success toast, fired a beat after the sheet
    /// dismisses: the toast fired inside save() — at the same
    /// moment the sheet tears down — never reached the owner
    /// (Dec 1, 2026 — no toast after a merchant save), and the
    /// dismiss is the only thing in the path that can swallow
    /// it. A short delay lands the toast on the list, after the
    /// teardown. Error toasts stay immediate — the form stays
    /// open for those, so nothing tears down under them.
    private func showSavedToast(_ message: String) {
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            await MainActor.run { showToast(message, .success) }
        }
    }

    /// Stay-open toasts — errors, and successes where the form
    /// stays open (icon picked/uploaded/removed, spelling
    /// removed) — render in the sheet, never the shell.
    private func showInSheetToast(_ message: String, _ kind: ToastStyle.Kind) {
        toast = Toast(message: message, kind: kind)
    }

    // MARK: - Save

    /// Save the editor. Returns true only when the save committed
    /// — the view dismisses on true and stays open on false (a
    /// failed or no-op save never dismisses the form).
    func save() async -> Bool {
        guard !isSaving else { return false }
        let display = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !display.isEmpty else {
            formError = "Enter the name to show."
            showInSheetToast("Enter the name to show.", .error)
            return false
        }
        let words = matchWords.trimmingCharacters(in: .whitespacesAndNewlines)
        if matchType == "includes" {
            guard !words.isEmpty else {
                formError = "Enter the words to match."
                showInSheetToast("Enter the words to match.", .error)
                return false
            }
            // An Includes pattern must be contained in the
            // merchant's TRUE bank name — a stem that matches
            // nothing is a silent no-op save (the Abi case, Job 1).
            // The check reads trueBankName, never bankName: the
            // row's current merchant string is the DISPLAY name
            // once a rule renamed it, so checking against it could
            // never pass for a renamed row (owner, Dec 2, 2026 —
            // the editor saga root cause: "TRANSFER TO SAVINGS"
            // does not contain "INTERNAL TRANSFER CREDIT:
            // SAVINGS", though the words were correct all along).
            guard MerchantDisplayName.squash(trueBankName).contains(MerchantDisplayName.squash(words)) else {
                formError = "Those words don't appear in the bank name — check the words to match."
                showInSheetToast("Those words don't appear in the bank name — check the words to match.", .error)
                return false
            }
        }
        // A Website that names no site is a red toast, never a
        // saved useless domain (owner, Dec 1, 2026 — merchant
        // icons: a site with no usable favicon falls back to the
        // monogram).
        let websiteText = website.trimmingCharacters(in: .whitespacesAndNewlines)
        if !websiteText.isEmpty, domainFromWebsite(websiteText) == nil {
            formError = "That website doesn't look like a site address."
            showInSheetToast("That website doesn't look like a site address.", .error)
            return false
        }
        let iconValue = effectiveIconDomain
        if iconValue != nil {
            // Saving an icon (Website / pick / upload) ends an
            // earlier removal — suppressed only until the user
            // chooses (owner, Dec 20, 2026).
            TransactionIconLookup.clearIconSuppressed(forMerchant: bankName)
            TransactionIconLookup.clearIconSuppressed(forMerchant: displayName)
            if let entry { TransactionIconLookup.clearIconSuppressed(forMerchant: entry.displayName) }
        }
        let methodValue = selectedMethod?.ruleValue
        /// The scope this save carries, captured up front: the
        /// favicon check below awaits, and the scope buttons
        /// stay live during it, so the follow-up update and the
        /// verify must read the value this save started with,
        /// never the live property (audit, Dec 1, 2026).
        let scopeValue = scopeSaveValue
        let scopeChanged = (scopeSuffixes ?? []).sorted() != (loadedScope ?? []).sorted()
        // A new website domain must actually have a usable
        // favicon, or the save refuses: saving it would leave
        // rows trying an icon that can never render, and the
        // save would half-apply — the name saved, the icon
        // silently not. A domain already on the rule skips the
        // check (it rendered before, or the user is keeping it).
        // A KNOWN domain skips it too (audit, Dec 1, 2026):
        // the built-in map, the server-curated list and the P2P
        // brands were all verified when they were added, and
        // the check cannot tell "no favicon" from "no network"
        // — offline, it refused to save even a picked Amazon
        // icon. Unknown domains still need the live check.
        if let iconValue, iconValue.contains("."), iconValue != loadedIconDomain,
           !TransactionIconLookup.isKnownIconDomain(iconValue) {
            guard await Self.websiteHasFavicon(iconValue) else {
                formError = "That site has no icon we can use — check the address, or clear it to save without an icon."
                showInSheetToast("That site has no icon we can use.", .error)
                return false
            }
        }
        // An expense rule needs its frequency, picked once here
        // (owner, Dec 1, 2026 — expense-label rule): no silent
        // default, so Save refuses until one is picked. Away from
        // Expense nothing is saved — the frequency is nil there.
        let frequencyValue = fixedKind == "expense" ? expenseFrequency?.rawValue : nil
        if fixedKind == "expense", expenseFrequency == nil {
            formError = "Pick how often — an expense rule needs a frequency."
            showInSheetToast("Pick how often — an expense rule needs a frequency.", .error)
            return false
        }
        // Nothing changed (no rule yet): a red toast, never a
        // green success toast, never silence (naming rule point 7
        // + the owner, Nov 30, 2026 red-toast rule). The form
        // stays open. The rule-backed no-change case lives inside
        // the do block below (owner, Dec 3, 2026 — FIX 8b) — it
        // needs an RPC to check whether the rule's rows already
        // carry it, so it cannot short-circuit here.
        if entry?.hasRule != true
            && MerchantDisplayName.key(display) == MerchantDisplayName.key(bankName)
            && matchType == "exact"
            && fixedKind == nil
            && methodValue == nil
            && scopeValue == nil
            && iconValue == nil {
            showInSheetToast("Nothing changed.", .error)
            return false
        }
        formError = nil
        isSaving = true
        defer { isSaving = false }
        // Whether this save can change any row's kind: the rule
        // carries a "Counts as" kind AND (the kind itself changed,
        // the scope widened, the match changed, or the rule is
        // new — any of those re-applies the kind to rows that did
        // not carry it before). Computed HERE, before the save —
        // the fromTransaction path's follow-up load() resets the
        // form from the saved rule, so a later read would always
        // say "unchanged". A rule with no kind can never change a
        // row's kind, so renames, icons, methods and scopes on
        // kind-less rules never trigger.
        let matchChanged = matchType != loadedMatch
            || (matchType == "includes" && MerchantDisplayName.key(words) != MerchantDisplayName.key(loadedWords))
        let kindChanged = fixedKind != nil
            && (fixedKind != loadedKind || scopeChanged || matchChanged || entry?.hasRule != true)
        // The pattern the update (and the FIX 8b repair) writes
        // for an existing rule. For an exact rule it is the rule's
        // own pattern, not the row's spelling (owner, Dec 2, 2026
        // — audit follow-up): the editor can open from a renamed
        // row (CLEANING LADY, rule pattern ELBA MORALES SOLANO)
        // or from an alias counterpart (COMCAST, rule pattern
        // COMCAST XFINITY) — saving with the row's spelling would
        // rewrite the pattern and break future rows with the
        // original spelling. Only a match change away from exact
        // re-points the pattern, and then at the merchant's TRUE
        // bank name — never the display name rows wear (owner,
        // Dec 2, 2026 — the editor saga root cause: the display
        // name as pattern is how the duplicate exact "TRANSFER TO
        // SAVINGS" rule got created). The user never edits the
        // pattern directly for an exact rule.
        let pattern: String
        if matchType == "includes" {
            pattern = words
        } else if loadedMatch == "exact", let existingPattern = entry?.backingRule?.patternText {
            pattern = existingPattern
        } else {
            pattern = trueBankName
        }
        do {
            // Nothing changed — but only when the rule's rows
            // already carry it too (owner, Dec 3, 2026 — FIX 8b):
            // a no-change save used to short-circuit before any
            // RPC ran, so re-saving the CLEANING LADY editor to
            // stamp the Zelle method did nothing and the row kept
            // p2p_method NULL. When the form is unchanged but some
            // covered rows do not carry the rule's merchant, kind
            // or method, Save still runs the re-apply (the update
            // below — the server re-applies the rule to matching
            // rows on every update) and toasts honestly on the
            // outcome: "Updated N transactions." only when rows
            // actually changed, "Nothing changed." (red toast,
            // never green, never silence — the owner, Nov 30, 2026
            // red-toast rule) only when the form AND the rows
            // already match. The form stays open on the no-change
            // path. Kinds may have changed, so the week math is
            // refreshed even though the form itself did not.
            if entry?.hasRule == true
                && MerchantDisplayName.key(display) == MerchantDisplayName.key(loadedDisplay)
                && matchType == loadedMatch
                && (matchType == "includes" ? MerchantDisplayName.key(words) == MerchantDisplayName.key(loadedWords) : true)
                && fixedKind == loadedKind
                && expenseFrequency == loadedFrequency
                && methodValue == loadedMethod
                && !scopeChanged
                && iconValue == loadedIconDomain,
               let rule = entry?.backingRule {
                let before = try await uncoveredRowCount(for: rule)
                guard before > 0 else {
                    showInSheetToast("Nothing changed.", .error)
                    return false
                }
                // The update is a no-op on the rule itself (the
                // form is unchanged) — its purpose is the
                // server-side re-apply it triggers.
                try await client.rpcs.updateMerchantRule(
                    pRuleId: rule.id,
                    pDisplayName: display,
                    pFixedKind: fixedKind,
                    pMatchType: matchType,
                    pPattern: pattern,
                    pP2PMethod: methodValue,
                    pScopeSuffixes: scopeValue,
                    pIconDomain: iconValue,
                    pExpenseFrequency: frequencyValue
                )
                // The re-apply stamps only rows that differ, so
                // the honest count is before minus after — the
                // rows that actually changed. 0 means the server
                // stamped nothing (its sign guards differ from
                // the pre-read), so it is "Nothing changed", not
                // a success.
                let after = try await uncoveredRowCount(for: rule)
                let stamped = before - after
                guard stamped > 0 else {
                    showInSheetToast("Nothing changed.", .error)
                    return false
                }
                showSavedToast(stamped == 1 ? "Updated 1 transaction." : "Updated \(stamped) transactions.")
                onWeekMathChanged?()
                // The repair is done — do NOT fall through to the
                // update branch below (it would re-run the update
                // and overwrite this toast with "Saved.").
                // Rows were stamped retroactively: drop the
                // shared whole-history cache (speed, Dec 15, 2026).
                TransactionHistoryCache.shared.invalidate()
                onSaved()
                return true
            }
            // A rule for this merchant already exists — either
            // loaded at open, or taught by this session's rename
            // (createdRuleId, Dec 2, 2026 — the Elba/Zelle save:
            // the rename changes the row's name, so a later save
            // in the same session must still find the rule).
            // Re-renaming edits the SAME rule (match by
            // pattern and by display name) — never spawns a
            // second one. Saving re-applies the rule to
            // matching rows server-side. The 9-arg overload
            // carries the method, the scope, the icon domain
            // and the expense frequency together (the
            // rule-scope contract, owner, Dec 1, 2026, plus
            // the expense-frequency contract); a nil method
            // clears it — nil only ever means no method was
            // taught, so the clear is a no-op — and a nil
            // scope clears it back to all accounts, a nil
            // frequency back to no frequency (a rule changed
            // away from Expense drops its frequency). The
            // icon domain is the form's current icon
            // (iconValue — a newly picked or pasted icon, or
            // the loaded one) — the overload SETS it, so
            // passing null would wipe a stored domain.
            if let ruleId = entry?.backingRule?.id ?? createdRuleId {
                try await client.rpcs.updateMerchantRule(
                    pRuleId: ruleId,
                    pDisplayName: display,
                    pFixedKind: fixedKind,
                    pMatchType: matchType,
                    pPattern: pattern,
                    pP2PMethod: methodValue,
                    pScopeSuffixes: scopeValue,
                    pIconDomain: iconValue,
                    pExpenseFrequency: frequencyValue
                )
                // The success toast fires only when the re-read
                // rule carries everything this save wrote — the
                // whole save, all seven fields (name, method,
                // scope, icon, kind, match, pattern, frequency),
                // actually persisted (owner, Dec 1, 2026 — the
                // missing save toast is why the icon bug went
                // unnoticed).
                // The failure toast names the part that actually
                // mismatched (owner, Dec 2, 2026 — the Elba save
                // blamed the icon when the method was the part
                // that didn't stick).
                if let mismatch = await verifySaved(ruleId: ruleId, display: display, method: methodValue, scope: scopeValue, icon: iconValue, kind: fixedKind, matchType: matchType, pattern: pattern, frequency: frequencyValue) {
                    showInSheetToast(mismatch.toast, .error)
                    return false
                }
                showSavedToast("Saved.")
            } else if fromTransaction {
                // No rule yet, opened from a transaction: teach
                // the rule from the row and rename every matching
                // row. The RPC returns the renamed count — the
                // count of rows whose merchant/kind actually
                // changed — and the taught rule's id. 0 means the
                // rename matched nothing ONLY when the display
                // name differs from the bank name; when the name
                // is unchanged (an icon-only change — owner,
                // Dec 1, 2026: "You should be able to change
                // icon only.."), 0 is expected — the row already
                // wears the name — and the save proceeds to the
                // follow-up update below. (The rule itself was
                // already created by the RPC's upsert, so the
                // failure was purely the app's reading of the
                // count.)
                guard let transactionId else {
                    showInSheetToast("Couldn't rename without the transaction. Try again.", .error)
                    return false
                }
                let renameResult = try await client.rpcs.renameTransactionAndApplyRule(
                    pTransactionId: transactionId,
                    pDisplayName: display,
                    pFixedKind: fixedKind,
                    pMatchType: matchType,
                    pPattern: matchType == "includes" ? words : nil
                )
                let renamed = renameResult.renamedCount
                // Remember the taught rule for this session: a
                // later save updates it instead of renaming again
                // (Dec 2, 2026 — the Elba save: the rename changed
                // the row's name, so a re-find by name missed the
                // rule and a second save spawned a backwards one).
                createdRuleId = renameResult.ruleId
                guard renamed > 0 || MerchantDisplayName.key(display) == MerchantDisplayName.key(bankName) else {
                    showInSheetToast("Nothing matched — check the words to match.", .error)
                    return false
                }
                // A chosen payment method, scope, icon or expense
                // frequency rides a follow-up update on the rule
                // the rename just taught (the rename RPC carries
                // none of them). The update uses the rule id the
                // rename returned — never a load() re-find: the
                // rename changed the row's name, so re-finding by
                // name can miss the rule and silently skip the
                // method (Dec 2, 2026 — the Elba/Zelle save).
                // A failed follow-up keeps the form open on the
                // saved rule, so the method / scope / icon /
                // frequency can be retried — the name itself
                // already saved.
                if methodValue != nil || scopeValue != nil || iconValue != nil || frequencyValue != nil {
                    do {
                        try await client.rpcs.updateMerchantRule(
                            pRuleId: renameResult.ruleId,
                            pDisplayName: display,
                            pFixedKind: fixedKind,
                            pMatchType: matchType,
                            pPattern: matchType == "includes" ? words : trueBankName,
                            pP2PMethod: methodValue,
                            pScopeSuffixes: scopeValue,
                            pIconDomain: iconValue,
                            pExpenseFrequency: frequencyValue
                        )
                    } catch {
                        showInSheetToast("Name saved, but the payment method, scope, icon or frequency didn't stick. Try again.", .error)
                        return false
                    }
                }
                if let mismatch = await verifySaved(ruleId: renameResult.ruleId, display: display, method: methodValue, scope: scopeValue, icon: iconValue, kind: fixedKind, matchType: matchType, pattern: matchType == "includes" ? words : trueBankName, frequency: frequencyValue) {
                    showInSheetToast(mismatch.toast, .error)
                    return false
                }
                showSavedToast(
                    renamed == 0 ? "Saved." : (renamed == 1 ? "Renamed 1 transaction." : "Renamed \(renamed) transactions.")
                )
            } else {
                // No rule yet, opened from the Merchants page:
                // create the rule (it re-applies to matching rows
                // server-side). The no-change check above is the
                // silent-no-op guard here — create returns an id,
                // not a count.
                let createdId = try await client.rpcs.createMerchantRule(
                    pHouseholdId: householdId,
                    pPattern: matchType == "includes" ? words : trueBankName,
                    pMatchType: matchType,
                    pDisplayName: display,
                    pFixedKind: fixedKind,
                    pP2PMethod: methodValue,
                    pScopeSuffixes: scopeValue,
                    pIconDomain: iconValue,
                    pExpenseFrequency: frequencyValue
                )
                if let mismatch = await verifySaved(ruleId: createdId, display: display, method: methodValue, scope: scopeValue, icon: iconValue, kind: fixedKind, matchType: matchType, pattern: matchType == "includes" ? words : trueBankName, frequency: frequencyValue) {
                    showInSheetToast(mismatch.toast, .error)
                    return false
                }
                showSavedToast("Saved.")
            }
            if kindChanged { onWeekMathChanged?() }
            // A rule save can rename/reclassify rows
            // retroactively: drop the shared whole-history
            // cache (speed, Dec 15, 2026).
            TransactionHistoryCache.shared.invalidate()
            onSaved()
            return true
        } catch {
            showInSheetToast(OnBudgetError.displayMessage(for: error), .error)
            return false
        }
    }

    /// The rule's covered rows that don't yet carry it (owner,
    /// Dec 3, 2026 — FIX 8b): rows wearing the display name or
    /// the true bank name whose merchant, kind, or P2P method
    /// differs from the rule. Mirrors the server re-apply's match
    /// + write guards (scope, kind sign guards) so the count is
    /// the number the re-apply will stamp for the rows the app
    /// can see. Dec 3, 2026 — M-N4: for an includes or prefix
    /// rule the fetch also covers rows wearing variant spellings
    /// (e.g. AMZN ONLINE under an AMAZON rule), which the
    /// server's squash-contains re-apply stamps but the old
    /// exact-name fetch never counted — so the repair falsely
    /// reported "Nothing changed." The pattern itself is never a
    /// fetch key for an exact rule: for an includes rule it is a
    /// stem (e.g. "AMAZON"), never a row's merchant.
    private func uncoveredRowCount(for rule: MerchantRule) async throws -> Int {
        struct CoveredRow: Decodable {
            let id: UUID
            let merchant: String
            let kind: String?
            let p2pMethod: String?
            let amountCents: Int
            let cardSuffix: String?
            enum CodingKeys: String, CodingKey {
                case id
                case merchant
                case kind
                case p2pMethod = "p2p_method"
                case amountCents = "amount_cents"
                case cardSuffix = "card_suffix"
            }
        }
        var names = [rule.displayName]
        if trueBankName != rule.displayName { names.append(trueBankName) }
        var rows: [CoveredRow] = try await client.postgrest.fetchAllPages(PostgrestQuery(
            table: "transactions",
            columns: "id,merchant,kind,p2p_method,amount_cents,card_suffix",
            filters: [.householdId(householdId), .or(names.map { .equal("merchant", $0) })]
        ))
        // M-N4: variant spellings under an includes / prefix rule.
        // Dec 5, 2026 — audit S3: the covered spellings are
        // computed client-side from the loaded merchant list with
        // the same squash check the server's re-apply uses, then
        // rows are fetched for those names. The old ilike
        // pre-filter used the RAW stem, so a merchant whose squash
        // contains the stem but whose raw string doesn't (e.g.
        // "TOIREM.ORG CHARITY" under a TOIREMORG stem) was never
        // fetched and never counted — the no-change repair falsely
        // reported "Nothing changed." The precise squash match is
        // still checked below, so a contains-but-not-prefix row is
        // never counted for a prefix rule.
        let stemSquash = MerchantDisplayName.squash(rule.patternText)
        if (rule.matchType == "includes" || rule.matchType == "prefix"), !stemSquash.isEmpty {
            let coveredNames = allMerchants.filter { name in
                let squash = MerchantDisplayName.squash(name)
                if rule.matchType == "includes" { return squash.contains(stemSquash) }
                return squash.hasPrefix(stemSquash)
            }
            if !coveredNames.isEmpty {
                let variants: [CoveredRow] = (try? await client.postgrest.fetchAllPages(PostgrestQuery(
                    table: "transactions",
                    columns: "id,merchant,kind,p2p_method,amount_cents,card_suffix",
                    filters: [.householdId(householdId), .or(coveredNames.map { .equal("merchant", $0) })]
                ))) ?? []
                var seen = Set(rows.map(\.id))
                for row in variants where seen.insert(row.id).inserted {
                    rows.append(row)
                }
            }
        }
        return rows.filter { row in
            // Outside the rule's scope: not covered, so never
            // uncovered. A NULL suffix is outside a scoped rule
            // (the server's btrim(NULL) never equals a scope
            // entry).
            if let scope = rule.scopeSuffixes, !scope.isEmpty {
                guard let suffix = row.cardSuffix?.trimmingCharacters(in: .whitespaces),
                      scope.contains(suffix) else { return false }
            }
            // A variant-spelling row only counts when the rule's
            // match actually covers it (M-N4): includes = the
            // merchant's squash contains the stem; prefix = it
            // starts with the stem. Rows wearing the display name
            // or the true bank name are covered by definition.
            if row.merchant != rule.displayName && row.merchant != trueBankName {
                guard !stemSquash.isEmpty else { return false }
                let merchantSquash = MerchantDisplayName.squash(row.merchant)
                if rule.matchType == "includes" {
                    guard merchantSquash.contains(stemSquash) else { return false }
                } else if rule.matchType == "prefix" {
                    guard merchantSquash.hasPrefix(stemSquash) else { return false }
                } else {
                    return false
                }
            }
            // The merchant the row wears, not the display name
            // the rule stamps.
            if row.merchant != rule.displayName { return true }
            // The kind, with the server's sign guards: a
            // money-out kind stamps only a positive row, a
            // money-in kind only a negative one — a row whose
            // sign forbids the stamp keeps its kind, so it is
            // not uncovered on kind. Transfer and any other
            // kind have no sign guard.
            if let kind = rule.fixedKind, row.kind != kind {
                let moneyOut: Set<String> = ["charge", "charity", "fund_charge", "expense"]
                let moneyIn: Set<String> = ["refund", "payment", "cashback", "income"]
                let stamps: Bool
                if moneyOut.contains(kind) { stamps = row.amountCents > 0 }
                else if moneyIn.contains(kind) { stamps = row.amountCents < 0 }
                else { stamps = true }
                if stamps { return true }
            }
            // The P2P method. 'not_p2p' is no method to stamp —
            // the row never stores it — so it never makes a row
            // uncovered.
            if let method = rule.p2pMethod, method != "not_p2p", row.p2pMethod != method {
                return true
            }
            return false
        }.count
    }

    /// The part of a save the re-read found missing, for the
    /// failure toast (owner, Dec 2, 2026 — the Elba save blamed
    /// the icon when the payment method was the part that didn't
    /// stick; the toast names the actual mismatch). Dec 3, 2026
    /// — M-P9: all seven fields are checked, not just four — a
    /// fixed kind, match, pattern or expense frequency that did
    /// not stick is named too.
    private enum SaveMismatch {
        case name, method, scope, icon, kind, match, pattern, frequency
        var toast: String {
            switch self {
            case .name: return "Saved, but the name didn't stick. Try again."
            case .method: return "Saved, but the payment method didn't stick. Try again."
            case .scope: return "Saved, but the accounts didn't stick. Try again."
            case .icon: return "Saved, but the icon didn't stick. Try again."
            case .kind: return "Saved, but the counts-as kind didn't stick. Try again."
            case .match: return "Saved, but the match didn't stick. Try again."
            case .pattern: return "Saved, but the words to match didn't stick. Try again."
            case .frequency: return "Saved, but the expense frequency didn't stick. Try again."
            }
        }
    }

    /// Re-read the rule this save wrote and confirm the name,
    /// method, scope, icon, kind, match, pattern and expense
    /// frequency all landed (owner, Dec 1, 2026 — the save toast
    /// must only fire when the WHOLE save actually persisted; the
    /// icon silently not saving is the live bug). Returns nil
    /// when the re-read matches — or when the re-read itself
    /// fails: a failed re-read must not report a failure the RPCs
    /// say succeeded, it only means the check couldn't run.
    /// Otherwise returns the first part that mismatched, so the
    /// toast names it. Nil ruleId matches by display name +
    /// scope instead of by id.
    private func verifySaved(ruleId: UUID?, display: String, method: String?, scope: [String]?, icon: String?, kind: String? = nil, matchType: String? = nil, pattern: String? = nil, frequency: String? = nil) async -> SaveMismatch? {
        guard let rules = try? await client.postgrest.merchantRules(householdId: householdId) else { return nil }
        let rule: MerchantRule?
        if let ruleId {
            rule = rules.first { $0.id == ruleId }
        } else {
            rule = rules.first {
                MerchantDisplayName.key($0.displayName) == MerchantDisplayName.key(display)
                && ($0.scopeSuffixes ?? []).sorted() == (scope ?? []).sorted()
            }
        }
        guard let rule else { return .name }
        if MerchantDisplayName.key(rule.displayName) != MerchantDisplayName.key(display) { return .name }
        if rule.p2pMethod != method { return .method }
        if Self.scopeMismatch(saved: rule.scopeSuffixes, sent: scope) { return .scope }
        if rule.iconDomain != icon { return .icon }
        if let kind, rule.fixedKind != kind { return .kind }
        // No kind was saved — the rule must carry none. A stale
        // kind left behind is a mismatch.
        if kind == nil, rule.fixedKind != nil { return .kind }
        if let matchType, rule.matchType != matchType { return .match }
        if let pattern, MerchantDisplayName.key(rule.patternText) != MerchantDisplayName.key(pattern) { return .pattern }
        if let frequency, rule.expenseFrequency?.rawValue != frequency { return .frequency }
        // No frequency was saved (the rule is not an expense rule,
        // or was changed away from Expense) — the rule must carry
        // none. A stale frequency left behind is a mismatch.
        if frequency == nil, rule.expenseFrequency != nil { return .frequency }
        return nil
    }

    /// The editor is only ever opened from a transaction with an
    /// id; a missing id is a programming error, so the rename
    /// path refuses instead of calling the RPC with a made-up id
    /// (see the guard in save()).
    // MARK: - Remove rule / spelling

    func removeRule() async -> Bool {
        guard let rule = entry?.backingRule else { return false }
        do {
            try await client.rpcs.deleteMerchantRule(pRuleId: rule.id)
            // A rule change can reclassify/rename rows
            // retroactively: drop the shared whole-history
            // cache (speed, Dec 15, 2026).
            TransactionHistoryCache.shared.invalidate()
            showToast("Rule removed.", .success)
            onRemoved()
            return true
        } catch {
            showInSheetToast(OnBudgetError.displayMessage(for: error), .error)
            return false
        }
    }

    /// Remove one included spelling: delete its rule (a merged or
    /// stale rule pattern) or its alias row. Future rows with
    /// that spelling stop following this merchant; already-renamed
    /// rows keep their current name. The editor reloads in place
    /// — the spelling leaves the list, the entry stays.
    func removeSpelling(_ spelling: MerchantSpelling) async {
        do {
            switch spelling.source {
            case .rule(let rule):
                try await client.rpcs.deleteMerchantRule(pRuleId: rule.id)
            case .alias(let nameA, let nameB):
                try await client.rpcs.deleteMerchantAlias(
                    pHouseholdId: householdId,
                    pNameA: nameA,
                    pNameB: nameB
                )
            }
            showInSheetToast("\(TransactionFormatting.displayMerchant(spelling.text)) is its own merchant again.", .success)
            await load()
        } catch {
            showInSheetToast(OnBudgetError.displayMessage(for: error), .error)
        }
    }

    // MARK: - Icon (per-device pick + rule icon, owner Dec 1, 2026)

    /// Choose one of the icons the app already knows (owner, Dec
    /// 1, 2026 — the editor's Choose): a built-in brand or bank
    /// icon, recorded as this merchant's picked icon so it shows
    /// at once, AND staged on the rule — the Website field fills
    /// with its domain — so Save carries it onto the rule and it
    /// survives a rename (the old pick-only path keyed by the
    /// bank name, so INTEREST DEPOSIT → MONTHLY INTEREST lost
    /// the icon the moment the row wore the new name). A pick
    /// with no Save stays per-device-only, like before.
    /// (A payment-method brand tile still wins while a method is
    /// set; the pick shows once the method is cleared.)
    func chooseIcon(domain: String) {
        TransactionIconLookup.recordPickedIconDomain(domain, forMerchant: bankName)
        // Choosing ends an earlier removal under either name
        // rows wear (bank name above, display name here).
        TransactionIconLookup.clearIconSuppressed(forMerchant: displayName)
        if let entry { TransactionIconLookup.clearIconSuppressed(forMerchant: entry.displayName) }
        iconDomain = domain
        website = domain
        showInSheetToast("Icon updated.", .success)
        refreshIconLists()
    }

    private struct IconUploadTarget {
        let merchant: String
        let domain: String
        let isSlug: Bool
    }

    private var iconUploadTarget: IconUploadTarget?

    func beginIconUpload() {
        let merchant = bankName
        if let domain = TransactionIconLookup.merchantDomain(for: merchant, cardSuffix: iconCardSuffix) {
            iconUploadTarget = IconUploadTarget(merchant: merchant, domain: domain, isSlug: false)
            iconPickerItem = nil
            showingIconPicker = true
            return
        }
        guard let slug = TransactionIconLookup.iconSlug(for: merchant) else {
            showInSheetToast("Couldn't make an icon key for this merchant.", .error)
            return
        }
        let key = TransactionIconLookup.customIconKey(for: merchant)
        if TransactionIconLookup.customIconDomains().contains(where: { $0.value == slug && $0.key != key }) {
            showInSheetToast("That icon key is already used by another merchant.", .error)
            return
        }
        iconUploadTarget = IconUploadTarget(merchant: merchant, domain: slug, isSlug: true)
        iconPickerItem = nil
        showingIconPicker = true
    }

    func handlePickedIcon(_ item: PhotosPickerItem) async {
        guard let target = iconUploadTarget else { return }
        iconPickerItem = nil
        guard let data = try? await item.loadTransferable(type: Data.self),
              let png = iconPNGData(from: data) else {
            showInSheetToast("Couldn't read that image. Try another.", .error)
            return
        }
        isUploadingIcon = true
        defer { isUploadingIcon = false }
        let ok = await FaviconImageLoader.uploadIcon(data: png, domain: target.domain)
        guard ok else {
            showInSheetToast("Couldn't upload the icon. Try again.", .error)
            return
        }
        if target.isSlug {
            TransactionIconLookup.recordCustomIconDomain(target.domain, forMerchant: target.merchant)
        }
        TransactionIconLookup.clearRemovedIconDomain(target.domain)
        TransactionIconLookup.clearIconSuppressed(forMerchant: target.merchant)
        TransactionIconLookup.clearIconSuppressed(forMerchant: displayName)
        if let entry { TransactionIconLookup.clearIconSuppressed(forMerchant: entry.displayName) }
        if let url = TransactionIconLookup.iconURL(for: target.merchant, cardSuffix: iconCardSuffix) {
            FaviconImageLoader.shared.evict(url: url)
        }
        if let googleURL = TransactionIconLookup.faviconURL(forDomain: target.domain) {
            FaviconImageLoader.shared.evict(url: googleURL)
        }
        // Stage the upload on the rule too: the slug is not a
        // website, so the Website field clears (a slug shown
        // there would read as a site address) and Save carries
        // the slug onto the rule, where it survives a rename.
        iconDomain = target.domain
        website = ""
        showInSheetToast(target.isSlug ? "Icon uploaded." : "Icon updated.", .success)
        refreshIconLists()
    }

    func removeIcon() async {
        // One tap removes the icon whatever its source — pick,
        // rule, upload, or AUTO (curated / server / lookup /
        // Plaid) — and the merchant shows the monogram from
        // then on, permanently, until the user chooses or
        // uploads an icon again (owner, Dec 20, 2026).
        //
        // Diagnosis of the old failure on auto icons: removal
        // deleted the shared Storage file for the curated
        // domain and gated success on that delete — no token
        // or storage rules refusing a shared seed file meant
        // "Couldn't remove the icon" and the icon stayed. A
        // picked/rule icon also fell back to the auto icon, so
        // one tap never reached the monogram. And the removal
        // was recorded against the DOMAIN, poisoning every
        // merchant sharing it. Now: no bucket delete gates an
        // auto icon (the shared seed is not this merchant's to
        // delete), and suppression is per merchant, under both
        // names rows wear (bank name and display name).
        let domain = TransactionIconLookup.merchantDomain(for: bankName, cardSuffix: iconCardSuffix)
        let iconURL = TransactionIconLookup.iconURL(for: bankName, cardSuffix: iconCardSuffix)
        // An uploaded slug's bucket file is this merchant's own
        // — delete it best-effort. Failure never blocks the
        // removal: suppression hides the icon regardless, and
        // a later upload overwrites the file.
        if let domain, !domain.contains(".") {
            isUploadingIcon = true
            _ = await FaviconImageLoader.deleteIcon(domain: domain)
            isUploadingIcon = false
        }
        TransactionIconLookup.clearPickedIconDomain(forMerchant: bankName)
        TransactionIconLookup.recordIconSuppressed(forMerchant: bankName)
        TransactionIconLookup.recordIconSuppressed(forMerchant: displayName)
        if let entry {
            TransactionIconLookup.recordIconSuppressed(forMerchant: entry.displayName)
            TransactionIconLookup.recordIconSuppressed(forMerchant: entry.bankName)
        }
        if let domain {
            TransactionIconLookup.clearConfirmedIconDomain(domain)
            if let googleURL = TransactionIconLookup.faviconURL(forDomain: domain) {
                FaviconImageLoader.shared.evict(url: googleURL)
            }
        }
        if let iconURL { FaviconImageLoader.shared.evict(url: iconURL) }
        // The rule's icon clears with it, so Save carries the
        // removal onto the rule; closing without Save still
        // leaves the suppression in place.
        iconDomain = nil
        website = ""
        showInSheetToast("Icon removed.", .success)
        refreshIconLists()
    }

    private func refreshIconLists() {
        noteIconStateChanged()
    }

    private func iconPNGData(from imageData: Data) -> Data? {
        guard let image = UIImage(data: imageData) else { return nil }
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let maxSide: CGFloat = 512
        guard max(size.width, size.height) > maxSide else { return image.pngData() }
        let scale = maxSide / max(size.width, size.height)
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: newSize)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: newSize)) }
        return resized.pngData()
    }
}

// MARK: - Editor sheet sizing
//
// iPhone: LARGE from the first frame — loading and loaded alike
// (owner, Dec 2, 2026 — the editor opened at the medium detent
// with the skeleton, and the form (through Save) did not fit:
// the bottom was cut off). The medium opening was the Dec 1
// blank-editor guard against a full-height blank slab, and the
// build-138 fix before it changed the detent SET (medium ->
// large) once content landed — but the owner still sees the
// editor open short on build 142, so the transition itself is
// the unreliable part: it is gone now, the sheet simply opens
// large. The slab is never blank — the skeleton fills the large
// sheet (4d) — and a load error still shows its Try Again box in
// the large sheet. Dec 17, 2026 popup audit: the old split
// (fitted on regular, large on compact) was dead code — a
// presented sheet is compact even on iPad, so the fitted
// branch never ran and the editor always opened at the large
// detent, on every device. That large detent is now stated
// plainly; fitted would also mis-measure this ScrollView-
// containing root (the builds 171–172 strip class).

// MARK: - The editor sheet

struct MerchantEditorView: View {
    @ObservedObject var viewModel: MerchantEditorViewModel
    /// Walkthrough (Dec 17, 2026): when the tour opens this
    /// editor from a transaction's Actions, the overlay lives
    /// here, inside the editor sheet. Nil everywhere else.
    var appState: AppViewModel? = nil
    @Environment(\.dismiss) private var dismiss
    /// The unsaved-changes confirm (owner, Dec 8, 2026 — the
    /// KAHANS rename): shown when the form is dirty and the
    /// user taps X or swipes down.
    @State private var showUnsavedConfirm = false

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Merchant") { requestDismiss() }
            if viewModel.isLoading {
                ScrollView {
                    editorSkeleton
                        .padding()
                }
                .disabled(true)
            } else if let loadError = viewModel.loadError {
                VStack(spacing: 16) {
                    SoftErrorBox(loadError)
                    Button("Try Again") {
                        Task { await viewModel.load() }
                    }
                    .buttonStyle(TertiaryButtonStyle())
                }
                .padding()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        // Walkthrough spotlight: the name /
                        // Show As fields at the top.
                        VStack(alignment: .leading, spacing: 16) {
                            headerSection
                            showAsSection
                        }
                        .tourAnchor(.merchantEditorFields, tour: appState?.tour)
                        .tourFrame(.merchantEditorFields, tour: appState?.tour)
                        matchesSection
                        countsAsSection
                        expenseFrequencySection
                        iconSection
                        paymentMethodSection
                        includedSpellingsSection
                        scopeSection
                        if let formError = viewModel.formError {
                            SoftErrorBox(formError)
                        }
                        Text(viewModel.effectLine)
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .lineLimit(1)
                    }
                    .padding()
                }
                .scrollDismissesKeyboard(.interactively)
                // Save bar IN the layout, under the scroll area
                // (owner, Dec 20, 2026 — Save overlapped the
                // Choose / Upload buttons). It used to ride a
                // bottom safeAreaInset over the ScrollView: the
                // scroll area ran underneath it, so scrolled
                // content — the icon row's Choose / Upload at
                // the bottom of the scroll — sat under Save.
                // As a VStack row the bar reserves its own
                // height (Save, plus Remove Rule when a rule
                // exists) and the scroll area ends above it;
                // nothing can slide under it, keyboard or not.
                saveBar
            }
        }
        .background(DesignTokens.background)
        // iPad width (owner, Dec 1, 2026 — "Way too thin for an
        // iPad?"): a skinny centred column with "From the bank:"
        // wrapping awkwardly. Up to 560pt, filling narrower
        // proposals (Dec 17, 2026 popup audit — the old
        // regular-class pin never fired inside the sheet).
        // Opens large from the first frame on every device
        // (see the sizing note above).
        .popupSheetWidth(560)
        .presentationDetents([.large])
        // Walkthrough overlay inside the editor (Dec 17, 2026),
        // only for the merchant-editor step.
        .tourFrameCollector(tour: appState?.tour)
        .overlayPreferenceValue(TourAnchorKey.self) { anchors in
            if let appState, appState.tour.isActive,
               appState.tour.currentStep == .merchantEditor {
                TourOverlayView(tour: appState.tour, appState: appState, anchors: anchors)
            }
        }
        .toastOverlay($viewModel.toast)
        // Unsaved-changes guard (owner, Dec 8, 2026 — the
        // KAHANS rename): a dirty form cannot be swiped away —
        // the swipe routes through the same confirm as the X,
        // so neither path can silently discard an edit. A clean
        // form swipes away at once.
        .interactiveDismissDisabled(viewModel.isDirty)
        // The three-way confirm: Save runs save() and dismisses
        // only on success (a failed save stays open, with the
        // in-sheet error, exactly like the Save button);
        // Discard closes and drops the edits; Keep Editing stays
        // in the form. A native action sheet, not appConfirmDialog
        // — that dialog only carries two buttons, and this guard
        // needs three. Save reads brand blue, Discard reads
        // destructive red, and Keep Editing is the separated
        // system Cancel — the options are told apart by colour
        // as well as by words (owner, Dec 7, 2026 popup rule).
        .confirmationDialog(
            "Unsaved Changes",
            isPresented: $showUnsavedConfirm,
            titleVisibility: .visible
        ) {
            Button("Save") {
                Task {
                    if await viewModel.save() { dismiss() }
                }
            }
            Button("Discard", role: .destructive) {
                dismiss()
            }
            Button("Keep Editing", role: .cancel) { }
        } message: {
            Text("You have changes that haven't been saved yet.")
        }
        // The rule data may already be loaded — the Actions
        // sheet prefetches it when it opens (owner, Dec 1,
        // 2026 — the merchant editor opened blank on first
        // tap while the first fetch was still running), so a
        // second fetch here would flash the skeleton over
        // content that is already there. Only fetch when no
        // load has started yet (first open, or a failed
        // prefetch retries here) — `loadStarted` also covers
        // a prefetch still in flight, which `entry == nil`
        // alone cannot tell apart from "never started"
        // (blank-editor fix, Dec 1, 2026 — same guard as
        // audit/merchants 38109ab).
        .task { if viewModel.entry == nil && !viewModel.loadStarted { await viewModel.load() } }
        .photosPicker(
            isPresented: $viewModel.showingIconPicker,
            selection: $viewModel.iconPickerItem,
            matching: .images
        )
        .onChange(of: viewModel.iconPickerItem) { _, item in
            guard let item else { return }
            Task { await viewModel.handlePickedIcon(item) }
        }
        .sheet(isPresented: $viewModel.showingIconChooser) {
            IconPickerSheet(
                currentDomain: TransactionIconLookup.pickedIconDomain(for: viewModel.bankName)
                    ?? TransactionIconLookup.merchantDomain(for: viewModel.bankName)
            ) { domain in
                viewModel.chooseIcon(domain: domain)
            }
        }
        .appConfirmDialog(
            isPresented: $viewModel.showRemoveConfirm,
            title: "Remove This Rule?",
            message: "“\(TransactionFormatting.displayMerchant(viewModel.displayName))” goes back to showing its bank name, and future payments stop following these settings. Past payments keep the name they already have.",
            primaryTitle: "Remove Rule",
            tone: .destructive
        ) {
            Task {
                if await viewModel.removeRule() { dismiss() }
            }
        }
    }

    /// Close, guarded when the form is dirty (owner, Dec 8,
    /// 2026 — the KAHANS rename: X / swipe-down discarded a
    /// typed rename silently). A clean form closes at once; a
    /// dirty form asks first — Save, Discard, or Keep Editing.
    /// The Nov 24 "back button IS the cancel" rule is about not
    /// needing a Cancel button — the X still dismisses, it just
    /// asks first when there is something to lose.
    private func requestDismiss() {
        if viewModel.isDirty {
            showUnsavedConfirm = true
        } else {
            dismiss()
        }
    }

    /// Save pinned at the bottom, under the scrolling content —
    /// never scrolled away, never floating in dead space. Delete
    /// (Remove Rule) sits under it.
    ///
    /// Local to this save bar (owner, Dec 1, 2026). Save uses the
    /// local SaveButtonStyle below — same blue primary treatment
    /// as PrimaryButtonStyle, but 17pt semibold with 16pt vertical
    /// padding (~52pt tall). Remove Rule uses the local
    /// RemoveRuleButtonStyle below — the same destructive
    /// treatment (soft-red bg, standard destructive red text) at
    /// the SAME 17pt / 16pt size (~52pt tall), so both buttons are
    /// the same size and only the color differs (owner, Dec 1,
    /// 2026, build 138 feedback: "the remove/delete button looks
    /// too thin" — the ~37pt small treatment overshot). The
    /// shared styles are untouched — they serve the whole app.
    private var saveBar: some View {
        VStack(spacing: 8) {
            Button("Save") {
                Task {
                    if await viewModel.save() { dismiss() }
                }
            }
            .buttonStyle(SaveButtonStyle())
            .disabled(viewModel.isSaving)
            if viewModel.entryHasRule {
                // Owner, Dec 1, 2026 — bare red text did not look
                // tappable. Remove Rule gets the same proper
                // destructive button treatment as Remove Icon
                // (soft-red bg, standard destructive red text),
                // full-width like Save above it and the SAME height
                // (~52pt) — only the color differs, never a solid
                // red button. (Build 138 feedback: the small
                // treatment looked too thin next to Save.)
                Button {
                    viewModel.showRemoveConfirm = true
                } label: {
                    Text("Remove Rule")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(RemoveRuleButtonStyle())
            }
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(DesignTokens.background)
    }

    /// Save button for the editor save bar only — mirrors
    /// PrimaryButtonStyle (blue primary, white text, radius 10)
    /// at 17pt semibold with 16pt vertical padding, ~52pt tall.
    private struct SaveButtonStyle: ButtonStyle {
        func makeBody(configuration: ButtonStyle.Configuration) -> some View {
            configuration.label
                .font(.system(size: 17, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(.white)
                .padding(.vertical, 16)
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity)
                .background(DesignTokens.primaryFill)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .opacity(configuration.isPressed ? 0.85 : 1)
        }
    }

    /// Remove Rule button for the editor save bar only — mirrors
    /// SaveButtonStyle (17pt semibold, 16pt vertical padding,
    /// ~52pt tall, radius 10) with the destructive treatment:
    /// soft-red background, standard destructive red text.
    private struct RemoveRuleButtonStyle: ButtonStyle {
        func makeBody(configuration: ButtonStyle.Configuration) -> some View {
            configuration.label
                .font(.system(size: 17, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(DesignTokens.errorText)
                .padding(.vertical, 16)
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity)
                .background(DesignTokens.errorBackground)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .opacity(configuration.isPressed ? 0.85 : 1)
        }
    }

    // MARK: - Sections

    /// Big icon + name + "From the bank: …" (naming rule point
    /// 3: the bank name never disappears). Owner, Dec 1, 2026
    /// (one-line rule): the label sits on its OWN line and the
    /// bank name on its OWN full-width line below it — never the
    /// label floating mid-way against a wrapped value, and the
    /// name never wraps (ellipsis only if extremely long). The
    /// display name is one line too.
    private var headerSection: some View {
        HStack(alignment: .top, spacing: 12) {
            TransactionIconView(
                merchant: viewModel.bankName,
                p2pMethod: viewModel.entry?.p2pMethod,
                cardSuffix: viewModel.iconCardSuffix,
                size: 64
            )
            .id(viewModel.iconStateVersion)
            VStack(alignment: .leading, spacing: 4) {
                Text(TransactionFormatting.displayMerchant(viewModel.displayName.isEmpty ? viewModel.bankName : viewModel.displayName))
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
                    .textSelection(.enabled)
                    .lineLimit(1)
                // The bank name alone is selectable (owner, Dec 1,
                // 2026): long-press to copy it, then paste it into
                // "Show as" or "Words to match". The label stays
                // plain text so a copy holds only the name.
                Text("From the bank:")
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
                    .lineLimit(1)
                Text(TransactionFormatting.displayMerchant(viewModel.fromBankLine))
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
                    .textSelection(.enabled)
                    .lineLimit(1)
            }
        }
    }

    /// "Show as", with the ⓘ that reveals the naming-rule
    /// paragraph on tap — the paragraph never shows inline any
    /// more (owner, Dec 1, 2026).
    private var showAsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            InfoFirstLabel(glyphSize: 14,
                           action: { viewModel.showNamingRule.toggle() },
                           accessibilityLabel: "About the naming rule") {
                sectionLabel("Show as")
            }
            TextField("Name to show", text: $viewModel.displayName)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
            if viewModel.showNamingRule {
                VStack(alignment: .leading, spacing: 4) {
                    Text("One rule for this bank name — never two.")
                    Text("The name shows on every old and new row.")
                    Text("Renaming never changes the kind, method, or icon.")
                }
                .font(.system(size: 14))
                .foregroundStyle(DesignTokens.muted)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DesignTokens.inset)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    /// The Matches section, right after the name: Exact vs
    /// Includes as two compact radio rows in ONE small card, one
    /// short example line each; the words field sits under the
    /// Includes row when it is selected. The "Applies to" scope
    /// picker used to live in this card, under a divider — it
    /// moved to its own section at the bottom of the sheet
    /// (owner, Dec 1, 2026: it usually won't be used).
    private var matchesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Matches")
            Text("Which payments follow these settings?")
                .font(.system(size: 14))
                .foregroundStyle(DesignTokens.muted)
            VStack(spacing: 0) {
                matchRadioRow(
                    isSelected: viewModel.matchType == "exact",
                    title: "This exact name only",
                    example: "Only \(TransactionFormatting.displayMerchant(viewModel.trueBankName)) matches."
                ) {
                    viewModel.matchType = "exact"
                }
                Divider()
                    .padding(.leading, 42)
                matchRadioRow(
                    isSelected: viewModel.matchType == "includes",
                    title: "Any name with these words",
                    example: "Also matches \(TransactionFormatting.displayMerchant(viewModel.exactDoesNotMatch))."
                ) {
                    viewModel.matchType = "includes"
                    if viewModel.matchWords.isEmpty {
                        viewModel.matchWords = viewModel.trueBankName
                    }
                }
                if viewModel.matchType == "includes" {
                    TextField("Words to match", text: $viewModel.matchWords)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                }
            }
            .background(DesignTokens.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(DesignTokens.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    /// "Applies to": its own section at the bottom of the
    /// sheet (owner, Dec 1, 2026 — it usually won't be used,
    /// so it shouldn't sit in the middle of the page). All
    /// accounts stays the default. Every connected account is
    /// offered and the section always shows when an account
    /// exists (owner, Dec 14, 2026 — it used to list only
    /// accounts already carrying this charge and hid entirely
    /// for a single-account merchant, so a rule could not be
    /// set for a specific card anymore).
    private var scopeSection: some View {
        Group {
            if viewModel.showsScopeSection {
                VStack(alignment: .leading, spacing: 8) {
                    sectionLabel("Applies to")
                    VStack(alignment: .leading, spacing: 10) {
                        Button {
                            viewModel.scopeSuffixes = nil
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: viewModel.scopeSuffixes == nil ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 20))
                                    .foregroundStyle(viewModel.scopeSuffixes == nil ? DesignTokens.primary : DesignTokens.muted)
                                Text("All accounts")
                                    .font(.system(size: 15))
                                    .foregroundStyle(DesignTokens.ink)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        ForEach(viewModel.availableAccounts) { account in
                            let picked = viewModel.scopeSuffixes?.contains(account.suffix) == true
                            Button {
                                viewModel.toggleScope(account.suffix)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: picked ? "checkmark.square.fill" : "square")
                                        .font(.system(size: 20))
                                        .foregroundStyle(picked ? DesignTokens.primary : DesignTokens.muted)
                                    BankLogoView(institutionName: account.institutionName, size: 28)
                                    Text(account.label)
                                        .font(.system(size: 15))
                                        .foregroundStyle(DesignTokens.ink)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("··\(account.suffix)")
                                        .font(.system(size: 15))
                                        .foregroundStyle(DesignTokens.muted)
                                        .lineLimit(1)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        Text("Only picked accounts follow these settings.")
                            .font(.system(size: 13))
                            .foregroundStyle(DesignTokens.muted)
                            .lineLimit(1)
                    }
                    .padding(12)
                    .background(DesignTokens.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(DesignTokens.border, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    /// One match option as a whole-row button: the selected row
    /// wears a filled radio; the unselected one an empty radio.
    /// Tapping anywhere on the row selects it. Owner, Dec 1,
    /// 2026 (one-line rule): the title and the example each stay
    /// on one line — never wrap, never clip (ellipsis only if
    /// the bank name in the example is extremely long).
    private func matchRadioRow(
        isSelected: Bool,
        title: String,
        example: String,
        onSelect: @escaping () -> Void
    ) -> some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(isSelected ? DesignTokens.primary : DesignTokens.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    Text(example)
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.muted)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// "Counts as": one row with the picker only — the section
    /// header is the label, so the repeated "Counts as" row label
    /// is gone (owner, Dec 1, 2026). Owner, Dec 1, 2026
    /// (Counts-as + expense ordering): everyday kinds first —
    /// Purchase, Expense, Income, Charity, Refund, Transfer —
    /// then a "More kinds" section with Payment and Cash Back.
    /// Fund Charge is gone (see MerchantEntries.fixedKindOptions).
    private var countsAsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Counts as")
            Picker("", selection: $viewModel.fixedKind) {
                Text("No Fixed Kind").tag(nil as String?)
                ForEach(MerchantEntries.countsAsOptions, id: \.raw) { option in
                    Text(option.label).tag(option.raw as String?)
                }
                Section("More kinds") {
                    ForEach(MerchantEntries.countsAsMoreOptions, id: \.raw) { option in
                        Text(option.label).tag(option.raw as String?)
                    }
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .onChange(of: viewModel.fixedKind) { _, new in
                // Away from Expense the frequency picker hides
                // and nothing is saved — a stale frequency must
                // never ride along on a non-expense rule.
                if new != "expense" {
                    viewModel.expenseFrequency = nil
                }
            }
        }
    }

    /// "How Often": the frequency an expense rule stamps on
    /// future matching rows (owner, Dec 1, 2026 — Counts-as +
    /// expense ordering). Shown only while "Counts as" is
    /// Expense; the frequency is picked ONCE here, when the rule
    /// is set, and future rows use it with no asking per row.
    /// Required — Save refuses an expense rule without one, so
    /// there is no silent default.
    @ViewBuilder
    private var expenseFrequencySection: some View {
        if viewModel.fixedKind == "expense" {
            VStack(alignment: .leading, spacing: 8) {
                FieldLabel("How Often", required: true)
                Text("Future expenses from this merchant repeat this often.")
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
                VStack(spacing: 0) {
                    ForEach(ExpenseFrequency.allCases, id: \.self) { option in
                        matchRadioRow(
                            isSelected: viewModel.expenseFrequency == option,
                            title: option.displayName,
                            example: Self.frequencyExample(option)
                        ) {
                            viewModel.expenseFrequency = option
                        }
                        if option != ExpenseFrequency.allCases.last {
                            Divider()
                                .padding(.leading, 42)
                        }
                    }
                }
                .background(DesignTokens.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(DesignTokens.border, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    /// The one-line meaning of a rule frequency (the picker has
    /// no amount, so there is no monthly figure to show here —
    /// the expense editor shows that per row instead).
    private static func frequencyExample(_ frequency: ExpenseFrequency) -> String {
        switch frequency {
        case .weekly: return "Every week"
        case .monthly: return "Every month"
        case .quarterly: return "Every three months"
        case .yearly: return "Every year"
        case .oneTime: return "Just once — it does not repeat"
        }
    }

    /// Icon: one row — the current icon, then Choose + Upload
    /// side by side below it, with real breathing room between
    /// the icon row and the buttons (owner, Dec 1, 2026). Choose
    /// and Upload wear different treatments (outline blue vs
    /// grey tertiary) — no two adjacent buttons share a
    /// treatment. Icons stay per-device for this build.
    ///
    /// Owner, Dec 1, 2026 — "Buttons should all be the same
    /// size": all three icon-row buttons share 15pt semibold +
    /// 13pt vertical padding, so they are exactly the same
    /// height, and each carries maxWidth .infinity, so the
    /// HStack gives each exactly one third of the row (one half
    /// when only two show). Only the treatments differ — blue
    /// outline, grey tertiary, destructive red — never the size.
    private var iconSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionLabel("Icon")
            HStack(spacing: 12) {
                TransactionIconView(
                    merchant: viewModel.bankName,
                    p2pMethod: viewModel.selectedMethod?.ruleValue ?? viewModel.entry?.p2pMethod,
                    cardSuffix: viewModel.iconCardSuffix,
                    size: 44
                )
                .id(viewModel.iconStateVersion)
                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.iconLabel)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    Text(viewModel.hasIcon ? "Change or remove this merchant's icon." : "Add an icon for this merchant.")
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.muted)
                        .lineLimit(1)
                }
                Spacer()
                if viewModel.isUploadingIcon {
                    ProgressView()
                }
            }
            HStack(spacing: 12) {
                Button("Choose") {
                    viewModel.showingIconChooser = true
                }
                .buttonStyle(OutlineButtonStyle())
                .frame(maxWidth: .infinity, minHeight: 48)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .disabled(viewModel.isUploadingIcon)
                Button(viewModel.hasIcon ? "Change Icon" : "Upload Icon") {
                    viewModel.beginIconUpload()
                }
                .buttonStyle(TertiaryButtonStyle())
                .frame(maxWidth: .infinity, minHeight: 48)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .disabled(viewModel.isUploadingIcon)
                if viewModel.hasRemovableIcon {
                    Button("Remove Icon") {
                        Task { await viewModel.removeIcon() }
                    }
                    .buttonStyle(IconRowDangerButtonStyle())
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                    .disabled(viewModel.isUploadingIcon)
                }
            }
            // Owner, Dec 1, 2026 — the icon IS part of the scoped
            // rule: it applies only to the rows inside the picked
            // scope, so the editor says so plainly instead of
            // leaving the user guessing.
            Text("Follows the Applies to accounts below.")
                .font(.system(size: 13))
                .foregroundStyle(DesignTokens.muted)
                .lineLimit(1)
            // Owner, Dec 1, 2026 — the merchant's website, the
            // manual override for its icon: paste the site, STAGE
            // fetches its favicon and saves the domain with the
            // rule, so it applies to every matching row (and
            // survives a rename). A site with no usable favicon
            // keeps the monogram — the save refuses the address
            // with a red toast instead of saving an icon that can
            // never render. The field shows the picked icon's
            // domain too; an upload clears it (a Storage slug is
            // not a website).
            VStack(alignment: .leading, spacing: 4) {
                Text("Website")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DesignTokens.muted)
                TextField("example.com", text: $viewModel.website)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .textFieldStyle(.roundedBorder)
                Text("Paste the merchant's site to use its icon.")
                    .font(.system(size: 13))
                    .foregroundStyle(DesignTokens.muted)
                    .lineLimit(1)
            }
        }
    }

    /// Remove Icon button for the icon row only — mirrors
    /// DangerButtonStyle's destructive red treatment (soft-red
    /// bg, standard destructive red text) at the row's shared
    /// metrics: 15pt semibold, 13pt vertical padding, 12pt
    /// horizontal padding, maxWidth .infinity, radius 10.
    /// 12pt horizontal (not the shared styles' 18pt) so
    /// "Remove Icon" fits on one line in its third on the
    /// narrowest iPhone; the call-site minimumScaleFactor(0.9)
    /// is the backstop for the longest labels. Owner, Dec 1,
    /// 2026 — "Buttons should all be the same size".
    private struct IconRowDangerButtonStyle: ButtonStyle {
        func makeBody(configuration: ButtonStyle.Configuration) -> some View {
            configuration.label
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(DesignTokens.errorText)
                .padding(.vertical, 13)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .background(DesignTokens.errorBackground)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .opacity(configuration.isPressed ? 0.85 : 1.0)
        }
    }

    /// Payment Method — NEVER auto-shown (owner, Dec 1, 2026).
    /// One tappable row: the current method when one is set, else
    /// "This is a payment to a person ›". Tapping drops the brand
    /// chips down inline; tapping a chip picks it and closes them
    /// again. "Not a P2P payment" (inside the chips) clears it.
    private var paymentMethodSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Payment Method")
            Button {
                viewModel.p2pExpanded.toggle()
            } label: {
                HStack(spacing: 10) {
                    if let method = viewModel.selectedMethod, method != .notP2P {
                        TransactionIconView(merchant: "", p2pMethod: method.ruleValue, size: 26)
                        Text(method.label)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                            .lineLimit(1)
                    } else if viewModel.selectedMethod == .notP2P {
                        Text("Not a P2P payment")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                            .lineLimit(1)
                    } else {
                        Text("This is a payment to a person")
                            .font(.system(size: 15))
                            .foregroundStyle(DesignTokens.ink)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                }
                .padding(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(DesignTokens.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(DesignTokens.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
            if viewModel.p2pExpanded {
                P2PMethodChips(
                    current: viewModel.selectedMethod,
                    onChoose: { choice in
                        viewModel.selectedMethod = choice
                        viewModel.p2pExpanded = false
                    }
                )
            }
        }
    }

    /// Included spellings (owner, Nov 30, 2026): every distinct
    /// bank-name spelling the rule covers, one row each with a
    /// remove ×. Removing one excludes it going forward — those
    /// rows go back to their own bank name as their own merchant
    /// entry; nothing is deleted.
    private var includedSpellingsSection: some View {
        Group {
            if let spellings = viewModel.entry?.includedSpellings, !spellings.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    sectionLabel("Included Spellings")
                    Text("These spellings all follow this merchant.")
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.muted)
                        .lineLimit(1)
                    VStack(spacing: 0) {
                        ForEach(spellings, id: \.id) { spelling in
                            HStack {
                                Text(TransactionFormatting.displayMerchant(spelling.text))
                                    .font(.system(size: 15))
                                    .foregroundStyle(DesignTokens.ink)
                                    .lineLimit(1)
                                Spacer()
                                Button {
                                    Task { await viewModel.removeSpelling(spelling) }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(DesignTokens.errorText)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(TransactionFormatting.displayMerchant(spelling.text)) from this merchant")
                            }
                            if spelling.id != spellings.last?.id {
                                Divider()
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .background(DesignTokens.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(DesignTokens.border, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    // MARK: - Small pieces

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(DesignTokens.ink)
    }

    /// Skeleton mirroring the loaded editor (standing rule:
    /// skeletons mirror the loaded page), in the shared shimmer
    /// language. Owner, Dec 14, 2026: the old bars were "small
    /// and thin" — fixed 70-230pt widths clustered left in the
    /// 560pt iPad sheet with large empty areas. Every text line
    /// is now a `SkeletonTextBar` fraction of the sheet width at
    /// the loaded line's thickness (labels 18, body 16-18), and
    /// fields/buttons stand at their real heights, so the
    /// skeleton fills the sheet on iPhone and iPad alike.
    private var editorSkeleton: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header: 64 icon + name + "From the bank:" + bank
            // name, mirroring the loaded header.
            HStack(alignment: .top, spacing: 12) {
                SkeletonBlock(width: 64, height: 64, cornerRadius: 12)
                VStack(alignment: .leading, spacing: 6) {
                    SkeletonTextBar(fraction: 0.74, height: 22)
                    SkeletonTextBar(fraction: 0.36, height: 16)
                    SkeletonTextBar(fraction: 0.88, height: 16)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Show as: label + info glyph + field.
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    SkeletonBlock(width: 72, height: 18)
                    SkeletonBlock(width: 18, height: 18, cornerRadius: 9)
                }
                SkeletonBlock(width: nil, height: 44, cornerRadius: 8)
            }
            // Matches: label + question + card of two radio rows.
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBlock(width: 82, height: 18)
                SkeletonTextBar(fraction: 0.78, height: 16)
                VStack(alignment: .leading, spacing: 14) {
                    editorSkeletonRadioRow(titleFraction: 0.58, exampleFraction: 0.86)
                    Divider().padding(.leading, 42)
                    editorSkeletonRadioRow(titleFraction: 0.68, exampleFraction: 0.92)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(DesignTokens.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(DesignTokens.border, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            // Counts as: label + picker row.
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBlock(width: 92, height: 18)
                HStack(spacing: 8) {
                    SkeletonTextBar(fraction: 0.46, height: 22)
                    SkeletonBlock(width: 16, height: 16, cornerRadius: 4)
                    Spacer()
                }
            }
            // Icon: label + icon row + buttons + follows line +
            // Website label/field/helper, mirroring the loaded
            // section (the Website block was missing entirely).
            VStack(alignment: .leading, spacing: 12) {
                SkeletonBlock(width: 48, height: 18)
                HStack(spacing: 12) {
                    SkeletonBlock(width: 44, height: 44, cornerRadius: 10)
                    VStack(alignment: .leading, spacing: 5) {
                        SkeletonTextBar(fraction: 0.52, height: 18)
                        SkeletonTextBar(fraction: 0.84, height: 16)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 12) {
                    SkeletonBlock(width: nil, height: 48, cornerRadius: 10)
                    SkeletonBlock(width: nil, height: 48, cornerRadius: 10)
                }
                SkeletonTextBar(fraction: 0.72, height: 16)
                VStack(alignment: .leading, spacing: 6) {
                    SkeletonBlock(width: 72, height: 16)
                    SkeletonBlock(width: nil, height: 44, cornerRadius: 8)
                    SkeletonTextBar(fraction: 0.68, height: 16)
                }
            }
            // Payment Method: label + row.
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBlock(width: 140, height: 18)
                SkeletonBlock(width: nil, height: 52, cornerRadius: 10)
            }
            // Included Spellings: label + helper + card rows.
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBlock(width: 150, height: 18)
                SkeletonTextBar(fraction: 0.76, height: 16)
                VStack(spacing: 0) {
                    ForEach(0..<2, id: \.self) { index in
                        HStack(spacing: 12) {
                            SkeletonTextBar(fraction: index == 0 ? 0.72 : 0.58, height: 18)
                            SkeletonBlock(width: 18, height: 18, cornerRadius: 4)
                        }
                        .padding(.vertical, 13)
                        if index == 0 { Divider() }
                    }
                }
                .padding(.horizontal, 12)
                .background(DesignTokens.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(DesignTokens.border, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            // Applies to: label + card (two pick rows + helper).
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBlock(width: 92, height: 18)
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        SkeletonBlock(width: 22, height: 22, cornerRadius: 11)
                        SkeletonTextBar(fraction: 0.42, height: 18)
                    }
                    HStack(spacing: 10) {
                        SkeletonBlock(width: 22, height: 22, cornerRadius: 6)
                        SkeletonTextBar(fraction: 0.3, height: 18)
                    }
                    SkeletonTextBar(fraction: 0.82, height: 16)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(DesignTokens.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(DesignTokens.border, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            // Effect line, centred like the loaded one.
            HStack {
                Spacer()
                SkeletonBlock(width: 240, height: 16)
                Spacer()
            }
            // Save bar mirror: Save + Remove Rule at real height.
            SkeletonBlock(width: nil, height: 52, cornerRadius: 10)
            SkeletonBlock(width: nil, height: 52, cornerRadius: 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(true)
    }

    /// One Matches radio row in the editor skeleton: radio glyph
    /// + title/example bars spanning the card.
    private func editorSkeletonRadioRow(titleFraction: CGFloat, exampleFraction: CGFloat) -> some View {
        HStack(spacing: 10) {
            SkeletonBlock(width: 22, height: 22, cornerRadius: 11)
            VStack(alignment: .leading, spacing: 5) {
                SkeletonTextBar(fraction: titleFraction, height: 18)
                SkeletonTextBar(fraction: exampleFraction, height: 16)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Choose-icon picker

/// The icons the app already knows (owner, Dec 1, 2026): the
/// built-in merchant brands plus the banks, one row per icon —
/// the brand's own tile and name, with a checkmark on the one
/// this merchant wears now. Picking one records it as the
/// merchant's picked icon at once (like an upload — there is no
/// Save step for icons). Search filters the list; brands and
/// banks are separate sections.
private struct IconPickerSheet: View {
    let currentDomain: String?
    let onChoose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var icons: [(keyword: String, domain: String, isBank: Bool)] {
        let all = TransactionIconLookup.knownIcons
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return all }
        // Shared SearchMatch rules (owner, Dec 14, 2026).
        return all.filter { SearchMatch.matches(query: query, fields: [$0.keyword, $0.domain]) }
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Choose Icon") { dismiss() }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.muted)
                TextField("Search icons", text: $query)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(DesignTokens.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(DesignTokens.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .padding()
            List {
                let brands = icons.filter { !$0.isBank }
                let banks = icons.filter { $0.isBank }
                if !brands.isEmpty {
                    Section("Brands") {
                        ForEach(brands, id: \.domain) { icon in
                            iconRow(icon)
                        }
                    }
                }
                if !banks.isEmpty {
                    Section("Banks") {
                        ForEach(banks, id: \.domain) { icon in
                            iconRow(icon)
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
        .background(DesignTokens.background)
    }

    private func iconRow(_ icon: (keyword: String, domain: String, isBank: Bool)) -> some View {
        Button {
            onChoose(icon.domain)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                if icon.isBank {
                    TransactionIconView(merchant: "", institutionName: icon.keyword, isBankRow: true, size: 32)
                } else {
                    TransactionIconView(merchant: icon.keyword, size: 32)
                }
                Text(TransactionFormatting.displayMerchant(icon.keyword))
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.ink)
                Spacer()
                if currentDomain?.lowercased() == icon.domain.lowercased() {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(DesignTokens.primary)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
