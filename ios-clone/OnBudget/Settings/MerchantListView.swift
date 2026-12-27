import SwiftUI
import OnBudgetKit

// MARK: - Merchants page (owner, Nov 30, 2026)
//
// The Merchants page replaces Merchant Rules in place (same
// Transactions chip — one place, not two). One row per merchant:
// icon tile, name ALL CAPS, a second line naming what's set
// ("Zelle · Purchase", "No rule yet", "Always Charity").
// Every merchant that ever appeared is listed. Admin-only — the
// Transactions chip that reaches here is admin-gated, and a
// member who somehow lands here sees nothing but a note.
//
// Governing rule (owner, Nov 30, 2026): one merchant, one entry.
// The rows come from `MerchantEntries.build`, which groups rules
// and aliases by bank name — a merchant with two rules today
// shows one entry backed by the bank-name rule, with the stale
// display-name rule offered for removal in the editor's
// Included spellings. The page never shows or creates a second
// entry for the same merchant.
//
// The page is built with a PINNED back button from the start
// (PinnedPageHeader above the ScrollView via safeAreaInset) and
// the edge swipe (`.edgeSwipeBack()`), so the back control can
// never scroll away and the swipe always works.

@MainActor
final class MerchantListViewModel: ObservableObject {
    enum Filter: String, CaseIterable {
        case all = "All"
        case noRule = "No Rule"
        case noIcon = "No Icon"
        case p2p = "P2P"
    }

    @Published var entries: [MerchantEntry] = []
    @Published var isLoading = true
    @Published var loadError: String?
    @Published var searchText = ""
    @Published var filter: Filter = .all

    private let context: SettingsContext
    private let showToast: (String, ToastStyle.Kind) -> Void

    init(context: SettingsContext, showToast: @escaping (String, ToastStyle.Kind) -> Void) {
        self.context = context
        self.showToast = showToast
    }

    var filteredEntries: [MerchantEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { entry in
            switch filter {
            case .all:
                break
            case .noRule:
                guard !entry.hasRule else { return false }
            case .noIcon:
                guard !entry.hasIcon else { return false }
            case .p2p:
                // Actually a P2P payment: taught Zelle, PayPal,
                // Venmo, or Cash App. The old person-name guess
                // (`isPersonLike`) is gone (owner, Dec 1, 2026 —
                // it called "INTEREST DEPOSIT" a person); a
                // merchant with no method taught is not P2P,
                // however person-like its name reads. Neither is
                // one taught "Not P2P" (owner, Dec 20, 2026 —
                // `not_p2p` is a stored method value, so the old
                // `p2pMethod != nil` check listed those rows
                // here, the opposite of what the filter means).
                guard entry.isP2P else { return false }
            }
            guard !query.isEmpty else { return true }
            // Same matcher as Transactions search (owner,
            // Dec 14, 2026): every query word must match, in
            // any order — over the squashed names, so
            // "7eleven" still finds "7-ELEVEN".
            let fields = [MerchantDisplayName.squash(entry.displayName),
                          MerchantDisplayName.squash(entry.bankName)]
            return SearchMatch.tokens(query).allSatisfy { word in
                SearchMatch.matches(query: MerchantDisplayName.squash(word), fields: fields)
            }
        }
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            async let rulesLoad = context.client.postgrest.merchantRules(householdId: context.householdId)
            async let aliasesLoad = context.client.postgrest.merchantAliases(householdId: context.householdId)
            async let merchantsLoad = context.client.postgrest.distinctMerchants(householdId: context.householdId)
            let rules = try await rulesLoad
            // Dec 5, 2026 — audit P2: the aliases read is
            // best-effort, like loadMerchantRules — a failed read
            // used to fail the whole page.
            let aliases = (try? await aliasesLoad) ?? []
            let merchants = try await merchantsLoad
            // The icon resolver reads the rules synchronously
            // (the rule's icon survives a rename — owner, Dec 1,
            // 2026, merchant icons), so hand them over as soon
            // as they land.
            TransactionIconLookup.setRuleIconRules(rules)
            entries = MerchantEntries.build(merchants: merchants, rules: rules, aliases: aliases)
            loadError = nil
            // No-icon merchants look themselves up (owner,
            // Dec 26, 2026 — KEREN SIMCHAS CHOSSON V'KALLAH
            // should find kscvk.org on its own): detached and
            // capped like Transactions, so the list never waits
            // and a found icon bumps the shared refresh, landing
            // on the row (and out of No Icon) without a reload.
            // Suppressed (owner-removed) icons never look up.
            let noIconNames = entries
                .filter { !$0.hasIcon && !$0.isP2P }
                .map(\.bankName)
            let client = context.client
            Task.detached {
                await TransactionIconLookup.refreshServerIconLists(client: client)
                var lookups = 0
                for name in noIconNames {
                    guard lookups < 10 else { break }
                    guard !TransactionIconLookup.isIconSuppressed(forMerchant: name) else { continue }
                    lookups += 1
                    _ = await TransactionIconLookup.lookupDomain(for: name, client: client)
                }
            }
        } catch {
            loadError = OnBudgetError.displayMessage(for: error)
        }
    }

    func editorViewModel(for entry: MerchantEntry) -> MerchantEditorViewModel {
        MerchantEditorViewModel(
            client: context.client,
            householdId: context.householdId,
            bankName: entry.bankName,
            transaction: nil,
            fromTransaction: false,
            // Two entries can share a bank name (same display
            // name, different accounts — owner, Dec 1, 2026), so
            // the editor opens the one whose rule this row is.
            targetRuleId: entry.backingRule?.id,
            showToast: showToast,
            onSaved: { [weak self] in
                guard let self else { return }
                Task { await self.load() }
            },
            onRemoved: { [weak self] in
                guard let self else { return }
                Task { await self.load() }
            },
            onWeekMathChanged: context.onWeekMathChanged
        )
    }
}

