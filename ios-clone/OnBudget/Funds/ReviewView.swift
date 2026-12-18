import SwiftUI
import OnBudgetKit

// MARK: - Review area (admin only — spec §9.4)
//
// Two tabs (owner, Dec 2, 2026 — Review tabs), switched by the
// toggle in ReviewPageView:
// Pending Review: Possible Duplicates, Possibly Same Merchant,
//   Conflicting Merchant Rules, Payments to People, Split Refunds,
//   Refund Links (unlinked refunds).
// Decided: Decided Payments, Decided Split Refunds, Resolved
//   Duplicates, Decided Rule Conflicts, Refund Restorations &
//   Held Refunds, Linked Refunds.
//
// Every link / merge / release is an admin tap; nothing here links
// anything by itself. Server refusals surface verbatim.
//
// Build 30: the confirms are NOT one set of confirmationDialogs
// on this root — on iPad those floated at the top of the page
// instead of next to the button tapped (owner report, Nov 15,
// 2026). Same Purchase / Separate are CENTERED alerts (the owner
// wants the Same Purchase explainer centred on the screen, Nov 15,
// 2026); Release / Reopen / Link / Dismiss are confirmationDialogs
// attached to their own buttons. Each card/row owns its confirm
// state, so no two dialogs ever share one view — the same stacked-
// `.alert` pitfall as the Settings screens (build 30, item A).

/// The Review page's two tabs (owner, Dec 2, 2026 — Review
/// tabs): what still needs a human call, and what is already
/// decided. Pending is the default — it is the actionable tab.
public enum ReviewTab: String, CaseIterable {
    case pending
    case decided

    public var displayName: String {
        switch self {
        case .pending: return "Pending Review"
        case .decided: return "Decided"
        }
    }
}

public struct ReviewView: View {
    @ObservedObject public var viewModel: FundsViewModel
    /// Which tab this page is showing — owned by ReviewPageView
    /// (the toggle sits below the page title, above this view).
    public let tab: ReviewTab
    @State private var dedupeShownCount = 20
    @State private var resolvedShownCount = 20
    @State private var refundLinkShownCount = 20
    @State private var decidedP2PShownCount = 20
    /// Decided Payments starts COLLAPSED (owner, Nov 30, 2026):
    /// same pattern as Resolved Duplicates — the decided list
    /// must not dominate the page.
    @State private var decidedP2PExpanded = false
    /// Decided Split Refunds starts COLLAPSED (owner, Dec 1,
    /// 2026): same pattern as Decided Payments.
    @State private var decidedSplitRefundExpanded = false
    @State private var decidedSplitRefundShownCount = 20
    /// Decided Refund Destinations starts COLLAPSED (owner, Dec 9,
    /// 2026 — refund choose-category): same pattern as Decided
    /// Split Refunds.
    @State private var decidedRefundDestinationExpanded = false
    @State private var decidedRefundDestinationShownCount = 20
    /// The rule the conflict card's tap opened in the merchant
    /// editor (build 140 — conflicting rules): nil when no
    /// editor is open. The editor gets transaction: nil and the
    /// rule's id as its target, so it opens that exact rule.
    @State private var editingConflictRule: MerchantRule?
    /// The conflict the Merge picker is open for (owner, Dec 2,
    /// 2026 — Merge option): nil when no picker is open.
    @State private var mergingConflict: MerchantRuleConflict?
    /// Resolved Duplicates starts COLLAPSED (build 52): the list
    /// dominated the page and every row repeated the same line.
    @State private var resolvedExpanded = false
    /// Decided Rule Conflicts starts COLLAPSED (owner, Dec 2,
    /// 2026 — Review tabs): same pattern as Decided Payments and
    /// Resolved Duplicates — the decided list must not dominate
    /// the tab.
    @State private var decidedRuleConflictsExpanded = false
    @State private var decidedRuleConflictsShownCount = 20
    /// Linked Refunds starts COLLAPSED (owner, Dec 7, 2026):
    /// same pattern as Resolved Duplicates and Decided Rule
    /// Conflicts — the list dominated the Decided tab. (It
    /// started expanded on Dec 2, when the owner asked to SEE
    /// the linked refunds.)
    @State private var linkedRefundsExpanded = false
    @State private var linkedRefundsShownCount = 20

    public init(viewModel: FundsViewModel, tab: ReviewTab = .pending) {
        self.viewModel = viewModel
        self.tab = tab
    }

    /// Nothing pending at all — no possible duplicates, no
    /// payments to people waiting, no unlinked refunds, no
    /// conflicting rules, no split refunds waiting, no held refunds
    /// waiting — and no load error hiding one of them.
    /// (Restorations and decided held refunds live on the Decided
    /// tab, so they don't count here; the Review badge counts
    /// pending held refunds, and now the Pending tab shows them.)
    /// Resolved items are already dealt with, so they don't count.
    private var pendingEmpty: Bool {
        viewModel.pendingDuplicates.isEmpty && viewModel.pendingP2PReview.isEmpty && viewModel.pendingSplitRefundReview.isEmpty && viewModel.merchantPairCandidates.isEmpty && viewModel.ruleConflicts.isEmpty && !viewModel.hasUnlinkedRefunds && viewModel.pendingHeldRefunds.isEmpty
            && viewModel.duplicatesError == nil && viewModel.p2pReviewError == nil && viewModel.splitRefundReviewError == nil && viewModel.merchantPairsError == nil && viewModel.ruleConflictsError == nil && viewModel.refundLinksError == nil && viewModel.heldError == nil
    }

    /// Nothing decided yet — no decided payments, split refunds,
    /// refund destinations, resolved duplicates, decided rule
    /// conflicts, linked refunds, restorations, or decided held
    /// refunds — and no load error hiding one of them. (Pending
    /// held refunds live on the Pending tab now, so they don't
    /// count here.)
    private var decidedEmpty: Bool {
        viewModel.resolvedP2PReview.isEmpty && viewModel.decidedSplitRefundReview.isEmpty && viewModel.decidedRefundDestinations.isEmpty && viewModel.resolvedDuplicates.isEmpty && viewModel.resolvedRuleConflicts.isEmpty && viewModel.linkedRefunds.isEmpty && viewModel.visibleRestorations.isEmpty && viewModel.decidedHeldRefunds.isEmpty
            && viewModel.resolvedP2PReviewError == nil && viewModel.decidedSplitRefundReviewError == nil && viewModel.decidedRefundDestinationError == nil && viewModel.resolvedError == nil && viewModel.resolvedRuleConflictsError == nil && viewModel.restorationsError == nil && viewModel.heldError == nil && viewModel.refundLinksError == nil
    }

    public var body: some View {
        // Eager feed (owner, Dec 15, 2026 — build 166 overlap):
        // the Dec 15 lazy feed nested lazy stacks (this stack
        // inside ReviewPageView's VStack, each section another
        // lazy stack inside it). A lazy stack nested in a plain
        // stack, and sections whose height changes on expand,
        // get positioned from cached/estimated heights — the
        // same fault that drew Extra Spending's detail over
        // the Tzedaka card on Funds. Sections are capped /
        // collapsed by default, so eager layout is bounded;
        // exact heights in one pass, no overlap. Same spacing.
        VStack(alignment: .leading, spacing: 20) {
            switch tab {
            case .pending:
                // Build 64 (F-39, owner Nov 23, 2026): when there
                // is nothing to review, this ONE card is the whole
                // tab — the sections below stay hidden, so the tab
                // never reads as a list of "No…" lines. When there
                // IS something to review, the sections show as
                // before. Owner, Dec 2, 2026 — Review tabs: only
                // the still-open items live here.
                if pendingEmpty {
                    allClearCard
                } else {
                    duplicatesSection
                        // Walkthrough anchor (Dec 17, 2026): the
                        // Possible Duplicates card. The tour
                        // state is not threaded here; the anchor
                        // preference reports unconditionally.
                        .tourAnchor(.reviewDuplicates, tour: nil)
                        .id(TourAnchor.reviewDuplicates)
                    merchantPairsSection
                    ruleConflictsSection
                    p2pReviewSection
                    splitRefundReviewSection
                    refundLinksSection
                        // Walkthrough anchor (Dec 17, 2026): the
                        // Refunds card.
                        .tourAnchor(.reviewRefunds, tour: nil)
                        .id(TourAnchor.reviewRefunds)
                    pendingHeldRefundsSection
                }
            case .decided:
                // Owner, Dec 2, 2026 — Review tabs: everything
                // already decided, plus the informational history
                // (restorations, held refunds) and the linked
                // refunds. Same empty rule as Pending: one card,
                // no "No…" lines.
                if decidedEmpty {
                    decidedEmptyCard
                } else {
                    decidedP2PSection
                    decidedSplitRefundSection
                    resolvedSection
                    decidedRuleConflictsSection
                    linkedRefundsSection
                }
            }
        }
        .sheet(item: $editingConflictRule) { rule in
            MerchantEditorView(viewModel: MerchantEditorViewModel(
                client: viewModel.context.client,
                householdId: viewModel.context.householdId,
                bankName: rule.sourceMerchant ?? rule.patternText,
                transaction: nil,
                fromTransaction: false,
                targetRuleId: rule.id,
                showToast: { message, kind in viewModel.toast = Toast(message: message, kind: kind) },
                // Speed (Dec 15, 2026): a merchant-rule edit only
                // changes Review data — the full Funds refresh
                // (whole history + every card) behind it froze
                // the page after the toast.
                onSaved: { Task { await viewModel.refreshReview(force: true) } },
                onRemoved: { Task { await viewModel.refreshReview(force: true) } },
                onWeekMathChanged: { viewModel.onWeekMathChanged?() }
            ))
        }
        .sheet(item: $mergingConflict) { conflict in
            MergeRuleConflictSheet(
                conflict: conflict,
                ruleA: viewModel.merchantRules.first { $0.id == conflict.ruleAId },
                ruleB: viewModel.merchantRules.first { $0.id == conflict.ruleBId },
                onMerge: { winner in
                    mergingConflict = nil
                    Task { await viewModel.mergeRuleConflict(conflict, winningRule: winner) }
                },
                onClose: { mergingConflict = nil },
                // Dec 5, 2026 — audit P5: Merge with no winner
                // resolves says so in red instead of dead-tapping.
                onNoWinner: { viewModel.toast = Toast(message: "The selected rule is gone — pick a rule to keep, or close the sheet.", kind: .error) }
            )
            // Build 164 audit: short pick-one sheet, fitted.
            .presentationSizing(.fitted)
        }
    }

