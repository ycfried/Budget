import SwiftUI
import OnBudgetKit

/// One Transactions row + its detail panel (CLONE_SPEC §7.2).
///
/// The text column is exactly as tall as the 40pt icon, split
/// into two halves (owner, Nov 14, 2026): the merchant name sits
/// centred on the icon's top half, the badges line centred on its
/// bottom half. Row line 1: icon, ALL-CAPS merchant (bold) —
/// ALWAYS the merchant name, even for transfers (build 50, owner
/// Nov 20, 2026: the transfer title hid the merchant) — signed
/// amount, chevron (rotates when open). Line 2 (collapsed only):
/// plain grey state text (+ a "Transfer" badge for transfers) +
/// "`Today` · ••1005" meta — the source is NOT shown here (build
/// 42, owner Nov 17, 2026: source shows only in the expanded
/// detail); the badges hide while the card is open, because the
/// detail already says all of it (owner, Nov 12, 2026). Row
/// accessible name: merchant + amount + day + status + "— show
/// detail".
///
/// Detail: labelled rows Date (long) / Account / Status
/// (plain grey text) / Source (plain grey text) (+ Refund Link row
/// for refunds; + Amount row for refunded purchases, whose
/// collapsed amount is struck through; + Type row, the bottom row
/// — the kind in the Actions sheet's labels, build 65). Then the Actions button —
/// one small tertiary button, only when the viewer has any action
/// on that row. Build 75 (owner, Nov 25, 2026): the detail is ONE
/// card with the header — the rows flow directly under it, no inner
/// panel box and no divider rows between them (the old inner box +
/// dividers read as a listing with a dropdown, not one unit).
/// The bold merchant — amount header is gone (owner,
/// Nov 13, 2026): the collapsed row already says both, so
/// repeating them here said the merchant and the price twice. No
/// explainer sentences: the facts already say it.
/// The whole row is the tap target — the chevron is only a visual
/// hint. Expand/collapse is instant, no animation at all (owner
/// decision, Nov 15, 2026 — build 34: the motion itself was ugly,
/// not just the fade).
public struct TransactionRowView: View {
    let transaction: Transaction
    /// Institution name for the card suffix, when known.
    let institutionName: String?
    let isExpanded: Bool
    let hasActions: Bool
    /// The active search query (build 41, owner Nov 17, 2026):
    /// the matched part of the merchant name and the amount is
    /// highlighted, so the user can see why the row matched.
    /// Dec 5, 2026 (search by fund / type): the fund label and
    /// the Transfer / Expense badges highlight too, and the
    /// detail's Type row highlights once expanded — a row found
    /// by "chanukah" or "refund" shows why. Empty when no search
    /// is active — the row renders unchanged.
    let searchQuery: String
    /// Build 52 (week mode): this charge has a linked refund —
    /// its amount nets to $0 in the header total. Build 53 (owner,
    /// Nov 21, 2026): the row shows the amount struck through and
    /// the status reads just "Refunded" (replacing
    /// "Pending"/"Posted"); the original amount stays visible in
    /// the expanded detail.
    let isRefunded: Bool
    /// Owner, Nov 26, 2026 (Needs Review): this row is one side
    /// of a pending duplicate pair — a small blue dot sits on
    /// the icon's corner so it can be spotted in the list.
    let isPendingDuplicate: Bool
    /// Event funds (owner, Nov 28, 2026 — core): the name of the
    /// event fund this row is tagged to, when it is — the row
    /// shows a small label for which fund it is on. Nil renders
    /// nothing. The name comes from the owning view (the view
    /// model resolves it from the loaded funds).
    let eventFundName: String?
    /// Split purchase (owner, Dec 1, 2026): the row's parts, when
    /// it is split between Spending and Tzedaka. Nil / empty
    /// renders nothing. The row still shows its TOTAL in Spending
    /// ink with a small "Split" label (the task's row rule — a
    /// split row is never wholly Tzedaka, since both parts are
    /// > 0); the expanded detail lists the parts.
    let splitParts: [SplitAllocation]?
    /// Where an unlinked refund's money was sent (owner, Dec 16,
    /// 2026), nil when undecided/linked.
    let refundDestinationLabel: String?
    /// Merchant rules + confirmed aliases for the row title
    /// (owner, Dec 2, 2026 — display follows aliases): a merged
    /// bank row reads under its rule's display name, not the raw
    /// bank name. Empty until the view model's detached load
    /// lands; the title then re-renders with the resolved name.
    let merchantRules: [MerchantRule]
    let merchantAliases: [MerchantAlias]
    let onToggle: () -> Void
    let onActions: () -> Void

