import SwiftUI
import OnBudgetKit

/// Transaction Actions sheet (CLONE_SPEC §7.4, live.js:3763-3970).
///
/// ONE sheet, no "Other" bucket (build 52, owner Nov 20, 2026 —
/// the flow was "too hard to navigate": row → Actions → Other →
/// Reclassify page, with the same action in two places). Build 54
/// (owner, Nov 21, 2026) splits it into TWO groups, because the
/// most-used actions were buried under the rest of the kinds:
///
/// - Group 1, "How It Counts", always visible: the row's CURRENT
///   category first (marked with a checkmark, not a Button — it is
///   the current state, not an action), then the actions that drive
///   the math, in the brief's order — Purchase, Income, Tzedaka,
///   Edit Merchant (build 64, F-41 — out of "More", at the end
///   of this group). Build 64 (F-33) splits the old seven-row
///   Group 1: Exclude + Delete sit below it, Delete last below
///   its own rule, in its own block — the actions are unchanged,
///   only the grouping. Savings has no actions here any more
///   (owner, Dec 1, 2026 — Savings is a spending fund: tag the
///   row in the Spending Fund picker below instead).
///   Build 63 (Lean): the group renders as a flat list with no
///   "How It Counts" header, and Delete sits last below its own
///   rule, in its own block — the actions are unchanged, only
///   the look.
///   Purchase IS in the list now (it was not, even though the
///   charge IS a purchase). For a kind that lives in Group 2
///   (Transfer, Refund, Payment, Cashback), the current
///   category is prepended to Group 1 marked — the current
///   category is always visible, never hidden in "More".
///
/// Build 62 (owner, Nov 22, 2026 — the Actions options "all look
/// the same"): every row is colour-coded from the transaction
/// colour code with an SF Symbol in a tinted chip, so each option
/// is easy to spot at a glance — Purchase ink, Income deep blue,
/// Tzedaka primary blue, Exclude grey, Delete red. The label
/// names the category; the subline says what it does (owner:
/// "The word should just name the category").
/// - Group 2, "More", collapsed by default behind a "More"
///   disclosure row that expands inline: Transfer, Refund,
///   Payment, Cashback. Fund Charge is gone (owner, Dec 1, 2026 —
///   Counts-as + expense ordering: live has zero fund_charge
///   rows, and the fund tag does that job now). The sheet opens
///   showing only Group 1 + the More row.
/// - Build 64 (C-4, owner Nov 23, 2026): fitted detents, not a
///   full-screen cover (reverses the Nov 17 full-screen rule) —
///   .medium for the list, small for the confirms — with the
///   merchant + amount summary header at the top of every
///   confirm flow.
///
/// Subtitles STAY (owner, Nov 21, 2026 — they help many users).
/// "Tzedaka" IS the Tzedaka reclassify (there is no second
/// Tzedaka row; build 62 dropped the "Mark as" prefix — the label
/// is just the fund name, the subline says what it does). A refund
/// row keeps "Link to Purchase" in Group 1 (it was a TOP action;
/// dropping it would break refund linking). Savings is tagged in
/// the Spending Fund picker below the actions (owner, Dec 1,
/// 2026 — Savings is a spending fund now; the old "Cover with
/// Savings" / "Add to Savings" actions are gone).
///
/// Which actions appear is decided by the `actionGroups` table —
/// the clone uses this exact table (relaxed Nov 8, 2026: Charity
/// is offered on ANY charge; members do not see it at all — owner
/// rule, Nov 13, 2026: the sheet never renders a disabled row,
/// only actions that work). Per-kind applicability follows the
/// build-52 table, reorganised into the two groups (Transfer moves
/// from TOP to "More" for every kind):
///
/// | kind | Admin — Group 1 ("How It Counts" + rest) | Admin — Group 2 (More) | Member |
/// | charge | Purchase (current), Income, Tzedaka, Expense, Split, Edit Merchant; Exclude, Delete | Transfer, Refund, Payment, Cashback | Purchase (current) |
/// | refund | Refund (current), Link to Purchase, Purchase, Income, Edit Merchant; Exclude, Delete | Transfer, Payment, Cashback | — (no actions) |
/// | transfer, payment | current kind, Purchase, Income, Expense, Edit Merchant; Exclude, Delete | the other kinds | — |
/// | cashback | Cashback (current), Purchase, Income, Expense, Edit Merchant; Exclude, Delete | Transfer, Refund, Payment | — |
/// | fund_charge (stale rows only) | Fund Charge (current), Purchase, Income, Expense, Edit Merchant; Exclude, Delete | Transfer, Refund, Payment, Cashback | — |
/// | charity | Tzedaka (current), Purchase, Income, Edit Merchant, Exclude, Delete | — (no More group) | — |
/// | income | Income (current), Purchase, Edit Merchant; Exclude, Delete | Transfer, Refund, Payment, Cashback | — |
/// | other | Other (current), Purchase, Income, Expense, Edit Merchant; Exclude, Delete | Transfer, Refund, Payment, Cashback | — |
///
/// Owner, Dec 1, 2026 (Counts-as + expense ordering): the order
/// is the owner's principle — everyday reclassifications first,
/// then the basic actions (Split, Edit Merchant, Exclude,
/// Delete), then everything extra (the "More" kinds, event-fund
/// tagging — Savings first in the picker). `grouped()`
/// renders the sections in that order; Delete stays last in its
/// own Remove block.
///
/// Sheet header: X close (top-left symbol) on the list flow, back
/// chevron on a sub-flow, title centred (owner, Nov 14, 2026 — the
/// toolbar "Cancel" text truncated to "Ca…" and the NavigationStack
/// root broke fitted sizing, so the sheet rendered tall and mostly
/// empty). The merchant + amount line is bold, the amount in the
/// transaction's colour, with a Divider below it — clearly
/// separated from the action rows. Rows are tappable list rows
/// (label bold + muted sub-line + ›).
///
/// Owner rule (Nov 13, 2026): the sheet never renders a disabled
/// row — only actions that work. A member simply does not see
/// the Tzedaka action (it used to render greyed-out with an
/// "Only the admin can..." subline). The `disabled` flag is gone
/// from SheetAction entirely so the pattern cannot come back. The
/// current-category row is a non-Button indicator, not a disabled
/// button, for the same reason.
///
/// Plus the note under the sheet for transfer/payment/cashback/
/// fund_charge: "This row does not count toward weekly spending."
public struct TransactionActionsSheet: View {
    enum Flow: Equatable {
        case list
        case charityConfirm
        case linkCandidates
        case unlinkConfirm
        case manageRefund
        case manageDestination
        case reclassifyReason(TransactionKind)
        case deleteConfirm
        /// Build 50 (owner, Nov 20, 2026): exclude this row from
        /// the spending math without reclassifying it — the owner
        /// had to misuse "Transfer" to get a row out of the math
        /// because there was no Exclude. Same server call as
        /// Delete → Trash (`exclude_transaction`, restorable),
        /// but labelled for its intent.
        case excludeConfirm
        /// Split this purchase between Spending and Tzedaka
        /// (owner, Dec 1, 2026): the editor, not a confirm.
        case split
    }

    enum ActionKind: Hashable {
        case charity
        case linkRefund
        case manageRefund
        /// Reclassify directly to a kind — the reclassify kinds
        /// sit in this sheet (build 52), so there is no
        /// "Other" bucket and no separate reclassify page.
        case reclassifyTo(TransactionKind)
        /// Build 50: take the row out of the spending math
        /// without reclassifying it.
        case exclude
        /// Build 160 follow-up (owner, Dec 9, 2026 — "Add
        /// restore option instead of exclude again"): a trash
        /// row offers Restore instead of Exclude — it is already
        /// excluded, so Exclude is a dead action. Restoring puts
        /// it back in the spending math via the existing restore
        /// path (`viewModel.restore` → `restoreTransaction`).
        case restore
        case delete
        case rename
        /// Split this purchase between Spending and Tzedaka
        /// (owner, Dec 1, 2026 — Purchases & Tzedaka only).
        case split
    }

    struct SheetAction: Identifiable {
        let id: ActionKind
        let label: String
        let subline: String
        /// Build 54: this row IS the transaction's current
        /// category — rendered as a non-Button indicator with a
        /// checkmark, never a tappable action and never a
        /// greyed-out button (the standing rule forbids those).
        let isCurrent: Bool
        /// Build 62 (owner, Nov 22, 2026 — the options "all look
        /// the same"): the row's colour, from the transaction
        /// colour code — Purchase ink, Income deep blue, Tzedaka
        /// primary blue, Exclude grey, Delete error red, the fund
        /// pair muted slate. The label renders in this colour and
        /// the icon chip is tinted with it, so each option is easy
        /// to spot at a glance. A hex string (not a Color) so the
        /// mapping is unit-testable.
        let colorHex: String
        /// Build 62: the SF Symbol for the row, shown in the
        /// action's colour in a tinted chip — rows are
        /// distinguishable by icon as well as colour.
        let icon: String

        init(id: ActionKind, label: String, subline: String, colorHex: String, icon: String, isCurrent: Bool = false) {
            self.id = id
            self.label = label
            self.subline = subline
            self.colorHex = colorHex
            self.icon = icon
            self.isCurrent = isCurrent
        }
    }

    let transaction: Transaction
    let isAdmin: Bool
    @Bindable var viewModel: TransactionsViewModel
    let onDismiss: () -> Void
    /// Custom fund names (build 37 — fund rename, owner Nov 16,
    /// 2026): the household's `fund_names` map, so the Tzedaka
    /// action label uses the renamed fund's name. [:] means the
    /// defaults.
    let fundNames: [String: String]
    /// Tour state (Dec 17, 2026): the Actions walkthrough steps.
    public var appState: AppViewModel?

    @State private var flow: Flow = .list
    @State private var reclassifyReason: String = ""
    @State private var deleteReason: String = ""
    @State private var deleteReasonError: String?
    @State private var excludeReason: String = ""
    @State private var excludeReasonError: String?
    /// Refund-link picker state (owner, Dec 15, 2026 — search,
    /// Load More over the whole history, Same merchant / All
    /// merchants toggle, exact-amount candidates pinned first).
    /// `linkCandidates` nil = first page still loading;
    /// `linkPageOffset` counts paged rows only (the pinned
    /// exact-amount fetch overlaps and must not shift paging);
    /// `linkSearchCorpus` is the whole-scope fetch search runs
    /// over, loaded once per scope when a query is typed.
    @State private var linkCandidates: [Transaction]?
    @State private var linkScope: RefundLinkCandidates.Scope = .sameMerchant
    @State private var linkQuery: String = ""
    @State private var linkPageOffset: Int = 0
    @State private var linkHasMore: Bool = false
    @State private var linkLoadingMore: Bool = false
    @State private var linkSearchCorpus: [Transaction]?
    @State private var linkSearching: Bool = false
    @State private var linkLoadToken: Int = 0
    @State private var linkedSummary: (merchant: String, amountCents: Int, date: String)?
    /// Build 99 (loading audit): true once the linked-purchase
    /// summary fetch (the sheet's `.task`) has resolved — the
    /// Unlink confirm's message must not swap from its generic
    /// fallback to the specific merchant line after the sheet is
    /// already showing.
    @State private var linkedSummaryLoaded = false
    @State private var manageDebtCents: Int?
    @State private var isWorking: Bool = false
    /// Build 54: whether the "More" group is expanded. The sheet
    /// opens collapsed (Group 1 + the More row only); the toggle
    /// is instant, no animation (standing rule). Fresh per sheet
    /// open — a new sheet instance always starts collapsed.
    @State private var moreExpanded: Bool = false
    /// Measured layout for the list flow (owner, Dec 1, 2026 —
    /// the "More" row was cut off mid-row at the sheet's bottom
    /// edge with no sign more options exist): the first detent is
    /// measured from the real layout, not a fixed fraction — tall
    /// enough to show the "More" header fully, plus a peek of
    /// what follows. Same PreferenceKey measuring pattern as the
    /// merchant editor's fitted sheet. All 0 until the first
    /// layout pass, so the detent falls back to .fraction(0.8)
    /// until then.
    @State private var listHeaderHeight: CGFloat = 0
    @State private var listContentHeight: CGFloat = 0
    /// The "More" header row's bottom edge, within the scroll
    /// content — 0 when this sheet has no More group (member
    /// view, charity rows), so the measured detent never
    /// applies there.
    @State private var moreBottomY: CGFloat = 0
    /// The scroll content's bottom edge in the ScrollView's own
    /// space, and the ScrollView's height — the bottom fade shows
    /// exactly while the content extends past the viewport (more
    /// below), and vanishes at the bottom.
    @State private var contentBottomY: CGFloat = 0
    @State private var scrollViewportHeight: CGFloat = 0
    /// The sheet's bottom safe-area inset (home-indicator zone):
    /// the root VStack's bottom padding sits inside the safe
    /// area, so the detent must include it or the last visible
    /// row is short by exactly this much.
    @State private var bottomSafeInset: CGFloat = 0
    /// The unified merchant editor (owner, Nov 30, 2026 —
    /// Merchants redesign): "Edit Merchant" opens it over this
    /// sheet, pre-filled for this row.
    @State private var merchantEditorViewModel: MerchantEditorViewModel?
    @State private var showMerchantEditor = false
    /// Split editor (owner, Dec 1, 2026; Exclude added Dec 14):
    /// the Tzedaka and Exclude amounts the user types — Spending
    /// is always the remainder, so the parts can never over-split
    /// and always sum exactly to the charge.
    @State private var splitTzedakaAmount: String = ""
    @State private var splitExcludeAmount: String = ""
    @State private var splitError: String?

