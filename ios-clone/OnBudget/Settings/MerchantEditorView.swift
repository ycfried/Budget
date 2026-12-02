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
//  * Matches, right after the name (NOT at the end): two compact
//    radio rows in ONE small card, one short example line each,
//    with the "Applies to" scope picker inside it.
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
// Icons stay per-device for this build (curated map + bucket +
// UserDefaults, phase 1) — they are NOT migrated server-side.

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
    /// The accounts that actually carry this charge (card
    /// suffixes from the household's rows) — what the "Applies
    /// to" picker offers. Best-effort: a failed read hides the
    /// picker, never the editor.
    @Published var availableSuffixes: [String] = []
    @Published var formError: String?
    @Published var isSaving = false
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

    /// The loaded state, for the no-change check (a save that
    /// changes nothing is a red toast, not a success).
    private var loadedDisplay = ""
    private var loadedMatch = "exact"
    private var loadedWords = ""
    private var loadedKind: String?
    private var loadedFrequency: ExpenseFrequency?
    private var loadedMethod: String?
    private var loadedScope: [String]?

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
        onRemoved: @escaping () -> Void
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
    }

    var entryHasRule: Bool { entry?.hasRule == true }

    /// The "From the bank" line: the original bank name when the
    /// rule remembers one, else the name rows wear.
    var fromBankLine: String { entry?.originalBankName ?? bankName }

    /// The icon row's label: the brand logo when a P2P method is
    /// set, the resolved domain when a favicon/custom icon
    /// exists, "No icon yet" otherwise.
    var iconLabel: String {
        if let method = selectedMethod ?? entry?.p2pMethod.flatMap({ P2PMethodChoice(rawValue: $0) }),
           method != .notP2P {
            return "\(method.label) logo"
        }
        if let domain = TransactionIconLookup.merchantDomain(for: bankName) {
            return domain
        }
        return "No icon yet"
    }

    var hasIcon: Bool {
        entry?.hasIcon == true
            || (selectedMethod != nil && selectedMethod != .notP2P)
            || TransactionIconLookup.merchantDomain(for: bankName) != nil
    }

    /// Whether there is a removable icon: a custom upload, a
    /// picked icon, or a favicon (a domain resolves). A brand tile
    /// from the payment method is NOT removable here — it leaves
    /// with the method (tap "Not a P2P payment"), so Remove only
    /// shows when a domain icon exists.
    var hasRemovableIcon: Bool {
        TransactionIconLookup.merchantDomain(for: bankName) != nil
    }

    /// The Matches example (mockup): the exact card matches the
    /// bank name and does not match the same name with a store
    /// number; the includes card also matches that variant.
    var exactDoesNotMatch: String {
        bankName.contains("#") ? "\(bankName) ONLINE" : "\(bankName) #1042"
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

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            async let rulesLoad = client.postgrest.merchantRules(householdId: householdId)
            async let aliasesLoad = client.postgrest.merchantAliases(householdId: householdId)
            async let merchantsLoad = client.postgrest.distinctMerchants(householdId: householdId)
            let rules = try await rulesLoad
            let aliases = try await aliasesLoad
            allMerchants = (try? await merchantsLoad) ?? []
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
            let matches = entries.filter {
                MerchantDisplayName.key($0.bankName) == MerchantDisplayName.key(bankName)
                    || MerchantDisplayName.key($0.displayName) == MerchantDisplayName.key(bankName)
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
            // The scope picker lists the accounts that actually
            // carry this charge (best-effort — a failed read hides
            // the picker, never the editor). The entry's own scope
            // is always offered, so a scoped rule's accounts show
            // even when the suffix read fails.
            let names = [bankName, entry?.displayName ?? bankName]
            var suffixes = (try? await client.postgrest.cardSuffixesForMerchant(householdId: householdId, merchantNames: names)) ?? []
            if let scoped = entry?.scopeSuffixes {
                suffixes = Array(Set(suffixes + scoped)).sorted()
            }
            availableSuffixes = suffixes
            loadError = nil
        } catch {
            loadError = OnBudgetError.displayMessage(for: error)
        }
    }

    /// Reset the form from the loaded entry (on open, and after a
    /// mutation, so the form always shows the saved state).
    private func resetFormFromEntry() {
        guard let entry else { return }
        displayName = entry.displayName
        matchType = entry.matchType
        matchWords = entry.matchWords
        fixedKind = entry.fixedKind
        expenseFrequency = entry.backingRule?.expenseFrequency
        selectedMethod = entry.p2pMethod.flatMap { P2PMethodChoice(rawValue: $0) }
        scopeSuffixes = entry.scopeSuffixes
        p2pExpanded = false
        loadedDisplay = entry.displayName
        loadedMatch = entry.matchType
        loadedWords = entry.matchWords
        loadedKind = entry.fixedKind
        loadedFrequency = entry.backingRule?.expenseFrequency
        loadedMethod = entry.p2pMethod
        loadedScope = entry.scopeSuffixes
        formError = nil
    }

    func noteIconStateChanged() { iconStateVersion += 1 }

    // MARK: - Save

    /// Save the editor. Returns true only when the save committed
    /// — the view dismisses on true and stays open on false (a
    /// failed or no-op save never dismisses the form).
    func save() async -> Bool {
        guard !isSaving else { return false }
        let display = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !display.isEmpty else {
            formError = "Enter the name to show."
            return false
        }
        let words = matchWords.trimmingCharacters(in: .whitespacesAndNewlines)
        if matchType == "includes" {
            guard !words.isEmpty else {
                formError = "Enter the words to match."
                return false
            }
            // An Includes pattern must be contained in the row's
            // own bank name — a stem that matches nothing is a
            // silent no-op save (the Abi case, Job 1).
            guard MerchantDisplayName.squash(bankName).contains(MerchantDisplayName.squash(words)) else {
                formError = "Those words don't appear in the bank name — check the words to match."
                return false
            }
        }
        let methodValue = selectedMethod?.ruleValue
        let scopeChanged = (scopeSuffixes ?? []).sorted() != (loadedScope ?? []).sorted()
        // An expense rule needs its frequency, picked once here
        // (owner, Dec 1, 2026 — expense-label rule): no silent
        // default, so Save refuses until one is picked. Away from
        // Expense nothing is saved — the frequency is nil there.
        let frequencyValue = fixedKind == "expense" ? expenseFrequency?.rawValue : nil
        if fixedKind == "expense", expenseFrequency == nil {
            formError = "Pick how often — an expense rule needs a frequency."
            return false
        }
        // Nothing changed: a red toast, never a green success
        // toast, never silence (naming rule point 7 + the
        // owner, Nov 30, 2026 red-toast rule). The form stays open.
        if entry?.hasRule == true
            && MerchantDisplayName.key(display) == MerchantDisplayName.key(loadedDisplay)
            && matchType == loadedMatch
            && (matchType == "includes" ? MerchantDisplayName.key(words) == MerchantDisplayName.key(loadedWords) : true)
            && fixedKind == loadedKind
            && expenseFrequency == loadedFrequency
            && methodValue == loadedMethod
            && !scopeChanged {
            showToast("Nothing changed.", .error)
            return false
        }
        if entry?.hasRule != true
            && MerchantDisplayName.key(display) == MerchantDisplayName.key(bankName)
            && matchType == "exact"
            && fixedKind == nil
            && methodValue == nil
            && scopeSuffixes == nil {
            showToast("Nothing changed.", .error)
            return false
        }
        formError = nil
        isSaving = true
        defer { isSaving = false }
        do {
            if let rule = entry?.backingRule {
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
                // icon domain is carried through from the loaded
                // rule, never set here — the overload SETS it, so
                // passing null would wipe a stored domain.
                let pattern = matchType == "includes" ? words : bankName
                try await client.rpcs.updateMerchantRule(
                    pRuleId: rule.id,
                    pDisplayName: display,
                    pFixedKind: fixedKind,
                    pMatchType: matchType,
                    pPattern: pattern,
                    pP2PMethod: methodValue,
                    pScopeSuffixes: scopeSuffixes,
                    pIconDomain: rule.iconDomain,
                    pExpenseFrequency: frequencyValue
                )
                showToast("Saved.", .success)
            } else if fromTransaction {
                // No rule yet, opened from a transaction: teach
                // the rule from the row and rename every matching
                // row. The RPC returns the renamed count — 0 is a
                // failed save, not a success.
                guard let transactionId else {
                    showToast("Couldn't rename without the transaction. Try again.", .error)
                    return false
                }
                let renamed = try await client.rpcs.renameTransactionAndApplyRule(
                    pTransactionId: transactionId,
                    pDisplayName: display,
                    pFixedKind: fixedKind,
                    pMatchType: matchType,
                    pPattern: matchType == "includes" ? words : nil
                )
                guard renamed > 0 else {
                    showToast("Nothing matched — check the words to match.", .error)
                    return false
                }
                // A chosen payment method, scope or expense
                // frequency rides a follow-up update on the rule
                // the rename just taught (the rename RPC carries
                // none of them). A failed follow-up keeps the form
                // open on the saved rule, so the method / scope /
                // frequency can be retried — the name itself
                // already saved.
                if methodValue != nil || scopeSuffixes != nil || frequencyValue != nil {
                    await load()
                    if let rule = entry?.backingRule {
                        do {
                            try await client.rpcs.updateMerchantRule(
                                pRuleId: rule.id,
                                pDisplayName: rule.displayName,
                                pFixedKind: rule.fixedKind,
                                pMatchType: rule.matchType,
                                pPattern: rule.patternText,
                                pP2PMethod: methodValue,
                                pScopeSuffixes: scopeSuffixes,
                                pIconDomain: rule.iconDomain,
                                pExpenseFrequency: frequencyValue
                            )
                        } catch {
                            showToast("Name saved, but the payment method, scope or frequency didn't stick. Try again.", .error)
                            return false
                        }
                    }
                }
                showToast(
                    renamed == 1 ? "Renamed 1 transaction." : "Renamed \(renamed) transactions.",
                    .success
                )
            } else {
                // No rule yet, opened from the Merchants page:
                // create the rule (it re-applies to matching rows
                // server-side). The no-change check above is the
                // silent-no-op guard here — create returns an id,
                // not a count.
                _ = try await client.rpcs.createMerchantRule(
                    pHouseholdId: householdId,
                    pPattern: matchType == "includes" ? words : bankName,
                    pMatchType: matchType,
                    pDisplayName: display,
                    pFixedKind: fixedKind,
                    pP2PMethod: methodValue,
                    pScopeSuffixes: scopeSuffixes,
                    pIconDomain: nil,
                    pExpenseFrequency: frequencyValue
                )
                showToast("Saved.", .success)
            }
            onSaved()
            return true
        } catch {
            showToast(OnBudgetError.displayMessage(for: error), .error)
            return false
        }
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
            showToast("Rule removed.", .success)
            onRemoved()
            return true
        } catch {
            showToast(OnBudgetError.displayMessage(for: error), .error)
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
            showToast("\(TransactionFormatting.displayMerchant(spelling.text)) is its own merchant again.", .success)
            await load()
        } catch {
            showToast(OnBudgetError.displayMessage(for: error), .error)
        }
    }

    // MARK: - Icon (per-device, phase 1)

    /// Choose one of the icons the app already knows (owner, Dec
    /// 1, 2026 — the editor's Choose): a built-in brand or bank
    /// icon, recorded as this merchant's picked icon. It applies
    /// at once, like an upload — there is no Save step for icons.
    /// (A payment-method brand tile still wins while a method is
    /// set; the pick shows once the method is cleared.)
    func chooseIcon(domain: String) {
        TransactionIconLookup.recordPickedIconDomain(domain, forMerchant: bankName)
        showToast("Icon updated.", .success)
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
        if let domain = TransactionIconLookup.merchantDomain(for: merchant) {
            iconUploadTarget = IconUploadTarget(merchant: merchant, domain: domain, isSlug: false)
            iconPickerItem = nil
            showingIconPicker = true
            return
        }
        guard let slug = TransactionIconLookup.iconSlug(for: merchant) else {
            showToast("Couldn't make an icon key for this merchant.", .error)
            return
        }
        let key = TransactionIconLookup.customIconKey(for: merchant)
        if TransactionIconLookup.customIconDomains().contains(where: { $0.value == slug && $0.key != key }) {
            showToast("That icon key is already used by another merchant.", .error)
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
            showToast("Couldn't read that image. Try another.", .error)
            return
        }
        isUploadingIcon = true
        defer { isUploadingIcon = false }
        let ok = await FaviconImageLoader.uploadIcon(data: png, domain: target.domain)
        guard ok else {
            showToast("Couldn't upload the icon. Try again.", .error)
            return
        }
        if target.isSlug {
            TransactionIconLookup.recordCustomIconDomain(target.domain, forMerchant: target.merchant)
        }
        TransactionIconLookup.clearRemovedIconDomain(target.domain)
        if let url = TransactionIconLookup.iconURL(for: target.merchant) {
            FaviconImageLoader.shared.evict(url: url)
        }
        if let googleURL = TransactionIconLookup.faviconURL(forDomain: target.domain) {
            FaviconImageLoader.shared.evict(url: googleURL)
        }
        showToast(target.isSlug ? "Icon uploaded." : "Icon updated.", .success)
        refreshIconLists()
    }

    func removeIcon() async {
        // A picked icon (Choose) clears with one tap — there is no
        // bucket file to delete for it. The merchant then falls
        // back to its curated icon, if it has one; tapping Remove
        // again removes that one the usual way.
        if TransactionIconLookup.pickedIconDomain(for: bankName) != nil {
            TransactionIconLookup.clearPickedIconDomain(forMerchant: bankName)
            showToast("Icon removed.", .success)
            refreshIconLists()
            return
        }
        guard let domain = TransactionIconLookup.merchantDomain(for: bankName) else {
            showToast("That merchant has no icon to remove.", .error)
            return
        }
        let iconURL = TransactionIconLookup.iconURL(for: bankName)
        let googleURL = TransactionIconLookup.faviconURL(forDomain: domain)
        isUploadingIcon = true
        defer { isUploadingIcon = false }
        let deleted = await FaviconImageLoader.deleteIcon(domain: domain)
        guard deleted else {
            showToast("Couldn't remove the icon. Try again.", .error)
            return
        }
        TransactionIconLookup.recordRemovedIconDomain(domain)
        TransactionIconLookup.clearConfirmedIconDomain(domain)
        if let iconURL { FaviconImageLoader.shared.evict(url: iconURL) }
        if let googleURL { FaviconImageLoader.shared.evict(url: googleURL) }
        TransactionIconLookup.recordNeedsIcon(bankName)
        showToast("Icon removed.", .success)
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

// MARK: - Fitted-sheet sizing
//
// The sheet sizes to its content (owner, Dec 1, 2026 — the old
// sheet opened tall with dead space). The measured heights of
// the header, the scroll content, and the pinned save bar add up
// to the sheet height, capped at 92% of the screen so taller
// content still scrolls instead of running off-screen. The
// screen height is the largest sheet height ever seen — the
// sheet first lays out at the default large detent, so the first
// measurement is the screen; later (smaller) layouts never lower
// it. iPad keeps `.presentationSizing(.fitted)` — the same split
// as the Settings hub (AppShellView).

private struct EditorContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct EditorHeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct EditorSaveBarHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct EditorSheetHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private extension View {
    @ViewBuilder func editorSheetSizing(sheetHeight: CGFloat?, horizontalSizeClass: UserInterfaceSizeClass?) -> some View {
        if horizontalSizeClass == .regular {
            self.presentationSizing(.fitted)
        } else if let sheetHeight {
            self.presentationDetents([.height(sheetHeight)])
        } else {
            self
        }
    }
}

// MARK: - The editor sheet

struct MerchantEditorView: View {
    @ObservedObject var viewModel: MerchantEditorViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// Measured heights for the fitted sheet (see above).
    @State private var contentHeight: CGFloat = 0
    @State private var headerHeight: CGFloat = 0
    @State private var saveBarHeight: CGFloat = 0
    @State private var screenHeight: CGFloat = 0

    /// The fitted sheet height, once every part is measured.
    private var sheetHeight: CGFloat? {
        guard contentHeight > 0, headerHeight > 0, saveBarHeight > 0, screenHeight > 0 else { return nil }
        return min(headerHeight + contentHeight + saveBarHeight, screenHeight * 0.92)
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Merchant") { dismiss() }
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: EditorHeaderHeightKey.self, value: proxy.size.height)
                    }
                )
            if viewModel.isLoading {
                ScrollView {
                    editorSkeleton
                        .padding()
                        .background(
                            GeometryReader { proxy in
                                Color.clear.preference(key: EditorContentHeightKey.self, value: proxy.size.height)
                            }
                        )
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
                        headerSection
                        showAsSection
                        matchesSection
                        countsAsSection
                        expenseFrequencySection
                        iconSection
                        paymentMethodSection
                        includedSpellingsSection
                        if let formError = viewModel.formError {
                            SoftErrorBox(formError)
                        }
                        Text(viewModel.effectLine)
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                    }
                    .padding()
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(key: EditorContentHeightKey.self, value: proxy.size.height)
                        }
                    )
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: EditorSheetHeightKey.self, value: proxy.size.height)
            }
        )
        .safeAreaInset(edge: .bottom) {
            if !viewModel.isLoading, viewModel.loadError == nil {
                saveBar
            }
        }
        .background(DesignTokens.background)
        .editorSheetSizing(sheetHeight: sheetHeight, horizontalSizeClass: horizontalSizeClass)
        .onPreferenceChange(EditorContentHeightKey.self) { contentHeight = $0 }
        .onPreferenceChange(EditorHeaderHeightKey.self) { headerHeight = $0 }
        .onPreferenceChange(EditorSaveBarHeightKey.self) { saveBarHeight = $0 }
        .onPreferenceChange(EditorSheetHeightKey.self) { height in
            // The largest height ever seen is the screen — the
            // sheet first lays out large, then shrinks to fit.
            if height > screenHeight { screenHeight = height }
        }
        .task { await viewModel.load() }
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

    /// Save pinned at the bottom, under the scrolling content —
    /// never scrolled away, never floating in dead space. Delete
    /// (Remove Rule) sits under it.
    private var saveBar: some View {
        VStack(spacing: 8) {
            Button("Save") {
                Task {
                    if await viewModel.save() { dismiss() }
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(viewModel.isSaving)
            if viewModel.entryHasRule {
                Button("Remove Rule") {
                    viewModel.showRemoveConfirm = true
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DesignTokens.errorText)
                .frame(maxWidth: .infinity, alignment: .center)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(DesignTokens.background)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: EditorSaveBarHeightKey.self, value: proxy.size.height)
            }
        )
    }

    // MARK: - Sections

    /// Big icon + name + "From the bank: …" (naming rule point
    /// 3: the bank name never disappears).
    private var headerSection: some View {
        HStack(spacing: 12) {
            TransactionIconView(
                merchant: viewModel.bankName,
                p2pMethod: viewModel.entry?.p2pMethod,
                size: 64
            )
            .id(viewModel.iconStateVersion)
            VStack(alignment: .leading, spacing: 4) {
                Text(TransactionFormatting.displayMerchant(viewModel.displayName.isEmpty ? viewModel.bankName : viewModel.displayName))
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
                    .textSelection(.enabled)
                // The bank name alone is selectable (owner, Dec 1,
                // 2026): long-press to copy it, then paste it into
                // "Show as" or "Words to match". The label stays
                // plain text so a copy holds only the name.
                HStack(spacing: 0) {
                    Text("From the bank: ")
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.muted)
                    Text(TransactionFormatting.displayMerchant(viewModel.fromBankLine))
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.muted)
                        .textSelection(.enabled)
                }
            }
        }
    }

    /// "Show as", with the ⓘ that reveals the naming-rule
    /// paragraph on tap — the paragraph never shows inline any
    /// more (owner, Dec 1, 2026).
    private var showAsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                sectionLabel("Show as")
                Button(action: { viewModel.showNamingRule.toggle() }) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                        .hitArea44()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("About the naming rule")
            }
            TextField("Name to show", text: $viewModel.displayName)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
            if viewModel.showNamingRule {
                VStack(alignment: .leading, spacing: 4) {
                    Text("One rule for this bank name — never two.")
                    Text("The name you type shows on every old row and every new one.")
                    Text("Renaming never changes what it counts as, the payment method, or the icon.")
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
    /// picker lives in the same card, under a divider.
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
                    example: "Only \(TransactionFormatting.displayMerchant(viewModel.bankName)) matches."
                ) {
                    viewModel.matchType = "exact"
                }
                Divider()
                    .padding(.leading, 42)
                matchRadioRow(
                    isSelected: viewModel.matchType == "includes",
                    title: "Any name containing these words",
                    example: "Also matches \(TransactionFormatting.displayMerchant(viewModel.exactDoesNotMatch))."
                ) {
                    viewModel.matchType = "includes"
                    if viewModel.matchWords.isEmpty {
                        viewModel.matchWords = viewModel.bankName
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
                if !viewModel.availableSuffixes.isEmpty {
                    Divider()
                    scopeRows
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

    /// "Applies to": all accounts, or only the accounts picked
    /// (owner, Dec 1, 2026 — rule-scope contract). The picker
    /// lists only the accounts that actually carry this charge.
    private var scopeRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Applies to")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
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
                }
            }
            .buttonStyle(.plain)
            ForEach(viewModel.availableSuffixes, id: \.self) { suffix in
                let picked = viewModel.scopeSuffixes?.contains(suffix) == true
                Button {
                    viewModel.toggleScope(suffix)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: picked ? "checkmark.square.fill" : "square")
                            .font(.system(size: 20))
                            .foregroundStyle(picked ? DesignTokens.primary : DesignTokens.muted)
                        Text("··\(suffix)")
                            .font(.system(size: 15))
                            .foregroundStyle(DesignTokens.ink)
                    }
                }
                .buttonStyle(.plain)
            }
            Text("Only payments from the accounts you pick follow these settings.")
                .font(.system(size: 13))
                .foregroundStyle(DesignTokens.muted)
        }
        .padding(12)
    }

    /// One match option as a whole-row button: the selected row
    /// wears a filled radio; the unselected one an empty radio.
    /// Tapping anywhere on the row selects it.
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
                    Text(example)
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.muted)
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
    private var iconSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionLabel("Icon")
            HStack(spacing: 12) {
                TransactionIconView(
                    merchant: viewModel.bankName,
                    p2pMethod: viewModel.selectedMethod?.ruleValue ?? viewModel.entry?.p2pMethod,
                    size: 44
                )
                .id(viewModel.iconStateVersion)
                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.iconLabel)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    Text(viewModel.hasIcon ? "Change or remove the icon for this merchant." : "Add an icon for this merchant.")
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.muted)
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
                .disabled(viewModel.isUploadingIcon)
                Button(viewModel.hasIcon ? "Change Icon" : "Upload Icon") {
                    viewModel.beginIconUpload()
                }
                .buttonStyle(TertiaryButtonStyle())
                .disabled(viewModel.isUploadingIcon)
                if viewModel.hasRemovableIcon {
                    Button("Remove Icon") {
                        Task { await viewModel.removeIcon() }
                    }
                    .buttonStyle(DangerButtonStyle())
                    .disabled(viewModel.isUploadingIcon)
                }
            }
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
                    } else if viewModel.selectedMethod == .notP2P {
                        Text("Not a P2P payment")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                    } else {
                        Text("This is a payment to a person")
                            .font(.system(size: 15))
                            .foregroundStyle(DesignTokens.ink)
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
                    sectionLabel("Included spellings")
                    Text("These spellings all follow this merchant's settings.")
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.muted)
                    VStack(spacing: 0) {
                        ForEach(spellings, id: \.id) { spelling in
                            HStack {
                                Text(TransactionFormatting.displayMerchant(spelling.text))
                                    .font(.system(size: 15))
                                    .foregroundStyle(DesignTokens.ink)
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

    /// Skeleton mirroring the new layout exactly (the standing
    /// rule: skeletons mirror the loaded page), in the app's
    /// shared shimmer language (`SkeletonBlock` — the same blocks
    /// the Transactions list shimmers with). Slot heights are
    /// estimates of the loaded rows, not device measurements.
    private var editorSkeleton: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header: 64 icon + name + bank line.
            HStack(spacing: 12) {
                SkeletonBlock(width: 64, height: 64, cornerRadius: 12)
                VStack(alignment: .leading, spacing: 8) {
                    SkeletonBlock(width: 170, height: 20)
                    SkeletonBlock(width: 210, height: 14)
                }
            }
            // Show as: label + field.
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBlock(width: 70, height: 15)
                SkeletonBlock(width: nil, height: 36, cornerRadius: 8)
            }
            // Matches: label + question + one card (two radio
            // rows + the applies-to line).
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBlock(width: 70, height: 15)
                SkeletonBlock(width: 230, height: 14)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        SkeletonBlock(width: 20, height: 20, cornerRadius: 10)
                        VStack(alignment: .leading, spacing: 4) {
                            SkeletonBlock(width: 150, height: 15)
                            SkeletonBlock(width: 200, height: 13)
                        }
                    }
                    HStack(spacing: 10) {
                        SkeletonBlock(width: 20, height: 20, cornerRadius: 10)
                        VStack(alignment: .leading, spacing: 4) {
                            SkeletonBlock(width: 190, height: 15)
                            SkeletonBlock(width: 200, height: 13)
                        }
                    }
                    SkeletonBlock(width: 110, height: 14)
                }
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
                SkeletonBlock(width: 80, height: 15)
                SkeletonBlock(width: 110, height: 24)
            }
            // Icon: label + icon row + buttons row.
            VStack(alignment: .leading, spacing: 12) {
                SkeletonBlock(width: 40, height: 15)
                HStack(spacing: 12) {
                    SkeletonBlock(width: 44, height: 44, cornerRadius: 10)
                    VStack(alignment: .leading, spacing: 4) {
                        SkeletonBlock(width: 120, height: 15)
                        SkeletonBlock(width: 200, height: 13)
                    }
                }
                HStack(spacing: 12) {
                    SkeletonBlock(width: nil, height: 44, cornerRadius: 10)
                    SkeletonBlock(width: nil, height: 44, cornerRadius: 10)
                }
            }
            // Payment method: label + row.
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBlock(width: 120, height: 15)
                SkeletonBlock(width: nil, height: 48, cornerRadius: 10)
            }
            // Save button.
            SkeletonBlock(width: nil, height: 44, cornerRadius: 10)
        }
        .disabled(true)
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
        let squashQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let all = TransactionIconLookup.knownIcons
        guard !squashQuery.isEmpty else { return all }
        return all.filter { $0.keyword.contains(squashQuery) || $0.domain.contains(squashQuery) }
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