    public init(
        transaction: Transaction,
        institutionName: String? = nil,
        isExpanded: Bool,
        hasActions: Bool,
        searchQuery: String = "",
        isRefunded: Bool = false,
        isPendingDuplicate: Bool = false,
        eventFundName: String? = nil,
        splitParts: [SplitAllocation]? = nil,
        refundDestinationLabel: String? = nil,
        merchantRules: [MerchantRule] = [],
        merchantAliases: [MerchantAlias] = [],
        onToggle: @escaping () -> Void,
        onActions: @escaping () -> Void
    ) {
        self.transaction = transaction
        self.institutionName = institutionName
        self.isExpanded = isExpanded
        self.hasActions = hasActions
        self.searchQuery = searchQuery
        self.isRefunded = isRefunded
        self.isPendingDuplicate = isPendingDuplicate
        self.eventFundName = eventFundName
        self.splitParts = splitParts
        self.refundDestinationLabel = refundDestinationLabel
        self.merchantRules = merchantRules
        self.merchantAliases = merchantAliases
        self.onToggle = onToggle
        self.onActions = onActions
    }

    /// The row's amount under the one shared kind rule
    /// (TransactionFormatting.amountDisplay): money in deep blue
    /// with "+", charity primary blue, transfers / payments /
    /// trashed rows grey, spending ink, event-fund charges gold —
    /// never green or red (owner, Nov 17, 2026 — build 42; gold
    /// added owner, Dec 1, 2026).
    private var amount: (text: String, color: Color) {
        TransactionFormatting.amountDisplay(for: transaction)
    }

    /// The icon's edge — the text column is exactly this tall, split
    /// into two equal halves (owner, Nov 14, 2026): the merchant
    /// name sits centred on the icon's top half, the badges line
    /// centred on its bottom half, so the two lines are spread
    /// across the icon instead of the name hugging the top with the
    /// badges crammed just under it.
    private let iconSize: CGFloat = 40

    /// Gap between the icon and the text column (the outer header
    /// HStack's spacing). The expanded detail is indented by the
    /// row padding (14) + iconSize + this gap, so its labels sit
    /// under the merchant name, not under the icon (owner,
    /// Nov 25, 2026).
    private let iconTextGap: CGFloat = 10

    /// Gap between the merchant name, the amount, and the chevron
    /// in the header's top half. Static so the expanded detail
    /// can share the same geometry (owner, Dec 1, 2026).
    static let headerRowGap: CGFloat = 10

    /// Fixed slot for the expand chevron. The amount and the
    /// date/card share one right edge: the amount is inset by this
    /// slot + headerRowGap, and the date line carries the same
    /// trailing inset, so the right edge is a straight line
    /// (owner, Nov 25, 2026 — the column read ragged because the
    /// chevron only sat on the amount line). Static so the
    /// expanded detail can share the same geometry (owner,
    /// Dec 1, 2026).
    static let chevronSlotWidth: CGFloat = 16

