import PhotosUI
import SwiftUI
import UIKit
import OnBudgetKit

// MARK: - Unified merchant editor (owner, Nov 30, 2026)
//
// One sheet, everything: name, payment method, counts-as, icon,
// match, included spellings. The same editor opens from a
// transaction (Actions sheet → "Edit Merchant"), from the
// Merchants page (tap a row), and — via the same view model —
// from Review. One way to rename, same result everywhere
// (naming rule point 6).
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
    @Published var selectedMethod: P2PMethodChoice?
    /// Whether the Payment Method chips are shown. The chips
    /// appear only where the merchant could be a P2P payment
    /// (has a method, is person-like, or the transaction wears a
    /// marker); otherwise a quiet link reveals them.
    @Published var showP2PChips = false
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
    private let transactionP2PMethod: String?
    /// The transaction id the rename path needs (nil when the
    /// editor opens from the Merchants page). A rename with no
    /// transaction is refused, never run with a made-up id.
    private let transactionId: UUID?
    private let showToast: (String, ToastStyle.Kind) -> Void
    private let onSaved: () -> Void
    private let onRemoved: () -> Void

    /// The loaded state, for the no-change check (a save that
    /// changes nothing is a red toast, not a success).
    private var loadedDisplay = ""
    private var loadedMatch = "exact"
    private var loadedWords = ""
    private var loadedKind: String?
    private var loadedMethod: String?

    /// The bank name this editor is for (the row's merchant, or
    /// the list entry's bank name).
    let bankName: String

    init(
        client: SupabaseClient,
        householdId: UUID,
        bankName: String,
        transaction: Transaction?,
        fromTransaction: Bool,
        showToast: @escaping (String, ToastStyle.Kind) -> Void,
        onSaved: @escaping () -> Void,
        onRemoved: @escaping () -> Void
    ) {
        self.client = client
        self.householdId = householdId
        self.bankName = bankName
        self.transactionP2PMethod = transaction?.p2pMethod
        self.transactionId = transaction?.id
        self.fromTransaction = fromTransaction
        self.showToast = showToast
        self.onSaved = onSaved
        self.onRemoved = onRemoved
    }

    var entryHasRule: Bool { entry?.hasRule == true }

    /// The "From the bank" line: the original bank name when the
    /// rule remembers one, else the name rows wear.
    var fromBankLine: String { entry?.originalBankName ?? bankName }

    /// Whether the Payment Method chips belong on this merchant
    /// (owner, Nov 30, 2026): already has a method set, was
    /// flagged in the Review queue, or its payments come through
    /// as transfers under a person's name. The editor infers it
    /// from data it already has — the rule's method, the name's
    /// shape, and the transaction's marker — instead of asking
    /// every time. The quiet link covers a miss.
    var p2pCouldApply: Bool {
        if entry?.p2pMethod != nil { return true }
        if transactionP2PMethod != nil { return true }
        return MerchantEntries.isPersonLike(bankName)
    }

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

    /// Whether there is a removable icon: a custom upload or a
    /// favicon (a domain resolves). A brand tile from the payment
    /// method is NOT removable here — it leaves with the method
    /// (tap "Not a P2P payment"), so Remove only shows when a
    /// domain icon exists.
    var hasRemovableIcon: Bool {
        TransactionIconLookup.merchantDomain(for: bankName) != nil
    }

    /// The Matches examples (mockup): the exact card matches the
    /// bank name and does not match the same name with a store
    /// number; the includes card also matches that variant, and
    /// does not match another merchant in the household.
    var exactDoesNotMatch: String {
        bankName.contains("#") ? "\(bankName) ONLINE" : "\(bankName) #1042"
    }

    var includesDoesNotMatch: String {
        let wordsSquash = MerchantDisplayName.squash(matchWords.isEmpty ? bankName : matchWords)
        let other = allMerchants.first {
            MerchantDisplayName.key($0) != MerchantDisplayName.key(bankName)
                && !MerchantDisplayName.squash($0).contains(wordsSquash)
        }
        return other.map { TransactionFormatting.displayMerchant($0) } ?? "SOME OTHER MERCHANT"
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
            entry = entries.first {
                MerchantDisplayName.key($0.bankName) == MerchantDisplayName.key(bankName)
                    || MerchantDisplayName.key($0.displayName) == MerchantDisplayName.key(bankName)
            } ?? MerchantEntry(
                displayName: bankName,
                bankName: bankName,
                originalBankName: bankName,
                rules: [],
                aliases: []
            )
            resetFormFromEntry()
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
        selectedMethod = entry.p2pMethod.flatMap { P2PMethodChoice(rawValue: $0) }
        showP2PChips = p2pCouldApply
        loadedDisplay = entry.displayName
        loadedMatch = entry.matchType
        loadedWords = entry.matchWords
        loadedKind = entry.fixedKind
        loadedMethod = entry.p2pMethod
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
        // Nothing changed: a red toast, never a green success
        // toast, never silence (naming rule point 7 + the
        // owner, Nov 30, 2026 red-toast rule). The form stays open.
        if entry?.hasRule == true
            && MerchantDisplayName.key(display) == MerchantDisplayName.key(loadedDisplay)
            && matchType == loadedMatch
            && (matchType == "includes" ? MerchantDisplayName.key(words) == MerchantDisplayName.key(loadedWords) : true)
            && fixedKind == loadedKind
            && methodValue == loadedMethod {
            showToast("Nothing changed — it already shows as \(TransactionFormatting.displayMerchant(loadedDisplay)).", .error)
            return false
        }
        if entry?.hasRule != true
            && MerchantDisplayName.key(display) == MerchantDisplayName.key(bankName)
            && matchType == "exact"
            && fixedKind == nil
            && methodValue == nil {
            showToast("Nothing changed — it already shows as \(TransactionFormatting.displayMerchant(bankName)).", .error)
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
                // matching rows server-side.
                let pattern = matchType == "includes" ? words : bankName
                if let methodValue {
                    try await client.rpcs.updateMerchantRule(
                        pRuleId: rule.id,
                        pDisplayName: display,
                        pFixedKind: fixedKind,
                        pMatchType: matchType,
                        pPattern: pattern,
                        pP2PMethod: methodValue
                    )
                } else {
                    try await client.rpcs.updateMerchantRule(
                        pRuleId: rule.id,
                        pDisplayName: display,
                        pFixedKind: fixedKind,
                        pMatchType: matchType,
                        pPattern: pattern
                    )
                }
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
                // A chosen payment method rides a follow-up update
                // on the rule the rename just taught (the rename
                // RPC carries no method). A failed follow-up keeps
                // the form open on the saved rule, so the method
                // can be retried — the name itself already saved.
                if let methodValue {
                    await load()
                    if let rule = entry?.backingRule {
                        do {
                            try await client.rpcs.updateMerchantRule(
                                pRuleId: rule.id,
                                pDisplayName: rule.displayName,
                                pFixedKind: rule.fixedKind,
                                pMatchType: rule.matchType,
                                pPattern: rule.patternText,
                                pP2PMethod: methodValue
                            )
                        } catch {
                            showToast("Name saved, but the payment method didn't stick. Try again.", .error)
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
                    pP2PMethod: methodValue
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

// MARK: - The editor sheet

struct MerchantEditorView: View {
    @ObservedObject var viewModel: MerchantEditorViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Merchant") { dismiss() }
            if viewModel.isLoading {
                editorSkeleton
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
                    VStack(alignment: .leading, spacing: 20) {
                        headerSection
                        showAsSection
                        paymentMethodSection
                        countsAsSection
                        iconSection
                        howRenamingWorksSection
                        matchesSection
                        includedSpellingsSection
                        if let formError = viewModel.formError {
                            SoftErrorBox(formError)
                        }
                        Text(viewModel.effectLine)
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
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
                    .padding()
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .background(DesignTokens.background)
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

    // MARK: - Sections

    /// Big icon + name + "From the bank: …" (naming rule point
    /// 3: the bank name never disappears).
    private var headerSection: some View {
        HStack(spacing: 16) {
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

    private var showAsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Show as")
            TextField("Name to show", text: $viewModel.displayName)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
        }
    }

    /// Payment Method as the 4 brand chips — ONLY where the
    /// merchant could be a P2P payment (already has a method, is
    /// person-like, or the transaction wears a marker). Otherwise
    /// the section is absent and a quiet link reveals the chips
    /// (owner, Nov 30, 2026 — the conditional-P2P rule).
    private var paymentMethodSection: some View {
        Group {
            if viewModel.showP2PChips {
                VStack(alignment: .leading, spacing: 8) {
                    sectionLabel("Payment Method")
                    P2PMethodChips(
                        current: viewModel.selectedMethod,
                        onChoose: { viewModel.selectedMethod = $0 }
                    )
                }
            } else {
                Button("This is a payment to a person ›") {
                    viewModel.showP2PChips = true
                }
                .font(.system(size: 14))
                .foregroundStyle(DesignTokens.muted)
                .buttonStyle(.plain)
            }
        }
    }

    private var countsAsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Counts as")
            HStack {
                Text("Counts as")
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.ink)
                Spacer()
                Picker("", selection: $viewModel.fixedKind) {
                    Text("No Fixed Kind").tag(nil as String?)
                    ForEach(MerchantEntries.fixedKindOptions, id: \.raw) { option in
                        Text(option.label).tag(option.raw as String?)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
            .padding(.vertical, 4)
        }
    }

    /// Icon (change/remove inline; icons stay per-device for
    /// this build — they are NOT migrated server-side).
    private var iconSection: some View {
        VStack(alignment: .leading, spacing: 8) {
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
                Button(viewModel.hasIcon ? "Change Icon" : "Upload Icon") {
                    viewModel.beginIconUpload()
                }
                .buttonStyle(OutlineButtonStyle())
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

    /// "How renaming works" — short, plain words (naming rule).
    private var howRenamingWorksSection: some View {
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

    /// The Matches section, OPEN (not a link): Exact vs Includes,
    /// plain words, each with Matches / Does-not-match examples;
    /// the words field sits under the second option.
    private var matchesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionLabel("Matches")
            Text("Which payments follow this merchant's settings?")
                .font(.system(size: 14))
                .foregroundStyle(DesignTokens.muted)
            matchOptionCard(
                isSelected: viewModel.matchType == "exact",
                title: "This exact name only",
                explanation: "Only payments whose bank name is exactly \(TransactionFormatting.displayMerchant(viewModel.bankName)) follow these settings."
            ) {
                matchRow(matches: true, label: "Matches", name: viewModel.bankName)
                matchRow(matches: false, label: "Does not match", name: viewModel.exactDoesNotMatch)
            } onSelect: {
                viewModel.matchType = "exact"
            }
            matchOptionCard(
                isSelected: viewModel.matchType == "includes",
                title: "Any name containing these words",
                explanation: "Any payment whose bank name contains these words follows these settings."
            ) {
                if viewModel.matchType == "includes" {
                    TextField("Words to match", text: $viewModel.matchWords)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                }
                matchRow(matches: true, label: "Matches", name: viewModel.bankName)
                matchRow(matches: true, label: "Also matches", name: viewModel.exactDoesNotMatch)
                matchRow(matches: false, label: "Does not match", name: viewModel.includesDoesNotMatch)
            } onSelect: {
                viewModel.matchType = "includes"
                if viewModel.matchWords.isEmpty {
                    viewModel.matchWords = viewModel.bankName
                }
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

    private func matchRow(matches: Bool, label: String, name: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: matches ? "checkmark" : "xmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(matches ? DesignTokens.successText : DesignTokens.errorText)
            Text("\(label): \(TransactionFormatting.displayMerchant(name))")
                .font(.system(size: 14))
                .foregroundStyle(DesignTokens.ink)
        }
    }

    /// One match option as a whole-card button: the selected card
    /// wears a blue border + a filled radio; the unselected one a
    /// plain border + an empty radio. Tapping anywhere on the card
    /// selects it.
    private func matchOptionCard<Content: View>(
        isSelected: Bool,
        title: String,
        explanation: String,
        @ViewBuilder content: () -> Content,
        onSelect: @escaping () -> Void
    ) -> some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(isSelected ? DesignTokens.primary : DesignTokens.muted)
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                }
                Text(explanation)
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
                content()
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DesignTokens.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isSelected ? DesignTokens.primary : DesignTokens.border, lineWidth: isSelected ? 1.5 : 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    /// Skeleton mirroring the editor while its rules load (the
    /// standing rule: skeletons mirror the loaded page).
    private var editorSkeleton: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 16) {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(DesignTokens.skeleton)
                        .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(DesignTokens.skeleton)
                            .frame(width: 180, height: 20)
                        RoundedRectangle(cornerRadius: 6)
                            .fill(DesignTokens.skeleton)
                            .frame(width: 220, height: 14)
                    }
                }
                ForEach(0..<4, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 10)
                        .fill(DesignTokens.skeleton)
                        .frame(maxWidth: .infinity)
                        .frame(height: 64)
                }
            }
            .padding()
        }
        .disabled(true)
    }
}