    public init(
        transaction: Transaction,
        isAdmin: Bool,
        viewModel: TransactionsViewModel,
        fundNames: [String: String] = [:],
        appState: AppViewModel? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.transaction = transaction
        self.isAdmin = isAdmin
        self.viewModel = viewModel
        self.fundNames = fundNames
        self.appState = appState
        self.onDismiss = onDismiss
    }

    /// The tour is walking this sheet (Dec 17, 2026): it
    /// opens EXPANDED full size and carries the overlay.
    private var isTourSheet: Bool {
        appState?.tour.isActive == true && appState?.tour.currentStep.sheet == .actions
    }

    /// The charity display name (build 37 — fund rename): the
    /// custom name when stored, else the default.
    private var charityName: String { FundSectionID.charity.displayName(customNames: fundNames) }

    /// The Extra Spending display name: the household's custom
    /// fund name when stored ("Extra Spending"), else the
    /// savings fund row's own name, else the default.
    private var extraFundName: String {
        if let custom = fundNames[FundSectionID.fund.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return viewModel.savingsFund?.name ?? FundSectionID.fund.displayName(customNames: fundNames)
    }

    /// The Extra Spending row's subline (owner, Dec 20, 2026 —
    /// WHITE HOUSE $113.88): balance and shortfall in plain
    /// words, ALWAYS — an insufficient cap never hides the
    /// option. Static + pure so the wording is unit-testable.
    /// `remainingCents` nil = balance not loaded yet: the plain
    /// what-it-does line, never a made-up $0.
    static func extraSpendingSubline(amountCents: Int, remainingCents: Int?, isCurrent: Bool) -> String {
        if isCurrent { return "Current — against the fund, not spending" }
        guard let remainingCents else { return "Against the fund, not spending" }
        if amountCents > remainingCents {
            return "\(MoneyFormat.formatCents(remainingCents)) left · \(MoneyFormat.formatCents(amountCents - remainingCents)) short"
        }
        return "\(MoneyFormat.formatCents(remainingCents)) left"
    }

    /// Whether the Spending Fund section shows (owner, Dec 20,
    /// 2026): every admin purchase — including an EXCLUDED one
    /// (tagging restores it; excluding was the workaround when
    /// no label showed) and including when the household has
    /// no savings fund row yet or the cap is short. Only a
    /// reversed or auto-merged shell row has no fund choice.
    /// Static + pure so the rule is unit-testable.
    static func showsSpendingFundSection(isAdmin: Bool, kind: TransactionKind, state: TransactionState, isAutoMergedShell: Bool) -> Bool {
        isAdmin && kind == .charge && state != .reversed && !isAutoMergedShell
    }

    // MARK: - Action table (build 54 — two groups, no "Other")

    /// One group in the single Actions sheet: Group 1 ("How It
    /// Counts", always visible) and Group 2 ("More", collapsed
    /// behind a disclosure row by default, expands inline).
    private struct ActionGroup {
        let label: String?
        let isMore: Bool
        let actions: [SheetAction]

        init(label: String?, actions: [SheetAction], isMore: Bool = false) {
            self.label = label
            self.isMore = isMore
            self.actions = actions
        }
    }

    /// Whether "Split" is offered for this row (owner, Dec 1,
    /// 2026 — Purchases & Tzedaka only): admin only, a charge of
    /// more than 1¢ (a 1¢ charge has no two positive parts), and
    /// a live row — never a reversed or trashed one. Members and
    /// income rows never see it (the sheet never renders a row
    /// that cannot work, owner rule Nov 13, 2026).
    private var canSplit: Bool {
        guard isAdmin else { return false }
        guard transaction.kind == .charge, transaction.amountCents > 1 else { return false }
        guard transaction.state != .reversed && !transaction.isInTrash else { return false }
        return true
    }

    /// The "Split" row (owner, Dec 1, 2026): when the row is
    /// already split, the subline names the parts — otherwise it
    /// says what splitting does.
    private var splitAction: SheetAction? {
        guard canSplit else { return nil }
        let parts = viewModel.splitParts(for: transaction)
        let subline: String
        if parts.isEmpty {
            subline = "Part Spending, Tzedaka or Exclude"
        } else {
            subline = parts.map { "\(MoneyFormat.formatCents($0.amountCents)) \($0.destination.label)" }
                .joined(separator: " · ")
        }
        return SheetAction(id: .split, label: "Split", subline: subline, colorHex: DesignTokens.inkHex, icon: "square.split.2x1")
    }

    /// The plain label for a reclassify kind. Build 62: a charge
    /// is "Purchase", not "Spending" (owner, Nov 22, 2026 —
    /// "change spending to purchase"), and charity is just the
    /// fund name (owner: "just plain tzedaka"). The label names
    /// the category; the subline says what it does. Static + pure
    /// (the charity display name is passed in) so the mapping is
    /// unit-testable.
    static func kindLabel(_ kind: TransactionKind, charityName: String) -> String {
        switch kind {
        case .charge: return "Purchase"
        case .refund: return "Refund"
        case .fundCharge: return "Fund Charge"
        case .transfer: return "Transfer"
        case .payment: return "Payment"
        case .cashback: return "Cashback"
        case .income: return "Income"
        case .charity: return charityName
        case .expense: return "Expense"
        case .other: return "Other"
        }
    }

    /// The colour + SF Symbol for one kind. Build 62 (owner Nov 22,
    /// 2026 — the Actions options "all look the same") colour-coded
    /// the options by category; build 69 (owner, Nov 24, 2026 —
    /// "the delete can stay red") reverses that — ALL Actions sheet
    /// options are one neutral ink. Income and Tzedaka no longer
    /// render in blue, which made them stand out for no good
    /// reason; the ONLY colour that stands out is Delete, which
    /// stays red (set where the Delete action is built, not here).
    /// The icons stay distinct per kind, so every option is still
    /// spottable by icon. A hex string (not a Color) so the
    /// mapping is unit-testable. This is the ACTIONS SHEET only —
    /// the transaction-list colour rule (Income deep blue,
    /// Spending ink, Charity primary blue, Excluded grey) is
    /// unchanged.
    static func kindStyle(_ kind: TransactionKind) -> (colorHex: String, icon: String) {
        switch kind {
        case .charge: return (DesignTokens.inkHex, "bag")
        case .income: return (DesignTokens.inkHex, "arrow.down.left")
        case .charity: return (DesignTokens.inkHex, "heart")
        case .refund: return (DesignTokens.inkHex, "arrow.uturn.left")
        case .transfer: return (DesignTokens.inkHex, "arrow.left.arrow.right")
        case .fundCharge: return (DesignTokens.inkHex, "banknote")
        case .payment: return (DesignTokens.inkHex, "creditcard")
        case .cashback: return (DesignTokens.inkHex, "dollarsign.circle")
        case .expense: return (DesignTokens.inkHex, "house")
        case .other: return (DesignTokens.inkHex, "ellipsis.circle")
        }
    }

    /// The one-line plain-English subline for a reclassify kind.
    /// Static + pure so it is unit-testable alongside the label.
    static func kindSubline(_ kind: TransactionKind) -> String {
        switch kind {
        case .charge: return "Count it as a purchase"
        case .refund: return "Count it as a refund"
        case .fundCharge: return "Count it as a fund charge"
        case .transfer: return "Between accounts, not spending"
        case .payment: return "Count it as a card payment"
        case .cashback: return "Count it as cash back"
        case .income: return "Count it as money in"
        case .charity: return "Count it as a charity gift"
        case .expense: return "A recurring living cost"
        case .other: return "Count it as something else"
        }
    }

    /// Which of Exclude/Restore a row offers (owner, Dec 9, 2026 —
    /// "Add restore option instead of exclude again"): a trash row
    /// offers Restore — it is already excluded, so Exclude is a
    /// dead action; a live row offers Exclude. Static + pure so it
    /// is unit-testable; `actionGroups` uses it as the single
    /// source for the swap, so the action list can never offer
    /// both or neither.
    static func removeActionId(for transaction: Transaction) -> ActionKind? {
        // Auto-merged email shell (owner, Dec 14, 2026):
        // neither Restore (would double-count) nor Exclude
        // (already out of the math) — no remove action at all.
        if transaction.isAutoMergedShell { return nil }
        return transaction.isInTrash ? .restore : .exclude
    }

    /// The Restore action (owner, Dec 9, 2026): label "Restore",
    /// standard ink — never destructive red, since restoring is
    /// not destructive. Static so its styling is unit-testable
    /// alongside the decision above.
    static func restoreAction() -> SheetAction {
        SheetAction(id: .restore, label: "Restore", subline: "Puts it back in the spending math", colorHex: DesignTokens.inkHex, icon: "arrow.counterclockwise")
    }

    /// Build 64 (F-33/F-41): split the old Group 1 into its
    /// sections — "How It Counts" (the math-driving reclassifies
    /// and Link) and "Remove" (Exclude + Delete, build 75 —
    /// their own subheader, so the destructive rows read as
    /// their own group instead of a continuation).
    /// The split is by action id, so the per-kind tables
    /// in `actionGroups` stay as they were; only the grouping
    /// changes. A group with a label renders a small section
    /// header above its rows (see `listContent`); the counting
    /// group keeps the flat build-63 look with no header.
    /// Restore is deliberately NOT in `restIds` — it is not a
    /// removal, so it renders with the basic actions, not under
    /// the "Remove" header; only Delete stays there.
    /// Edit Merchant (F-41) arrives here already appended to
    /// `group1` — it moved out of "More" into Group 1, at the end
    /// of the counting rows, because it is the most-used typing
    /// action and was the hardest to reach.
    /// Owner, Dec 1, 2026 (Counts-as + expense ordering): the
    /// sections render in the owner's order — everyday
    /// reclassifications first, then the basic actions (Split,
    /// Edit Merchant, Exclude, Delete), then everything extra
    /// (the "More" kinds, event-fund tagging — Savings first
    /// in the picker). `grouped()` renders the sections in
    /// that order; Delete stays last in its own Remove block.
    private func grouped(_ group1: [SheetAction], more: [SheetAction]) -> [ActionGroup] {
        let restIds: Set<ActionKind> = [.exclude, .delete]
        let counting = group1.filter { !restIds.contains($0.id) }
        let rest = group1.filter { restIds.contains($0.id) }
        var groups: [ActionGroup] = []
        if !counting.isEmpty { groups.append(ActionGroup(label: nil, actions: counting)) }
        if !rest.isEmpty { groups.append(ActionGroup(label: "Remove", actions: rest)) }
        if !more.isEmpty { groups.append(ActionGroup(label: nil, actions: more, isMore: true)) }
        return groups
    }

    private var actionGroups: [ActionGroup] {
        let isVerified = transaction.state == .verified
        // Charity hint (owner, Dec 20, 2026): a CHARIDY row is
        // very likely a gift, so the Tzedaka action says so —
        // a hint only. Nothing reclassifies on its own; the
        // owner's tap is still the decision, and an uncertain
        // name hints nothing.
        let charityHint = transaction.kind == .charge
            ? MerchantNameCleaning.charityHint(for: transaction.merchant)
            : nil
        let charitySubline = charityHint != nil
            ? "Looks like \(charityName) — tap to count as a gift"
            : (isVerified
                ? "Counts as a gift, out of spending"
                : "Counts as a charity gift")
        let deleteSubline = transaction.source == .manual
            ? "Permanently deletes this row"
            : "Moves this row to the Trash"
        // Build 69 (owner, Nov 24, 2026): every Actions sheet
        // option is one neutral ink — only Delete stands out, in
        // the standard destructive red. (Rename and Exclude were
        // muted/slate before; Tzedaka was primary blue; Link to
        // Purchase was deep blue — all ink now.)
        let rename = SheetAction(id: .rename, label: "Edit Merchant", subline: "Name, icon, and payment method", colorHex: DesignTokens.inkHex, icon: "pencil")
        let delete = SheetAction(id: .delete, label: "Delete", subline: deleteSubline, colorHex: DesignTokens.errorTextHex, icon: "trash")
        let exclude = SheetAction(id: .exclude, label: "Exclude", subline: "Takes it out of the spending math", colorHex: DesignTokens.inkHex, icon: "eye.slash")
        let restore = Self.restoreAction()
        /// Owner, Dec 9, 2026 — a trash row offers Restore
        /// instead of Exclude (see `removeActionId`): the one
        /// swap, used by every kind table below, so no table can
        /// offer the dead Exclude on a trash row.
        let removeAction: SheetAction? = Self.removeActionId(for: transaction).map {
            $0 == .restore ? restore : exclude
        }
        let charity = SheetAction(id: .charity, label: charityName, subline: charitySubline, colorHex: DesignTokens.inkHex, icon: "heart")

        /// A reclassify row for a kind — nil when it IS the row's
        /// current kind (reclassifying to what it already is is
        /// not an action). Tzedaka is never a reclassify row here:
        /// it is the top Tzedaka action.
        func reclassify(_ kind: TransactionKind) -> SheetAction? {
            guard kind != transaction.kind else { return nil }
            let style = Self.kindStyle(kind)
            return SheetAction(id: .reclassifyTo(kind), label: Self.kindLabel(kind, charityName: charityName), subline: Self.kindSubline(kind), colorHex: style.colorHex, icon: style.icon)
        }

        /// The row's CURRENT category (build 54): always first in
        /// Group 1, marked with a checkmark, not a Button — it is
        /// the current state, not an action. Purchase is in the
        /// list now (it was not, even though the charge IS a
        /// purchase). For a kind that lives in Group 2 (Transfer,
        /// Refund, Payment, Cashback), the current category is
        /// prepended to Group 1 marked — the current category is
        /// always visible, never hidden in "More".
        func current() -> SheetAction {
            let style = Self.kindStyle(transaction.kind)
            switch transaction.kind {
            case .charity:
                return SheetAction(id: .charity, label: charityName, subline: "Current category", colorHex: style.colorHex, icon: style.icon, isCurrent: true)
            default:
                // Owner, Dec 1, 2026 — the checked Expense row is
                // tappable and opens the expense editor, so its
                // subline says what tapping does instead of just
                // marking it current. Every other kind stays a
                // plain "Current category" indicator.
                let subline = transaction.kind == .expense
                    ? "Tap to edit this expense"
                    : "Current category"
                return SheetAction(id: .reclassifyTo(transaction.kind), label: Self.kindLabel(transaction.kind, charityName: charityName), subline: subline, colorHex: style.colorHex, icon: style.icon, isCurrent: true)
            }
        }

        switch transaction.kind {
        case .charge:
            if isAdmin {
                var group1 = [current()]
                group1 += [reclassify(.income)].compactMap { $0 }
                group1.append(charity)
                // Build 67 (owner, Nov 23, 2026): Expense sits in
                // Group 1 right after Tzedaka — it is a counting
                // choice (out of weekly spending, into the fixed
                // expenses), not a "More" afterthought.
                group1 += [reclassify(.expense)].compactMap { $0 }
                // Split (owner, Dec 1, 2026): a counting choice —
                // part of the purchase counts as Tzedaka — so it
                // sits in Group 1 with the other counting rows.
                if let split = splitAction { group1.append(split) }
                if let removeAction { group1.append(removeAction) }
                group1.append(delete)
                let group2 = [reclassify(.transfer), reclassify(.refund), reclassify(.payment), reclassify(.cashback)].compactMap { $0 }
                return grouped(group1 + [rename], more: group2)
            }
            // Owner rule (Nov 13, 2026): no disabled rows — a
            // member simply does not see the Tzedaka action.
            return grouped([current()], more: [])
        case .expense:
            // Build 67: a row already tagged as an Expense — the
            // current category is Expense (marked), and it can be
            // corrected back to a Purchase or Income, or excluded
            // / deleted. No Tzedaka or fund actions: an expense is
            // a fixed living cost, not a charge to cover or a gift
            // to mark — reclassify to Purchase first, then use
            // those actions. Removing the expense (back to a
            // purchase) also lives in the expense editor.
            guard isAdmin else { return [] }
            var expenseGroup1 = [current()]
            expenseGroup1 += [reclassify(.charge), reclassify(.income)].compactMap { $0 }
            if let removeAction { expenseGroup1.append(removeAction) }
            expenseGroup1.append(delete)
            return grouped(expenseGroup1 + [rename], more: [])
        case .refund:
            guard isAdmin else { return [] }
            let linkSubline = transaction.originalPurchaseId != nil
                ? "Linked to a purchase"
                : (viewModel.refundDestinationLabel(for: transaction) ?? "Not linked yet")
            let link = SheetAction(id: .manageRefund, label: "Manage Refund", subline: linkSubline, colorHex: DesignTokens.inkHex, icon: "arrow.uturn.left")
            var group1 = [current(), link]
            group1 += [reclassify(.charge), reclassify(.income)].compactMap { $0 }
            if let removeAction { group1.append(removeAction) }
            group1.append(delete)
            let group2 = [reclassify(.transfer), reclassify(.payment), reclassify(.cashback)].compactMap { $0 }
            return grouped(group1 + [rename], more: group2)
        case .transfer, .payment, .cashback:
            guard isAdmin else { return [] }
            var group1 = [current()]
            group1 += [reclassify(.charge), reclassify(.income), reclassify(.expense)].compactMap { $0 }
            if let removeAction { group1.append(removeAction) }
            group1.append(delete)
            let group2 = [reclassify(.transfer), reclassify(.refund), reclassify(.payment), reclassify(.cashback)].compactMap { $0 }
            return grouped(group1 + [rename], more: group2)
        case .fundCharge:
            // Stale rows only (owner, Dec 1, 2026 — Fund Charge is
            // offered nowhere any more): a fund_charge row can
            // still be corrected back to a Purchase, Income or
            // Expense, or excluded / deleted — it just never offers
            // Fund Charge as a destination again.
            guard isAdmin else { return [] }
            var fundChargeGroup1 = [current()]
            fundChargeGroup1 += [reclassify(.charge), reclassify(.income), reclassify(.expense)].compactMap { $0 }
            if let removeAction { fundChargeGroup1.append(removeAction) }
            fundChargeGroup1.append(delete)
            let fundChargeGroup2 = [reclassify(.transfer), reclassify(.refund), reclassify(.payment), reclassify(.cashback)].compactMap { $0 }
            return grouped(fundChargeGroup1 + [rename], more: fundChargeGroup2)
        case .charity:
            // Build 62 (owner, Nov 22, 2026 — "Why shouldn't you
            // be able to reclassify it?"): a charity row can be
            // reclassified to Purchase or Income, and excluded —
            // so a misclassified gift can be corrected in-app
            // instead of only deleted. The backend already
            // reverses the charity accrual on reclassify (trigger
            // v4), and the reclassify flow requires a reason
            // (audited), so no server change is needed.
            guard isAdmin else { return [] }
            var group1 = [current()]
            group1 += [reclassify(.charge), reclassify(.income)].compactMap { $0 }
            if let removeAction { group1.append(removeAction) }
            group1.append(delete)
            return grouped(group1 + [rename], more: [])
        case .income:
            guard isAdmin else { return [] }
            var incomeGroup1 = [current()]
            // For an income row reclassify(.income) is nil (it is
            // the current kind). No Expense here: an expense is
            // money out, and an income row is money in.
            incomeGroup1 += [reclassify(.charge), reclassify(.income)].compactMap { $0 }
            if let removeAction { incomeGroup1.append(removeAction) }
            incomeGroup1.append(delete)
            let incomeGroup2 = [reclassify(.transfer), reclassify(.refund), reclassify(.payment), reclassify(.cashback)].compactMap { $0 }
            return grouped(incomeGroup1 + [rename], more: incomeGroup2)
        case .other:
            guard isAdmin else { return [] }
            var otherGroup1 = [current()]
            // An unclassified row can be a recurring living cost —
            // Expense is offered here (unlike Income, where money
            // in can never be an expense).
            otherGroup1 += [reclassify(.charge), reclassify(.income), reclassify(.expense)].compactMap { $0 }
            if let removeAction { otherGroup1.append(removeAction) }
            otherGroup1.append(delete)
            let otherGroup2 = [reclassify(.transfer), reclassify(.refund), reclassify(.payment), reclassify(.cashback)].compactMap { $0 }
            return grouped(otherGroup1 + [rename], more: otherGroup2)
        }
    }

    var showsNonCountingNote: Bool {
        switch transaction.kind {
        case .transfer, .payment, .cashback, .fundCharge: return true
        default: return false
        }
    }

    /// Event funds (owner, Nov 28, 2026 — core): a purchase can be
    /// tagged to an active event fund from this sheet — admin only,
    /// charge rows only, live rows only. The section shows whenever
    /// there is a fund to pick, or the row is already tagged (so
    /// it can be moved back to regular spending even after its
    /// fund ended — the fund list then offers only the "Regular
    /// Spending" row). Savings is first in the picker (owner,
    /// Dec 1, 2026 — Savings is a spending fund now).
    private var showEventFundSection: Bool {
        Self.showsSpendingFundSection(
            isAdmin: isAdmin, kind: transaction.kind,
            state: transaction.state, isAutoMergedShell: transaction.isAutoMergedShell)
    }

    /// One event-fund row in the section below: the fund name, what
    /// it does ("Counts against the fund, not weekly spending"), and
    /// a checkmark when this row is already on that fund. Tapping a
    /// fund tags the row at once (optimistic, like reclassify —
    /// the sheet dismisses and the toast confirms); tapping
    /// "Regular Spending" untags it.
    @ViewBuilder
    private func eventFundRow(fund: EventFund?, isCurrent: Bool, labelOverride: String? = nil, sublineOverride: String? = nil) -> some View {
        let label = labelOverride ?? fund?.name ?? "Regular Spending"
        let subline = sublineOverride ?? (fund == nil
            ? "Counts against weekly spending"
            : "Against the fund, not spending")
        let chip = ZStack {
            RoundedRectangle(cornerRadius: 7)
                .fill(DesignTokens.ink.opacity(0.12))
                .frame(width: 30, height: 30)
            Image(systemName: fund == nil ? "bag" : "calendar")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
        }
        if isCurrent {
            HStack(spacing: 12) {
                chip
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                        // Owner, Dec 1, 2026 (button hard rule):
                        // the fund name must stay on one line —
                        // shrinks a little instead of wrapping or
                        // clipping.
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(subline)
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.muted)
                        // Owner, Dec 1, 2026 (one-line rule): the
                        // wording is shortened to fit; this keeps
                        // it on one line even for a long fund name.
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                Spacer()
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.primary)
            }
            .padding(.vertical, 12)
        } else {
            Button {
                Task {
                    // A refused tag (Extra Spending guard) returns
                    // false and the sheet stays open; a tagged row
                    // dismisses at once (the tag is optimistic).
                    if await viewModel.setTransactionEventFund(transaction, to: fund) {
                        onDismiss()
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    chip
                    VStack(alignment: .leading, spacing: 2) {
                        Text(label)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(DesignTokens.ink)
                            // Owner, Dec 1, 2026 (button hard
                            // rule): one line, shrinking a little
                            // for a long fund name — never wrapping
                            // or clipping (see above).
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text(subline)
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                            // Owner, Dec 1, 2026 (one-line rule):
                            // shortened to fit; stays on one line
                            // even for a long fund name.
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    /// Resolves an action's `colorHex` to the adaptive Color it
    /// renders as. The hex strings stay the unit-testable mapping
    /// (build 62), but `Color(hex:)` is a FIXED colour — in Dark
    /// Mode the ink hex (#0f172a) on the dark sheet surface is
    /// unreadable (owner, Nov 29, 2026 — the Actions labels and
    /// icons could not be read). The adaptive tokens resolve to
    /// the light hex in Light Mode and the dark hex in Dark Mode,
    /// so Light Mode is unchanged and Dark Mode reads. Delete
    /// stays red — the adaptive error text is #dc2626 in Light
    /// Mode and a lighter #f87171 in Dark Mode.
    private static func actionColor(_ hex: String) -> Color {
        switch hex {
        case DesignTokens.inkHex: return DesignTokens.ink
        case DesignTokens.errorTextHex: return DesignTokens.errorText
        case DesignTokens.actionSlateHex: return DesignTokens.actionSlate
        default: return Color(hex: hex)
        }
    }

    /// The "Event Fund" section of the list flow (see
    /// `showEventFundSection`): Savings first, then the active
    /// event funds, then "Regular Spending" when the row is
    /// tagged. Its own small muted header — it reads as its
    /// own group instead of a continuation of the counting rows.
    @ViewBuilder
    private var eventFundSection: some View {
        if showEventFundSection {
            VStack(alignment: .leading, spacing: 6) {
                Text("Spending Fund")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DesignTokens.muted)
                VStack(spacing: 0) {
                    // Extra Spending FIRST and ALWAYS (owner,
                    // Dec 20, 2026): even when the cap is short
                    // (balance + shortfall in the subline), even
                    // on an excluded row, and even when the
                    // household's savings fund row is missing —
                    // the option is never hidden.
                    let savings = viewModel.savingsFund
                    let isExtraCurrent = savings != nil && transaction.eventFundId == savings?.id
                    if let savings {
                        eventFundRow(
                            fund: savings, isCurrent: isExtraCurrent,
                            labelOverride: extraFundName,
                            sublineOverride: Self.extraSpendingSubline(
                                amountCents: transaction.amountCents,
                                remainingCents: viewModel.extraSpendingRemainingCents,
                                isCurrent: isExtraCurrent))
                    } else {
                        Button {
                            viewModel.extraSpendingUnavailableTap(transaction, fundName: extraFundName)
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(DesignTokens.ink.opacity(0.12))
                                        .frame(width: 30, height: 30)
                                    Image(systemName: "calendar")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(DesignTokens.ink)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(extraFundName)
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundStyle(DesignTokens.ink)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                    Text(Self.extraSpendingSubline(
                                        amountCents: transaction.amountCents,
                                        remainingCents: viewModel.extraSpendingRemainingCents,
                                        isCurrent: false))
                                        .font(.system(size: 14))
                                        .foregroundStyle(DesignTokens.muted)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(DesignTokens.muted)
                            }
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    let funds = viewModel.activeEventFunds
                    ForEach(funds) { fund in
                        Divider()
                        eventFundRow(fund: fund, isCurrent: transaction.eventFundId == fund.id)
                    }
                    if transaction.eventFundId != nil {
                        Divider()
                        eventFundRow(fund: nil, isCurrent: false)
                    }
                }
            }
            // Walkthrough anchor (Dec 17, 2026): Tag It to a Fund.
            .tourAnchor(.actionsTagFund, tour: appState?.tour)
            .id(TourAnchor.actionsTagFund)
        }
    }

    // MARK: - Body

    /// Build 75 (owner, Nov 25, 2026 — Actions sheet header):
    /// the merchant + amount IS the header — icon + name +
    /// amount as ONE unit, the amount directly beside the name
    /// (never stranded in the far corner), X to close at top
    /// left (the same 44pt tap target as SheetHeader's X).
    /// The swipe-right-to-dismiss comes from here (the list
    /// flow no longer uses SheetHeader, which used to supply
    /// it) — swipe behaves exactly like the X.
    private var listHeader: some View {
        let amount = TransactionFormatting.amountDisplay(for: transaction)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button(action: { onDismiss() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.mid)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                TransactionIconView(
                    merchant: transaction.merchant,
                    isBankRow: transaction.kind == .transfer || transaction.kind == .payment,
                    p2pMethod: transaction.p2pMethod,
                    plaidLogoURL: transaction.plaidLogoURL,
                    // Dec 3, 2026 — T-18: the card suffix lets a
                    // scoped rule's icon apply only to rows on a
                    // picked account — the main list passes it, and
                    // this header did not, so scoped icons fell
                    // back to the monogram here.
                    cardSuffix: transaction.cardSuffix,
                    size: 34
                )
                Text(TransactionFormatting.rowTitle(for: transaction, rules: viewModel.merchantRules, aliases: viewModel.merchantAliases))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
                    // Owner, Dec 1, 2026 (one-line rule): a long
                    // name shrinks a little instead of clipping.
                    .minimumScaleFactor(0.7)
                Text(amount.text)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(amount.color)
                Spacer()
            }
            Divider()
                .padding(.top, 12)
        }
        .sheetSwipeBack()
    }

    /// Build 64 (C-4): the merchant + amount summary header —
    /// at the top of EVERY sub-flow, so a short confirm never
    /// ends at 1/4 screen with no context for what it is
    /// confirming. Build 75: the same compact unit as the list
    /// header — icon + name + amount together, amount beside
    /// the name, never stranded in the far corner.
    private var summaryHeader: some View {
        let amount = TransactionFormatting.amountDisplay(for: transaction)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                TransactionIconView(
                    merchant: transaction.merchant,
                    isBankRow: transaction.kind == .transfer || transaction.kind == .payment,
                    p2pMethod: transaction.p2pMethod,
                    plaidLogoURL: transaction.plaidLogoURL,
                    // Dec 3, 2026 — T-18: the card suffix lets a
                    // scoped rule's icon apply only to rows on a
                    // picked account (same as the list header).
                    cardSuffix: transaction.cardSuffix,
                    size: 34
                )
                Text(TransactionFormatting.rowTitle(for: transaction, rules: viewModel.merchantRules, aliases: viewModel.merchantAliases))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
                    // Owner, Dec 1, 2026 (one-line rule): a long
                    // name shrinks a little instead of clipping.
                    .minimumScaleFactor(0.7)
                Text(amount.text)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(amount.color)
                Spacer()
            }
            Divider()
                .padding(.top, 12)
        }
    }

    /// Build 64 (C-4): fitted detents, not a full-screen cover
    /// (reverses the Nov 17 full-screen rule, build 43 item 17).
    /// The list opens tall enough to show Group 1 + the whole
    /// "More" row (owner, Nov 27, 2026 — item 7); the confirm
    /// flows are small (sized to their content, build 74 — see
    /// `isConfirmFlow`); the taller flows (Rename, Link) get
    /// .medium. iPad: the 600pt frame (regular size class) keeps
    /// the sheet a centred card, never full-width or awkwardly
    /// small — the build-42 detents were the version that did
    /// not work well, so the width is pinned and the heights
    /// come from the detents, not from the content.
    private var sheetDetents: Set<PresentationDetent> {
        switch flow {
        case .list:
            // Owner, Nov 27, 2026 (item 7): at .medium the "More"
            // disclosure row sat below the fold, cut off mid-row
            // with no sign more options exist. Group 1 (7 rows) +
            // the More row + header is ~520pt: .fraction(0.8) is
            // ~534pt on the smallest iPhone (SE) and ~675pt on
            // iPhone 14, so the More row is fully visible on open
            // without going full-screen .large — .large stays the
            // second detent for the expanded More group.
            // Owner, Dec 1, 2026: that fixed fraction stopped
            // working — Split added a row and the event-fund
            // section grew, so "More" was cut off mid-row again.
            // The first detent is now MEASURED (see
            // `listFirstDetent`); .fraction(0.8) is only the
            // fallback until the first layout pass measures it.
            if let first = listFirstDetent {
                return [first, .large]
            }
            return [.fraction(0.8), .large]
        case .linkCandidates:
            return [.medium, .large]
        default:
            return [.fraction(0.45), .medium]
        }
    }

    /// The list flow's first detent, measured from the real
    /// layout (owner, Dec 1, 2026 — "More" cut off mid-row):
    /// - the whole list fits → the sheet sizes to its content
    ///   (no overflow, so no fade either);
    /// - it overflows → tall enough to show the "More" header
    ///   fully, plus a peek of what follows, so the bottom fade
    ///   reads as "more below" instead of "the sheet ends here".
    /// Expanding More grows the detent the same way (the fitted
    /// height now includes the expanded rows), capped at 92% of
    /// the screen — the same cap as the merchant editor — so the
    /// sheet never runs off-screen. Nil until every part is
    /// measured, or while More is expanded past the cap (the
    /// caller then falls back to the fixed fractions). On the
    /// smallest phones the through-More height can exceed the
    /// cap, so "More" is as visible as it can be there and the
    /// fade is the signal — it cannot be fully visible on open
    /// on a 667pt screen when the rows above it already fill
    /// one.
    private var listFirstDetent: PresentationDetent? {
        guard flow == .list,
              listHeaderHeight > 0, listContentHeight > 0 else { return nil }
        let screenHeight = UIScreen.main.bounds.height
        guard screenHeight > 0 else { return nil }
        // Root chrome: 16pt padding top + header + 16pt spacing
        // + 16pt padding bottom + the bottom safe-area inset
        // (the root's bottom padding sits inside the safe area).
        let chrome = listHeaderHeight + 48 + bottomSafeInset
        let fitted = chrome + listContentHeight
        let cap = screenHeight * 0.92
        if fitted <= cap { return .height(fitted) }
        // Overflowing, collapsed: through the "More" header plus
        // a peek of the next section. No More group (member /
        // charity) → the cap; those sheets are short in practice
        // and the cap only bites on the smallest screens.
        guard !moreExpanded, moreBottomY > 0 else { return .height(cap) }
        return .height(min(chrome + moreBottomY + Self.morePeek, cap))
    }

    /// How much of the section below "More" the collapsed sheet
    /// shows: more than the fade is tall, so the "More" header
    /// itself is never dimmed by it.
    private static let morePeek: CGFloat = 56
    /// The bottom fade's height: tall enough to read as a scroll
    /// signal, short enough to leave the peek visible above it.
    private static let moreFadeHeight: CGFloat = 48

    /// Whether there is more list content below the fold — the
    /// bottom fade shows exactly then, and vanishes at the
    /// bottom. A static gradient, not an animated fade: the
    /// no-fade rule is about motion (expand/collapse, toasts);
    /// this is a scroll affordance that appears and disappears
    /// instantly with the scroll position, like the More toggle.
    private var hasMoreBelow: Bool {
        guard flow == .list else { return false }
        return contentBottomY > scrollViewportHeight + 1
    }

    /// Build 74 (B12): the short confirm flows size to their
    /// content (.presentationSizing(.fitted)) instead of opening
    /// in a half-empty 0.45 sheet; the long flows (list, link
    /// candidates) keep their detents.
    private var isConfirmFlow: Bool {
        switch flow {
        case .list, .linkCandidates:
            return false
        default:
            return true
        }
    }

    /// The scrolling flow content, extracted so the body
    /// expression stays type-checkable (Dec 17, 2026 — the
    /// tour scroll wiring pushed it over the limit).
    private var flowScrollView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                switch flow {
                case .list: listContent
                case .charityConfirm: charityConfirmContent
                case .linkCandidates: linkCandidatesContent
                case .unlinkConfirm: unlinkConfirmContent
                case .manageRefund: manageRefundContent
                case .manageDestination: manageDestinationContent
                case .reclassifyReason(let kind): reclassifyReasonContent(kind: kind)
                case .deleteConfirm: deleteConfirmContent
                case .excludeConfirm: excludeConfirmContent
                case .split: splitContent
                }
            }
            .coordinateSpace(name: "actionsScroll")
            .onChange(of: appState?.tour.stepIndex) { _, _ in
                if let appState {
                    scrollTourSheetAnchorIntoViewAfterSettle(proxy, tour: appState.tour, sheet: .actions)
                }
            }
            .onAppear {
                if let appState {
                    scrollTourSheetAnchorIntoViewAfterSettle(proxy, tour: appState.tour, sheet: .actions)
                }
            }
        }
    }

    public var body: some View {
        // No NavigationStack root (owner, Nov 14, 2026): the
        // toolbar "Cancel" truncated to "Ca…", and a NavigationStack
        // reports an unbounded ideal height, so the fitted sheet
        // rendered tall and mostly empty (build 24) — a single
        // "Use Extra Fund" row in a full-height card. A plain VStack
        // root + SheetHeader + ScrollView keeps the content at the
        // top of the sheet (build 74 — the ScrollView top-anchors;
        // the build-43 trailing Spacer is gone). On the list flow
        // the header shows X (dismiss); on a sub-flow it shows a
        // back chevron (return to the list).
        // Build 64 (C-4): fitted detents (see `sheetDetents`) —
        // the cover is a sheet now, not full-screen.
        VStack(alignment: .leading, spacing: 16) {
            if flow == .list {
                // Build 75 (owner, Nov 25, 2026 — Actions sheet
                // header): the merchant + amount IS the header —
                // icon + name + amount as ONE unit, the amount
                // directly beside the name (never stranded in
                // the far corner), X to close at top left. The
                // old stretched "AMAZON … $5.30" row and the
                // "Actions" title are gone.
                listHeader
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(key: ActionsListHeaderHeightKey.self, value: proxy.size.height)
                        }
                    )
            } else {
                SheetHeader(
                    title: flowTitle,
                    onClose: { onDismiss() },
                    onBack: { flow = .list }
                )
            }
            // Build 74 (owner, Nov 24, 2026 — popup sizing):
            // the flows are unbounded (the list grows with More
            // expanded; link candidates can be many rows) but
            // there was no ScrollView — rows past the detent were
            // concealed until the user dragged up. The flows now
            // scroll under a pinned header; the trailing Spacer
            // is gone (a ScrollView top-anchors on its own).
            flowScrollView
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: ActionsViewportHeightKey.self, value: proxy.size.height)
                }
            )
            .overlay(alignment: .bottom) {
                // Owner, Dec 1, 2026 — the "More" row was cut off
                // mid-row with nothing signalling more options
                // below it. While content extends past the
                // viewport, a subtle gradient at the bottom edge
                // reads as "there's more below" instead of "the
                // sheet ends here". It never intercepts taps, and
                // it is gone when everything fits or the user
                // reaches the bottom.
                if hasMoreBelow {
                    LinearGradient(
                        colors: [DesignTokens.surface.opacity(0), DesignTokens.surface],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: Self.moreFadeHeight)
                    .allowsHitTesting(false)
                }
            }
        }
        .padding()
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: ActionsBottomSafeInsetKey.self, value: proxy.safeAreaInsets.bottom)
            }
        )
        // iPad width (owner, Nov 12, 2026): 600pt in the regular
        // size class, full-width on iPhone — same treatment as the
        // Weekly Budget sheet. Short confirms sit at the top of
        // the sheet (the ScrollView top-anchors them, build 74) —
        // the build-43 trailing Spacer is gone.
        .popupSheetWidth()
        // Build 64 (C-4): the fitted detents for this flow — the
        // modifier lives on the presented content, so the sheet
        // resizes when the flow changes (list → confirm). Short
        // confirms use .presentationSizing(.fitted) (build 74,
        // B12); long flows keep their detents.
        .modifier(ConfirmFittedSizing(fitted: isConfirmFlow && !isTourSheet, detents: isTourSheet ? [.large] : sheetDetents))
        // Build 74 (owner, Nov 25, 2026 — "why is it so dark?"):
        // the one sheet in the app without an explicit white
        // background — every other sheet sets
        // `.presentationBackground(DesignTokens.surface)`, so this one rendered
        // with the system default and read dark against the
        // dimmed list behind it. The dim itself is the system
        // sheet scrim (no public API to lighten it).
        .presentationBackground(DesignTokens.surface)
        .presentationDragIndicator(.visible)
        // Walkthrough overlay inside the sheet (Dec 17, 2026).
        .coordinateSpace(name: "tourSpace")
        .overlayPreferenceValue(TourAnchorKey.self) { anchors in
            if let appState, isTourSheet {
                TourOverlayView(tour: appState.tour, appState: appState, anchors: anchors)
            }
        }
        // Measured layout (owner, Dec 1, 2026 — "More" cut off):
        // the first detent and the bottom fade are driven by
        // these; the fallback detent covers the first frames
        // before they land.
        .onPreferenceChange(ActionsListHeaderHeightKey.self) { listHeaderHeight = $0 }
        .onPreferenceChange(ActionsListContentHeightKey.self) { listContentHeight = $0 }
        .onPreferenceChange(ActionsMoreBottomKey.self) { moreBottomY = $0 }
        .onPreferenceChange(ActionsContentBottomKey.self) { contentBottomY = $0 }
        .onPreferenceChange(ActionsViewportHeightKey.self) { scrollViewportHeight = $0 }
        .onPreferenceChange(ActionsBottomSafeInsetKey.self) { bottomSafeInset = $0 }
        // Owner, Nov 30, 2026 (Merchants redesign): Edit Merchant
        // opens the SAME unified editor the Merchants page uses,
        // as a sheet over this sheet — the editor dismisses itself
        // on save, and onSaved/onRemoved close this sheet too.
        // The content is UNCONDITIONAL (blank-editor fix, Dec 1,
        // 2026): it used to be `if let` on the prefetched view
        // model, and on the owner's phone (build 136) the sheet
        // presented with the view model nil, so the sheet had NO
        // content at all — no header, no skeleton, no error.
        // `merchantEditorViewModelForSheet` below guarantees a
        // view model exists by construction, so this sheet can
        // never present empty.
        .sheet(isPresented: $showMerchantEditor) {
            MerchantEditorView(viewModel: merchantEditorViewModelForSheet, appState: appState)
        }
        // Walkthrough (Dec 17, 2026): the merchant-editor step
        // opens Edit Merchant over this sheet; leaving the step
        // closes it back to Actions. Tour-only.
        .onChange(of: appState?.tour.stepIndex) { _, _ in
            syncMerchantEditorForTour()
        }
        .onAppear { syncMerchantEditorForTour() }
        // T-P2-1: the failure alert lives on this sheet, not on the
        // Transactions parent — an alert attached behind a presented
        // sheet never surfaces, so failures from markAsCharity,
        // reclassify, delete and link/unlinkRefund were invisible.
        .alert(
            viewModel.alertTitle ?? "Something Went Wrong",
            isPresented: $viewModel.showAlert,
            presenting: viewModel.alertMessage
        ) { _ in
            Button("Close", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        // Closed-week guard (owner, Dec 3, 2026 — v1): the confirm
        // alert lives here too (same T-P2-1 rule). Continue re-runs
        // the stored mutation with confirm=true and the sheet
        // dismisses on acceptance, like the mutation itself.
        .closedWeekGuardAlert(confirming: viewModel, onConfirmed: onDismiss)
        .task {
            if transaction.originalPurchaseId != nil {
                linkedSummary = await viewModel.linkedPurchaseSummary(for: transaction)
            }
            linkedSummaryLoaded = true
        }
        // Owner, Dec 1, 2026 — the merchant editor opened blank
        // on first tap: its rule fetch only started when the
        // sheet appeared, and the first fetch takes seconds.
        // Start it when this sheet opens instead, so the data is
        // usually ready before Edit Merchant is tapped. If the
        // tap lands before the fetch finishes, the editor still
        // opens at once on its skeleton and flips to content
        // when the fetch lands.
        .task {
            if merchantEditorViewModel == nil {
                merchantEditorViewModel = makeMerchantEditorViewModel()
            }
            // Load unless a load already started: the view model
            // may have been created by the sheet-content fallback
            // below (not only by this prefetch), and it still
            // needs its data before Edit Merchant is tapped.
            if let editorViewModel = merchantEditorViewModel, !editorViewModel.loadStarted {
                await editorViewModel.load()
            }
        }
    }

    private var flowTitle: String {
        switch flow {
        case .list: return "Actions"
        case .charityConfirm: return "Mark as \(charityName) Gift"
        case .linkCandidates: return "Link Refund to Purchase"
        case .unlinkConfirm: return "Unlink Refund"
        case .manageRefund: return "Manage Refund"
        case .manageDestination: return "Where Should It Go?"
        case .reclassifyReason:
            // Owner, Dec 1, 2026 — the expense path no longer
            // comes here (the Expense row tags and opens the
            // editor straight away), so there is no "Tag as
            // Expense" title any more.
            return "Reclassify Transaction"
        case .excludeConfirm: return "Exclude Transaction"
        case .deleteConfirm:
            return transaction.source == .manual ? "Delete Transaction" : "Move to Trash"
        case .split:
            return "Split Purchase"
        }
    }

    // MARK: - List

    /// One group of actions — the More disclosure or a labelled
    /// flat group (counting, Remove). Extracted from
    /// `listContent` (owner, Dec 1, 2026).
    @ViewBuilder
    private func groupView(_ group: ActionGroup) -> some View {
        if group.isMore {
            VStack(spacing: 0) {
                Button {
                    // Instant, no animation (standing rule).
                    moreExpanded.toggle()
                } label: {
                    HStack {
                        Text("More")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                        Spacer()
                        Image(systemName: moreExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DesignTokens.muted)
                    }
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(key: ActionsMoreBottomKey.self, value: proxy.frame(in: .named("actionsListContent")).maxY)
                        }
                    )
                }
                .buttonStyle(.plain)
                if moreExpanded {
                    ForEach(group.actions) { action in
                        Divider()
                        actionRow(action)
                    }
                }
            }
        } else {
            // Build 63 (Lean): a flat list — no group
            // header — and Delete sits last below its own
            // rule, in its own block, so the destructive
            // action reads as separate from the rest. The
            // actions themselves are unchanged — only the
            // look changes.
            // Build 64 (F-33): the one exception is a labelled
            // group (Remove) — it carries a small muted header,
            // so the destructive rows read as their own group
            // instead of a continuation of the counting rows.
            // The counting group keeps the flat build-63 look
            // with no header.
            // Build 75: a labelled group (Remove) keeps its
            // header tight to its rows (6pt) — the old 16pt
            // (the list's own spacing) left a dead gap under
            // the subheader.
            let mainActions = group.actions.filter { $0.id != .delete }
            let deleteActions = group.actions.filter { $0.id == .delete }
            VStack(alignment: .leading, spacing: 6) {
                if let label = group.label {
                    Text(label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                }
                VStack(spacing: 0) {
                    ForEach(mainActions) { action in
                        actionRow(action)
                        if action.id != mainActions.last?.id {
                            Divider()
                        }
                    }
                    if !deleteActions.isEmpty {
                        Divider()
                            .padding(.top, 12)
                        ForEach(deleteActions) { action in
                            actionRow(action)
                        }
                    }
                }
            }
            // Walkthrough anchors (Dec 17, 2026): the counting
            // group and the Remove group are separate steps.
            .tourAnchor(group.label == "Remove" ? .actionsRemove : .actionsCounting, tour: appState?.tour)
            .id(group.label == "Remove" ? TourAnchor.actionsRemove : TourAnchor.actionsCounting)
        }
    }

    private var listContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Build 75: the merchant + amount now lives in the
            // pinned list header above (one unit, amount beside
            // the name) — the old stretched row + Divider here
            // are gone.
            // Build 54: Group 1 ("How It Counts") renders always;
            // Group 2 ("More") renders behind a disclosure row
            // that expands inline. The sheet opens showing only
            // Group 1 + the More row.
            // Owner, Dec 1, 2026 — order: counting → Remove →
            // More → Spending Fund (Savings first in the picker).
            // Everyday actions visible, never under "More"
            // (owner, Dec 20, 2026): counting rows, then the
            // Spending Fund picker (Extra Spending first), then
            // Remove, then the collapsed More kinds last. The
            // fund picker used to sit below More, where it read
            // as hidden.
            let everydayGroups = actionGroups.filter { !$0.isMore && $0.label != "Remove" }
            let removeGroups = actionGroups.filter { $0.label == "Remove" }
            let moreGroups = actionGroups.filter { $0.isMore }
            ForEach(everydayGroups.indices, id: \.self) { groupView(everydayGroups[$0]) }
            eventFundSection
            ForEach(removeGroups.indices, id: \.self) { groupView(removeGroups[$0]) }
            ForEach(moreGroups.indices, id: \.self) { groupView(moreGroups[$0]) }
            if showsNonCountingNote {
                Text("Doesn't count toward weekly spending.")
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
            }
        }
        .coordinateSpace(name: "actionsListContent")
        .background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: ActionsListContentHeightKey.self, value: proxy.size.height)
                    .preference(key: ActionsContentBottomKey.self, value: proxy.frame(in: .named("actionsScroll")).maxY)
            }
        )
    }

    /// One action row (build 54): a tappable Button, or — when
    /// `isCurrent` — a non-Button indicator row with a checkmark.
    /// A non-Button is honest: the current category is not an
    /// action, and the standing rule forbids greyed-out buttons.
    /// Build 62: every row carries a tinted icon chip (the
    /// action's colour at low opacity, icon in the full colour)
    /// and the label renders in the action's colour, so each
    /// option is easy to spot at a glance; the subline and
    /// chevron stay muted. Delete's colour is error red.
    @ViewBuilder
    private func actionRow(_ action: SheetAction) -> some View {
        /// The tinted icon chip (build 62): a small squarish chip
        /// in the action's colour at low opacity, icon in the full
        /// colour — rows are distinguishable by icon as well as
        /// colour.
        let chip = ZStack {
            RoundedRectangle(cornerRadius: 7)
                .fill(Self.actionColor(action.colorHex).opacity(0.12))
                .frame(width: 30, height: 30)
            Image(systemName: action.icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Self.actionColor(action.colorHex))
        }
        // The current-category row content is shared: the checked
        // Expense row renders the same current look (checkmark, no
        // chevron) but wrapped in a Button — see below.
        let currentRow = HStack(spacing: 12) {
            chip
            VStack(alignment: .leading, spacing: 2) {
                Text(action.label)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Self.actionColor(action.colorHex))
                    // Owner, Dec 1, 2026 (button hard rule): the
                    // label carries the fund name, so it must stay
                    // on one line — it shrinks a little for a long
                    // name instead of wrapping or clipping.
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(action.subline)
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
                    // Owner, Dec 1, 2026 (one-line rule): the
                    // wording is shortened to fit; this keeps it
                    // on one line even for a long fund name.
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer()
            Image(systemName: "checkmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DesignTokens.primary)
        }
        if action.isCurrent {
            // Owner, Dec 1, 2026 — the Expense row IS the editor:
            // the checked Expense row is tappable and opens the
            // expense editor. Every other current category stays
            // a non-Button indicator, not a tappable action and
            // never a greyed-out button (build 54).
            if action.id == .reclassifyTo(.expense) {
                Button {
                    select(action.id)
                } label: {
                    currentRow
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                currentRow
                    .padding(.vertical, 12)
            }
        } else {
            // Whole-row tap target (owner, Nov 15, 2026
            // app-wide pass): `.contentShape(Rectangle())`
            // makes the empty space between the text and the
            // chevron respond too — the same treatment as
            // the link-candidate rows below.
            Button {
                select(action.id)
            } label: {
                HStack(spacing: 12) {
                    chip
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.label)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Self.actionColor(action.colorHex))
                            // Owner, Dec 1, 2026 (button hard
                            // rule): one line, shrinking a little
                            // for a long fund name — never wrapping
                            // or clipping (see currentRow above).
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text(action.subline)
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                            // Owner, Dec 1, 2026 (one-line rule):
                            // shortened to fit; stays on one line
                            // even for a long fund name.
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    /// The beat the post-save teardown waits before dismissing
    /// this sheet and reloading the list (Dec 8, 2026): the same
    /// 0.35s the saved toast already uses.
    static let postSaveTeardownDelay: Duration = .milliseconds(350)

    /// Defers the post-save teardown (forced reload + dismiss)
    /// until the editor sheet has finished dismissing, so the two
    /// sheets never tear down simultaneously. save() calls onSaved()
    /// from inside save(), BEFORE the Save button dismisses the
    /// editor sheet — dismissing this sheet and starting a forced
    /// reload in that same moment tears down BOTH sheets at once
    /// and blanks the Transactions list for ~400ms (the forced
    /// load cancels the in-flight fetch in the same runloop).
    /// The reload is fire-and-forget (its own Task) so the dismiss
    /// is never blocked by the fetch, and the reload stays forced
    /// (build 140 Xfinity lesson); only the timing moves.
    /// The remove path uses the same helper: removeRule() calls
    /// onRemoved() from inside removeRule(), before the confirm
    /// button dismisses the editor — the same double teardown.
    static func schedulePostSaveTeardown(
        delay: Duration = postSaveTeardownDelay,
        reload: @escaping () async -> Void,
        dismiss: @escaping () -> Void
    ) {
        Task {
            try? await Task.sleep(for: delay)
            Task { await reload() }
            dismiss()
        }
    }

    /// Build the merchant editor's view model for this row.
    /// The Actions sheet prefetches it on open (see the
    /// prefetch `.task` on the body) and the Edit Merchant tap
    /// reuses it, so the first tap lands on content instead of
    /// a blank sheet while a cold fetch runs (owner, Dec 1,
    /// 2026). One builder for both paths, so the prefetch and
    /// the tap can never drift apart.
    private func makeMerchantEditorViewModel() -> MerchantEditorViewModel {
        MerchantEditorViewModel(
            client: viewModel.client,
            householdId: viewModel.householdId,
            bankName: transaction.merchant,
            transaction: transaction,
            fromTransaction: true,
            showToast: { message, kind in viewModel.showConfirmation(message, kind: kind) },
            onSaved: {
                TransactionActionsSheet.schedulePostSaveTeardown(
                    reload: { await viewModel.load(force: true) },
                    dismiss: onDismiss
                )
            },
            onRemoved: {
                TransactionActionsSheet.schedulePostSaveTeardown(
                    reload: { await viewModel.load(force: true) },
                    dismiss: onDismiss
                )
            },
            onWeekMathChanged: { viewModel.onWeekMathChanged?() }
        )
    }

    /// The view model the editor sheet shows — NEVER nil by
    /// construction (blank-editor fix, Dec 1, 2026). The sheet
    /// content used to be `if let` on the prefetched view
    /// model, and on the owner's phone the prefetch evidently
    /// had not delivered one when the sheet presented, so the
    /// sheet opened with NO content at all. The tap and the
    /// prefetch still create it first; this is the last resort:
    /// if it is somehow nil when the sheet builds, create one
    /// here and STORE it, so the sheet always has a view model
    /// — and the editor's own `.task` loads it when its entry
    /// is nil. Storing matters: a fresh view model built inline
    /// on every evaluation would lose its load and its form
    /// state on the next render.
    private func syncMerchantEditorForTour() {
        guard let appState, appState.tour.isActive else { return }
        // Split step (owner, Dec 17, 2026): open the Split
        // flow for its step, back to the list after.
        if appState.tour.currentStep == .actionsSplit {
            if flow != .split { flow = .split }
        } else if flow == .split {
            flow = .list
        }
        let wantsEditor = appState.tour.currentStep == .merchantEditor
        if wantsEditor, !showMerchantEditor {
            if merchantEditorViewModel == nil {
                merchantEditorViewModel = makeMerchantEditorViewModel()
            }
            showMerchantEditor = true
        } else if !wantsEditor, showMerchantEditor {
            showMerchantEditor = false
        }
    }

    private var merchantEditorViewModelForSheet: MerchantEditorViewModel {
        if let merchantEditorViewModel { return merchantEditorViewModel }
        let created = makeMerchantEditorViewModel()
        merchantEditorViewModel = created
        return created
    }

    private func select(_ action: ActionKind) {
        switch action {
        case .charity:
            flow = .charityConfirm
        case .manageRefund:
            flow = .manageRefund
            Task { manageDebtCents = await viewModel.fetchDebtBalanceCents() }
        case .linkRefund:
            if transaction.originalPurchaseId != nil {
                flow = .unlinkConfirm
            } else {
                flow = .linkCandidates
                Task { await loadLinkCandidates(resetScope: true) }
            }
        case .reclassifyTo(let kind):
            // Tzedaka is never a reclassify row (it is the top
            // Tzedaka action), but the guard keeps the
            // charity path honest if one is ever constructed.
            if kind == .charity {
                flow = .charityConfirm
            } else if kind == .expense {
                // Owner, Dec 1, 2026 — the Expense row IS the
                // editor, and the frequency is REQUIRED at label
                // time (no silent monthly default): tapping it
                // opens the expense editor FIRST with a draft —
                // name + amount prefilled from the row, frequency
                // unpicked — and Save stays disabled until a
                // frequency is picked; only then is
                // tag_transaction_expense called, with the chosen
                // frequency. Tapping it again when it is already
                // the current category opens the same editor for
                // the existing expense. No new row on the Actions
                // page. The draft waits in `pendingExpenseDraft`
                // and the editor opens once this sheet has
                // dismissed, same as the old reason-screen flow did.
                guard !isWorking else { return }
                if transaction.kind == .expense {
                    Task { await openExistingExpenseEditor() }
                } else {
                    // The draft's frequency is a placeholder the
                    // editor ignores — with requireFrequencyChoice
                    // it starts unpicked, so nothing is ever
                    // tagged at monthly by default.
                    viewModel.pendingExpenseDraft = RecurringExpense(
                        id: UUID(),
                        householdId: viewModel.householdId,
                        transactionId: transaction.id,
                        name: transaction.merchant,
                        amountCents: transaction.amountCents,
                        frequency: .monthly
                    )
                    onDismiss()
                }
            } else {
                flow = .reclassifyReason(kind)
            }
        case .split:
            // Pre-fill from the existing split when there is one
            // (Tzedaka and Exclude are the entered amounts,
            // Spending the remainder); otherwise start empty.
            let parts = viewModel.splitParts(for: transaction)
            func amountText(_ destination: SplitDestination) -> String {
                guard let part = parts.first(where: { $0.destination == destination }) else { return "" }
                return String(format: "%.2f", Double(part.amountCents) / 100.0)
            }
            splitTzedakaAmount = amountText(.tzedaka)
            splitExcludeAmount = amountText(.excluded)
            splitError = nil
            flow = .split
        case .exclude:
            flow = .excludeConfirm
        case .restore:
            // Owner, Dec 9, 2026 — Restore replaces Exclude on a
            // trash row: dismiss at once (same as the charity
            // confirm) and call the EXISTING restore path — no new
            // restore flow. The view model shows the success toast,
            // or the failure alert / closed-week confirm on the
            // main page.
            onDismiss()
            Task { _ = await viewModel.restore(transaction) }
        case .rename:
            // Owner, Nov 30, 2026 (Merchants redesign): "Rename
            // Merchant" is "Edit Merchant" now, and it opens the
            // SAME unified editor the Merchants page uses —
            // pre-filled for this row — instead of the old rename
            // form. The old form is gone: it showed a green
            // "Renamed 0 transactions" toast when nothing matched
            // (Abi's report), and it taught the rule on the
            // display name, so re-renaming spawned a second rule.
            // The editor carries the rename fix (0 rows → red
            // toast, form stays open), the Includes validation,
            // and the rule reuse. The standalone Payment Method
            // section is gone too — the method lives in the
            // editor now, one place to change how a payment is
            // tagged, not two. On save/remove the list reloads
            // (same-content reload keeps the rows visible) and
            // this sheet closes — the renamed row is behind it.
            // Owner, Dec 1, 2026: reuse the view model the
            // Actions sheet prefetched on open when it is there
            // (its rule data is usually loaded already), so the
            // first tap lands on content instead of a blank
            // sheet while a cold fetch runs.
            if merchantEditorViewModel == nil {
                merchantEditorViewModel = makeMerchantEditorViewModel()
            }
            showMerchantEditor = true
        case .delete:
            flow = .deleteConfirm
        }
    }

    /// Open the expense editor for the transaction's EXISTING
    /// expense (owner, Dec 1, 2026 — tapping the checked Expense
    /// row). Loads the household's expenses and picks the one
    /// linked to this transaction, then opens it through the same
    /// `pendingTaggedExpense` presentation the tag flow uses, so
    /// the editor opens once this sheet has dismissed. A missing
    /// expense (or a failed load) is a red toast, never silence.
    private func openExistingExpenseEditor() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let expenses = try await viewModel.client.postgrest.recurringExpenses(householdId: viewModel.householdId)
            if let expense = expenses.first(where: { $0.transactionId == transaction.id }) {
                viewModel.pendingTaggedExpense = expense
                onDismiss()
            } else {
                viewModel.showConfirmation("Couldn't find that expense. Try again.", kind: .error)
            }
        } catch {
            viewModel.showConfirmation(OnBudgetError.displayMessage(for: error), kind: .error)
        }
    }

    // MARK: - Charity

    private var charityConfirmContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            summaryHeader
            Text(charityMessage)
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.ink)
            // Build 70, item 5 (owner, Nov 24, 2026): the Cancel
            // button is gone — the header back chevron + swipe-
            // right return to the list, so Cancel duplicated them.
            // Dismiss at once (owner, Nov 25, 2026): the popup
            // used to stay open for the RPC + full reload (a few
            // seconds of lag), and the toast fired while it was
            // still open, so it rendered twice — once at the top
            // of the main page, once inside the popup.
            // Dismissing first means the sheet is gone before
            // the toast fires, so only the shell-root toast
            // renders it, once, at the top of the main page.
            // The action runs in the background; a failure still
            // surfaces as the error toast on the main page.
            Button {
                onDismiss()
                Task {
                    await viewModel.markAsCharity(transaction)
                }
            } label: {
                // Owner, Dec 1, 2026 (button hard rule): the label
                // carries the fund name, so it must stay on one
                // line — it shrinks a little for a long name
                // instead of wrapping or clipping.
                Text("Mark as \(charityName)")
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .buttonStyle(PrimaryButtonStyle())
        }
    }

    private var charityMessage: String {
        if transaction.state == .provisional {
            return "This moves the whole transaction out of weekly spending. It counts as charity given once it posts. If only part of it was a gift, do not mark it here: part-gifts are not supported yet."
        }
        return "This moves the whole transaction out of weekly spending and counts it as charity given. If only part of it was a gift, do not mark it here: part-gifts are not supported yet."
    }

    // MARK: - Split purchase (owner, Dec 1, 2026)

    /// The split editor (Exclude added Dec 14, 2026): Tzedaka and
    /// Exclude amount fields; Spending is ALWAYS the remainder,
    /// shown read-only — there is no free total field, so the
    /// parts can never over-split and always sum exactly to the
    /// charge. The row
    /// stays ONE row: the parts are allocations, not new
    /// transactions. Save dismisses at once (the optimistic
    /// pattern — the toast fires on the main page, the RPC +
    /// reload run behind it); a failure surfaces as a red toast
    /// and the parts revert.
    private var splitContent: some View {
        let total = transaction.amountCents
        let tzedakaEntered = TransactionFormatting.parseDollarsStrict(splitTzedakaAmount) ?? 0
        let excludeEntered = TransactionFormatting.parseDollarsStrict(splitExcludeAmount) ?? 0
        let spendingRemainder = total - tzedakaEntered - excludeEntered
        return VStack(alignment: .leading, spacing: 16) {
            summaryHeader
            Text("Split \(TransactionFormatting.amountDisplay(for: transaction).text) three ways. Tzedaka counts as a gift, Exclude counts nowhere, and the rest is Spending against the weekly allowance.")
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.ink)
            // Walkthrough spotlight: the split fields.
            VStack(alignment: .leading, spacing: 16) {
            splitAmountRow(
                label: "Amount for Tzedaka",
                icon: "heart",
                color: DesignTokens.primary,
                text: $splitTzedakaAmount
            )
            splitAmountRow(
                label: "Amount to Exclude",
                icon: "eye.slash",
                color: DesignTokens.actionSlate,
                text: $splitExcludeAmount
            )
            // The remainder, auto-filled — never typed, so the
            // parts always add up to the charge exactly.
            HStack(spacing: 6) {
                Image(systemName: "bag")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                Text("The Rest Is Spending")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.actionSlate)
                Spacer()
                Text(spendingRemainder >= 0 ? MoneyFormat.formatCents(spendingRemainder) : "Over by \(MoneyFormat.formatCents(-spendingRemainder))")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(spendingRemainder >= 0 ? DesignTokens.ink : DesignTokens.errorText)
            }
            }
            .tourAnchor(.actionsSplitFields, tour: appState?.tour)
            .tourFrame(.actionsSplitFields, tour: appState?.tour)
            if let splitError {
                SoftErrorBox(splitError)
            }
            Button("Save Split") {
                Task {
                    guard !isWorking else { return }
                    let tzedakaText = splitTzedakaAmount.trimmingCharacters(in: .whitespaces)
                    let excludeText = splitExcludeAmount.trimmingCharacters(in: .whitespaces)
                    let tzedaka = tzedakaText.isEmpty ? 0 : TransactionFormatting.parseDollarsStrict(tzedakaText)
                    let excluded = excludeText.isEmpty ? 0 : TransactionFormatting.parseDollarsStrict(excludeText)
                    guard let tzedaka, let excluded else {
                        splitError = "Enter amounts using numbers only."
                        return
                    }
                    guard tzedaka + excluded > 0 else {
                        splitError = "Enter an amount for Tzedaka or Exclude."
                        return
                    }
                    guard tzedaka + excluded <= total else {
                        splitError = "That is more than the full \(TransactionFormatting.amountDisplay(for: transaction).text)."
                        return
                    }
                    guard let parts = SplitMath.parts(totalCents: total, tzedakaCents: tzedaka, excludedCents: excluded) else {
                        splitError = "A split needs at least two parts. To count the whole purchase one way, use that action instead."
                        return
                    }
                    isWorking = true
                    let ok = await viewModel.setTransactionSplit(transaction, parts: parts)
                    isWorking = false
                    if ok { onDismiss() }
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(isWorking)
            // Remove Split is the one destructive-looking action
            // here, and it is a quiet red text row — not a second
            // filled button next to Save (the standing rule: no
            // two adjacent buttons share a colour or treatment).
            if !viewModel.splitParts(for: transaction).isEmpty {
                Button("Remove Split") {
                    Task {
                        guard !isWorking else { return }
                        isWorking = true
                        let ok = await viewModel.setTransactionSplit(transaction, parts: [])
                        isWorking = false
                        if ok { onDismiss() }
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DesignTokens.errorText)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    /// One entered split amount (Tzedaka / Exclude): distinct
    /// icon + colour per destination, same field height.
    private func splitAmountRow(label: String, icon: String, color: Color, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(color)
                FieldLabel(label)
            }
            DollarTextField(text: text, minHeight: 48)
        }
    }

    // MARK: - Rename merchant (build 30, teachable rules; build
    // 47, owner Nov 19, 2026: the popup shows three things
    // plainly — From the Bank (what the bank sends, raw), Show as
    // (the display name), Match (Exact name only vs Any name
    // containing this). Build 74 (owner, Nov 25, 2026): a fourth
    // — Words to Match, editable, shown only for "Any Name
    // Containing This". The old description paragraph is gone;
    // the fields say it. "Always Count As" is unchanged.

    /// Build 99 (loading audit): skeleton of the Rename form
    /// while the existing-rule lookup resolves — real labels with
    /// skeleton values, shaped like the form, so the sheet shows
    /// its final shape at once instead of defaults that then flip
    /// (Match flipping to Includes also grows the form by the
    /// Words to Match block). The summary header is synchronous
    /// (the row itself), so it renders real.
    private var renameSkeleton: some View {
        VStack(alignment: .leading, spacing: 16) {
            summaryHeader
            VStack(alignment: .leading, spacing: 6) {
                Text("From the Bank")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                SkeletonTextBar(fraction: 0.62, height: 18)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Show as")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                fieldSkeleton
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Match")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                fieldSkeleton
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Always Count as")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                fieldSkeleton
            }
            fieldSkeleton
        }
        .accessibilityLabel("Loading rename form")
    }

    /// A full-width shimmer field skeleton, 48pt like the form's
    /// fields — the GeometryReader sizes it to the sheet, so it
    /// holds the field's place on iPhone and iPad alike.
    private var fieldSkeleton: some View {
        GeometryReader { geometry in
            SkeletonBlock(width: geometry.size.width, height: 48, cornerRadius: 12)
        }
        .frame(height: 48)
    }

    @ViewBuilder
    // MARK: - Link / unlink refund

    /// Rows the picker shows: search runs over the whole-scope
    /// corpus once loaded (whole history), otherwise the paged
    /// rows; exact-amount candidates pin first either way.
    private var linkVisibleCandidates: [Transaction] {
        let source = linkQuery.isEmpty
            ? (linkCandidates ?? [])
            : (linkSearchCorpus ?? linkCandidates ?? [])
        return RefundLinkCandidates.visible(
            source,
            query: linkQuery,
            refundAmountCents: transaction.amountCents
        ) { purchase in
            TransactionFormatting.rowTitle(
                for: purchase,
                rules: viewModel.merchantRules,
                aliases: viewModel.merchantAliases
            )
        }
    }

    /// First page + pinned exact-amount candidates for the
    /// current scope. Same merchant with no rows at all falls
    /// back to All merchants (the toggle shows the switch), so
    /// the picker never opens on a dead end. A load token drops
    /// stale completions when the scope flips mid-fetch.
    private func loadLinkCandidates(resetScope: Bool) async {
        if resetScope {
            linkScope = .sameMerchant
            linkQuery = ""
        }
        linkLoadToken += 1
        let token = linkLoadToken
        let scope = linkScope
        linkCandidates = nil
        linkSearchCorpus = nil
        linkHasMore = false
        linkPageOffset = 0
        async let pageFetch = viewModel.linkCandidatePage(
            for: transaction, scope: scope, offset: 0)
        async let exactFetch = viewModel.linkExactAmountCandidates(
            for: transaction, scope: scope)
        let page = await pageFetch
        let exact = await exactFetch
        guard token == linkLoadToken else { return }
        // Scope flipped while loading: reload for the new scope
        // instead of showing the old scope's rows under it.
        if scope != linkScope {
            await loadLinkCandidates(resetScope: false)
            return
        }
        if page.rows.isEmpty, exact.isEmpty, linkScope == .sameMerchant {
            linkScope = .allMerchants
            await loadLinkCandidates(resetScope: false)
            return
        }
        linkCandidates = exact + page.rows
        linkPageOffset = page.rows.count
        linkHasMore = page.hasMore
        if !linkQuery.isEmpty {
            await loadLinkSearchCorpus(token: token)
        }
    }

    private func loadMoreLinkCandidates() async {
        guard linkHasMore, !linkLoadingMore else { return }
        linkLoadingMore = true
        let token = linkLoadToken
        let page = await viewModel.linkCandidatePage(
            for: transaction, scope: linkScope, offset: linkPageOffset)
        linkLoadingMore = false
        guard token == linkLoadToken else { return }
        linkCandidates = (linkCandidates ?? []) + page.rows
        linkPageOffset += page.rows.count
        linkHasMore = page.hasMore
    }

    /// Search covers the whole history in the current scope:
    /// fetch every page once, then filter client-side with the
    /// shared SearchMatch rules.
    private func loadLinkSearchCorpus(token: Int) async {
        guard linkSearchCorpus == nil, !linkSearching else { return }
        linkSearching = true
        let all = await viewModel.linkAllCandidates(
            for: transaction, scope: linkScope)
        linkSearching = false
        guard token == linkLoadToken else { return }
        linkSearchCorpus = all
    }

    private var linkCandidatesContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            summaryHeader
            Text("Choose the purchase this refund came from.")
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.ink)
            // Owner, Dec 15, 2026: search + Same merchant / All
            // merchants filter, so the purchase is findable even
            // under a different name or deep in the history.
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DesignTokens.muted)
                TextField("Search purchases", text: $linkQuery)
                    .font(.system(size: 17))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                if !linkQuery.isEmpty {
                    Button { linkQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Color(hex: "#9ca3af"))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 48)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(DesignTokens.sheetRowFieldFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(DesignTokens.border, lineWidth: 1)
                    )
            )
            .onChange(of: linkQuery) { _, newValue in
                guard !newValue.isEmpty else { return }
                Task { await loadLinkSearchCorpus(token: linkLoadToken) }
            }
            SegmentedPill(
                selection: $linkScope,
                options: [
                    (.sameMerchant, "Same merchant"),
                    (.allMerchants, "All merchants"),
                ]
            )
            .onChange(of: linkScope) { _, _ in
                // While a load is in flight it re-checks the scope
                // on completion; reloading here too would double it.
                guard linkCandidates != nil else { return }
                Task { await loadLinkCandidates(resetScope: false) }
            }
            if linkCandidates != nil {
                let visible = linkVisibleCandidates
                if visible.isEmpty {
                    Text(linkQuery.isEmpty
                        ? "No Matching Purchase Found"
                        : "No Purchases Match \"\(linkQuery)\"")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    Text(linkQuery.isEmpty
                        ? "No charge on or before \(TransactionFormatting.fmtLong(transaction.date)) to link this refund to."
                        : "Try a different merchant, amount, or date — or switch to All merchants.")
                        .font(.system(size: 15))
                        .foregroundStyle(DesignTokens.muted)
                } else {
                    VStack(spacing: 0) {
                        ForEach(visible) { purchase in
                            linkCandidateRow(purchase)
                            if purchase.id != visible.last?.id {
                                Divider()
                            }
                        }
                    }
                    if linkSearching {
                        Text("Searching all purchases…")
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                    } else if linkQuery.isEmpty, linkHasMore {
                        Button(linkLoadingMore ? "Loading…" : "Load More") {
                            Task { await loadMoreLinkCandidates() }
                        }
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(
                            RoundedRectangle(cornerRadius: 12)
                                .fill(DesignTokens.primaryFill)
                        )
                        .buttonStyle(.plain)
                        .disabled(linkLoadingMore)
                    }
                }
            } else {
                // Build 99 (loading audit): skeletons shaped like
                // the candidate rows (merchant line + amount ·
                // date line, same padding), not the centred logo
                // loader — the list swaps in place, top-anchored
                // under the same prompt line, so nothing moves.
                VStack(spacing: 0) {
                    ForEach(0..<3, id: \.self) { index in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                SkeletonTextBar(fraction: 0.66, height: 18)
                                SkeletonTextBar(fraction: 0.5, height: 16)
                            }
                            Spacer()
                            SkeletonBlock(width: 12, height: 16)
                        }
                        .padding(.vertical, 10)
                        if index < 2 {
                            Divider()
                        }
                    }
                }
                .accessibilityLabel("Loading matching purchases")
            }
            // Build 70, item 5 (owner, Nov 24, 2026): the Cancel
            // button is gone — the header back chevron + swipe-
            // right return to the list, so Cancel duplicated them.
        }
    }

    private func linkCandidateRow(_ purchase: Transaction) -> some View {
        let title = TransactionFormatting.rowTitle(
            for: purchase,
            rules: viewModel.merchantRules,
            aliases: viewModel.merchantAliases
        )
        let isExact = RefundLinkCandidates.isExactAmount(
            purchase, refundAmountCents: transaction.amountCents)
        return Button {
            Task {
                isWorking = true
                let ok = await viewModel.linkRefund(transaction, to: purchase)
                isWorking = false
                if ok { onDismiss() }
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        TransactionFormatting.highlightedSearchText(title, query: linkQuery)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(DesignTokens.ink)
                            // Owner, Dec 1, 2026 (one-line rule): a
                            // long name shrinks a little instead of
                            // wrapping.
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        if isExact {
                            Text("Same amount")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule().fill(DesignTokens.primaryFill)
                                )
                        }
                    }
                    // Amount highlights a search match; the date
                    // label never does (standing search rule).
                    (TransactionFormatting.highlightedSearchText(
                        TransactionFormatting.formatCents(purchase.amountCents),
                        query: linkQuery
                    ) + Text(" · \(TransactionFormatting.displayDay(purchase.date))"))
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.muted)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DesignTokens.muted)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isWorking)
    }

    @ViewBuilder
    private var unlinkConfirmContent: some View {
        // Build 99 (loading audit): the message names the linked
        // purchase, which arrives with the sheet's `.task` fetch —
        // until it resolves, skeletons hold the message's place
        // instead of the generic fallback swapping to the specific
        // line (and growing the sheet) after the sheet is showing.
        if !linkedSummaryLoaded {
            VStack(alignment: .leading, spacing: 16) {
                summaryHeader
                SkeletonTextBar(fraction: 0.86, height: 18)
                SkeletonTextBar(fraction: 0.68, height: 18)
            }
            .accessibilityLabel("Loading linked purchase")
        } else {
        VStack(alignment: .leading, spacing: 16) {
            summaryHeader
            Text(unlinkMessage)
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.ink)
            // Build 70, item 5 (owner, Nov 24, 2026): the Cancel
            // button is gone — the header back chevron + swipe-
            // right return to the list, so Cancel duplicated them.
            Button("Unlink") {
                Task {
                    isWorking = true
                    let ok = await viewModel.unlinkRefund(transaction)
                    isWorking = false
                    if ok { onDismiss() }
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(isWorking)
        }
        }
    }

    private var unlinkMessage: String {
        if let linkedSummary {
            return "This refund is linked to \(TransactionFormatting.displayMerchant(MerchantDisplayName.displayName(for: linkedSummary.merchant, rules: viewModel.merchantRules, aliases: viewModel.merchantAliases))) — \(TransactionFormatting.formatCents(linkedSummary.amountCents)) · \(TransactionFormatting.displayDay(linkedSummary.date)). Unlink it? It will count as an unlinked refund again."
        }
        return "This refund is linked to a purchase. Unlink it? It will count as an unlinked refund again."
    }


    // MARK: - Manage Refund (owner, Dec 18, 2026)

    private var manageRefundContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            summaryHeader
            Text(manageRefundStatus)
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.ink)
            if transaction.originalPurchaseId != nil {
                Button("Change Link") {
                    Task {
                        let ok = await viewModel.unlinkRefund(transaction)
                        if !ok { return }
                        flow = .linkCandidates
                        await loadLinkCandidates(resetScope: true)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                Button("Unlink") { flow = .unlinkConfirm }
                    .buttonStyle(TertiaryButtonStyle())
            } else {
                Button("Link to a Purchase") {
                    Task {
                        // A decided destination comes off first, so
                        // the money is never counted twice.
                        if viewModel.refundDestinations[transaction.id] != nil {
                            let ok = await viewModel.changeRefundDestination(transaction, to: nil)
                            if !ok { return }
                        }
                        flow = .linkCandidates
                        await loadLinkCandidates(resetScope: true)
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                Button(viewModel.refundDestinations[transaction.id] == nil
                       ? "Choose Where It Goes" : "Change Where It Goes") {
                    flow = .manageDestination
                    Task { manageDebtCents = await viewModel.fetchDebtBalanceCents() }
                }
                .buttonStyle(TertiaryButtonStyle())
                if viewModel.refundDestinations[transaction.id] != nil {
                    Button("Remove Destination") {
                        Task {
                            isWorking = true
                            let ok = await viewModel.changeRefundDestination(transaction, to: nil)
                            isWorking = false
                            if ok { onDismiss() }
                        }
                    }
                    .buttonStyle(TertiaryButtonStyle())
                    .disabled(isWorking)
                }
            }
        }
    }

    private var manageRefundStatus: String {
        if transaction.originalPurchaseId != nil {
            return "This refund is linked to its purchase."
        }
        if let label = viewModel.refundDestinationLabel(for: transaction) {
            return "Sent to \(label). Changing it moves the money back first."
        }
        return "This refund is not linked to a purchase yet."
    }

    private var manageDestinationContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            summaryHeader
            Text("Where should \(MoneyFormat.formatCents(abs(transaction.amountCents))) go?")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
            manageDestinationRow(.spending, fundId: nil, name: nil)
            manageDestinationRow(.tzedaka, fundId: nil, name: nil)
            manageDestinationRow(.extraSpending, fundId: nil, name: nil)
            ForEach(viewModel.activeEventFunds) { fund in
                manageDestinationRow(.eventFund, fundId: fund.id, name: fund.name)
            }
            if (manageDebtCents ?? 0) > 0 {
                manageDestinationRow(.debt, fundId: nil, name: nil)
            }
        }
    }

    private func manageDestinationRow(_ destination: RefundDestination, fundId: UUID?, name: String?) -> some View {
        Button {
            Task {
                isWorking = true
                let ok = await viewModel.changeRefundDestination(transaction, to: destination, fundId: fundId)
                isWorking = false
                if ok { onDismiss() }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(name ?? destination.label(fundNames: fundNames))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                Text(destination == .debt
                     ? "Pays down \(fundNames["debt"] ?? "Overspent (Past)") — \(MoneyFormat.formatCents(manageDebtCents ?? 0)) owed"
                     : destination.effectNote(fundNames: fundNames))
                    .font(.system(size: 13))
                    .foregroundStyle(DesignTokens.muted)
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isWorking)
    }

    // MARK: - Reclassify (build 52: the kinds sit directly in
    // the Actions sheet — there is no "Other" bucket and no
    // separate reclassify page. A kind tap lands here for its
    // reason; Cancel returns to the list, not to a reclassify
    // page. `charity` is never a reason here: it routes to the
    // guarded mark-as-charity path from the top action.)

    /// Exclude confirm (build 50, owner Nov 20, 2026): takes the
    /// row out of the spending math without changing its kind. It
    /// moves to the Trash — the admin can bring it back from the
    /// Trash — and the reason is required (audited, like Delete
    /// and Reclassify).
    private var excludeConfirmContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            summaryHeader
            Text("This takes it out of the spending math — it will not count toward weekly spending, and its kind stays as it is. It moves to the Trash. The admin can bring it back from the Trash. Give a reason to continue.")
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.ink)
            VStack(alignment: .leading, spacing: 6) {
                Text("Reason (Required)")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                TextField("Reason", text: $excludeReason, axis: .vertical)
                    .foregroundColor(DesignTokens.ink)
                    // Build 68 (item 7/13): 48pt minimum height,
                        // 14pt horizontal / 12pt vertical padding,
                        // 12pt radius — matches the other fields.
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(minHeight: 48, alignment: .leading)
                    .background(DesignTokens.fieldBackground)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(DesignTokens.border, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            if let excludeReasonError {
                SoftErrorBox(excludeReasonError)
            }
            // "Keep It" stays (build 70, item 5): this is a
            // confirmation dialog, and "Keep It" is the explicit
            // safe choice — the rule's stated exception. The
            // header back chevron also returns to the list, but
            // the safe answer in a destructive confirm reads
            // as a button, not a chevron to discover.
            TwoButtonRow {
                Button("Exclude") {
                    Task {
                        let reason = excludeReason.trimmingCharacters(in: .whitespaces)
                        guard !reason.isEmpty else {
                            excludeReasonError = "Reason required"
                            return
                        }
                        isWorking = true
                        let ok = await viewModel.exclude(transaction, reason: reason)
                        isWorking = false
                        if ok { onDismiss() }
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(isWorking)
            } secondary: {
                Button("Keep It") { flow = .list }
                    .buttonStyle(TertiaryButtonStyle())
            }
        }
    }

    private func reclassifyReasonContent(kind: TransactionKind) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            summaryHeader
            Text(kind == .income
                 ? "What kind of income is this? Leave blank to keep the bank name."
                 : "Add a reason if you want — it is optional.")
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.ink)
            VStack(alignment: .leading, spacing: 6) {
                Text(kind == .income ? "Income Source (Optional)" : "Reason (Optional)")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                TextField(kind == .income ? "e.g. Cheder" : "Reason", text: $reclassifyReason, axis: .vertical)
                    .foregroundColor(DesignTokens.ink)
                    // Build 68 (item 7/13): 48pt minimum height,
                        // 14pt horizontal / 12pt vertical padding,
                        // 12pt radius — matches the other fields.
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(minHeight: 48, alignment: .leading)
                    .background(DesignTokens.fieldBackground)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(DesignTokens.border, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            // Build 70, item 5 (owner, Nov 24, 2026): the Cancel
            // button is gone — the header back chevron + swipe-
            // right return to the list, so Cancel duplicated them.
            // Owner, Dec 1, 2026 — the Reason screen is gone from
            // the expense path (the Expense row tags and opens the
            // editor straight away); only the other kinds come
            // here, and the reason still feeds their audit log.
            Button("Continue") {
                Task {
                    // Owner, Dec 18, 2026: reason optional for
                    // every reclassify, income included — Continue
                    // works blank; server audits "no reason given".
                    let reason = reclassifyReason.trimmingCharacters(in: .whitespaces)
                    isWorking = true
                    let ok = await viewModel.reclassify(transaction, to: kind, reason: reason)
                    isWorking = false
                    if ok { onDismiss() }
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(isWorking)
        }
    }

    // MARK: - Delete

    private var deleteConfirmContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            summaryHeader
            if transaction.source == .manual {
                Text("This removes the hand-entered transaction and cannot be undone.")
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.ink)
                TwoButtonRow {
                    // Build 74 (B13): the one delete treatment —
                    // soft-red (FundsDangerButton), not the solid
                    // #dc2626 fill the build-68 style used. Keep It
                    // stays grey.
                    FundsDangerButton("Delete", isBusy: isWorking) {
                        Task {
                            isWorking = true
                            let ok = await viewModel.delete(transaction, reason: "")
                            isWorking = false
                            if ok { onDismiss() }
                        }
                    }
                } secondary: {
                    Button("Keep It") { flow = .list }
                        .buttonStyle(TertiaryButtonStyle())
                }
            } else {
                Text("This moves it to the Trash. The admin can bring it back from the Trash. Give a reason to continue.")
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.ink)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Reason (Required)")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    TextField("Reason", text: $deleteReason, axis: .vertical)
                        .foregroundColor(DesignTokens.ink)
                        // Build 68 (item 7/13): 48pt minimum height,
                        // 14pt horizontal / 12pt vertical padding,
                        // 12pt radius — matches the other fields.
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .frame(minHeight: 48, alignment: .leading)
                        .background(DesignTokens.fieldBackground)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(DesignTokens.border, lineWidth: 1))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                if let deleteReasonError {
                    SoftErrorBox(deleteReasonError)
                }
                TwoButtonRow {
                    // Build 74 (B13): same one delete treatment as
                    // Delete above — soft-red (FundsDangerButton).
                    // Moving to Trash is the delete action for a
                    // bank row. Keep It stays grey.
                    FundsDangerButton("Move to Trash", isBusy: isWorking) {
                        Task {
                            let reason = deleteReason.trimmingCharacters(in: .whitespaces)
                            guard !reason.isEmpty else {
                                deleteReasonError = "Reason required"
                                return
                            }
                            isWorking = true
                            let ok = await viewModel.delete(transaction, reason: reason)
                            isWorking = false
                            if ok { onDismiss() }
                        }
                    }
                } secondary: {
                    Button("Keep It") { flow = .list }
                        .buttonStyle(TertiaryButtonStyle())
                }
            }
        }
    }
}

// MARK: - Measured list sizing (owner, Dec 1, 2026 — "More" cut off)
//
// Same PreferenceKey measuring pattern as the merchant editor's
// fitted sheet: the list flow's first detent and the bottom fade
// are driven by the real layout, not a fixed fraction.

private struct ActionsListHeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct ActionsListContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct ActionsMoreBottomKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct ActionsContentBottomKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct ActionsViewportHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct ActionsBottomSafeInsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Build 74 (B12): applies `.presentationSizing(.fitted)` for
/// short confirm flows, `.presentationDetents` otherwise — the
/// two cannot both apply to the same sheet.
private struct ConfirmFittedSizing: ViewModifier {
    let fitted: Bool
    let detents: Set<PresentationDetent>
    func body(content: Content) -> some View {
        if fitted {
            content.presentationSizing(.fitted)
        } else {
            content.presentationDetents(detents)
        }
    }
}