    /// Trailing inset for the expanded detail's right-side values
    /// (owner, Dec 1, 2026): the chevron slot + the header gap —
    /// the same 26pt the date line carries — so Source / Type /
    /// Actions end on the price/date column instead of running
    /// under the chevron. Derived from the two constants above,
    /// so the header and the detail can't drift apart.
    static let detailValueTrailingInset: CGFloat = chevronSlotWidth + headerRowGap

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(alignment: .top, spacing: iconTextGap) {
                    ZStack(alignment: .topTrailing) {
                        TransactionIconView(
                            merchant: transaction.merchant,
                            institutionName: institutionName,
                            // Build 53 (owner, Nov 21, 2026): only a
                            // bank row (transfer / card payment) keeps
                            // the bank logo — an unmapped merchant gets
                            // the monogram, never the bank logo.
                            isBankRow: transaction.kind == .transfer || transaction.kind == .payment,
                            p2pMethod: transaction.p2pMethod,
                            plaidLogoURL: transaction.plaidLogoURL,
                            // Owner, Dec 1, 2026 (merchant icons):
                            // the card suffix lets a scoped rule's
                            // icon apply only to rows on a picked
                            // account.
                            cardSuffix: transaction.cardSuffix,
                            size: iconSize
                        )
                        // Owner, Nov 26, 2026 (Needs Review): the
                        // blue dot on the icon's corner, marking
                        // a row in a pending duplicate pair. The
                        // white ring keeps it readable on any logo.
                        if isPendingDuplicate {
                            Circle()
                                .fill(DesignTokens.primary)
                                .frame(width: 11, height: 11)
                                .overlay(Circle().stroke(Color.white, lineWidth: 2))
                                .offset(x: 3, y: -3)
                        }
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        // Top half: merchant + amount + chevron.
                        // The title is ALWAYS the merchant name
                        // (build 50, owner Nov 20, 2026) — a
                        // transfer used to show "Transfer to" here
                        // and hide the merchant — in ALL CAPS
                        // (build 65: `rowTitle` uppercases via the
                        // shared `displayMerchant` helper, so the
                        // collapsed row, its search highlight, and
                        // its accessibility label all agree). The
                        // kind is a badge on the bottom line; the
                        // direction + other account live in the
                        // detail panel.
                        HStack(spacing: Self.headerRowGap) {
                            TransactionFormatting.highlightedSearchText(
                                TransactionFormatting.rowTitle(for: transaction, rules: merchantRules, aliases: merchantAliases),
                                query: searchQuery
                            )
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(DesignTokens.ink)
                                .lineLimit(1)
                            Spacer()
                            TransactionFormatting.highlightedSearchText(amount.text, query: searchQuery)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(amount.color)
                                // Tabular figures (owner, Nov 25, 2026):
                                // digits share one width, so $7.41 and
                                // $36.69 line up down the column instead
                                // of reading ragged.
                                .monospacedDigit()
                                // Build 53 (owner, Nov 21, 2026): a
                                // refunded purchase shows its amount
                                // struck through — the week's total
                                // already nets it to $0, and the
                                // struck-through amount still reads
                                // as the original charge.
                                .strikethrough(isRefunded)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(DesignTokens.muted)
                                // Fixed slot (owner, Nov 25, 2026): the
                                // chevron's width no longer shifts with
                                // the row — the amount and the date line
                                // share one right edge (see the date's
                                // trailing inset below).
                                .frame(width: Self.chevronSlotWidth, alignment: .center)
                                .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        }
                        .frame(height: iconSize / 2)
                        // Bottom half: state + date meta — always
                        // visible, open or closed (owner, Nov 25,
                        // 2026): hiding it on expand shrank the
                        // header a line while the detail grew, and
                        // the info read as jumping down. Badges are
                        // plain grey text, no pills, no tint
                        // (build 42, owner Nov 17, 2026 — Version A);
                        // the source is NOT shown here — it shows
                        // only in the expanded detail view.
                        HStack(spacing: 8) {
                            // Transfer badge (build 50, owner
                            // Nov 20, 2026): the merchant stays
                            // on the top line, and the kind
                            // reads here as plain grey text, no
                            // pill (build 42, Version A) —
                            // never a bare "Transfer to" in
                            // place of the merchant name. Dec 5,
                            // 2026 (search by type): the badge
                            // highlights a type match, like the
                            // merchant above it.
                            if transaction.kind == .transfer {
                                TransactionFormatting.highlightedSearchText("Transfer", query: searchQuery)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(DesignTokens.muted)
                                    .lineLimit(1)
                            }
                            // Expense badge (owner, Dec 1, 2026 —
                            // Counts-as + expense ordering): a row
                            // tagged as an expense reads as one in
                            // the collapsed list, not only in the
                            // expanded detail's Type row ("Expense",
                            // via typeLabel) — the same plain grey
                            // badge the Transfer kind wears, no pill
                            // (build 42, Version A). Without it a
                            // merged expense row looked exactly like
                            // a purchase until expanded. Dec 5,
                            // 2026 (search by type): the badge
                            // highlights a type match.
                            if transaction.kind == .expense {
                                TransactionFormatting.highlightedSearchText("Expense", query: searchQuery)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(DesignTokens.muted)
                                    .lineLimit(1)
                            }
                            // Build 53 (owner, Nov 21, 2026): the
                            // status IS "Refunded" — it replaces
                            // "Pending"/"Posted", it does not sit
                            // next to it ("Refunded Pending" read
                            // as neither one clearly). Visible
                            // style: primary blue semibold, not
                            // small grey text.
                            if isRefunded {
                                Text("Refunded")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(DesignTokens.primary)
                                    .lineLimit(1)
                            } else {
                                Text(TransactionFormatting.stateWord(for: transaction))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(DesignTokens.muted)
                                    .lineLimit(1)
                            }
                            // Event funds (owner, Nov 28, 2026 —
                            // core): the small label for which fund
                            // the row is on. Plain grey text like
                            // the other badges — no pill (owner,
                            // Nov 17, 2026 — Version A). Dec 5,
                            // 2026 (search by fund): the name
                            // highlights a fund match, like the
                            // merchant above it — the "· " bullet
                            // stays a separate Text, so the bare
                            // fund name is the highlighted text
                            // (a query that contains the name, e.g.
                            // "chanukah" for "Chanuka", highlights
                            // the whole name).
                            if let eventFundName {
                                (Text("· ") + TransactionFormatting.highlightedSearchText(
                                    eventFundName,
                                    query: searchQuery
                                ))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(DesignTokens.muted)
                                    .lineLimit(1)
                            }
                            // Split purchase (owner, Dec 1, 2026):
                            // the small "Split" label next to the
                            // state — the row keeps its total in
                            // Spending ink, and the detail lists
                            // the parts. Plain grey text, no pill.
                            if let splitParts, !splitParts.isEmpty {
                                Text("· Split")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(DesignTokens.muted)
                                    .lineLimit(1)
                            }
                            Spacer()
                            // Date + card sit at the row's trailing edge —
                            // a fixed column that never moves with the
                            // badge widths (owner, Nov 11, 2026).
                            // Owner, Dec 14, 2026: the date label
                            // ("Today", "Dec 4") is NEVER a search
                            // match and NEVER highlighted — it is
                            // plain text, outside the highlight
                            // path entirely. Only the card suffix
                            // beside it can light up, and only
                            // when a query word actually matches
                            // the suffix digits.
                            // Dec 3, 2026 — T-21: the badges above have
                            // no truncation guard beyond the fund
                            // label's `lineLimit(1)` — a long fund name
                            // + Split + state used to compress this
                            // date instead. The date keeps its width
                            // (`layoutPriority`) and the badges give:
                            // the fund label truncates first, the short
                            // badges never wrap.
                            (Text("\(TransactionFormatting.displayDay(transaction.date)) · ")
                                + TransactionFormatting.highlightedSearchText(
                                    TransactionFormatting.cardLabel(for: transaction),
                                    query: SearchMatch.tokens(searchQuery)
                                        .filter { transaction.cardSuffix.contains($0) }
                                        .joined(separator: " ")
                                ))
                                .font(.system(size: 13))
                                .foregroundStyle(DesignTokens.muted)
                                .lineLimit(1)
                                .layoutPriority(1)
                                // Same trailing inset as the amount's
                                // chevron slot + gap (owner, Nov 25,
                                // 2026): the date's right edge lines up
                                // with the amount's, so the column's
                                // right edge is a straight line.
                                .padding(.trailing, Self.detailValueTrailingInset)
                        }
                        .frame(height: iconSize / 2)
                    }
                }
                // The whole card is the tap target — the padding is
                // inside the button, so taps on the card edge toggle
                // too; the chevron is only a visual hint. When
                // expanded the detail follows directly underneath,
                // so the header keeps only a small bottom gap
                // (owner, Nov 15, 2026): the full 14pt plus the
                // detail's own top padding left a dead blank line
                // between the header and the first detail row.
                .padding(.top, 14)
                .padding(.horizontal, 14)
                .padding(.bottom, isExpanded ? 4 : 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                "\(TransactionFormatting.rowTitle(for: transaction, rules: merchantRules, aliases: merchantAliases)) \(amount.text) \(TransactionFormatting.displayDay(transaction.date)) \(isRefunded ? "Refunded" : TransactionFormatting.stateWord(for: transaction)) — show detail"
            )
            .accessibilityIdentifier("transaction.row")