struct MerchantListView: View {
    let context: SettingsContext
    @ObservedObject var toast: ToastState
    /// Icon state changes (Remove / Choose / Upload in the
    /// editor) bump this shared counter; observing it here
    /// re-renders the rows and re-runs the filters at once —
    /// a removed icon leaves the row and joins No Icon
    /// immediately, no reload (owner, Dec 20, 2026; the
    /// Dec 6 icon-lag rule).
    @ObservedObject private var iconRefresh = TransactionIconLookup.iconRefresh
    let onBack: () -> Void
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @StateObject private var viewModel: MerchantListViewModel
    @State private var editorViewModel: MerchantEditorViewModel?
    @State private var editorEntry: MerchantEntry?
    @State private var editorOpen = false

    init(context: SettingsContext, toast: ToastState, onBack: @escaping () -> Void) {
        self.context = context
        self.toast = toast
        self.onBack = onBack
        _viewModel = StateObject(wrappedValue: MerchantListViewModel(context: context, showToast: { message, kind in
            toast.show(message, kind: kind)
        }))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Filters beside the title, above search (owner,
                // Dec 20, 2026) — compact chips, one row where
                // they fit (iPad, larger iPhones), stacked
                // title-over-chips where they do not. Shown in
                // every admin state so the header never jumps
                // when the list lands.
                if context.isAdmin {
                    MerchantListHeader(filter: $viewModel.filter)
                } else {
                    Text("Merchants")
                        .font(.largeTitle)
                        .fontWeight(.bold)
                        .foregroundStyle(DesignTokens.ink)
                }
                if !context.isAdmin {
                    // Admin-only (members see nothing, as today):
                    // the chip that reaches here is admin-gated,
                    // so this is only a backstop.
                    Text("Only the admin can manage merchants.")
                        .font(.system(size: 15))
                        .foregroundStyle(DesignTokens.muted)
                } else if viewModel.isLoading {
                    merchantSkeleton
                } else if let loadError = viewModel.loadError {
                    SoftErrorBox(loadError)
                    Button("Try Again") {
                        Task { await viewModel.load() }
                    }
                    .buttonStyle(TertiaryButtonStyle())
                } else if viewModel.entries.isEmpty {
                    Text("No merchants yet.")
                        .font(.system(size: 15))
                        .foregroundStyle(DesignTokens.muted)
                } else {
                    searchField
                    if viewModel.filteredEntries.isEmpty {
                        Text("No merchants match.")
                            .font(.system(size: 15))
                            .foregroundStyle(DesignTokens.muted)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(viewModel.filteredEntries) { entry in
                                merchantRow(entry)
                                if entry.id != viewModel.filteredEntries.last?.id {
                                    Divider()
                                        .padding(.leading, 52)
                                }
                            }
                        }
                        .background(DesignTokens.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(DesignTokens.border, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            .padding([.horizontal, .bottom])
            .padding(.top, 16)
        }
        // Pinned page header (owner, Nov 30, 2026 — whole-app
        // audit): the shared PinnedPageHeader above the ScrollView
        // via safeAreaInset — never as its first row. Built pinned
        // from the start.
        .safeAreaInset(edge: .top) {
            PinnedPageHeader(onBack: onBack)
        }
        .background(DesignTokens.background)
        .task { await viewModel.load() }
        // Edge swipe (owner, Nov 30, 2026 — Abi: swipe-back does
        // nothing on the subpages): a rightward drag from the left
        // edge pops, every time, even over the ScrollView.
        .edgeSwipeBack(onPop: onBack)
        .sheet(isPresented: $editorOpen) {
            MerchantEditorView(viewModel: editorViewModelForSheet)
        }
    }

    /// The editor view model for the sheet (Dec 3, 2026 — M-P15):
    /// never `if let` on the stored view model — the sheet always
    /// has content. The tap sets the view model synchronously
    /// before opening, so this normally just returns it; the
    /// last resort mirrors TransactionActionsSheet: if it is
    /// somehow nil when the sheet builds, build one from the
    /// tapped entry and STORE it, so the sheet never opens blank
    /// — and the editor's own load runs when its entry is set.
    /// (The stored entry is the fallback's source; when no entry
    /// was ever tapped the sheet cannot be open, and the empty
    /// entry below is only a type-level fallback, never shown.)
    private var editorViewModelForSheet: MerchantEditorViewModel {
        if let editorViewModel { return editorViewModel }
        let entry = editorEntry ?? viewModel.entries.first
            ?? MerchantEntry(displayName: "", bankName: "", originalBankName: "", rules: [], aliases: [])
        let created = viewModel.editorViewModel(for: entry)
        editorViewModel = created
        return created
    }

    // MARK: - Search + filters

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DesignTokens.muted)
            TextField("Search merchants", text: $viewModel.searchText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.characters)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(DesignTokens.surface)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Rows

    /// One row per merchant: icon tile, name ALL CAPS, second
    /// line naming what's set. The whole row is the button — it
    /// opens the unified editor pre-filled for that merchant.
    private func merchantRow(_ entry: MerchantEntry) -> some View {
        Button {
            editorEntry = entry
            editorViewModel = viewModel.editorViewModel(for: entry)
            editorOpen = true
        } label: {
            HStack(spacing: 12) {
                TransactionIconView(
                    merchant: entry.bankName,
                    p2pMethod: entry.p2pMethod,
                    cardSuffix: entry.scopeSuffixes?.first,
                    size: 40
                )
                VStack(alignment: .leading, spacing: 2) {
                    // A scoped entry wears its account on the name
                    // line ("INTEREST DEPOSIT ··1005" vs "··1636",
                    // owner, Dec 1, 2026) — two entries with the
                    // same name are distinguishable and never look
                    // like duplicates.
                    Text("\(TransactionFormatting.displayMerchant(entry.displayName))\(entry.scopeLabel.map { " \($0)" } ?? "")")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    Text(entry.detailLine)
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.muted)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DesignTokens.muted)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(TransactionFormatting.displayMerchant(entry.displayName))\(entry.scopeLabel.map { " \($0)" } ?? ""), \(entry.detailLine)")
    }

    /// Skeleton rows while the list loads (owner, Dec 9, 2026 —
    /// six rows left a large empty area below: the live household
    /// has 40+ merchants). A FULL page on first load — ten fills
    /// the viewport on iPhone, sixteen on iPad — the same fix as
    /// the Transactions list (build 47) and Home's Recent list.
    /// On a reload the previous entries are still in memory, so
    /// the skeleton mirrors that count instead, and never shrinks
    /// below the list it is about to replace.
    private var skeletonRowCount: Int {
        Self.skeletonRowCount(
            previousEntryCount: viewModel.entries.count,
            isRegularWidth: horizontalSizeClass == .regular)
    }

    /// Pure skeleton-row rule, unit-tested in
    /// `MerchantListSkeletonTests`: the screen-fill floor (ten on
    /// iPhone, sixteen on iPad) or the previous entry count,
    /// whichever is larger — so the skeleton fills the visible
    /// page on first load and matches the loaded list on a reload.
    static func skeletonRowCount(previousEntryCount: Int, isRegularWidth: Bool) -> Int {
        max(isRegularWidth ? 16 : 10, previousEntryCount)
    }

    /// Skeleton mirroring the list while it loads (the standing
    /// rule: skeletons mirror the loaded page).
    private var merchantSkeleton: some View {
        VStack(spacing: 0) {
            ForEach(0..<skeletonRowCount, id: \.self) { index in
                HStack(spacing: 12) {
                    // Shared shimmer blocks (owner, Dec 14,
                    // 2026): this skeleton was the one place
                    // still drawing static grey rectangles with
                    // fixed 140/90pt bars — no shimmer, and
                    // tiny on a wide screen. Same language as
                    // every other skeleton now, fractional
                    // widths included.
                    SkeletonBlock(width: 40, height: 40, cornerRadius: 8)
                    VStack(alignment: .leading, spacing: 6) {
                        SkeletonTextBar(fraction: 0.55, height: 16, cornerRadius: 5)
                        SkeletonTextBar(fraction: 0.35, height: 12, cornerRadius: 5)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                if index < skeletonRowCount - 1 {
                    Divider()
                        .padding(.leading, 52)
                }
            }
        }
        .background(DesignTokens.surface)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .disabled(true)
    }
}

/// Merchants header (owner, Dec 20, 2026): the title with the
/// four filters beside it, above search — compact chips
/// (13pt, tight padding) so title + filters share one row on
/// iPad and larger iPhones; where they cannot fit (narrow
/// iPhone, large Dynamic Type) ViewThatFits stacks the chips
/// under the title, still above search, never squeezed or
/// wrapping. The four filters (owner, Nov 30, 2026): All /
/// No Rule / No Icon / P2P — no fifth "Needs Review" filter,
/// the Review queue already surfaces the unsure ones.
struct MerchantListHeader: View {
    @Binding var filter: MerchantListViewModel.Filter

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                title
                Spacer(minLength: 0)
                filterChips
            }
            VStack(alignment: .leading, spacing: 8) {
                title
                filterChips
            }
        }
    }

    private var title: some View {
        Text("Merchants")
            .font(.largeTitle)
            .fontWeight(.bold)
            .foregroundStyle(DesignTokens.ink)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var filterChips: some View {
        HStack(spacing: 6) {
            ForEach(MerchantListViewModel.Filter.allCases, id: \.self) { chip in
                Button(chip.rawValue) {
                    filter = chip
                }
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(filter == chip ? DesignTokens.primaryFill : DesignTokens.surface)
                .foregroundStyle(filter == chip ? .white : DesignTokens.ink)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(filter == chip ? Color.clear : DesignTokens.border, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .buttonStyle(.plain)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}
