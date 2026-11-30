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
///   Rename Merchant (build 64, F-41 — out of "More", at the end
///   of this group). Build 64 (F-33) splits the old seven-row
///   Group 1: the two fund actions live in their own "Savings"
///   section below it (Cover with Savings, Add to Savings),
///   and Exclude + Delete sit below that, Delete last below its
///   own rule, in its own block — the actions are unchanged,
///   only the grouping.
///   Build 63 (Lean): the group renders as a flat list with no
///   "How It Counts" header, and Delete sits last below its own
///   rule, in its own block — the actions are unchanged, only
///   the look.
///   Purchase IS in the list now (it was not, even though the
///   charge IS a purchase). For a kind that lives in Group 2
///   (Transfer, Refund, Fund Charge, Payment, Cashback), the
///   current category is prepended to Group 1 marked — the current
///   category is always visible, never hidden in "More".
///
/// Build 62 (owner, Nov 22, 2026 — the Actions options "all look
/// the same"): every row is colour-coded from the transaction
/// colour code with an SF Symbol in a tinted chip, so each option
/// is easy to spot at a glance — Purchase ink, Income deep blue,
/// Tzedaka primary blue, Exclude grey, Delete red, and the two
/// fund actions share one muted slate family so they read as a
/// pair. The label names the category; the subline says what it
/// does (owner: "The word should just name the category").
/// - Group 2, "More", collapsed by default behind a "More"
///   disclosure row that expands inline: Transfer, Refund, Fund
///   Charge, Payment, Cashback. The sheet opens showing only
///   Group 1 + the More row.
/// - Build 64 (C-4, owner Nov 23, 2026): fitted detents, not a
///   full-screen cover (reverses the Nov 17 full-screen rule) —
///   .medium for the list, small for the confirms — with the
///   merchant + amount summary header at the top of every
///   confirm flow.
///
/// Subtitles STAY (owner, Nov 21, 2026 — they help many users).
/// "Tzedaka" IS the Tzedaka reclassify (there is no second
/// Tzedaka row; build 62 dropped the "Mark as" prefix — the label
/// is just the fund name, the subline says what it does), and
/// "Cover with Savings" (ask the fund to cover this charge) and
/// "Add to Savings" (count this amount toward the fund) are
/// different functions, so each appears exactly once, clearly
/// labelled, not literally merged. A refund row keeps
/// "Link to Purchase" in Group 1 (it was a TOP action; dropping it
/// would break refund linking).
///
/// Which actions appear is decided by the `actionGroups` table —
/// the clone uses this exact table (relaxed Nov 8, 2026: Charity
/// is offered on ANY charge; members do not see it at all — owner
/// rule, Nov 13, 2026: the sheet never renders a disabled row,
/// only actions that work). Per-kind applicability follows the
/// build-52 table, reorganised into the two groups (Transfer moves
/// from TOP to "More" for every kind):
///
/// | kind | Admin — Group 1 ("How It Counts" + "Savings" + rest) | Admin — Group 2 (More) | Member |
/// | charge | Purchase (current), Income, Tzedaka, Rename Merchant; Savings: Cover with Savings, Add to Savings; Exclude, Delete | Transfer, Refund, Fund Charge, Payment, Cashback | Purchase (current); Savings: Cover with Savings |
/// | refund | Refund (current), Link to Purchase, Purchase, Income, Rename Merchant; Savings: Add to Savings; Exclude, Delete | Transfer, Fund Charge, Payment, Cashback | — (no actions) |
/// | transfer, payment, fund_charge | current kind, Purchase, Income, Rename Merchant; Savings: Add to Savings where offered; Exclude, Delete | the other kinds | — |
/// | cashback | Cashback (current), Purchase, Income, Rename Merchant; Savings: Add to Savings; Exclude, Delete | Transfer, Refund, Fund Charge, Payment | — |
/// | charity | Tzedaka (current), Purchase, Income, Rename Merchant, Exclude, Delete | — (no More group) | — |
/// | income | Income (current), Purchase, Rename Merchant; Savings: Add to Savings; Exclude, Delete | Transfer, Refund, Fund Charge, Payment, Cashback | — |
/// | other | Other (current), Purchase, Income, Rename Merchant; Savings: Add to Savings; Exclude, Delete | Transfer, Refund, Fund Charge, Payment, Cashback | — |
///
/// "Add to Savings" only appears when `canDesignateAsSavings`
/// (admin, non-zero, live row, charge/income/refund/cashback).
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
        case extraFund
        case linkCandidates
        case unlinkConfirm
        case reclassifyReason(TransactionKind)
        case deleteConfirm
        /// Build 50 (owner, Nov 20, 2026): exclude this row from
        /// the spending math without reclassifying it — the owner
        /// had to misuse "Transfer" to get a row out of the math
        /// because there was no Exclude. Same server call as
        /// Delete → Trash (`exclude_transaction`, restorable),
        /// but labelled for its intent.
        case excludeConfirm
        /// Build 30: teachable merchant rename (name + fixed kind, when set,
        /// fixed kind, remembered for all matching rows).
        case rename
        /// Build 42 (owner, Nov 17, 2026): designate this row as a
        /// Savings transaction — money-in adds to Savings Available,
        /// a charge subtracts from it (Available → Pending →
        /// carried debt).
        case savingsConfirm
    }

    enum ActionKind: Hashable {
        case charity
        case extraFund
        case linkRefund
        /// Reclassify directly to a kind — the reclassify kinds
        /// sit in this sheet (build 52), so there is no
        /// "Other" bucket and no separate reclassify page.
        case reclassifyTo(TransactionKind)
        /// Build 42: count this amount toward the fund. A
        /// different function from "Use Extra Fund" (a coverage
        /// request), so it is its own action, not a merge.
        case designateSavings
        /// Build 50: take the row out of the spending math
        /// without reclassifying it.
        case exclude
        case delete
        case rename
    }

    /// Fixed-kind options for the rename flow: the server's kind
    /// values with plain labels. "No Fixed Kind" (nil) is name-only.
    private static let fixedKindOptions: [(raw: String, label: String)] = [
        ("charge", "Charge"),
        ("refund", "Refund"),
        ("fund_charge", "Fund Charge"),
        ("payment", "Payment"),
        ("cashback", "Cash Back"),
        ("charity", "Charity"),
        ("transfer", "Transfer"),
        ("income", "Income"),
    ]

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
    /// 2026): the household's `fund_names` map, so the Tzedaka /
    /// Cover with Savings action labels use the renamed fund's
    /// name. [:] means the defaults.
    let fundNames: [String: String]
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var flow: Flow = .list
    @State private var extraFundAmount: String = ""
    @State private var extraFundError: String?
    @State private var reclassifyReason: String = ""
    @State private var reclassifyReasonError: String?
    @State private var deleteReason: String = ""
    @State private var deleteReasonError: String?
    @State private var excludeReason: String = ""
    @State private var excludeReasonError: String?
    @State private var renameName: String = ""
    @State private var renameFixedKind: String?
    @State private var renameError: String?
    /// Build 47 (owner, Nov 19, 2026): the rename popup shows
    /// HOW the rule matches — "exact" (the current behaviour,
    /// normalised for case/punctuation) or "includes" (any future
    /// bank name containing the match words — build 74, editable
    /// in the sheet). Pre-filled from the existing rule when
    /// there is one, else Exact.
    @State private var renameMatchType: String = "exact"
    /// Build 47: the bank name as the bank sends it — the rule's
    /// stored source merchant when there is one, else this row's
    /// raw merchant. Shown raw, never Title-Cased.
    @State private var renameBankName: String = ""
    /// Build 74 (owner, Nov 25, 2026): the words an 'includes'
    /// rule matches on — editable in the sheet, separate from
    /// "Show as" (the display name) and from "From the Bank"
    /// (the raw bank name). Defaults to the bank name; pre-filled
    /// from the existing rule's pattern when there is one. Only
    /// sent to the server when the match type is "includes".
    @State private var renameMatchWords: String = ""
    @State private var linkCandidates: [Transaction]?
    @State private var linkedSummary: (merchant: String, amountCents: Int, date: String)?
    /// Build 99 (loading audit): true once the linked-purchase
    /// summary fetch (the sheet's `.task`) has resolved — the
    /// Unlink confirm's message must not swap from its generic
    /// fallback to the specific merchant line after the sheet is
    /// already showing.
    @State private var linkedSummaryLoaded = false
    /// Build 99 (loading audit): true once the existing-rule
    /// lookup for the Rename flow has resolved — the form's
    /// fields (Show as / Match / Words to Match) are pre-filled
    /// from it when one exists, so the form must not render with
    /// the defaults first and then flip. True until a Rename
    /// flow starts; reset to false on entry (see `select`).
    @State private var renameRuleLoaded = true
    @State private var isWorking: Bool = false
    /// Build 54: whether the "More" group is expanded. The sheet
    /// opens collapsed (Group 1 + the More row only); the toggle
    /// is instant, no animation (standing rule). Fresh per sheet
    /// open — a new sheet instance always starts collapsed.
    @State private var moreExpanded: Bool = false

    public init(
        transaction: Transaction,
        isAdmin: Bool,
        viewModel: TransactionsViewModel,
        fundNames: [String: String] = [:],
        onDismiss: @escaping () -> Void
    ) {
        self.transaction = transaction
        self.isAdmin = isAdmin
        self.viewModel = viewModel
        self.fundNames = fundNames
        self.onDismiss = onDismiss
    }

    /// The charity / Extra Fund display names (build 37 — fund
    /// rename): the custom name when stored, else the default.
    private var charityName: String { FundSectionID.charity.displayName(customNames: fundNames) }
    private var extraFundName: String { FundSectionID.fund.displayName(customNames: fundNames) }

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

    /// Whether "Add to <Extra Fund>" is offered for this row
    /// (build 42, owner Nov 17, 2026): admin only, a charge or a
    /// money-in kind (income / refund / cashback), a non-zero
    /// amount, and a live row — never a reversed or trashed one.
    /// Members never see it (owner rule, Nov 13, 2026: the sheet
    /// never renders a row that cannot work). Build 54 (owner, Nov
    /// 21, 2026): it lives in Group 1 ("How It Counts") of this
    /// sheet, next to the other math-driving actions, and routes
    /// to .savingsConfirm. It is a DIFFERENT function from "Cover
    /// with Savings" (a coverage request), so each appears exactly
    /// once, clearly labelled.
    private var canDesignateAsSavings: Bool {
        guard isAdmin else { return false }
        guard transaction.amountCents != 0 else { return false }
        guard transaction.state != .reversed && !transaction.isInTrash else { return false }
        switch transaction.kind {
        case .charge, .income, .refund, .cashback: return true
        default: return false
        }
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
        case .transfer: return "Move money between accounts, not spending"
        case .payment: return "Count it as a card payment"
        case .cashback: return "Count it as cash back"
        case .income: return "Count it as money in"
        case .charity: return "Count it as a charity gift"
        case .expense: return "Count it as a recurring living cost"
        case .other: return "Count it as something else"
        }
    }

    /// Build 64 (F-33/F-41): split the old Group 1 into its
    /// sections — "How It Counts" (the math-driving reclassifies
    /// and Link), "Savings" (Cover with Savings + Add to
    /// Savings — the two fund actions no longer sit adjacent
    /// inside one seven-row group), and "Remove" (Exclude +
    /// Delete, build 75 — their own subheader, so the destructive
    /// rows read as their own group instead of a continuation).
    /// The split is by action id, so the per-kind tables
    /// in `actionGroups` stay as they were; only the grouping
    /// changes. A group with a label renders a small section
    /// header above its rows (see `listContent`); the counting
    /// group keeps the flat build-63 look with no header.
    /// Rename Merchant (F-41) arrives here already appended to
    /// `group1` — it moved out of "More" into Group 1, at the end
    /// of the counting rows, because it is the most-used typing
    /// action and was the hardest to reach.
    private func grouped(_ group1: [SheetAction], more: [SheetAction]) -> [ActionGroup] {
        let savingsIds: Set<ActionKind> = [.extraFund, .designateSavings]
        let restIds: Set<ActionKind> = [.exclude, .delete]
        let counting = group1.filter { !savingsIds.contains($0.id) && !restIds.contains($0.id) }
        let savings = group1.filter { savingsIds.contains($0.id) }
        let rest = group1.filter { restIds.contains($0.id) }
        var groups: [ActionGroup] = []
        if !counting.isEmpty { groups.append(ActionGroup(label: nil, actions: counting)) }
        if !savings.isEmpty { groups.append(ActionGroup(label: "Savings", actions: savings)) }
        if !rest.isEmpty { groups.append(ActionGroup(label: "Remove", actions: rest)) }
        if !more.isEmpty { groups.append(ActionGroup(label: nil, actions: more, isMore: true)) }
        return groups
    }

    private var actionGroups: [ActionGroup] {
        let isVerified = transaction.state == .verified
        let charitySubline = isVerified
            ? "Counts it as a charity gift, out of weekly spending"
            : "Counts as a charity gift"
        let deleteSubline = transaction.source == .manual
            ? "Permanently deletes this hand-entered row"
            : "Moves this row to the Trash"
        // Build 69 (owner, Nov 24, 2026): every Actions sheet
        // option is one neutral ink — only Delete stands out, in
        // the standard destructive red. (Rename, Exclude, Cover
        // with Savings and Add to Savings were muted/slate before;
        // Tzedaka was primary blue; Link to Purchase was deep
        // blue — all ink now.)
        let rename = SheetAction(id: .rename, label: "Rename Merchant", subline: "Rename this merchant everywhere", colorHex: DesignTokens.inkHex, icon: "pencil")
        let delete = SheetAction(id: .delete, label: "Delete", subline: deleteSubline, colorHex: DesignTokens.errorTextHex, icon: "trash")
        let exclude = SheetAction(id: .exclude, label: "Exclude", subline: "Takes it out of the spending math", colorHex: DesignTokens.inkHex, icon: "eye.slash")
        // Build 54 (owner, Nov 21, 2026): the owner renamed "Pay
        // from Savings" to "Cover with Savings" (build 53 used
        // "Pay from Savings" for audit item 8). "Cover with
        // Savings" spends from the fund for this purchase; "Add
        // to Savings" moves this money into the fund — the two
        // labels say their direction, so they no longer read as
        // the same thing. Build 62: the two fund actions share
        // one muted slate family so they read as a pair.
        let extraFund = SheetAction(id: .extraFund, label: "Cover with \(extraFundName)", subline: "Use the fund to cover this charge", colorHex: DesignTokens.inkHex, icon: "shield")
        let charity = SheetAction(id: .charity, label: charityName, subline: charitySubline, colorHex: DesignTokens.inkHex, icon: "heart")
        let designate = SheetAction(id: .designateSavings, label: "Add to \(extraFundName)", subline: "Counts this amount toward the fund", colorHex: DesignTokens.inkHex, icon: "plus.circle")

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
        /// Refund, Fund Charge, Payment, Cashback), the current
        /// category is prepended to Group 1 marked — the current
        /// category is always visible, never hidden in "More".
        func current() -> SheetAction {
            let style = Self.kindStyle(transaction.kind)
            switch transaction.kind {
            case .charity:
                return SheetAction(id: .charity, label: charityName, subline: "Current category", colorHex: style.colorHex, icon: style.icon, isCurrent: true)
            default:
                return SheetAction(id: .reclassifyTo(transaction.kind), label: Self.kindLabel(transaction.kind, charityName: charityName), subline: "Current category", colorHex: style.colorHex, icon: style.icon, isCurrent: true)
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
                group1.append(extraFund)
                if canDesignateAsSavings { group1.append(designate) }
                group1.append(exclude)
                group1.append(delete)
                let group2 = [reclassify(.transfer), reclassify(.refund), reclassify(.fundCharge), reclassify(.payment), reclassify(.cashback)].compactMap { $0 }
                return grouped(group1 + [rename], more: group2)
            }
            // Owner rule (Nov 13, 2026): no disabled rows — a
            // member simply does not see the Tzedaka action.
            return grouped([current(), extraFund], more: [])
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
            expenseGroup1.append(exclude)
            expenseGroup1.append(delete)
            return grouped(expenseGroup1 + [rename], more: [])
        case .refund:
            guard isAdmin else { return [] }
            let linkSubline = transaction.originalPurchaseId != nil
                ? "Change or remove the purchase this refund is linked to"
                : "Link this refund to the purchase it came from"
            let link = SheetAction(id: .linkRefund, label: "Link to Purchase", subline: linkSubline, colorHex: DesignTokens.inkHex, icon: "link")
            var group1 = [current(), link]
            group1 += [reclassify(.charge), reclassify(.income)].compactMap { $0 }
            if canDesignateAsSavings { group1.append(designate) }
            group1.append(exclude)
            group1.append(delete)
            let group2 = [reclassify(.transfer), reclassify(.fundCharge), reclassify(.payment), reclassify(.cashback)].compactMap { $0 }
            return grouped(group1 + [rename], more: group2)
        case .transfer, .payment, .cashback, .fundCharge:
            guard isAdmin else { return [] }
            var group1 = [current()]
            group1 += [reclassify(.charge), reclassify(.income), reclassify(.expense)].compactMap { $0 }
            if canDesignateAsSavings { group1.append(designate) }
            group1.append(exclude)
            group1.append(delete)
            let group2 = [reclassify(.transfer), reclassify(.refund), reclassify(.fundCharge), reclassify(.payment), reclassify(.cashback)].compactMap { $0 }
            return grouped(group1 + [rename], more: group2)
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
            group1.append(exclude)
            group1.append(delete)
            return grouped(group1 + [rename], more: [])
        case .income:
            guard isAdmin else { return [] }
            var incomeGroup1 = [current()]
            // For an income row reclassify(.income) is nil (it is
            // the current kind). No Expense here: an expense is
            // money out, and an income row is money in.
            incomeGroup1 += [reclassify(.charge), reclassify(.income)].compactMap { $0 }
            if canDesignateAsSavings { incomeGroup1.append(designate) }
            incomeGroup1.append(exclude)
            incomeGroup1.append(delete)
            let incomeGroup2 = [reclassify(.transfer), reclassify(.refund), reclassify(.fundCharge), reclassify(.payment), reclassify(.cashback)].compactMap { $0 }
            return grouped(incomeGroup1 + [rename], more: incomeGroup2)
        case .other:
            guard isAdmin else { return [] }
            var otherGroup1 = [current()]
            // An unclassified row can be a recurring living cost —
            // Expense is offered here (unlike Income, where money
            // in can never be an expense).
            otherGroup1 += [reclassify(.charge), reclassify(.income), reclassify(.expense)].compactMap { $0 }
            if canDesignateAsSavings { otherGroup1.append(designate) }
            otherGroup1.append(exclude)
            otherGroup1.append(delete)
            let otherGroup2 = [reclassify(.transfer), reclassify(.refund), reclassify(.fundCharge), reclassify(.payment), reclassify(.cashback)].compactMap { $0 }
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
    /// there is an active fund to pick, or the row is already
    /// tagged (so it can be moved back to regular spending even
    /// after its fund ended — the fund list then offers only the
    /// "Regular Spending" row).
    private var showEventFundSection: Bool {
        guard transaction.kind == .charge, isAdmin,
              transaction.state != .reversed, !transaction.isInTrash else { return false }
        return !viewModel.activeEventFunds.isEmpty || transaction.eventFundId != nil
    }

    /// One event-fund row in the section below: the fund name, what
    /// it does ("Counts against the fund, not weekly spending"), and
    /// a checkmark when this row is already on that fund. Tapping a
    /// fund tags the row at once (optimistic, like reclassify —
    /// the sheet dismisses and the toast confirms); tapping
    /// "Regular Spending" untags it.
    @ViewBuilder
    private func eventFundRow(fund: EventFund?, isCurrent: Bool) -> some View {
        let label = fund?.name ?? "Regular Spending"
        let subline = fund == nil
            ? "Counts as a purchase against weekly spending"
            : "Counts against the fund, not weekly spending"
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
                    Text(subline)
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.muted)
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
                    _ = await viewModel.setTransactionEventFund(transaction, to: fund)
                    onDismiss()
                }
            } label: {
                HStack(spacing: 12) {
                    chip
                    VStack(alignment: .leading, spacing: 2) {
                        Text(label)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(DesignTokens.ink)
                        Text(subline)
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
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
    /// `showEventFundSection`): the active funds first, then
    /// "Regular Spending" when the row is tagged. Its own small
    /// muted header, like the "Savings" section — it reads as its
    /// own group instead of a continuation of the counting rows.
    @ViewBuilder
    private var eventFundSection: some View {
        if showEventFundSection {
            VStack(alignment: .leading, spacing: 6) {
                Text("Spending Fund")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DesignTokens.muted)
                VStack(spacing: 0) {
                    let funds = viewModel.activeEventFunds
                    ForEach(funds) { fund in
                        eventFundRow(fund: fund, isCurrent: transaction.eventFundId == fund.id)
                        if fund.id != funds.last?.id || transaction.eventFundId != nil {
                            Divider()
                        }
                    }
                    if transaction.eventFundId != nil {
                        eventFundRow(fund: nil, isCurrent: false)
                    }
                }
            }
        }
    }

    /// Payment Method (owner, Nov 30, 2026 — P2P review queue,
    /// layer 2): Mark-as — the row's method, taught as a merchant
    /// rule so future payments from this merchant stamp
    /// automatically. Admin only, live rows only (not reversed /
    /// trashed), any kind. Its own small muted header, like the
    /// event-fund section — it reads as its own group instead of
    /// a continuation of the counting rows.
    private var showPaymentMethodSection: Bool {
        guard isAdmin, transaction.state != .reversed, !transaction.isInTrash else { return false }
        return true
    }

    @ViewBuilder
    private var paymentMethodSection: some View {
        if showPaymentMethodSection {
            VStack(alignment: .leading, spacing: 6) {
                Text("Payment Method")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DesignTokens.muted)
                VStack(spacing: 0) {
                    let choices = P2PMethodChoice.allCases
                    ForEach(choices) { choice in
                        paymentMethodRow(choice: choice, isCurrent: P2PMethodChoice.current(for: transaction) == choice)
                        if choice != choices.last {
                            Divider()
                        }
                    }
                }
            }
        }
    }

    /// One Payment Method row: the method's brand icon (the marker
    /// alone resolves it) or a neutral chip for Not P2P, the label,
    /// and what tapping it does. The current method is a non-Button
    /// checkmark row, like the current event fund — a tap on it
    /// would re-apply the same value, and the standing rule is no
    /// greyed-out buttons, only buttons that work.
    @ViewBuilder
    private func paymentMethodRow(choice: P2PMethodChoice, isCurrent: Bool) -> some View {
        let chip = Group {
            if choice == .notP2P {
                ZStack {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(DesignTokens.ink.opacity(0.12))
                        .frame(width: 30, height: 30)
                    Image(systemName: "nosign")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                }
            } else {
                TransactionIconView(merchant: "", p2pMethod: choice.ruleValue, size: 30)
            }
        }
        if isCurrent {
            HStack(spacing: 12) {
                chip
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.label)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                    Text(choice.subline)
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.muted)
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
                    let ok = await viewModel.markAsP2PMethod(transaction, method: choice)
                    if ok { onDismiss() }
                }
            } label: {
                HStack(spacing: 12) {
                    chip
                    VStack(alignment: .leading, spacing: 2) {
                        Text(choice.label)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(DesignTokens.ink)
                        Text(choice.subline)
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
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
            .accessibilityLabel("Mark as \(choice.label)")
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
                    size: 34
                )
                Text(TransactionFormatting.displayMerchant(transaction.merchant))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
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
                    size: 34
                )
                Text(TransactionFormatting.displayMerchant(transaction.merchant))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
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
            return [.fraction(0.8), .large]
        case .rename, .linkCandidates:
            return [.medium, .large]
        default:
            return [.fraction(0.45), .medium]
        }
    }

    /// Build 74 (B12): the short confirm flows size to their
    /// content (.presentationSizing(.fitted)) instead of opening
    /// in a half-empty 0.45 sheet; the long flows (list, rename,
    /// link candidates) keep their detents.
    private var isConfirmFlow: Bool {
        switch flow {
        case .list, .rename, .linkCandidates:
            return false
        default:
            return true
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
            ScrollView {
                switch flow {
                case .list: listContent
                case .charityConfirm: charityConfirmContent
                case .extraFund: extraFundContent
                case .linkCandidates: linkCandidatesContent
                case .unlinkConfirm: unlinkConfirmContent
                case .reclassifyReason(let kind): reclassifyReasonContent(kind: kind)
                case .deleteConfirm: deleteConfirmContent
                case .excludeConfirm: excludeConfirmContent
                case .rename: renameContent
                case .savingsConfirm: savingsConfirmContent
                }
            }
        }
        .padding()
        // iPad width (owner, Nov 12, 2026): 600pt in the regular
        // size class, full-width on iPhone — same treatment as the
        // Weekly Budget sheet. Short confirms sit at the top of
        // the sheet (the ScrollView top-anchors them, build 74) —
        // the build-43 trailing Spacer is gone.
        .frame(width: horizontalSizeClass == .regular ? 600 : nil)
        // Build 64 (C-4): the fitted detents for this flow — the
        // modifier lives on the presented content, so the sheet
        // resizes when the flow changes (list → confirm). Short
        // confirms use .presentationSizing(.fitted) (build 74,
        // B12); long flows keep their detents.
        .modifier(ConfirmFittedSizing(fitted: isConfirmFlow, detents: sheetDetents))
        // Build 74 (owner, Nov 25, 2026 — "why is it so dark?"):
        // the one sheet in the app without an explicit white
        // background — every other sheet sets
        // `.presentationBackground(DesignTokens.surface)`, so this one rendered
        // with the system default and read dark against the
        // dimmed list behind it. The dim itself is the system
        // sheet scrim (no public API to lighten it).
        .presentationBackground(DesignTokens.surface)
        .presentationDragIndicator(.visible)
        // T-P2-1: the failure alert lives on this sheet, not on the
        // Transactions parent — an alert attached behind a presented
        // sheet never surfaces, so failures from markAsCharity,
        // reclassify, delete, designate-as-Savings and
        // link/unlinkRefund were invisible.
        .alert(
            viewModel.alertTitle ?? "Something Went Wrong",
            isPresented: $viewModel.showAlert,
            presenting: viewModel.alertMessage
        ) { _ in
            Button("Close", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .task {
            if transaction.originalPurchaseId != nil {
                linkedSummary = await viewModel.linkedPurchaseSummary(for: transaction)
            }
            linkedSummaryLoaded = true
        }
    }

    private var flowTitle: String {
        switch flow {
        case .list: return "Actions"
        case .charityConfirm: return "Mark as \(charityName) Gift"
        case .extraFund: return "Cover with \(extraFundName)"
        case .linkCandidates: return "Link Refund to Purchase"
        case .unlinkConfirm: return "Unlink Refund"
        case .reclassifyReason(let kind):
            // Build 67: tagging as an Expense is a reclassify
            // with a different outcome (and its own editor after),
            // so its title says so.
            return kind == .expense ? "Tag as Expense" : "Reclassify Transaction"
        case .excludeConfirm: return "Exclude Transaction"
        case .rename: return "Rename Merchant"
        // Build 64 (F-29): was "Designate as …" — the old name;
        // the action is "Add to …", so the confirm title matches it.
        case .savingsConfirm: return "Add to \(extraFundName)"
        case .deleteConfirm:
            return transaction.source == .manual ? "Delete Transaction" : "Move to Trash"
        }
    }

    // MARK: - List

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
            ForEach(actionGroups.indices, id: \.self) { groupIndex in
                let group = actionGroups[groupIndex]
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
                    // Build 64 (F-33): the one exception is the
                    // "Savings" section — it carries a small muted
                    // header, so the two fund actions read as
                    // their own group instead of a continuation of
                    // the counting rows. The counting group keeps
                    // the flat build-63 look with no header.
                    // Build 75: a labelled group (Savings / Remove)
                    // keeps its header tight to its rows (6pt) —
                    // the old 16pt (the list's own spacing) left a
                    // dead gap under the subheader.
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
                }
            }
            if showsNonCountingNote {
                Text("This row does not count toward weekly spending.")
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
            }
            // Event funds (owner, Nov 28, 2026 — core): the fund
            // picker lives below the counting actions, in its own
            // section — tagging a purchase is a counting choice,
            // and it sits next to the other math-driving actions.
            eventFundSection
            // Payment Method (owner, Nov 30, 2026 — P2P review
            // queue, layer 2): the Mark-as rows live below the
            // fund picker, in their own section.
            paymentMethodSection
        }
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
        if action.isCurrent {
            HStack(spacing: 12) {
                chip
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.label)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Self.actionColor(action.colorHex))
                    Text(action.subline)
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.muted)
                }
                Spacer()
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.primary)
            }
            .padding(.vertical, 12)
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
                        Text(action.subline)
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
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

    private func select(_ action: ActionKind) {
        switch action {
        case .charity:
            flow = .charityConfirm
        case .extraFund:
            extraFundAmount = String(format: "%.2f", Double(transaction.amountCents) / 100.0)
            flow = .extraFund
        case .linkRefund:
            if transaction.originalPurchaseId != nil {
                flow = .unlinkConfirm
            } else {
                flow = .linkCandidates
                Task {
                    linkCandidates = await viewModel.linkCandidates(for: transaction)
                }
            }
        case .reclassifyTo(let kind):
            // Tzedaka is never a reclassify row (it is the top
            // Tzedaka action), but the guard keeps the
            // charity path honest if one is ever constructed.
            if kind == .charity {
                flow = .charityConfirm
            } else {
                flow = .reclassifyReason(kind)
            }
        case .designateSavings:
            flow = .savingsConfirm
        case .exclude:
            flow = .excludeConfirm
        case .rename:
            renameName = TitleCase.apply(to: transaction.merchant.lowercased())
            renameFixedKind = nil
            renameMatchType = "exact"
            renameBankName = transaction.merchant
            renameMatchWords = transaction.merchant
            renameError = nil
            // Build 99 (loading audit): the form must not render
            // until the existing-rule lookup below has resolved —
            // it pre-fills the fields, and rendering the defaults
            // first would flip them (and grow the form by the
            // Words to Match block) after the sheet is showing.
            renameRuleLoaded = false
            flow = .rename
            // Build 47: when a rule already matches this bank name,
            // pre-fill from it — the stored display name, match
            // type and bank name — so editing a rule shows what it
            // already says instead of the defaults. Only what the
            // owner has not already edited while the rule loaded
            // gets overwritten.
            Task {
                defer { renameRuleLoaded = true }
                let initialName = renameName
                let initialKind = renameFixedKind
                let initialMatch = renameMatchType
                let initialWords = renameMatchWords
                if let rule = await viewModel.existingMerchantRule(for: transaction),
                   renameName == initialName, renameFixedKind == initialKind, renameMatchType == initialMatch, renameMatchWords == initialWords {
                    renameName = rule.displayName
                    renameFixedKind = rule.fixedKind
                    renameMatchType = rule.matchType
                    renameMatchWords = rule.patternText
                    if let source = rule.sourceMerchant, !source.isEmpty {
                        renameBankName = source
                    }
                }
            }
        case .delete:
            flow = .deleteConfirm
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
            Button("Mark as \(charityName)") {
                onDismiss()
                Task {
                    await viewModel.markAsCharity(transaction)
                }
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

    // MARK: - Designate as Savings (build 42, owner Nov 17, 2026)

    /// A FundsViewModel for the designate call: the sheet only owns
    /// a TransactionsViewModel, so one is built here from the same
    /// client / household / role. It loads fresh fund figures inside
    /// `designateTransactionAsSavings` before it splits anything.
    /// Nil when there is no signed-in user id to build the context
    /// from — the action is then refused, never attempted half-built.
    /// (The shell also owns a FundsViewModel for Review; it is not
    /// reachable from this sheet, and this throwaway instance is
    /// enough — the call refreshes its own figures and the Funds
    /// tab re-reads on its next refresh.)
    private func makeFundsViewModel() -> FundsViewModel? {
        guard let userId = viewModel.currentUserId else { return nil }
        // Build 43 (owner, Nov 17, 2026 — item 16): the throwaway
        // instance gets the sheet's fund names, so its toasts and
        // alerts read with the fund's CURRENT display name.
        let fundsViewModel = FundsViewModel(context: FundsContext(
            client: viewModel.client,
            householdId: viewModel.householdId,
            role: isAdmin ? .admin : .member,
            userId: userId
        ))
        fundsViewModel.fundNames = fundNames
        return fundsViewModel
    }

    private var savingsConfirmContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            summaryHeader
            Text(savingsMessage)
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.ink)
            // Build 70, item 5 (owner, Nov 24, 2026): the Cancel
            // button is gone — the header back chevron + swipe-
            // right return to the list, so Cancel duplicated them.
            // Build 64 (F-29): same rename as the confirm
            // title above — the button must read "Add to …",
            // not the old "Designate as …".
            Button("Add to \(extraFundName)") {
                Task {
                    isWorking = true
                    guard let fundsViewModel = makeFundsViewModel() else {
                        isWorking = false
                        viewModel.showAlert(title: "Could Not Add to \(extraFundName)", message: "Could not load your household. Try again.")
                        return
                    }
                    let message = await fundsViewModel.designateTransactionAsSavings(transaction)
                    isWorking = false
                    if let message {
                        viewModel.showConfirmation(message, kind: .success)
                        onDismiss()
                    } else {
                        viewModel.showAlert(
                            title: fundsViewModel.alertTitle ?? "Could Not Add to \(extraFundName)",
                            message: fundsViewModel.alertMessage ?? "Could not add this transaction to the fund. Try again."
                        )
                    }
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(isWorking)
        }
    }

    private var savingsMessage: String {
        let amount = TransactionFormatting.amountDisplay(for: transaction).text
        let merchant = TransactionFormatting.displayMerchant(transaction.merchant)
        if transaction.kind.isMoneyIn {
            return "This adds \(amount) to the \(extraFundName) Available balance — “\(merchant)” is already in checking, so it counts immediately, with no pending state. If money is owed back, the fund's shortfall is covered first and the rest is added to Available."
        }
        return "This takes \(amount) out of the \(extraFundName) Available balance for “\(merchant)”. If Available runs out, the rest comes from Pending top-ups, then adds to carried debt. The transaction row itself stays a charge — it still counts toward weekly spending; only the fund balance moves."
    }

    // MARK: - Extra Fund

    private var extraFundContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            summaryHeader
            Text("Ask the admin to cover “\(TransactionFormatting.displayMerchant(transaction.merchant))” (\(TransactionFormatting.amountDisplay(for: transaction).text)) from the \(extraFundName)?")
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.ink)
            VStack(alignment: .leading, spacing: 6) {
                FieldLabel("Amount", required: true)
                DollarTextField(text: $extraFundAmount, minHeight: 48)
            }
            if let extraFundError {
                SoftErrorBox(extraFundError)
            }
            // Build 70, item 5 (owner, Nov 24, 2026): the Cancel
            // button is gone — the header back chevron + swipe-
            // right return to the list, so Cancel duplicated them.
            Button("Send Request") {
                Task {
                    guard let cents = TransactionFormatting.parseDollarsStrict(extraFundAmount),
                          cents > 0 else {
                        extraFundError = "Enter a positive amount."
                        return
                    }
                    // T-P2-6: a request can never exceed the
                    // charge it covers.
                    guard cents <= transaction.amountCents else {
                        extraFundError = "The request can't be more than the charge (\(TransactionFormatting.amountDisplay(for: transaction).text))."
                        return
                    }
                    isWorking = true
                    let ok = await viewModel.requestExtraFund(for: transaction, amountCents: cents)
                    isWorking = false
                    if ok { onDismiss() }
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(isWorking)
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
                SkeletonBlock(width: 180, height: 15)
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
    private var renameContent: some View {
        // Build 99 (loading audit): the form renders only once
        // the existing-rule lookup has resolved — see
        // `renameRuleLoaded` in `select(.rename)`.
        if !renameRuleLoaded {
            renameSkeleton
        } else {
        VStack(alignment: .leading, spacing: 16) {
            summaryHeader
            VStack(alignment: .leading, spacing: 6) {
                Text("From the Bank")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                Text(renameBankName)
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.ink)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Show as")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                TextField("", text: $renameName)
                    .foregroundColor(DesignTokens.ink)
                    // Build 68 (item 7/13): 48pt field, 14pt
                    // horizontal padding, 12pt radius — same height
                    // as every other field in this sheet.
                    .padding(.horizontal, 14)
                    .frame(minHeight: 48, alignment: .leading)
                    .background(DesignTokens.fieldBackground)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(DesignTokens.border, lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Match")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                // Build 74 (B4): the Funds slider (SquarishPicker),
                // not a segmented pill — 48pt tall, like the
                // segmented control it replaces.
                SquarishPicker([("exact", "Exact Name Only"), ("includes", "Any Name Containing This")], selection: $renameMatchType, minHeight: 48)
                    .accessibilityIdentifier("rename.matchTypePicker")
            }
            // Build 74 (owner, Nov 25, 2026): the words the rule
            // matches on, editable — only for "Any Name Containing
            // This". Separate from "Show as" (the display name)
            // and from "From the Bank" (the raw bank name): what
            // the owner types here is what the rule matches on.
            if renameMatchType == "includes" {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Words to Match")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    TextField("", text: $renameMatchWords)
                        .foregroundColor(DesignTokens.ink)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48, alignment: .leading)
                        .background(DesignTokens.fieldBackground)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(DesignTokens.border, lineWidth: 1))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .accessibilityIdentifier("rename.matchWords")
                    // One short plain line, muted hint style — it
                    // explains the match; the behaviour itself lives
                    // server-side.
                    MutedLine(text: "Any future bank name containing these words gets this name.")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Always Count as")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                Picker("", selection: $renameFixedKind) {
                    Text("No Fixed Kind").tag(nil as String?)
                    ForEach(Self.fixedKindOptions, id: \.0) { option in
                        Text(option.label).tag(option.raw as String?)
                    }
                }
                .pickerStyle(.menu)
            }
            if let renameError {
                SoftErrorBox(renameError)
            }
            // Build 70, item 5 (owner, Nov 24, 2026): the Cancel
            // button is gone — the header back chevron + swipe-
            // right return to the list, so Cancel duplicated them.
            Button("Save Name") {
                Task {
                    let name = renameName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else {
                        renameError = "Enter a name."
                        return
                    }
                    // Build 74: the match words must not be blank
                    // when the rule matches by containing them.
                    let words = renameMatchWords.trimmingCharacters(in: .whitespacesAndNewlines)
                    if renameMatchType == "includes" && words.isEmpty {
                        renameError = "Enter the words to match."
                        return
                    }
                    isWorking = true
                    let ok = await viewModel.renameMerchant(transaction, to: name, fixedKind: renameFixedKind, matchType: renameMatchType, pattern: renameMatchType == "includes" ? words : nil)
                    isWorking = false
                    if ok { onDismiss() }
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(isWorking)
        }
        }
    }

    // MARK: - Link / unlink refund

    private var linkCandidatesContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            summaryHeader
            if let linkCandidates {
                if linkCandidates.isEmpty {
                    Text("No Matching Purchase Found")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    Text(
                        "No charge on the same card in the 90 days before \(TransactionFormatting.fmtLong(transaction.date)). If the purchase was older, on another card, or under a different name, it cannot be linked from here."
                    )
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.muted)
                } else {
                    Text("Choose the purchase this refund came from.")
                        .font(.system(size: 15))
                        .foregroundStyle(DesignTokens.ink)
                    VStack(spacing: 0) {
                        ForEach(linkCandidates) { purchase in
                            Button {
                                Task {
                                    isWorking = true
                                    let ok = await viewModel.linkRefund(transaction, to: purchase)
                                    isWorking = false
                                    if ok { onDismiss() }
                                }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(TransactionFormatting.displayMerchant(purchase.merchant))
                                            .font(.system(size: 16, weight: .bold))
                                            .foregroundStyle(DesignTokens.ink)
                                        Text("\(TransactionFormatting.formatCents(purchase.amountCents)) · \(TransactionFormatting.displayDay(purchase.date))")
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
                            if purchase.id != linkCandidates.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            } else {
                // Build 99 (loading audit): skeletons shaped like
                // the candidate rows (merchant line + amount ·
                // date line, same padding), not the centred logo
                // loader — the list swaps in place, top-anchored
                // under the same prompt line, so nothing moves.
                Text("Choose the purchase this refund came from.")
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.ink)
                VStack(spacing: 0) {
                    ForEach(0..<3, id: \.self) { index in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                SkeletonBlock(width: 160, height: 16)
                                SkeletonBlock(width: 120, height: 14)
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
                SkeletonBlock(width: 260, height: 15)
                SkeletonBlock(width: 200, height: 15)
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
            return "This refund is linked to \(TransactionFormatting.displayMerchant(linkedSummary.merchant)) — \(TransactionFormatting.formatCents(linkedSummary.amountCents)) · \(TransactionFormatting.displayDay(linkedSummary.date)). Unlink it? It will count as an unlinked refund again."
        }
        return "This refund is linked to a purchase. Unlink it? It will count as an unlinked refund again."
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
            Text(kind == .expense
                 ? "Give a reason for tagging this transaction as a recurring expense. It stops counting toward weekly spending, and appears in Recurring Expenses."
                 : "Give a reason for reclassifying this transaction.")
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.ink)
            VStack(alignment: .leading, spacing: 6) {
                Text("Reason (Required)")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                TextField("Reason", text: $reclassifyReason, axis: .vertical)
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
            if let reclassifyReasonError {
                SoftErrorBox(reclassifyReasonError)
            }
            // Build 70, item 5 (owner, Nov 24, 2026): the Cancel
            // button is gone — the header back chevron + swipe-
            // right return to the list, so Cancel duplicated them.
            Button(kind == .expense ? "Tag as Expense" : "Continue") {
                Task {
                    let reason = reclassifyReason.trimmingCharacters(in: .whitespaces)
                    guard !reason.isEmpty else {
                        reclassifyReasonError = "Reason required"
                        return
                    }
                    isWorking = true
                    if kind == .expense {
                        // Build 67: tagging is NOT the plain
                        // reclassify RPC — it also creates the
                        // expense row. On success the Actions
                        // sheet closes and the expense editor
                        // opens from the sheet's onDismiss (see
                        // pendingTaggedExpense) — the 400ms sleep
                        // is gone (owner, Nov 25, 2026 — same fix
                        // as build 78 item 9).
                        if let expense = await viewModel.tagExpense(transaction, reason: reason) {
                            isWorking = false
                            viewModel.pendingTaggedExpense = expense
                            onDismiss()
                        } else {
                            isWorking = false
                        }
                    } else {
                        let ok = await viewModel.reclassify(transaction, to: kind, reason: reason)
                        isWorking = false
                        if ok { onDismiss() }
                    }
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