            if isExpanded {
                TransactionDetailView(
                    transaction: transaction,
                    hasActions: hasActions,
                    isRefunded: isRefunded,
                    splitParts: splitParts,
                    refundDestinationLabel: refundDestinationLabel,
                    searchQuery: searchQuery,
                    onActions: onActions
                )
                .padding(.top, 2)
                // Indented to the header text column (owner,
                // Nov 25, 2026): the row padding (14) + icon (40)
                // + icon-to-text gap, so Source/Type/Edit sit under
                // the merchant name instead of under the icon.
                .padding(.leading, 14 + iconSize + iconTextGap)
                .padding(.trailing, 14)
                .padding(.bottom, 14)
            }
        }
        // Expanded highlight (owner, Dec 18, 2026): a jump lands
        // on this row expanded — tint it so the eye finds it.
        .background(isExpanded ? DesignTokens.primary.opacity(0.08) : Color.clear)
        // No per-row card: the list is ONE continuous list — the
        // container in TransactionsView carries the single white card
        // and the dividers between rows (owner, Nov 11, 2026).
    }
}

public struct TransactionDetailView: View {
    let transaction: Transaction
    let hasActions: Bool
    /// Build 53 (week mode): this charge has a linked refund —
    /// the Status row reads "Refunded" (replacing
    /// "Pending"/"Posted") and the detail restores the plain
    /// original amount, since the collapsed amount is struck
    /// through.
    let isRefunded: Bool
    /// Split purchase (owner, Dec 1, 2026): the row's parts, in
    /// sort order — the detail lists each part under the Type
    /// row, so tapping in shows the split. Nil / empty renders
    /// nothing.
    let splitParts: [SplitAllocation]?
    /// Where an unlinked refund's money was sent (owner, Dec 16,
    /// 2026), nil when undecided/linked.
    let refundDestinationLabel: String?
    /// The active search query (Dec 5, 2026 — search by type):
    /// the Type row's value highlights a type match, so a row
    /// found by "refund" shows why once expanded. Empty when no
    /// search is active — the detail renders unchanged.
    let searchQuery: String
    let onActions: () -> Void