    /// One "All caught up" card — the whole Pending tab when
    /// nothing needs review (build 52, owner Nov 20, 2026 — the
    /// page was "an ocean of text… especially when there's
    /// nothing to review"; build 64, F-39: the empty sections are
    /// hidden entirely now, so this card stands alone): a green
    /// checkmark and one line, not three empty sections.
    private var allClearCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 28))
                .foregroundStyle(DesignTokens.charity)
            VStack(alignment: .leading, spacing: 2) {
                Text("All caught up — nothing needs your review")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
                Text("You're all caught up.")
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
            }
            Spacer()
        }
        .padding(14)
        .background(DesignTokens.successBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(DesignTokens.successBorder, lineWidth: 1)
        )
    }

    /// One quiet card — the whole Decided tab when nothing is
    /// decided yet (owner, Dec 2, 2026 — Review tabs): no green
    /// "cleared" treatment, because nothing was cleared — there
    /// is simply no history yet.
    private var decidedEmptyCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 28))
                .foregroundStyle(DesignTokens.primary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Nothing decided yet — your decisions will show up here")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
                Text("Decide something on the Pending Review tab and it lands here.")
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
            }
            Spacer()
        }
        .padding(14)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
    }

    // MARK: - Section card chrome (build 52)

    /// One Review section as a card (build 52, owner Nov 20, 2026
    /// — the page had "no visual language — no icons, cards,
    /// color"): white card, SF Symbol icon + Title Case title in
    /// the header, a plain count when the section has items
    /// waiting. An empty section is a single compact muted line
    /// inside the card, not a heading plus a sentence.
    private struct ReviewSectionCard<Content: View>: View {
        let icon: String
        let title: String
        let count: Int?
        let content: Content

        init(icon: String, title: String, count: Int? = nil, @ViewBuilder content: () -> Content) {
            self.icon = icon
            self.title = title
            self.count = count
            self.content = content()
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                    Text(TitleCase.apply(to: title))
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                    Spacer()
                    if let count, count > 0 {
                        Text("\(count)")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(DesignTokens.primary)
                    }
                }
                content
            }
            .padding(14)
            .background(DesignTokens.surface)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(DesignTokens.border, lineWidth: 1)
            )
        }
    }

    // MARK: 5 — Restorations & Held Refunds

    /// A written-off held refund is not "Resolved": it was closed
    /// with no money moved and no release (F-P2-7).
    private func heldStatusText(_ held: HeldRefund) -> String {
        switch held.status {
        case "held", "pending":
            return "Held for review"
        case "written_off":
            return "Written off\(held.resolutionNote.map { " — \($0)" } ?? "")"
        default:
            return "Resolved\(held.resolutionNote.map { " — \($0)" } ?? "")"
        }
    }

    /// Plain words, only the parts that moved money.
    private func restorationText(_ entry: RestorationEntry) -> String {
        var parts: [String] = []
        if entry.restoredSurplusCents != 0 { parts.append("\(MoneyFormat.formatCents(entry.restoredSurplusCents)) put back") }
        if entry.debtReductionCents != 0 { parts.append("debt down \(MoneyFormat.formatCents(entry.debtReductionCents))") }
        if entry.fundCreditCents != 0 { parts.append("\(MoneyFormat.formatCents(entry.fundCreditCents)) to Extra Spending") }
        return "Week of \(MoneyFormat.fmtLong(entry.weekStart)): " + parts.joined(separator: ", ")
    }

    private var restorationsSection: some View {
        // The two groups keep quiet muted labels (the Funds
        // pattern: a quiet muted inline label, never a bold
        // sub-header) and a load error in one group no longer hides
        // the other. Both empty is one compact line. (Owner,
        // Dec 2, 2026 — only DECIDED held refunds live here now;
        // the ones still awaiting Release are on Pending.)
        ReviewSectionCard(
            icon: "arrow.uturn.backward",
            title: "Refund Restorations & Held Refunds",
            count: viewModel.visibleRestorations.count + viewModel.decidedHeldRefunds.count
        ) {
            if let error = viewModel.restorationsError {
                FundsErrorBox(error)
            } else if !viewModel.visibleRestorations.isEmpty {
                FundsMuted("Restorations")
                ForEach(Array(viewModel.visibleRestorations.enumerated()), id: \.offset) { _, entry in
                    Text(restorationText(entry))
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.muted)
                }
            }
            if let error = viewModel.heldError {
                FundsErrorBox(error)
            } else if !viewModel.decidedHeldRefunds.isEmpty {
                FundsMuted("Held Refunds")
                ForEach(viewModel.decidedHeldRefunds) { held in
                    HeldRefundRow(
                        held: held,
                        statusText: heldStatusText(held),
                        isBusy: viewModel.busyAction == "release-\(held.id.uuidString)",
                        onRelease: { Task { await viewModel.releaseHeldRefund(held) } }
                    )
                    if held.id != viewModel.decidedHeldRefunds.last?.id {
                        Divider()
                    }
                }
            }
            if viewModel.restorationsError == nil && viewModel.heldError == nil
                && viewModel.visibleRestorations.isEmpty && viewModel.decidedHeldRefunds.isEmpty {
                FundsMuted("No restorations or held refunds.")
            }
        }
    }

    // MARK: 6 — Held Refunds (Pending tab)

    /// Held refunds still awaiting a Release decision (owner,
    /// Dec 2, 2026 — they belong on Pending, not in Decided's
    /// restorations: they still need a decision, and the badge
    /// counts them as pending, so Pending saying "All caught up"
    /// while the badge read 1 was a contradiction). Same rows as
    /// the old Decided list, Release flow included.
    private var pendingHeldRefundsSection: some View {
        ReviewSectionCard(
            icon: "arrow.uturn.backward",
            title: "Held Refunds",
            count: viewModel.pendingHeldRefunds.count
        ) {
            if let error = viewModel.heldError {
                FundsErrorBox(error)
            } else if viewModel.pendingHeldRefunds.isEmpty {
                FundsMuted("No held refunds waiting.")
            } else {
                ForEach(viewModel.pendingHeldRefunds) { held in
                    HeldRefundRow(
                        held: held,
                        statusText: heldStatusText(held),
                        isBusy: viewModel.busyAction == "release-\(held.id.uuidString)",
                        onRelease: { Task { await viewModel.releaseHeldRefund(held) } }
                    )
                    if held.id != viewModel.pendingHeldRefunds.last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    // MARK: 1 — Possible Duplicates

    private var duplicatesSection: some View {
        ReviewSectionCard(
            icon: "doc.on.doc",
            title: "Possible Duplicates",
            count: viewModel.pendingDuplicates.count
        ) {
            if let error = viewModel.duplicatesError {
                FundsErrorBox(error)
            } else if viewModel.pendingDuplicates.isEmpty {
                FundsMuted("No possible duplicates waiting.")
            } else {
                let shown = Array(viewModel.pendingDuplicates.prefix(dedupeShownCount))
                if viewModel.pendingDuplicates.count > shown.count {
                    FundsMuted("Showing the first \(shown.count) of \(viewModel.pendingDuplicates.count) possible duplicates.")
                }
                ForEach(shown) { candidate in
                    DuplicatePairCard(
                        candidate: candidate,
                        keep: viewModel.duplicateTransactions[candidate.canonicalTransactionId],
                        duplicate: viewModel.duplicateTransactions[candidate.duplicateTransactionId],
                        onSamePurchase: {
                            Task { await viewModel.resolveDuplicate(candidate, action: .merge) }
                        },
                        onSeparate: {
                            Task { await viewModel.resolveDuplicate(candidate, action: .separate) }
                        }
                    )
                }
                if viewModel.pendingDuplicates.count > shown.count {
                    FundsSmallTertiaryButton("Show More") {
                        dedupeShownCount += 20
                    }
                }
            }
        }
    }

    // MARK: 1b — Possibly Same Merchant

    /// Merchants that look like the same merchant under two
    /// spellings (owner, Nov 30, 2026 — Possibly Same Merchant):
    /// one name contained in the other, same words with a
    /// different ending — a store number, ".COM", punctuation.
    /// The app only ever suggests: "Same Merchant" merges the
    /// two into ONE entry (the merged spelling lands in the
    /// surviving entry's Included spellings, removable later);
    /// "Separate" means different, never asked again. NEVER
    /// auto-merges. Candidates are capped at 20 by the builder,
    /// so there is no Show More here. Sits right after Possible
    /// Duplicates — it is the same kind of one-tap review.
    private var merchantPairsSection: some View {
        ReviewSectionCard(
            icon: "tag",
            title: "Possibly Same Merchant",
            count: viewModel.merchantPairCandidates.count
        ) {
            if let error = viewModel.merchantPairsError {
                FundsErrorBox(error)
            } else if viewModel.merchantPairCandidates.isEmpty {
                FundsMuted("No merchants that look the same.")
            } else {
                ForEach(viewModel.merchantPairCandidates) { candidate in
                    MerchantPairCard(
                        candidate: candidate,
                        onSameMerchant: {
                            Task { await viewModel.mergeMerchantPair(candidate) }
                        },
                        onSeparate: {
                            Task { await viewModel.separateMerchantPair(candidate) }
                        }
                    )
                }
            }
        }
    }

    // MARK: 1c — Conflicting Merchant Rules

    /// Two rules that can match the same merchant but disagree
    /// (build 140, owner Dec 2, 2026 — TOIREM / TOIREMORG): one
    /// rule's pattern contains the other's, and they stamp a
    /// different name or kind. The app only ever suggests — the
    /// pair sits here for a human call: Keep Both, Merge into one
    /// rule, or tap a rule to fix it in the editor. NEVER
    /// auto-merges or auto-deletes.
    /// Sits right after Possibly Same Merchant — it is the same
    /// kind of one-tap review. No Show More: a conflicting pair
    /// is rare, so the list stays short.
    private var ruleConflictsSection: some View {
        ReviewSectionCard(
            icon: "exclamationmark.triangle",
            title: "Conflicting Merchant Rules",
            count: viewModel.ruleConflicts.count
        ) {
            if let error = viewModel.ruleConflictsError {
                FundsErrorBox(error)
            } else if viewModel.ruleConflicts.isEmpty {
                FundsMuted("No rules that disagree about the same merchant.")
            } else {
                ForEach(viewModel.ruleConflicts) { conflict in
                    MerchantRuleConflictCard(
                        conflict: conflict,
                        ruleA: viewModel.merchantRules.first { $0.id == conflict.ruleAId },
                        ruleB: viewModel.merchantRules.first { $0.id == conflict.ruleBId },
                        onKeepBoth: {
                            Task { await viewModel.resolveRuleConflict(conflict) }
                        },
                        onMerge: {
                            mergingConflict = conflict
                        },
                        onEditRule: { rule in
                            editingConflictRule = rule
                        }
                    )
                }
            }
        }
    }

    // MARK: 2 — Payments to People

    /// Payments that look like person-to-person transfers, flagged
    /// once at ingest (owner, Nov 30, 2026 — P2P review queue,
    /// layer 2): one tap answers how it was paid, and the answer
    /// becomes a merchant rule, so the merchant is never asked
    /// about again. Sits right after Possible Duplicates — it is
    /// the same kind of one-tap review. No Show More: the queue
    /// is flagged once per payment, so it stays short.
    private var p2pReviewSection: some View {
        ReviewSectionCard(
            icon: "person.2",
            title: "Payments to People",
            count: viewModel.pendingP2PReview.count
        ) {
            if let error = viewModel.p2pReviewError {
                FundsErrorBox(error)
            } else if viewModel.pendingP2PReview.isEmpty {
                FundsMuted("No payments to people waiting.")
            } else {
                FundsMuted("Tap how each payment was made — the answer is remembered for future payments from the same person.")
                ForEach(viewModel.pendingP2PReview) { item in
                    P2PReviewCard(
                        item: item,
                        transaction: viewModel.p2pReviewTransactions[item.transactionId],
                        onResolve: { method in
                            Task { await viewModel.resolveP2PReview(item, method: method) }
                        }
                    )
                    if item.id != viewModel.pendingP2PReview.last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    // MARK: 3 — Decided Payments

    /// What a decided payment was answered with, one short line —
    /// the method's brand label + the decide date, mirroring the
    /// Resolved Duplicates status line ("Merged · Nov 20, 2026").
    private func decidedP2PStatusLine(for item: P2PReviewItem) -> String {
        let method = P2PMethodChoice(rawValue: item.resolvedMethod ?? "")?.label ?? "Decided"
        let when = item.resolvedAt.map { MoneyFormat.displayDay($0) } ?? ""
        let datePart = when.isEmpty ? "" : " · Decided \(when)"
        return "\(method)\(datePart)"
    }

    /// Payments already answered (owner, Nov 30, 2026 — Decided
    /// Payments): collapsed behind its count by default, same
    /// pattern as Resolved Duplicates — tap the header to expand,
    /// INSTANT, no animation. Each row wears the brand icon of
    /// the answer, and Change opens the same chips inline so the
    /// decision can be fixed without leaving Review. Decided items
    /// never count toward the Review badge or the all-clear.
    private var decidedP2PSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                decidedP2PExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                    Text("Decided Payments")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                    Spacer()
                    Text("\(viewModel.resolvedP2PReview.count) decided")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                        .rotationEffect(.degrees(decidedP2PExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Same as Resolved Duplicates: the subtitle is visible
            // while collapsed (the default), so the section says
            // what is behind it without opening it.
            if !decidedP2PExpanded {
                FundsMuted(viewModel.resolvedP2PReview.isEmpty
                    ? "No payments decided yet."
                    : "Tap to see the ones you've already decided.")
            }
            if decidedP2PExpanded {
                if let error = viewModel.resolvedP2PReviewError {
                    FundsErrorBox(error)
                } else if viewModel.resolvedP2PReview.isEmpty {
                    FundsMuted("No decided payments.")
                } else {
                    // Newest first (the fetch orders by resolved_at
                    // desc); first 20 + Show More, same pattern as
                    // Possible Duplicates (F-P2-6).
                    let shown = Array(viewModel.resolvedP2PReview.prefix(decidedP2PShownCount))
                    if viewModel.resolvedP2PReview.count > shown.count {
                        FundsMuted("Showing the first \(shown.count) of \(viewModel.resolvedP2PReview.count) decided payments.")
                    }
                    ForEach(shown) { item in
                        DecidedP2PRow(
                            item: item,
                            transaction: viewModel.resolvedP2PReviewTransactions[item.transactionId],
                            statusLine: decidedP2PStatusLine(for: item),
                            onChange: { method in
                                Task { await viewModel.changeP2PDecision(item, method: method) }
                            }
                        )
                        if item.id != shown.last?.id {
                            Divider()
                        }
                    }
                    if viewModel.resolvedP2PReview.count > shown.count {
                        FundsSmallTertiaryButton("Show More") {
                            decidedP2PShownCount += 20
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
    }

    // MARK: - Split Refunds

    /// Refunds on split purchases (owner, Dec 1, 2026): a refund
    /// on a split charge is NOT proportional and NOT automatic —
    /// one tap decides which part it comes off. Until it is
    /// decided the refund affects no totals. Same one-tap shape
    /// as Payments to People: the card shows the refund, the
    /// split purchase and its parts, and two destination chips.
    private var splitRefundReviewSection: some View {
        ReviewSectionCard(
            icon: "arrow.uturn.left",
            title: "Split Refunds",
            count: viewModel.pendingSplitRefundReview.count
        ) {
            if let error = viewModel.splitRefundReviewError {
                FundsErrorBox(error)
            } else if viewModel.pendingSplitRefundReview.isEmpty {
                FundsMuted("No split refunds waiting.")
            } else {
                FundsMuted("Tap which part each refund comes off — until you decide, it counts against neither.")
                ForEach(viewModel.pendingSplitRefundReview) { item in
                    SplitRefundReviewCard(
                        item: item,
                        refund: viewModel.splitRefundReviewTransactions[item.refundTransactionId],
                        purchase: viewModel.splitRefundReviewTransactions[item.splitTransactionId],
                        parts: viewModel.splitParts[item.splitTransactionId] ?? [],
                        onResolve: { destination in
                            Task { await viewModel.resolveSplitRefundReview(item, destination: destination) }
                        }
                    )
                    if item.id != viewModel.pendingSplitRefundReview.last?.id {
                        Divider()
                    }
                }
            }
        }
    }

    /// What a decided split refund was answered with, one short
    /// line — the destination + the decide date, mirroring the
    /// Decided Payments status line.
    private func decidedSplitRefundStatusLine(for item: SplitRefundReviewItem) -> String {
        let destination = item.decidedDestination?.label ?? "Decided"
        let when = item.decidedAt.map { MoneyFormat.displayDay($0) } ?? ""
        let datePart = when.isEmpty ? "" : " · Decided \(when)"
        return "\(destination)\(datePart)"
    }

    /// Split refunds already answered (owner, Dec 1, 2026):
    /// collapsed behind its count by default, same pattern as
    /// Decided Payments — read-only (re-deciding is not in the
    /// server contract). Decided items never count toward the
    /// Review badge or the all-clear.
    private var decidedSplitRefundSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                decidedSplitRefundExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                    Text("Decided Split Refunds")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                    Spacer()
                    Text("\(viewModel.decidedSplitRefundReview.count) decided")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                        .rotationEffect(.degrees(decidedSplitRefundExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !decidedSplitRefundExpanded {
                FundsMuted(viewModel.decidedSplitRefundReview.isEmpty
                    ? "No split refunds decided yet."
                    : "Tap to see the ones you've already decided.")
            }
            if decidedSplitRefundExpanded {
                if let error = viewModel.decidedSplitRefundReviewError {
                    FundsErrorBox(error)
                } else if viewModel.decidedSplitRefundReview.isEmpty {
                    FundsMuted("No decided split refunds.")
                } else {
                    let shown = Array(viewModel.decidedSplitRefundReview.prefix(decidedSplitRefundShownCount))
                    if viewModel.decidedSplitRefundReview.count > shown.count {
                        FundsMuted("Showing the first \(shown.count) of \(viewModel.decidedSplitRefundReview.count) decided split refunds.")
                    }
                    ForEach(shown) { item in
                        DecidedSplitRefundRow(
                            item: item,
                            refund: viewModel.decidedSplitRefundReviewTransactions[item.refundTransactionId],
                            statusLine: decidedSplitRefundStatusLine(for: item)
                        )
                        if item.id != shown.last?.id {
                            Divider()
                        }
                    }
                    if viewModel.decidedSplitRefundReview.count > shown.count {
                        FundsSmallTertiaryButton("Show More") {
                            decidedSplitRefundShownCount += 20
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
    }

    /// Refund destinations already decided (owner, Dec 9, 2026 —
    /// refund choose-category): collapsed behind its count by
    /// default, same pattern as Decided Split Refunds — read-only
    /// (decisions are final). Decided items never count toward
    /// the Review badge or the all-clear.
    private var decidedRefundDestinationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                decidedRefundDestinationExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                    Text("Decided Refund Destinations")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                    Spacer()
                    Text("\(viewModel.decidedRefundDestinations.count) decided")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                        .rotationEffect(.degrees(decidedRefundDestinationExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !decidedRefundDestinationExpanded {
                FundsMuted(viewModel.decidedRefundDestinations.isEmpty
                    ? "No refund destinations decided yet."
                    : "Tap to see the ones you've already decided.")
            }
            if decidedRefundDestinationExpanded {
                if let error = viewModel.decidedRefundDestinationError {
                    FundsErrorBox(error)
                } else if viewModel.decidedRefundDestinations.isEmpty {
                    FundsMuted("No decided refund destinations.")
                } else {
                    let shown = Array(viewModel.decidedRefundDestinations.prefix(decidedRefundDestinationShownCount))
                    if viewModel.decidedRefundDestinations.count > shown.count {
                        FundsMuted("Showing the first \(shown.count) of \(viewModel.decidedRefundDestinations.count) decided refund destinations.")
                    }
                    ForEach(shown) { decision in
                        DecidedRefundDestinationRow(
                            decision: decision,
                            refund: viewModel.decidedRefundDestinationTransactions[decision.refundId],
                            statusLine: decidedRefundDestinationStatusLine(for: decision)
                        )
                        if decision.id != shown.last?.id {
                            Divider()
                        }
                    }
                    if viewModel.decidedRefundDestinations.count > shown.count {
                        FundsSmallTertiaryButton("Show More") {
                            decidedRefundDestinationShownCount += 20
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
    }

    private func decidedRefundDestinationStatusLine(for decision: RefundDestinationDecision) -> String {
        let destination: String = {
            if decision.destination == .eventFund, let fundId = decision.fundId,
               let fund = viewModel.activeEventFunds.first(where: { $0.id == fundId }) {
                return fund.name
            }
            return decision.destination.label
        }()
        let when = MoneyFormat.displayDay(decision.decidedAt)
        let datePart = when.isEmpty ? "" : " · Decided \(when)"
        return "\(destination)\(datePart)"
    }

    /// Resolved row, second line (build 30 redesign — shorter,
    /// clearer): merchant names Title Cased above, then one short
    /// line — status + date. Build 52 drops the "— Restore from
    /// Trash." tail: Restore is now a real button on the row, not
    /// a repeated label.
    private func resolvedStatusLine(for row: DuplicateCandidate) -> String {
        let when = row.resolvedAt.map { MoneyFormat.displayDay($0) } ?? ""
        let datePart = when.isEmpty ? "" : " · \(when)"
        if row.status == "merged" {
            return "Merged\(datePart)."
        }
        return "Kept separate\(datePart)."
    }

    // MARK: 3 — Resolved Duplicates

    private var resolvedSection: some View {
        // Collapsed behind its count by default (build 52): the
        // resolved list dominated the page. Tap the header to
        // expand — INSTANT, no animation (standing rule). The
        // count reads "N resolved" so the header says what is
        // behind it without opening it.
        VStack(alignment: .leading, spacing: 12) {
            Button {
                resolvedExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                    Text("Resolved Duplicates")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                    Spacer()
                    Text("\(viewModel.resolvedDuplicates.count) resolved")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                        .rotationEffect(.degrees(resolvedExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Owner, Nov 25, 2026: Resolved was the only Review
            // section without a subtitle — add one, visible while
            // collapsed (the default), in the same FundsMuted
            // style as the other sections' subtitles.
            if !resolvedExpanded {
                FundsMuted(viewModel.resolvedDuplicates.isEmpty
                    ? "No duplicates resolved yet."
                    : "Tap to see the ones you've already decided.")
            }
            if resolvedExpanded {
                if let error = viewModel.resolvedError {
                    FundsErrorBox(error)
                } else if viewModel.resolvedDuplicates.isEmpty {
                    FundsMuted("No resolved duplicates.")
                } else {
                    // Newest first (the fetch orders by resolved_at
                    // desc); first 20 + Show More, same pattern as
                    // Possible Duplicates (F-P2-6).
                    let shown = Array(viewModel.resolvedDuplicates.prefix(resolvedShownCount))
                    if viewModel.resolvedDuplicates.count > shown.count {
                        FundsMuted("Showing the first \(shown.count) of \(viewModel.resolvedDuplicates.count) resolved duplicates.")
                    }
                    ForEach(shown) { row in
                        ResolvedDuplicateRow(
                            row: row,
                            statusLine: resolvedStatusLine(for: row),
                            isBusy: viewModel.busyAction == "reopen-\(row.id.uuidString)",
                            isRestoreBusy: viewModel.busyAction == "restore-\(row.duplicateTransactionId.uuidString)",
                            onReopen: { Task { await viewModel.reopenDuplicate(row) } },
                            onRestore: { Task { await viewModel.restoreResolvedDuplicate(row) } }
                        )
                        if row.id != shown.last?.id {
                            Divider()
                        }
                    }
                    if viewModel.resolvedDuplicates.count > shown.count {
                        FundsSmallTertiaryButton("Show More") {
                            resolvedShownCount += 20
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
    }

    /// What a decided rule conflict was answered with, one short
    /// line — the outcome + the decide date, mirroring the
    /// Resolved Duplicates status line. A merge names the
    /// surviving display: after a merge both rules wear the
    /// winner's name, so the shared display IS the winner.
    private func decidedRuleConflictStatusLine(for conflict: MerchantRuleConflict, ruleA: MerchantRule?, ruleB: MerchantRule?) -> String {
        let when = (conflict.resolvedAt ?? conflict.createdAt).map { MoneyFormat.displayDay($0) } ?? ""
        let datePart = when.isEmpty ? "" : " · \(when)"
        if conflict.status == "merged" {
            if let winnerDisplay = ruleA?.displayName ?? ruleB?.displayName {
                return "Merged — now shows as \(TransactionFormatting.displayMerchant(winnerDisplay))\(datePart)."
            }
            return "Merged\(datePart)."
        }
        if conflict.status == "resolved" {
            return "Kept Both\(datePart)."
        }
        return "\(conflict.status.capitalized)\(datePart)."
    }

    // MARK: - Decided Rule Conflicts

    /// Rule conflicts already answered (owner, Dec 2, 2026 —
    /// Review tabs): collapsed behind its count by default, same
    /// pattern as Decided Payments and Resolved Duplicates —
    /// read-only, the decision is already made. Decided items
    /// never count toward the Review badge or the all-clear.
    private var decidedRuleConflictsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                decidedRuleConflictsExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                    Text("Decided Rule Conflicts")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                    Spacer()
                    Text("\(viewModel.resolvedRuleConflicts.count) decided")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                        .rotationEffect(.degrees(decidedRuleConflictsExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !decidedRuleConflictsExpanded {
                FundsMuted(viewModel.resolvedRuleConflicts.isEmpty
                    ? "No rule conflicts decided yet."
                    : "Tap to see the ones you've already decided.")
            }
            if decidedRuleConflictsExpanded {
                if let error = viewModel.resolvedRuleConflictsError {
                    FundsErrorBox(error)
                } else if viewModel.resolvedRuleConflicts.isEmpty {
                    FundsMuted("No decided rule conflicts.")
                } else {
                    // Newest decided first (the fetch orders by
                    // resolved_at desc); first 20 + Show More,
                    // same pattern as Resolved Duplicates (F-P2-6).
                    let shown = Array(viewModel.resolvedRuleConflicts.prefix(decidedRuleConflictsShownCount))
                    if viewModel.resolvedRuleConflicts.count > shown.count {
                        FundsMuted("Showing the first \(shown.count) of \(viewModel.resolvedRuleConflicts.count) decided rule conflicts.")
                    }
                    ForEach(shown) { conflict in
                        DecidedRuleConflictRow(
                            conflict: conflict,
                            ruleA: viewModel.merchantRules.first { $0.id == conflict.ruleAId },
                            ruleB: viewModel.merchantRules.first { $0.id == conflict.ruleBId },
                            statusLine: decidedRuleConflictStatusLine(
                                for: conflict,
                                ruleA: viewModel.merchantRules.first { $0.id == conflict.ruleAId },
                                ruleB: viewModel.merchantRules.first { $0.id == conflict.ruleBId }
                            )
                        )
                        if conflict.id != shown.last?.id {
                            Divider()
                        }
                    }
                    if viewModel.resolvedRuleConflicts.count > shown.count {
                        FundsSmallTertiaryButton("Show More") {
                            decidedRuleConflictsShownCount += 20
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
    }

    // MARK: 4 — Refund Links

    private var refundLinksSection: some View {
        ReviewSectionCard(
            icon: "link",
            title: "Refund Links",
            count: viewModel.refundSuggestions.count
        ) {
            if let error = viewModel.refundLinksError {
                FundsErrorBox(error)
            } else if !viewModel.hasUnlinkedRefunds {
                FundsMuted("No unlinked refunds.")
            } else if viewModel.refundSuggestions.isEmpty {
                FundsMuted("No refund links to suggest.")
            } else {
                // One card per refund, not one per (refund, purchase)
                // pair — the count is refunds with suggestions.
                let shown = Array(viewModel.refundSuggestions.prefix(refundLinkShownCount))
                if viewModel.refundSuggestions.count > shown.count {
                    FundsMuted("Showing the first \(shown.count) of \(viewModel.refundSuggestions.count) refunds with suggestions.")
                }
                ForEach(shown) { group in
                    RefundLinkGroupCard(
                        group: group,
                        isLeaveUnlinkedBusy: viewModel.busyAction == "leave-unlinked-\(group.refund.id.uuidString)",
                        onLink: { suggestion in Task { await viewModel.linkRefund(suggestion) } },
                        onDismiss: { suggestion in Task { await viewModel.dismissSuggestion(suggestion) } },
                        onDecideDestination: { destination, fundId in Task { await viewModel.decideRefundDestination(refund: group.refund, destination: destination, fundId: fundId) } },
                        activeEventFunds: viewModel.activeEventFunds,
                        hasDebt: (viewModel.debtBalanceCents ?? 0) > 0,
                        debtCents: viewModel.debtBalanceCents,
                        fundNames: viewModel.fundNames,
                        isPickerLinkBusy: { viewModel.busyAction == "link-\(group.refund.id.uuidString)|\($0.id.uuidString)" },
                        onPickerLink: { refund, purchase in Task { await viewModel.linkRefundToPurchase(refund: refund, purchase: purchase) } },
                        allPurchases: viewModel.allTransactions
                    )
                }
                if viewModel.refundSuggestions.count > shown.count {
                    FundsSmallTertiaryButton("Show More") {
                        refundLinkShownCount += 20
                    }
                }
            }
        }
    }

    // MARK: - Linked Refunds (Decided tab)

    /// Refunds already linked to a purchase (owner, Dec 2, 2026
    /// — Review tabs): the history the owner asked to see — each
    /// refund with the purchase it is linked to, and an Unlink
    /// action on each row (the existing `unlink_refund` RPC — the
    /// server refuses when the refund already restored a week, and
    /// that refusal surfaces as a red toast). Collapsed by
    /// default (owner, Dec 7, 2026): same pattern as Resolved
    /// Duplicates and Decided Rule Conflicts — tap the header to
    /// expand, INSTANT, no animation. First 20 + Show More,
    /// newest refund first.
    /// Every refund decision in one place (owner, Dec 16, 2026):
    /// linked, sent to a destination unlinked, held, restored.
    private var refundsCount: Int {
        viewModel.linkedRefunds.count + viewModel.decidedRefundDestinations.count
            + viewModel.decidedHeldRefunds.count + viewModel.visibleRestorations.count
    }

    private var linkedRefundsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                linkedRefundsExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "link")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                    Text("Refunds")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                    Spacer()
                    Text("\(refundsCount) decided")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                        .rotationEffect(.degrees(linkedRefundsExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Same as Resolved Duplicates: the subtitle is visible
            // while collapsed (the default), so the section says
            // what is behind it without opening it.
            if !linkedRefundsExpanded {
                FundsMuted(refundsCount == 0
                    ? "No refund decisions yet."
                    : "Tap to see every refund decision.")
            }
            if linkedRefundsExpanded {
                if refundsCount == 0 {
                    FundsMuted("No refund decisions yet.")
                }
                if !viewModel.decidedRefundDestinations.isEmpty {
                    FundsMuted("Sent Somewhere (Not Linked)")
                    ForEach(viewModel.decidedRefundDestinations) { decision in
                        DecidedRefundDestinationRow(
                            decision: decision,
                            refund: viewModel.decidedRefundDestinationTransactions[decision.refundId],
                            statusLine: decidedRefundDestinationStatusLine(for: decision)
                        )
                        Divider()
                    }
                }
                if !viewModel.decidedHeldRefunds.isEmpty {
                    FundsMuted("Held Refunds")
                    ForEach(viewModel.decidedHeldRefunds) { held in
                        HeldRefundRow(
                            held: held,
                            statusText: heldStatusText(held),
                            isBusy: viewModel.busyAction == "release-\(held.id.uuidString)",
                            onRelease: { Task { await viewModel.releaseHeldRefund(held) } }
                        )
                        Divider()
                    }
                }
                if !viewModel.visibleRestorations.isEmpty {
                    FundsMuted("Restorations")
                    ForEach(Array(viewModel.visibleRestorations.enumerated()), id: \.offset) { _, entry in
                        Text(restorationText(entry))
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                    }
                }
                if let error = viewModel.refundLinksError {
                    FundsErrorBox(error)
                } else if !viewModel.linkedRefunds.isEmpty {
                    FundsMuted("Linked to a Purchase")
                    let shown = Array(viewModel.linkedRefunds.prefix(linkedRefundsShownCount))
                    if viewModel.linkedRefunds.count > shown.count {
                        FundsMuted("Showing the first \(shown.count) of \(viewModel.linkedRefunds.count) linked refunds.")
                    }
                    ForEach(shown) { linked in
                        LinkedRefundRow(
                            linked: linked,
                            isBusy: viewModel.busyAction == "unlink-\(linked.refund.id.uuidString)",
                            onUnlink: { Task { await viewModel.unlinkLinkedRefund(linked) } }
                        )
                        if linked.id != shown.last?.id {
                            Divider()
                        }
                    }
                    if viewModel.linkedRefunds.count > shown.count {
                        FundsSmallTertiaryButton("Show More") {
                            linkedRefundsShownCount += 20
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
    }

}

/// One held-refund row. Its Release confirm hangs off the row's
/// own button (build 30 anchoring fix — see DuplicatePairCard).
private struct HeldRefundRow: View {
    let held: HeldRefund
    let statusText: String
    let isBusy: Bool
    let onRelease: () -> Void
    @State private var showReleaseConfirm = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(MoneyFormat.formatCents(held.heldCents))
                    .font(.system(size: 15, weight: .semibold))
                Text(statusText)
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
            }
            Spacer()
            // PR #62 (live Nov 9, 2026): the server releases on
            // status='held'; the 'pending' arm is kept only so a
            // legacy row is not stranded.
            if held.status == "held" || held.status == "pending" {
                FundsSmallPrimaryButton("Release", isBusy: isBusy) {
                    showReleaseConfirm = true
                }
                .appConfirmDialog(
                    isPresented: $showReleaseConfirm,
                    title: "Release Held Refund",
                    message: "Release \(MoneyFormat.formatCents(held.heldCents)) to spendable surplus? Any amount owed back is covered first.",
                    primaryTitle: "Release",
                    onPrimary: { onRelease() }
                )
            }
        }
    }
}

/// One decided rule conflict (owner, Dec 2, 2026 — Review tabs):
/// the two rules and the outcome, read-only — the decision is
/// already made, so there are no Keep Both / Merge buttons and no
/// editor taps. A rule deleted after the decision reads as
/// removed, not blank (same rule as the pending card).
private struct DecidedRuleConflictRow: View {
    let conflict: MerchantRuleConflict
    let ruleA: MerchantRule?
    let ruleB: MerchantRule?
    let statusLine: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MerchantRuleConflictRuleLines(rule: ruleA)
            MerchantRuleConflictRuleLines(rule: ruleB)
            Text(statusLine)
                .font(.system(size: 14))
                .foregroundStyle(DesignTokens.muted)
        }
    }
}

/// One linked refund (owner, Dec 2, 2026 — Review tabs): the
/// refund and the purchase it is linked to, with an Unlink action
/// — the same `unlink_refund` RPC the Transactions Actions sheet
/// already calls. Amounts keep their signs — a refund is negative,
/// its purchase positive — so the pair reads as money out and
/// money back. A refund whose purchase is gone still shows, with
/// no purchase line. The Unlink confirm hangs off the row's own
/// button (build 30 anchoring fix), mirroring ResolvedDuplicateRow.
private struct LinkedRefundRow: View {
    let linked: LinkedRefund
    let isBusy: Bool
    let onUnlink: () -> Void
    @State private var showUnlinkConfirm = false

    /// The confirm message — the purchase it is linked to, when
    /// known (same wording as the Transactions Actions sheet's
    /// unlink confirm).
    private var unlinkMessage: String {
        if let purchase = linked.purchase {
            return "This refund is linked to \(TransactionFormatting.displayMerchant(purchase.merchant)) — \(MoneyFormat.formatCents(purchase.amountCents)) · \(MoneyFormat.displayDay(purchase.date)). Unlink it? It will count as an unlinked refund again."
        }
        return "Unlink this refund? It will count as an unlinked refund again."
    }

    var body: some View {
        // Dec 4, 2026 (owner — vacation fix): the Unlink button
        // sits under the refund amount on the right (amount on
        // top, Unlink underneath), not as a grey pill beside the
        // amount. And each row now says whether the refund is
        // partial or full — the refund against the purchase it
        // is linked to, on the "→ Linked to" line. Dec 5, 2026
        // (audit S4): the merchant name and the "→ Linked to"
        // line are one line each. The coverage label leads the
        // line, so a long merchant name truncates the date, never
        // the label the Dec 4 fix added.
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 10) {
                    TransactionIconView(merchant: linked.refund.merchant, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(TransactionFormatting.displayMerchant(linked.refund.merchant))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                            .lineLimit(1)
                        Text("Refund · \(MoneyFormat.displayDay(linked.refund.date))")
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                    }
                }
                if let purchase = linked.purchase {
                    Text("→ Linked to \(linked.coverageLabel ?? "") · \(MoneyFormat.formatCents(purchase.amountCents)) · \(TransactionFormatting.displayMerchant(purchase.merchant)) · \(MoneyFormat.displayDay(purchase.date))")
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.muted)
                        .padding(.leading, 42)
                        .lineLimit(1)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Text(MoneyFormat.formatCents(linked.refund.amountCents))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                FundsSmallTertiaryButton("Unlink", isBusy: isBusy) {
                    showUnlinkConfirm = true
                }
                .appConfirmDialog(
                    isPresented: $showUnlinkConfirm,
                    title: "Unlink Refund",
                    message: unlinkMessage,
                    primaryTitle: "Unlink",
                    onPrimary: { onUnlink() }
                )
            }
        }
    }
}

/// One rule in a conflict pair, as two one-line texts (Dec 5,
/// 2026 — audit S4): the rule line is long by construction
/// (pattern + display + kind + match), so a single Text wraps
/// and a bare lineLimit(1) would truncate the kind/match tail.
/// Line 1 is the pattern and display name; line 2 is the kind
/// and match — each one line, so the kind/match tail is always
/// visible. Shared by the pending card, the decided row, and
/// the merge sheet, so the three never drift. A rule whose row
/// is gone (deleted after the flag was raised) reads as one
/// "Rule removed" line, not blank.
private struct MerchantRuleConflictRuleLines: View {
    let rule: MerchantRule?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let rule {
                Text("\"\(rule.patternText)\" — Shows as \(TransactionFormatting.displayMerchant(rule.displayName))")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
                Text(merchantRuleConflictKindLine(for: rule))
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
                    .lineLimit(1)
            } else {
                Text("Rule removed")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.muted)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The kind + match half of a conflict rule line: "Counts as
/// Charity · Includes" (kind omitted when the rule has none).
private func merchantRuleConflictKindLine(for rule: MerchantRule) -> String {
    var parts: [String] = []
    if let kind = rule.fixedKind {
        parts.append("Counts as \(kind.capitalized)")
    }
    parts.append(rule.matchType == "includes" ? "Includes" : "Exact")
    return parts.joined(separator: " · ")
}

/// One resolved-duplicate row (build 30 redesign: Title-Cased
/// names, one short status line). Build 52: a MERGED row now has
/// a real Restore button — one action per row — instead of the
/// repeated "Restore from Trash." label; restoring returns the
/// merged transaction to its stored prior state so it counts
/// again. A SEPARATE row keeps its Reopen button. Each confirm
/// hangs off its own button (build 30 anchoring fix).
private struct ResolvedDuplicateRow: View {
    let row: DuplicateCandidate
    let statusLine: String
    let isBusy: Bool
    let isRestoreBusy: Bool
    let onReopen: () -> Void
    let onRestore: () -> Void
    @State private var showReopenConfirm = false
    @State private var showRestoreConfirm = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(TransactionFormatting.displayMerchant(row.merchantA)) / \(TransactionFormatting.displayMerchant(row.merchantB))")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Text(statusLine)
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
                    .lineLimit(1)
            }
            Spacer()
            if row.status == "separate" {
                FundsSmallTertiaryButton("Reopen", isBusy: isBusy) {
                    showReopenConfirm = true
                }
                .appConfirmDialog(
                    isPresented: $showReopenConfirm,
                    title: "Reopen Duplicate Review",
                    message: "Show this pair in Possible Duplicates again?",
                    primaryTitle: "Reopen",
                    onPrimary: { onReopen() }
                )
            } else if row.status == "merged" {
                FundsSmallTertiaryButton("Restore", isBusy: isRestoreBusy) {
                    showRestoreConfirm = true
                }
                .appConfirmDialog(
                    isPresented: $showRestoreConfirm,
                    title: "Restore This Transaction",
                    message: "Restore this transaction so it counts again? The pair stays resolved.",
                    primaryTitle: "Restore",
                    onPrimary: { onRestore() }
                )
            }
        }
    }
}

/// One refund and all of its candidate purchases, as a single card
/// (Dec 2, 2026 — the Refund Links flood: one card per pair turned
/// two unlinked refunds into 28 cards). The refund is shown once at
/// the top; each exact candidate is one row with its own Link /
/// Dismiss. When more than one exact purchase matches, the card says
/// plainly the app can't tell them apart and offers Leave Unlinked —
/// the refund still counts against the week it is dated in, so
/// leaving it loses nothing. When there is no exact match, the card
/// shows a "Link to a purchase" picker instead: same-merchant
/// charges, newest first — tapping one links it, and a bigger
/// purchase just counts as a partial. Confirms hang off their own
/// buttons (build 30 anchoring fix).
private struct RefundLinkGroupCard: View {
    let group: RefundSuggestionGroup
    let isLeaveUnlinkedBusy: Bool
    let onLink: (RefundSuggestion) -> Void
    let onDismiss: (RefundSuggestion) -> Void
    /// Decide where the refund's money goes (owner, Dec 9, 2026 —
    /// refund choose-category): the destination and, for an event
    /// fund, its id. Replaces the old bare Leave Unlinked — the
    /// user now picks a fund when leaving a refund unlinked.
    let onDecideDestination: (RefundDestination, UUID?) -> Void
    /// The funds the picker offers: active event funds, and
    /// whether there is debt to pay down (Debt shows only then).
    let activeEventFunds: [EventFund]
    let hasDebt: Bool
    var debtCents: Int? = nil
    var fundNames: [String: String] = [:]
    let isPickerLinkBusy: (Transaction) -> Bool
    let onPickerLink: (Transaction, Transaction) -> Void
    @State private var showDestinationPicker = false
    let allPurchases: [Transaction]
    @State private var expanded = false
    @State private var pickerShownCount = 20
    @State private var pickerSearch = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Owner, Dec 16, 2026: compact pending rows — tap one
            // refund to expand its options; never every refund's
            // suggestions/search upfront.
            Button { expanded.toggle() } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(TransactionFormatting.displayMerchant(group.refund.merchant))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink).lineLimit(1)
                        Text("\(MoneyFormat.fmtLong(group.refund.date)) · ••\(group.refund.cardSuffix)")
                            .font(.system(size: 13)).foregroundStyle(DesignTokens.muted)
                    }
                    Spacer()
                    Text(TransactionFormatting.amountDisplay(for: group.refund).text)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(TransactionFormatting.amountDisplay(for: group.refund).color)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
            Divider()
            if !group.candidates.isEmpty {
                ForEach(group.candidates) { suggestion in
                    RefundLinkCandidateRow(
                        suggestion: suggestion,
                        warnIndistinguishable: group.hasExactMulti,
                        onLink: { onLink(suggestion) },
                        onDismiss: { onDismiss(suggestion) }
                    )
                    if suggestion.id != group.candidates.last?.id {
                        Divider()
                    }
                }
            }
            pickerSection
            }
        }
        .padding(12)
        .background(DesignTokens.inset)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    /// The Leave Unlinked action (owner, Dec 9, 2026 — refund
    /// choose-category): opens the destination picker — "Where
    /// should this refund go?" — listing all funds on the account.
    /// One per card: the candidates section shows it when there is
    /// more than one candidate; the picker section shows it when
    /// the candidates section does not — so a card never carries
    /// two. The ink outline is clearly distinct from the solid
    /// blue Link buttons. Dec 7, 2026 — compact, not full-width:
    /// the big outlined button was too large and ugly for this
    /// secondary action.
    private var leaveUnlinkedButton: some View {
        FundsInkOutlineButton("Leave Unlinked", isBusy: isLeaveUnlinkedBusy, isCompact: true, height: 48) {
            showDestinationPicker = true
        }
        .sheet(isPresented: $showDestinationPicker) {
            RefundDestinationPickerSheet(
                fundNames: fundNames,
                refund: group.refund,
                activeEventFunds: activeEventFunds,
                hasDebt: hasDebt,
                debtCents: debtCents,
                onPick: { destination, fundId in
                    showDestinationPicker = false
                    onDecideDestination(destination, fundId)
                }
            )
        }
    }

    /// "Link to a purchase": same-merchant charges the refund could
    /// belong to, newest first, first 20 plus Show More — the Review
    /// page's existing list pattern. A bigger purchase counts as a
    /// partial refund; the server fit check stays the guard.
    private var pickerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Link to a Purchase")
                .font(.system(size: 14, weight: .semibold))
            HStack(spacing: 8) {
                SharedSearchField("Search purchases", text: $pickerSearch)
                leaveUnlinkedButton
            }
            // Dec 6, 2026 — the picker had no way to leave the
            // refund unlinked: the only Leave Unlinked lived in
            // the exact-candidates section, which is empty when
            // there is no exact match. Offer it here, at the top
            // of the picker (before the long list, so it is seen
            // without scrolling), whenever the candidates section
            // does not already show it.
            let filtered = pickerSearch.trimmingCharacters(in: .whitespaces).isEmpty
                ? group.pickerCandidates
                : allPurchases.filter {
                    ($0.kind == .charge || $0.kind == .fundCharge || $0.kind == .charity || $0.kind == .expense)
                        && !$0.excluded && $0.state != .excluded && $0.state != .reversed
                        && $0.amountCents > 0 && $0.date <= group.refund.date
                        && SearchMatch.matches(query: pickerSearch, fields: [$0.merchant, $0.date, String($0.amountCents), MoneyFormat.formatCents($0.amountCents)])
                }.sorted {
                    // Search (owner, Dec 16, 2026): exact amount
                    // first, then newest — closeness sorting buried
                    // the $444.84 Amazon gift beyond the first page
                    // when searching "Amazon" for a $148.28 refund.
                    let ra = abs(group.refund.amountCents)
                    let ea = $0.amountCents == ra; let eb = $1.amountCents == ra
                    if ea != eb { return ea }
                    if $0.date != $1.date { return $0.date > $1.date }
                    return $0.id.uuidString > $1.id.uuidString
                }
            if filtered.isEmpty {
                FundsMuted("No matches.")
            }
            let shown = Array(filtered.prefix(pickerSearch.isEmpty ? pickerShownCount : max(pickerShownCount, 100)))
            ForEach(shown) { purchase in
                RefundLinkPickerRow(
                    refund: group.refund,
                    purchase: purchase,
                    isLinkBusy: isPickerLinkBusy(purchase),
                    onLink: { onPickerLink(group.refund, purchase) }
                )
                if purchase.id != shown.last?.id {
                    Divider()
                }
            }
            if filtered.count > shown.count {
                FundsSmallTertiaryButton("Show More (\(filtered.count - shown.count) more)") {
                    pickerShownCount += 100
                }
            }
        }
    }

    @ViewBuilder
    private func refundLinkSide(label: String, transaction: Transaction) -> some View {
        // The Amount row uses the one shared kind rule
        // (amountDisplay): money in green with "+", charity blue,
        // regular kinds ink — never red.
        let display = TransactionFormatting.amountDisplay(for: transaction)
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 14, weight: .bold))
            Text(TransactionFormatting.displayMerchant(transaction.merchant))
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
            labeledRow("Amount", display.text, valueColor: display.color)
            labeledRow("Date", MoneyFormat.fmtLong(transaction.date))
            labeledRow("Card", transaction.cardSuffix.isEmpty ? "—" : "••\(transaction.cardSuffix)")
            labeledRow("Source", sourceLabel(transaction.source))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func labeledRow(_ label: String, _ value: String, valueColor: Color? = nil) -> some View {
        HStack {
            Text(label).foregroundStyle(DesignTokens.muted)
            Spacer()
            Text(value).fontWeight(.medium).foregroundStyle(valueColor ?? DesignTokens.ink)
        }
        .font(.system(size: 14))
    }
}

/// Where a dismissed refund's money goes (owner, Dec 9, 2026 —
/// refund choose-category): the sheet the Leave Unlinked button
/// opens. One row per fund on the account — Spending, Tzedaka,
/// Extra Spending, each active event fund, and Debt when there is
/// debt to pay down. Each row names the money effect in plain
/// words. Tapping a row picks it at once (the decision is final,
/// so the row's note is the confirm — no second dialog).
struct RefundDestinationPickerSheet: View {
    var fundNames: [String: String] = [:]
    let refund: Transaction
    let activeEventFunds: [EventFund]
    let hasDebt: Bool
    /// Debt owed, named on the Pay Overspent row when known
    /// (owner, Dec 18, 2026: the option shows only when debt is
    /// above zero — never greyed — and says how much is owed).
    var debtCents: Int? = nil
    let onPick: (RefundDestination, UUID?) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Where should \(MoneyFormat.formatCents(abs(refund.amountCents))) go?")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    FundsMuted("This refund stays unlinked — pick where the money goes. You can change it later from Manage Refund.")
                }
                Section {
                    destinationRow(destination: .spending, fundId: nil)
                    destinationRow(destination: .tzedaka, fundId: nil)
                    destinationRow(destination: .extraSpending, fundId: nil)
                    ForEach(activeEventFunds) { fund in
                        destinationRow(destination: .eventFund, fundId: fund.id, name: fund.name)
                    }
                    if hasDebt {
                        destinationRow(destination: .debt, fundId: nil)
                    }
                }
            }
            .navigationTitle("Where Should It Go?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func destinationRow(destination: RefundDestination, fundId: UUID?, name: String? = nil) -> some View {
        Button {
            onPick(destination, fundId)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(name ?? destination.label(fundNames: fundNames))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                Text(destination == .debt && (debtCents ?? 0) > 0
                     ? "Pays down \(fundNames["debt"] ?? "Overspent (Past)") — \(MoneyFormat.formatCents(debtCents ?? 0)) owed"
                     : destination.effectNote(fundNames: fundNames))
                    .font(.system(size: 13))
                    .foregroundStyle(DesignTokens.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One candidate purchase row inside a grouped refund-link card:
/// purchase summary plus its own Link / Dismiss, each with its own
/// confirm. Dec 5, 2026 (audit P1, R-P7 twin): the isLinkBusy /
/// isDismissBusy plumbing is gone — the flags read busy keys
/// linkRefund / dismissSuggestion never set (both are optimistic
/// and never call guarded()), so they could never be true. The
/// picker row keeps its own isLinkBusy: that path DOES set a
/// busy key (guarded("link-<refund>|<purchase>")).
private struct RefundLinkCandidateRow: View {
    let suggestion: RefundSuggestion
    let warnIndistinguishable: Bool
    let onLink: () -> Void
    let onDismiss: () -> Void
    @State private var showLinkConfirm = false
    @State private var showDismissConfirm = false

    private var linkMessage: String {
        var message = "Link this \(TransactionFormatting.amountDisplay(for: suggestion.refund).text) refund from \(TransactionFormatting.displayMerchant(suggestion.refund.merchant)) to \(TransactionFormatting.displayMerchant(suggestion.purchase.merchant)) \(MoneyFormat.formatCents(suggestion.purchase.amountCents))?"
        if warnIndistinguishable {
            message += " The app can't tell these purchases apart — link only if you know this is the right one."
        }
        return message
    }

    var body: some View {
        // Owner, Dec 18, 2026: clean symmetrical row — the whole
        // row taps to link, amount and Link aligned in the right
        // column at the same heights as merchant and date.
        HStack(alignment: .center, spacing: 12) {
            Button {
                showLinkConfirm = true
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(TransactionFormatting.displayMerchant(suggestion.purchase.merchant))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                            .lineLimit(1)
                        Text("\(MoneyFormat.fmtLong(suggestion.purchase.date)) · ••\(suggestion.purchase.cardSuffix)")
                            .font(.system(size: 13))
                            .foregroundStyle(DesignTokens.muted)
                            .lineLimit(1)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(MoneyFormat.formatCents(suggestion.purchase.amountCents))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                        Text("Link")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DesignTokens.primary)
                    }
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .appConfirmDialog(
                isPresented: $showLinkConfirm,
                title: "Link Refund",
                message: linkMessage,
                primaryTitle: "Link Refund",
                onPrimary: { onLink() }
            )
            Button("Dismiss") {
                showDismissConfirm = true
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(DesignTokens.muted)
            .frame(minHeight: 48)
            .appConfirmDialog(
                isPresented: $showDismissConfirm,
                title: "Dismiss Suggestion",
                message: "Hide this suggestion? It will not be shown again.",
                primaryTitle: "Dismiss",
                onPrimary: { onDismiss() }
            )
        }
    }
}

/// One row of the "Link to a purchase" picker: purchase summary
/// plus its own Link, with its own confirm. No Dismiss — the picker
/// is a tool, not a suggestion list; a refund simply stays unlinked
/// when nothing is tapped. A bigger purchase counts as a partial
/// refund, and the confirm says so.
private struct RefundLinkPickerRow: View {
    let refund: Transaction
    let purchase: Transaction
    let isLinkBusy: Bool
    let onLink: () -> Void
    @State private var showLinkConfirm = false

    private var linkMessage: String {
        var message = "Link this \(TransactionFormatting.amountDisplay(for: refund).text) refund from \(TransactionFormatting.displayMerchant(refund.merchant)) to \(TransactionFormatting.displayMerchant(purchase.merchant)) \(MoneyFormat.formatCents(purchase.amountCents))?"
        if purchase.amountCents > abs(refund.amountCents) {
            message += " The purchase is bigger, so this counts as a partial refund."
        }
        return message
    }

    var body: some View {
        // Dec 4, 2026 (owner — vacation fix): the Link button
        // sits under the amount on the right, not on its own
        // line under the merchant name on the left — the
        // left-side button made every row thick for no reason.
        // Merchant + date on the left, amount on top-right
        // with Link underneath: one compact row.
        Button {
            if !isLinkBusy { showLinkConfirm = true }
        } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(TransactionFormatting.displayMerchant(purchase.merchant))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    Text("\(MoneyFormat.fmtLong(purchase.date)) · ••\(purchase.cardSuffix)")
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.muted)
                        .lineLimit(1)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(MoneyFormat.formatCents(purchase.amountCents))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    if isLinkBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Link")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DesignTokens.primary)
                    }
                }
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .appConfirmDialog(
            isPresented: $showLinkConfirm,
            title: "Link Refund",
            message: linkMessage,
            primaryTitle: "Link Refund",
            onPrimary: { onLink() }
        )
    }
}

// MARK: - One possible-duplicate comparison card (spec §9.4)
//
// Vertical comparison card: match line, flag-reason line, two sides
// (Keep / Possible duplicate) with labelled Amount / Date / Card /
// Source / Counts rows, and the two decision buttons BELOW the
// comparison — a proper two-button row, equal width and same
// height, both unmistakably buttons (owner, Nov 30, 2026). Merge
// keeps the canonical row and excludes the duplicate — it NEVER
// deletes a row. (The "Remember as same merchant" toggle that used
// to sit below the buttons is gone, owner Nov 30, 2026 — it was
// confusing and did nothing anyone could see.)

/// One "Possibly Same Merchant" pair (owner, Nov 30, 2026):
/// two spellings that look like the same merchant, the reason
/// the app thinks so, and the prominent two-button row — "Same
/// Merchant" solid blue, "Separate" the distinct outline, equal
/// width and same height (the duplicate cards' row). The app
/// only ever suggests — never auto-merges.
public struct MerchantPairCard: View {
    public let candidate: MerchantPairCandidate
    public let onSameMerchant: () -> Void
    public let onSeparate: () -> Void

    public init(candidate: MerchantPairCandidate, onSameMerchant: @escaping () -> Void, onSeparate: @escaping () -> Void) {
        self.candidate = candidate
        self.onSameMerchant = onSameMerchant
        self.onSeparate = onSeparate
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The two spellings, each with its icon tile — the
            // surviving entry first, the merged-away one second.
            HStack(spacing: 10) {
                TransactionIconView(merchant: candidate.survivingName, size: 32)
                Text(TransactionFormatting.displayMerchant(candidate.survivingName))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
            }
            HStack(spacing: 10) {
                TransactionIconView(merchant: candidate.mergedName, size: 32)
                Text(TransactionFormatting.displayMerchant(candidate.mergedName))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
            }
            Text(candidate.reason)
                .font(.system(size: 14))
                .foregroundStyle(DesignTokens.muted)
            // Same two-button row as the duplicate cards: equal
            // width, same height, solid blue vs outline. No two
            // adjacent buttons share a colour or treatment.
            HStack(spacing: 12) {
                Button {
                    onSameMerchant()
                } label: {
                    Text("Same Merchant")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
                Button {
                    onSeparate()
                } label: {
                    Text("Separate")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(OutlineButtonStyle())
            }
        }
        .padding(12)
        .background(DesignTokens.inset)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// One "Conflicting Merchant Rules" pair (build 140, owner Dec 2,
/// 2026 — TOIREM / TOIREMORG): two rules that can match the same
/// merchant but disagree on the name or the kind, the reason the
/// server flagged them, and the human's call — "Keep Both" when
/// both rules are wanted, "Merge" to fold them into one rule, or
/// tap a rule to fix it in the editor. The app only ever
/// suggests — never auto-merges, never auto-deletes a rule.
/// Merge is the ink outline beside solid-blue Keep Both (standing
/// button rule: no two adjacent buttons share a colour or
/// treatment). Merge only shows when both rules still exist — a
/// rule that is gone cannot be merged.
public struct MerchantRuleConflictCard: View {
    public let conflict: MerchantRuleConflict
    public let ruleA: MerchantRule?
    public let ruleB: MerchantRule?
    public let onKeepBoth: () -> Void
    public let onMerge: () -> Void
    public let onEditRule: (MerchantRule) -> Void

    public init(conflict: MerchantRuleConflict, ruleA: MerchantRule?, ruleB: MerchantRule?, onKeepBoth: @escaping () -> Void, onMerge: @escaping () -> Void, onEditRule: @escaping (MerchantRule) -> Void) {
        self.conflict = conflict
        self.ruleA = ruleA
        self.ruleB = ruleB
        self.onKeepBoth = onKeepBoth
        self.onMerge = onMerge
        self.onEditRule = onEditRule
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Each rule is its own tappable row — tap to fix it in
            // the editor. A removed rule is plain text, not a tap.
            if let ruleA {
                Button { onEditRule(ruleA) } label: {
                    HStack(spacing: 10) {
                        TransactionIconView(merchant: ruleA.displayName, size: 32)
                        MerchantRuleConflictRuleLines(rule: ruleA)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DesignTokens.muted)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                MerchantRuleConflictRuleLines(rule: nil)
            }
            if let ruleB {
                Button { onEditRule(ruleB) } label: {
                    HStack(spacing: 10) {
                        TransactionIconView(merchant: ruleB.displayName, size: 32)
                        MerchantRuleConflictRuleLines(rule: ruleB)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DesignTokens.muted)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                MerchantRuleConflictRuleLines(rule: nil)
            }
            Text(conflict.reason)
                .font(.system(size: 14))
                .foregroundStyle(DesignTokens.muted)
            if ruleA != nil && ruleB != nil {
                HStack(spacing: 12) {
                    Button {
                        onKeepBoth()
                    } label: {
                        Text("Keep Both")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    FundsInkOutlineButton("Merge") {
                        onMerge()
                    }
                }
            } else {
                Button {
                    onKeepBoth()
                } label: {
                    Text("Keep Both")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(12)
        .background(DesignTokens.inset)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// "Merge" picker for one conflicting pair (owner, Dec 2, 2026):
/// the two rules, the owner taps the one to KEEP, then Merge
/// confirms. The other rule's pattern becomes an extra spelling
/// of the kept rule — old rows re-apply and new rows match under
/// the kept name — and nothing is deleted. The first rule is
/// pre-selected, so Merge has a winner while either rule still
/// exists. Dec 5, 2026 (audit P5): if BOTH rules vanish between
/// opening the sheet and tapping Merge, the tap used to do
/// nothing at all — it now reports that in a red toast via
/// onNoWinner instead.
public struct MergeRuleConflictSheet: View {
    public let conflict: MerchantRuleConflict
    public let ruleA: MerchantRule?
    public let ruleB: MerchantRule?
    public let onMerge: (MerchantRule) -> Void
    public let onClose: () -> Void
    public let onNoWinner: () -> Void
    @State private var selectedWinnerId: UUID?

    public init(conflict: MerchantRuleConflict, ruleA: MerchantRule?, ruleB: MerchantRule?, onMerge: @escaping (MerchantRule) -> Void, onClose: @escaping () -> Void, onNoWinner: @escaping () -> Void = {}) {
        self.conflict = conflict
        self.ruleA = ruleA
        self.ruleB = ruleB
        self.onMerge = onMerge
        self.onClose = onClose
        self.onNoWinner = onNoWinner
        self._selectedWinnerId = State(initialValue: ruleA?.id ?? ruleB?.id)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: "Merge Rules", onClose: onClose)
            Text("Pick the rule to keep. The other rule keeps matching its own pattern, under the kept name. Nothing is deleted.")
                .font(.system(size: 14))
                .foregroundStyle(DesignTokens.muted)
            ForEach([ruleA, ruleB].compactMap { $0 }) { rule in
                Button { selectedWinnerId = rule.id } label: {
                    HStack(spacing: 10) {
                        TransactionIconView(merchant: rule.displayName, size: 32)
                        MerchantRuleConflictRuleLines(rule: rule)
                        Spacer()
                        Image(systemName: selectedWinnerId == rule.id ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 20))
                            .foregroundStyle(selectedWinnerId == rule.id ? DesignTokens.primary : DesignTokens.muted)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Button {
                if let winner = [ruleA, ruleB].compactMap({ $0 }).first(where: { $0.id == selectedWinnerId }) {
                    onMerge(winner)
                } else {
                    onNoWinner()
                }
            } label: {
                Text("Merge")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 20)
        // B9 (audit, Dec 14, 2026): fitted sheet (at the
        // presentation site), 600pt in regular width, surface
        // background, drag indicator — like every other
        // short fitted sheet.
        .popupSheetWidth()
        .presentationDragIndicator(.visible)
        .presentationBackground(DesignTokens.surface)
    }
}

public struct DuplicatePairCard: View {
    public let candidate: DuplicateCandidate
    public let keep: Transaction?
    public let duplicate: Transaction?
    public let onSamePurchase: () -> Void
    public let onSeparate: () -> Void
    @State private var showSamePurchaseConfirm = false
    @State private var showSeparateConfirm = false

    public init(
        candidate: DuplicateCandidate,
        keep: Transaction?,
        duplicate: Transaction?,
        onSamePurchase: @escaping () -> Void,
        onSeparate: @escaping () -> Void
    ) {
        self.candidate = candidate
        self.keep = keep
        self.duplicate = duplicate
        self.onSamePurchase = onSamePurchase
        self.onSeparate = onSeparate
    }

    private var matchLine: String {
        guard let keep, let duplicate else { return "Compare the two records below." }
        var parts: [String] = []
        if keep.amountCents == duplicate.amountCents { parts.append("Same Amount") }
        if keep.date == duplicate.date { parts.append("Same Date") }
        if keep.cardSuffix == duplicate.cardSuffix { parts.append("Same Card") }
        if keep.source == duplicate.source { parts.append("Same Source") }
        return parts.isEmpty ? "Compare the two records below." : parts.joined(separator: ", ")
    }

    /// Build 68 (owner, Nov 23, 2026 — the Toiremorg $1 pair):
    /// both rows are charity gifts (kind = charity), not purchases.
    /// The owner confirmed the two $1.00 Toiremorg rows (Nov 4
    /// bank + Nov 5 email) are the SAME gift reported twice, and
    /// he will tap "Same Purchase" himself once build 68 lands —
    /// so "Same Purchase" stays ENABLED for charity pairs (it is
    /// never hidden or disabled here), with copy that says plainly
    /// what merging does. Audit, Dec 1, 2026: the server follow-up
    /// has landed — `resolve_duplicate_candidate` now unlinks
    /// refunds on the duplicate instead of refusing when the kept
    /// row is not a live purchase (verified end to end in Proof
    /// Household 2: a charity+charity merge with a linked refund
    /// succeeds and the refund is unlinked). No data is changed
    /// here — nothing is resolved or excluded from this screen;
    /// the owner merges the pair himself.
    private var isCharityPair: Bool {
        guard let keep, let duplicate else { return false }
        return keep.kind == .charity && duplicate.kind == .charity
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(matchLine)
                .font(.system(size: 14, weight: .semibold))
            // Build 68: for a charity pair, one plain line says
            // what the pair is — two reports of one gift — so the
            // choice below reads in context.
            if isCharityPair {
                Text("Both rows are charity gifts — the same gift reported twice.")
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
            }
            HStack(alignment: .top, spacing: 16) {
                DuplicateSide(label: "Keep", transaction: keep, fallback: "Keep: transaction not found")
                DuplicateSide(label: "Possible Duplicate", transaction: duplicate, fallback: "Possible duplicate: transaction not found")
            }
            // Owner, Nov 30, 2026: with the toggle gone, the two
            // buttons are the whole action — a proper two-button
            // row, equal width and same height, both unmistakably
            // buttons. "Same Purchase" is solid blue; "Separate"
            // is the distinct outline (brand-blue border + text on
            // the card surface). The old grey tertiary fill was
            // invisible in dark mode — the exact same #2c2c2e as
            // the card behind it, which is why "Separate" did not
            // look tappable. No two adjacent buttons share a colour
            // or treatment (standing rule).
            HStack(spacing: 12) {
                // Build 30: the two confirms are CENTRED dialogs,
                // not popovers — the owner (Nov 15, 2026) wants the
                // Same Purchase explainer centred on the screen,
                // not anchored next to its button. (Build 74: all
                // Review confirms are the app-styled choice dialog
                // now — the system alert rendered both buttons
                // blue, and a confirmationDialog on iPad is a
                // popover, which is how the old root-anchored
                // dialogs ended up floating at the top of the page.)
                Button {
                    showSamePurchaseConfirm = true
                } label: {
                    Text("Same Purchase")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(DesignTokens.primaryFill)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                // Audit, Dec 1, 2026: the old `.disabled(isBusy)` +
                // `.opacity(isBusy ? 0.6 : 1.0)` here was dead code
                // — `resolveDuplicate` is optimistic and never sets
                // `busyAction` to "dedupe-<id>", so the grey-out
                // could never fire. Removed: no greyed-out buttons,
                // only buttons that work (standing rule). The
                // double-tap guard is the optimistic removal — a
                // second tap finds the candidate already gone.
                .appConfirmDialog(
                    isPresented: $showSamePurchaseConfirm,
                    title: "Same Purchase",
                    // Build 68: a charity pair merges two reports
                    // of ONE gift — the message uses the gift wording,
                    // not the generic purchase wording. Shortened
                    // Nov 25 (owner): two short sentences; the button
                    // and the side-by-side rows already say the rest.
                    message: isCharityPair
                        ? "One gift stays counted, the other is excluded. Nothing is deleted."
                        : "One stays counted, the other is excluded. Nothing is deleted.",
                    primaryTitle: "Same Purchase",
                    onPrimary: { onSamePurchase() }
                )
                Button {
                    showSeparateConfirm = true
                } label: {
                    Text("Separate")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(DesignTokens.surface)
                        .foregroundStyle(DesignTokens.primary)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(DesignTokens.primary, lineWidth: 1.5)
                        )
                }
                .buttonStyle(.plain)
                // Audit, Dec 1, 2026: dead `.disabled(isBusy)` +
                // `.opacity(...)` removed with the Same Purchase
                // button above — see that note.
                .appConfirmDialog(
                    isPresented: $showSeparateConfirm,
                    title: "Separate Purchases",
                    message: "Keep both transactions and never flag this pair again?",
                    primaryTitle: "Separate",
                    onPrimary: { onSeparate() }
                )
            }
        }
        .padding(12)
        .background(DesignTokens.inset)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

/// One flagged payment (owner, Nov 30, 2026 — P2P review queue,
/// layer 2, redesigned the same day): one compact line — monogram
/// tile, merchant name, amount, date — plus one row of four brand
/// chips and a quiet "Not a P2P payment" link. One tap answers —
/// no confirm dialog: the answer is a small teaching choice, and
/// the optimistic remove + toast confirm it at once (the same
/// instant-answer pattern as the duplicate resolve). The chips
/// share one neutral outline treatment, distinguished by their
/// brand icons; "Not a P2P payment" is the "none of these"
/// answer, not a peer of the brands, so it is a quiet link, not a
/// fifth chip. The DuplicateSide metadata dump (Amount / Date /
/// Card / Source / Counts) is gone — only the name, the amount,
/// and the date matter to the decision.
private struct P2PReviewCard: View {
    let item: P2PReviewItem
    let transaction: Transaction?
    let onResolve: (P2PMethodChoice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let transaction {
                P2PReviewHeader(transaction: transaction)
                P2PMethodChips(current: nil) { choice in
                    onResolve(choice)
                }
            } else {
                FundsMuted("Payment: transaction not found")
            }
        }
        .padding(12)
        .background(DesignTokens.inset)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

/// One flagged split refund (owner, Dec 1, 2026): the refund
/// line, the split purchase it came from with its parts, and two
/// destination chips — Spending, Tzedaka, and Exclude when
/// the purchase has an excluded part. One tap answers —
/// no confirm dialog: the answer is a small teaching choice, and
/// the optimistic remove + toast confirm it at once (the same
/// instant-answer pattern as the P2P review card). The two chips
/// share one neutral outline treatment, distinguished by their
/// icons, like the P2P brand chips.
private struct SplitRefundReviewCard: View {
    let item: SplitRefundReviewItem
    let refund: Transaction?
    let purchase: Transaction?
    let parts: [SplitAllocation]
    let onResolve: (SplitDestination) -> Void

    /// Spending and Tzedaka always; Exclude too when the purchase
    /// has an excluded part (owner, Dec 14, 2026) — a refund off
    /// the excluded part nets nowhere, like the part itself.
    private var splitRefundDestinations: [SplitDestination] {
        parts.contains { $0.destination == .excluded }
            ? [.spending, .tzedaka, .excluded]
            : [.spending, .tzedaka]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let refund {
                P2PReviewHeader(transaction: refund)
                if let purchase {
                    // Audit, Dec 1, 2026: when the parts have not
                    // loaded, `parts` is empty and the line below
                    // used to print "split $0.00 Tzedaka · $0.00
                    // Spending" — false $0s stated as fact. With
                    // no parts, show the purchase alone; the
                    // "which part" question below still stands.
                    // (`loadReviewCore` now loads the parts, so
                    // this is defence in depth, not the fix.)
                    if parts.isEmpty {
                        Text("Refund on \(TransactionFormatting.displayMerchant(purchase.merchant)) · \(MoneyFormat.fmtLong(purchase.date))")
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                    } else {
                        let partsLine = parts.map { "\(MoneyFormat.formatCents($0.amountCents)) \($0.destination.label)" }
                            .joined(separator: " · ")
                        Text("Refund on \(TransactionFormatting.displayMerchant(purchase.merchant)) · \(MoneyFormat.fmtLong(purchase.date)) — split \(partsLine)")
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                    }
                }
                Text("Which part does this refund come off?")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                HStack(spacing: 8) {
                    ForEach(splitRefundDestinations, id: \.self) { destination in
                        Button {
                            onResolve(destination)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: destination == .tzedaka ? "heart" : destination == .excluded ? "eye.slash" : "bag")
                                    .font(.system(size: 14, weight: .semibold))
                                Text(destination.label)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(DesignTokens.ink)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(DesignTokens.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(DesignTokens.border, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Refund counts against \(destination.label)")
                    }
                }
            } else {
                FundsMuted("Refund: transaction not found")
            }
        }
        .padding(12)
        .background(DesignTokens.inset)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

/// One decided split refund (owner, Dec 1, 2026): the refund
/// line with the "Spending · Decided Dec 1, 2026" status line.
/// Read-only — re-deciding is not in the server contract.
/// One decided refund destination (owner, Dec 9, 2026 — refund
/// choose-category): the refund row plus the destination it went
/// to and the date it was decided. Read-only — decisions are final.
private struct DecidedRefundDestinationRow: View {
    let decision: RefundDestinationDecision
    let refund: Transaction?
    let statusLine: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let refund {
                P2PReviewHeader(transaction: refund)
            } else {
                FundsMuted("Refund: transaction not found")
            }
            Text(statusLine)
                .font(.system(size: 13))
                .foregroundStyle(DesignTokens.muted)
        }
    }
}

private struct DecidedSplitRefundRow: View {
    let item: SplitRefundReviewItem
    let refund: Transaction?
    let statusLine: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let refund {
                P2PReviewHeader(transaction: refund)
            } else {
                FundsMuted("Refund: transaction not found")
            }
            Text(statusLine)
                .font(.system(size: 13))
                .foregroundStyle(DesignTokens.muted)
        }
    }
}

/// The one compact header line for a P2P payment: monogram tile,
/// merchant name (ALL CAPS, semibold) with the date muted
/// underneath, amount right-aligned under the one shared kind
/// rule (Income deep blue with "+", Spending ink).
private struct P2PReviewHeader: View {
    let transaction: Transaction

    var body: some View {
        let display = TransactionFormatting.amountDisplay(for: transaction)
        HStack(alignment: .top, spacing: 10) {
            Text(String(TransactionFormatting.displayMerchant(transaction.merchant).prefix(1)))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(DesignTokens.ink)
                .frame(width: 40, height: 40)
                .background(DesignTokens.chip)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(TransactionFormatting.displayMerchant(transaction.merchant))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
                Text(MoneyFormat.fmtLong(transaction.date))
                    .font(.system(size: 13))
                    .foregroundStyle(DesignTokens.muted)
            }
            Spacer()
            Text(display.text)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(display.color)
        }
    }
}

/// The four brand chips plus the quiet "Not a P2P payment" link
/// (owner, Nov 30, 2026 — P2P redesign): the same chips answer a
/// pending payment and change a decided one. `current` is the
/// answer already given, if any — it wears a blue border and a
/// checkmark, like the Actions sheet's Mark-as. One tap resolves
/// (pending) or applies the change (decided); tapping the current
/// chip is a no-op for the caller — the row just collapses.
/// The four brand chips (owner, Nov 30, 2026 — the P2P deciding
/// card): one tap resolves the payment method. Shared with the
/// Merchants editor, which shows the same chips for a merchant
/// that could be a P2P payment (see `MerchantEditorView`).
struct P2PMethodChips: View {
    let current: P2PMethodChoice?
    let onChoose: (P2PMethodChoice) -> Void

    private static let brands: [P2PMethodChoice] = [.zelle, .paypal, .venmo, .cashApp]

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                ForEach(Self.brands) { choice in
                    Button {
                        onChoose(choice)
                    } label: {
                        // Owner, Dec 1, 2026 (one-line rule): the
                        // icon sits ABOVE the label, not beside
                        // it — side by side, "Cash App" + its
                        // icon needed ~94pt in an ~83pt chip on
                        // iPhone and wrapped to two lines. Stacked,
                        // the label gets the whole chip width and
                        // stays on one line.
                        VStack(spacing: 4) {
                            TransactionIconView(merchant: "", p2pMethod: choice.ruleValue, size: 26)
                            Text(choice.label)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(DesignTokens.ink)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(DesignTokens.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(current == choice ? DesignTokens.primary : DesignTokens.border, lineWidth: current == choice ? 1.5 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .topTrailing) {
                        if current == choice {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(DesignTokens.primary)
                                .background(Circle().fill(DesignTokens.surface))
                                .offset(x: 6, y: -6)
                        }
                    }
                    .accessibilityLabel(current == choice ? "\(choice.label) (current)" : "Mark as \(choice.label)")
                }
            }
            Button {
                onChoose(.notP2P)
            } label: {
                HStack(spacing: 4) {
                    if current == .notP2P {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                    }
                    Text("Not a P2P payment")
                        .font(.system(size: 14))
                        .lineLimit(1)
                }
                .foregroundStyle(current == .notP2P ? DesignTokens.primary : DesignTokens.muted)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityLabel(current == .notP2P ? "Not a P2P payment (current)" : "Mark as not a P2P payment")
        }
    }
}

/// One decided payment (owner, Nov 30, 2026 — Decided Payments):
/// the row wears the brand icon of the answer (a nosign tile for
/// "Not P2P"), with the merchant, the amount, and the "Zelle ·
/// Decided Nov 30, 2026" status line. The blue Change link on the
/// status line expands the row inline to the same chips; tapping
/// a different chip applies it at once (optimistic + toast) and
/// the row collapses back. Tapping the chip that is already the
/// answer just collapses the row — no RPC, no toast. No confirm
/// dialog, no navigation.
private struct DecidedP2PRow: View {
    let item: P2PReviewItem
    let transaction: Transaction?
    let statusLine: String
    let onChange: (P2PMethodChoice) -> Void
    @State private var editing = false

    private var currentChoice: P2PMethodChoice? {
        P2PMethodChoice(rawValue: item.resolvedMethod ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                if let choice = currentChoice, choice != .notP2P {
                    TransactionIconView(merchant: "", p2pMethod: choice.ruleValue, size: 40)
                } else {
                    Image(systemName: "nosign")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                        .frame(width: 40, height: 40)
                        .background(DesignTokens.chip)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let transaction {
                        Text(TransactionFormatting.displayMerchant(transaction.merchant))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                            .lineLimit(1)
                    } else {
                        Text("Payment Not Found")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                    }
                    Text(statusLine)
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.muted)
                        .lineLimit(1)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if let transaction {
                        let display = TransactionFormatting.amountDisplay(for: transaction)
                        Text(display.text)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(display.color)
                    }
                    Button("Change") {
                        editing.toggle()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DesignTokens.primary)
                }
            }
            if editing {
                P2PMethodChips(current: currentChoice) { choice in
                    editing = false
                    if choice != currentChoice {
                        onChange(choice)
                    }
                }
            }
        }
    }
}

public struct DuplicateSide: View {
    public let label: String
    public let transaction: Transaction?
    public let fallback: String

    public init(label: String, transaction: Transaction?, fallback: String) {
        self.label = label
        self.transaction = transaction
        self.fallback = fallback
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 14, weight: .bold))
            if let transaction {
                Text(TransactionFormatting.displayMerchant(transaction.merchant))
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                // The Amount row uses the one shared kind rule
                // (amountDisplay): money in green with "+",
                // charity blue, regular kinds ink — never red.
                DuplicateDetailRow("Amount", TransactionFormatting.amountDisplay(for: transaction).text, valueColor: TransactionFormatting.amountDisplay(for: transaction).color)
                DuplicateDetailRow("Date", MoneyFormat.fmtLong(transaction.date))
                DuplicateDetailRow("Card", transaction.cardSuffix.isEmpty ? "—" : "••\(transaction.cardSuffix)")
                DuplicateDetailRow("Source", sourceLabel(transaction.source))
                DuplicateDetailRow("Counts", transaction.excluded ? "Excluded" : "Counted")
            } else {
                FundsMuted(fallback)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

public struct DuplicateDetailRow: View {
    public let label: String
    public let value: String
    /// Amount colour under the shared kind rule, when this row is
    /// an amount; nil keeps the inherited ink.
    public let valueColor: Color?

    public init(_ label: String, _ value: String, valueColor: Color? = nil) {
        self.label = label
        self.value = value
        self.valueColor = valueColor
    }

    public var body: some View {
        HStack {
            Text(label).foregroundStyle(DesignTokens.muted)
            Spacer()
            Text(value).fontWeight(.medium).foregroundStyle(valueColor ?? DesignTokens.ink)
        }
        .font(.system(size: 14))
    }
}