    public init(transaction: Transaction, hasActions: Bool, isRefunded: Bool = false, splitParts: [SplitAllocation]? = nil, refundDestinationLabel: String? = nil, searchQuery: String = "", onActions: @escaping () -> Void) {
        self.transaction = transaction
        self.hasActions = hasActions
        self.isRefunded = isRefunded
        self.splitParts = splitParts
        self.refundDestinationLabel = refundDestinationLabel
        self.searchQuery = searchQuery
        self.onActions = onActions
    }

    public var body: some View {
        // Build 75 (owner, Nov 25, 2026): ONE card — the detail
        // rows flow directly under the header in the row's own
        // card, with no inner panel box and no divider rows
        // between them. The old inner white box (hairline outline,
        // cornerRadius 10) + Dividers read as a listing with a
        // dropdown inside the row, not one unit. Same info, same
        // actions, same row order — only the box and the lines
        // are gone, so header + details read as a single card.
        VStack(alignment: .leading, spacing: 0) {
            // No Week row: the Date already says it (owner,
            // Nov 12, 2026). No Date / Account / Status rows
            // either (owner, Nov 25, 2026): the header's bottom
            // line already shows them ("Pending · Today ··1005"),
            // so repeating them here duplicated the info. Source
            // renders as plain grey text (build 42, owner Nov 17,
            // 2026 — Version A): no pills, no tint, no background.
            // The source lives ONLY here — never on the
            // collapsed row.
            // Build 53 (owner, Nov 21, 2026): the collapsed
            // amount is struck through for a refunded purchase,
            // so the expanded detail restores the plain original
            // amount. The Nov 13 rule (no amount in the detail
            // — the collapsed row already says it) does not
            // apply here, because a struck-through amount is
            // not a readable value.
            if isRefunded {
                detailRow(label: "Amount", value: TransactionFormatting.amountDisplay(for: transaction).text)
            }
            // Auto-merged email shell (owner, Dec 14, 2026):
            // backend only, hidden from Transactions — but
            // wherever one can still surface expanded, it says
            // plainly what it is instead of looking excluded.
            if transaction.isAutoMergedShell {
                Text("Merged into the bank charge — counted once.")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(DesignTokens.muted)
                    .padding(.vertical, 9)
            }
            detailRow(label: "Source") {
                Text(TransactionFormatting.sourceLabel(for: transaction.source))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(DesignTokens.muted)
            }
            if transaction.kind == .refund {
                detailRow(
                    label: "Refund Link",
                    value: transaction.originalPurchaseId != nil
                        ? "Linked to a purchase"
                        : (refundDestinationLabel.map { "Not linked — sent to \($0)" }
                            ?? "Not linked to a purchase yet")
                )
            }
            // Type row (build 65, owner Nov 23, 2026): the
            // bottom row, below Source — the kind, in the
            // Actions sheet's own labels (`typeLabel`:
            // Purchase / Refund / Fund Charge / Transfer /
            // Payment / Cashback / Income / Tzedaka / Other).
            // For transfers the value keeps the old transfer
            // detail ("Transfer to ••5939" when the other
            // account's digits are derivable, else bare
            // "Transfer" — never a dangling "Transfer to"
            // with no destination, build 50, owner Nov 20,
            // 2026): that used to be the only Type row, and
            // the direction is part of what the detail says.
            // One Type row only — never two. Dec 5, 2026
            // (search by type): the value highlights a type
            // match, like the merchant in the collapsed row.
            detailRow(label: "Type") {
                TransactionFormatting.highlightedSearchText(
                    transaction.kind == .transfer
                        ? TransactionFormatting.transferDetailText(for: transaction)
                        : TransactionFormatting.typeLabel(for: transaction),
                    query: searchQuery
                )
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(DesignTokens.ink)
                    .multilineTextAlignment(.trailing)
            }
            // Split purchase (owner, Dec 1, 2026): the parts,
            // in sort order — the Tzedaka part counts as a gift,
            // the Spending part against the allowance. The row
            // header keeps the total; the parts add up to it.
            if let splitParts, !splitParts.isEmpty {
                ForEach(splitParts.sorted { $0.sortOrder < $1.sortOrder }) { part in
                    detailRow(
                        label: part.destination.label,
                        value: MoneyFormat.formatCents(part.amountCents)
                    )
                }
            }
            // Build 70 (owner, Nov 24, 2026): the floating
            // "Actions" button is GONE — it looked lost and
            // out of place in the panel, and the full-width
            // button was tried before and wasn't nice. The
            // panel's LAST row is "Edit" (matching the Date /
            // Account / Status / Source / Type rows), and a
            // tappable "Actions" with a chevron spans the row
            // — the whole row opens the Actions sheet. The
            // row reads as clearly tappable (brand-blue
            // "Actions" + chevron, like a navigation row),
            // not as a button floating in the panel.
            if hasActions {
                Button(action: onActions) {
                    // Same geometry as the header's top half (owner,
                    // Dec 1, 2026): "Actions" ends on the price/date
                    // column and the chevron sits in the fixed slot
                    // under the header's chevron, instead of the
                    // whole "Actions ›" running under it.
                    HStack(spacing: TransactionRowView.headerRowGap) {
                        Text("Edit")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(DesignTokens.actionSlate)
                        Spacer()
                        Text("Actions")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(DesignTokens.primary)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DesignTokens.primary)
                            .frame(width: TransactionRowView.chevronSlotWidth, alignment: .center)
                    }
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit transaction — open actions")
            }
        }
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DesignTokens.actionSlate)
            Spacer()
            Text(value)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(DesignTokens.ink)
                .multilineTextAlignment(.trailing)
                // Same column as the header price/date (owner,
                // Dec 1, 2026): inset by the chevron slot + gap,
                // one line only — a long value truncates, never
                // wraps or pushes past the column.
                .lineLimit(1)
                .padding(.trailing, TransactionRowView.detailValueTrailingInset)
        }
        .padding(.vertical, 9)
    }

    /// Label + custom value view (Status / Source render their
    /// plain grey text here — build 42, owner Nov 17, 2026).
    private func detailRow<Content: View>(label: String, @ViewBuilder value: () -> Content) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DesignTokens.actionSlate)
            Spacer()
            value()
                // Same column as the header price/date (owner,
                // Dec 1, 2026): inset by the chevron slot + gap,
                // one line only — a long value truncates, never
                // wraps or pushes past the column.
                .lineLimit(1)
                .padding(.trailing, TransactionRowView.detailValueTrailingInset)
        }
        .padding(.vertical, 9)
    }
}
